import Combine
import Foundation
import UIKit

struct PreparedConversationInput {
    let raw: RawMessage
    let message: AgentMessage
}

extension AIChatViewModel {
    /// Capture the draft once, immediately show a normal bubble and stage
    /// its own durable record. Never launch a second provider from here.
    func acceptConversationInput(text: String, files: [InputAttachment]) {
        guard !text.isEmpty || !files.isEmpty else { return }
        let pasted = planPastedCards(for: text)
        let bubble = ChatMessage(role: .user, content: text)
        bubble.awaitingHistoryEntry = true
        bubble.attachments = pasted.metas
        bubble.inputAttachments = files
        // Keep follow-ups visible while the peer is working. A pending row
        // is not an input to the current assistant response.
        bubble.isQueued = isolatedBotTurn != nil
        messages.append(bubble)
        if isolatedBotTurn == nil { programmaticSilentTurn = false }
        let previous = conversationInputs.entries.last?.value
        let staging = Task { @MainActor [self] () -> PreparedConversationInput? in
            _ = await previous?.value
            await ensureSession()
            guard let sid = sessionId else { return nil }
            var parts: [AgentContentPart] = []
            var stored: [String: [ContentPart]] = [:]
            if !files.isEmpty {
                let directory = Self.psycheUploadsDir(for: sid)
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let mounted = processAttachments(files, uploadsDir: directory,
                    nowStr: ISO8601DateFormatter().string(from: bubble.timestamp)) { name in
                    bubble.error = AppLocalized("Attachment unavailable") + " · " + name
                }
                guard mounted.metas.count == files.count else { return nil }
                parts += mounted.parts
                bubble.attachments = mounted.metas + pasted.metas
            }
            if !text.isEmpty {
                if !pasted.plan.isEmpty, let consumed = await consumePastedDraft(
                    text, sessionId: sid, plannedFileIds: pasted.plan
                ) {
                    parts.append(.text(consumed.modelText))
                    stored[consumed.modelText] = consumed.storedParts
                    let extra = consumed.liveCardMetas.filter { meta in
                        !bubble.attachments.contains { $0.path == meta.path }
                    }
                    bubble.attachments.append(contentsOf: extra)
                } else {
                    parts.append(.text(text))
                }
            }
            guard !parts.isEmpty else { return nil }
            var message = AgentMessage(role: .user, parts: parts)
            message.anchorId = bubble.id
            guard let raw = await buildRawMessage(message, pastedParts: stored,
                                                  messageID: bubble.id.uuidString, submittedAt: bubble.timestamp),
                  raw.sessionId == sid, await ChatStore.shared.stageConversationInput(raw) else { return nil }
            message.dbMessageId = raw.id
            if !files.isEmpty || !pasted.plan.isEmpty {
                bubble.inputAttachments = []
                NotificationCenter.default.post(name: .psycheUserAttachmentsMounted, object: bubble.id)
                Self.cleanupAttachmentFiles(files)
            }
            return PreparedConversationInput(raw: raw, message: message)
        }
        conversationInputs.accept(id: bubble.id, value: staging)
        if isolatedBotTurn == nil {
            interruptUnansweredStream?()
            supersedePendingUserAsk()
        }
        scrollToBottomSignal.send()
    }

    /// Only the owner of the provider loop calls this at a request boundary.
    /// IDs arriving during an await remain available to the next boundary.
    func admitConversationInputs(_ snapshot: [ConversationInputs<Task<PreparedConversationInput?, Never>>.Entry]) async -> UUID? {
        var last: UUID?
        for entry in snapshot {
            let prepared = await entry.value.value
            guard !Task.isCancelled else { break }
            guard conversationInputs.remove(entry.id) != nil else { continue }
            guard let bubble = messages.first(where: { $0.id == entry.id }) else {
                if let prepared { await ChatStore.shared.discardConversationInput(id: prepared.raw.id) }
                continue
            }
            bubble.awaitingHistoryEntry = false
            guard let prepared, sessionId == prepared.raw.sessionId else {
                bubble.error = bubble.error ?? AppLocalized("Unable to save this message. Please resend.")
                if !bubble.inputAttachments.isEmpty, editingMessageIndex == nil {
                    inputText = [bubble.content, inputText].filter { !$0.isEmpty }.joined(separator: "\n")
                    attachments.insert(contentsOf: bubble.inputAttachments, at: 0)
                    bubble.inputAttachments = []
                }
                errorMessage = bubble.error
                continue
            }
            guard await ChatStore.shared.commitConversationInput(prepared.raw) else {
                bubble.error = AppLocalized("Unable to save this message.")
                errorMessage = bubble.error
                continue
            }
            finishScheduledExecution(phase: .interrupted)
            agentHistory.append(prepared.message)
            bubble.historyAnchorId = prepared.message.anchorId
            bubble.historySourceIds.insert(prepared.raw.id)
            last = bubble.id
        }
        return last
    }

    /// A tool continuation keeps the same run and token accounting, but its
    /// text belongs below the new human bubbles. Reuse a blank placeholder.
    func continueConversation(after inputID: UUID, assistantID: UUID, usage: TokenUsage) -> Int? {
        guard let old = messages.firstIndex(where: { $0.id == assistantID }),
              let user = messages.firstIndex(where: { $0.id == inputID }) else { return nil }
        let prior = messages[old]
        if prior.isUnanswered {
            prior.blocks.removeAll()
            prior.isAwaitingModelResponse = true
            if old == user + 1 { return old }
            var reordered = messages
            reordered.remove(at: old)
            let next = old < user ? user : user + 1
            reordered.insert(prior, at: next)
            messages = reordered
            return next
        } else {
            prior.isAwaitingModelResponse = false
            prior.completedAt = Date()
            prior.usage = usage
        }
        guard let anchor = messages.firstIndex(where: { $0.id == inputID }) else { return nil }
        messages.insert(ChatMessage(role: .assistant, content: "", blocks: []), at: anchor + 1)
        scrollToBottomSignal.send()
        return anchor + 1
    }
}
