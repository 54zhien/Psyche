//
//  AIChatViewModel+EditMessage.swift
//  Psyche
//

import AVFoundation
import Combine
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UIKit
import os.log

private let logger = AppLogger(category: "AIChatVM")

extension AIChatViewModel {
    /// Append text to the chat input, separated by a single space on each side of an existing draft so
    /// quoted snippets stay visually distinct.
    func appendToInputText(_ snippet: String) {
        let trimmed = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let startsWithFence = trimmed.hasPrefix("```")
        let tail = trimmed.hasSuffix("```") ? "\n" : " "
        if inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            inputText = trimmed + tail
        } else {
            let separator: String
            if startsWithFence {
                separator = inputText.hasSuffix("\n") ? "" : "\n"
            } else {
                separator = (inputText.last?.isWhitespace ?? false) ? "" : " "
            }
            inputText += separator + trimmed + tail
        }
    }

    /// Populate the input bar with the content of a user message for editing.
    func editMessage(_ messageId: UUID) {
        guard !isProcessing else { return }
        guard let idx = messages.firstIndex(where: { $0.id == messageId }),
              messages[idx].role == .user else { return }

        let msg = messages[idx]

        let text = Self.editableText(of: msg.content)

        if messageHasPastedRef(idx) {
            errorMessage = AppLocalized(
                "This message contains pasted content that can't be edited yet. Send a new message instead."
            )
            return
        }

        inputText = text
        editingMessageIndex = idx
        editingMessageId = msg.id
        editingOriginalText = text

        if !msg.attachments.isEmpty, let sid = sessionId {
            let uploadsDir = Self.psycheUploadsDir(for: sid)
            var restored: [InputAttachment] = []
            for meta in msg.attachments {
                let fileName = (meta.path as NSString).lastPathComponent
                let fileURL = uploadsDir.appendingPathComponent(fileName)
                guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
                let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("InputAttachments")
                try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                let cacheURL = cacheDir.appendingPathComponent(fileName)
                try? FileManager.default.removeItem(at: cacheURL)
                try? FileManager.default.copyItem(at: fileURL, to: cacheURL)

                let ext = (fileName as NSString).pathExtension.lowercased()
                let kind: InputAttachment.Kind
                if ["jpg", "jpeg", "png", "gif", "webp", "heic"].contains(ext) {
                    kind = .image
                } else if ["mp4", "mov", "m4v"].contains(ext) {
                    kind = .video
                } else {
                    kind = .document
                }
                restored.append(InputAttachment(fileName: fileName, cacheURL: cacheURL, kind: kind))
            }
            attachments = restored
        }

        scrollToBottomSignal.send()
        logger.info("✏️ editMessage idx=\(idx) text=\(text.count)ch attachments=\(msg.attachments.count)")
    }

    func cancelEdit() {
        clearEditingState()
        inputText = ""
        attachments = []
        logger.info("✏️ cancelEdit")
    }

    func clearEditingState() {
        editingMessageIndex = nil
        editingMessageId = nil
        editingOriginalText = nil
    }

    /// A user bubble's text as the composer shows it when editing: the `<user-attached-files>` block
    /// stripped.
    static func editableText(of content: String) -> String {
        guard let start = content.range(of: "<user-attached-files>") else { return content }
        let end = content.range(of: "</user-attached-files>")
        let endBound = end?.upperBound ?? content.endIndex
        return String(content[content.startIndex..<start.lowerBound] + content[endBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Re-find the bubble being edited.
    func resolveEditedBubbleIndex() -> Int? {
        if let id = editingMessageId, let i = messages.firstIndex(where: { $0.id == id }) {
            return i
        }
        if let i = editingMessageIndex, i < messages.count, messages[i].role == .user,
           Self.editableText(of: messages[i].content) == (editingOriginalText ?? "") {
            return i
        }
        return nil
    }

    /// Where a user bubble lives in agentHistory.
    enum UserBubbleSpan: Equatable {
        /// Linked by anchor: its entry is agentHistory[entry]; the bubbles at
        /// messages[firstBubble...lastBubble] that share the anchor were merged into that one entry by a queue
        /// drain (first == last otherwise).
        case linked(entry: Int, firstBubble: Int, lastBubble: Int)
        /// send() showed the bubble but has not appended its entry yet.
        case pending
        /// No usable link: the ordinal rule (the n-th user bubble is the n-th bubble entry). entry nil = not
        /// found.
        case unlinked(entry: Int?)
    }

    // [T-bubble-span] The ONE locator shared by retry, delete-from-here and
    // edit. It used to be three copies of an ordinal count ("the n-th user
    // bubble is the n-th bubble entry"), which breaks whenever the chat and
    // agentHistory are not 1:1 — a queue drain folds several queued bubbles
    // into one entry. Then edit kept the pre-edit message in the model's
    // context (the field report), retry re-ran with turns the chat had
    // removed, and delete left "deleted" turns in context. Every user bubble
    // is now linked to its entry by anchor (ChatMessage.historyAnchorId ↔
    // AgentMessage.anchorId, written where the entry is created); the ordinal
    // rule survives only as the fallback for an unlinked bubble.
    // Kept byte-identical with PsycheTests/Standalone/BubbleSpanTests.swift.
    // BEGIN locateUserBubble
    static func locateUserBubble(at idx: Int, uiRows: [(isUser: Bool, anchor: UUID?)], pending: Bool,
                                 historyRows: [(anchor: UUID, isBubble: Bool)]) -> UserBubbleSpan {
        if let anchor = uiRows[idx].anchor,
           let entry = historyRows.firstIndex(where: { $0.anchor == anchor }) {
            let group = uiRows.indices.filter { uiRows[$0].isUser && uiRows[$0].anchor == anchor }
            return .linked(entry: entry, firstBubble: group.first ?? idx, lastBubble: group.last ?? idx)
        }
        if pending { return .pending }
        let n = uiRows[...idx].filter { $0.isUser }.count
        var seen = 0
        for (i, row) in historyRows.enumerated() where row.isBubble {
            seen += 1
            if seen == n { return .unlinked(entry: i) }
        }
        return .unlinked(entry: nil)
    }
    // END locateUserBubble

    // [T-bubble-span] Where a span cuts. uiFrom: first `messages` index to
    // remove. historyFrom: first agentHistory index to remove (nil = none).
    // keptEntry (for retry): the entry re-run from. keepBubble (retry) keeps
    // the bubble's group and entry; otherwise (delete, edit) they go too.
    // A pending bubble has nothing in history yet; an unlinked one that even
    // the ordinal rule cannot place fails OPEN — history kept whole.
    // Kept byte-identical with PsycheTests/Standalone/BubbleSpanTests.swift.
    // BEGIN cutPoints
    static func cutPoints(for span: UserBubbleSpan, at idx: Int, keepBubble: Bool,
                          historyCount: Int) -> (uiFrom: Int, historyFrom: Int?, keptEntry: Int?) {
        switch span {
        case .linked(let entry, let first, let last):
            return (keepBubble ? last + 1 : first, keepBubble ? entry + 1 : entry, entry)
        case .pending:
            return (keepBubble ? idx + 1 : idx, nil, nil)
        case .unlinked(let entry?):
            return (keepBubble ? idx + 1 : idx, keepBubble ? entry + 1 : entry, entry)
        case .unlinked(nil):
            return (keepBubble ? idx + 1 : idx, nil, historyCount - 1)
        }
    }
    // END cutPoints

    /// Cut the chat and agentHistory at the user bubble at `idx`. keepBubble (retry) keeps the bubble and
    /// its entry - for a merged entry, through the group's LAST bubble - and removes what follows.
    @discardableResult
    func cutAtUserBubble(_ idx: Int, keepBubble: Bool, site: String) -> (span: UserBubbleSpan, keptEntry: Int?) {
        let span = Self.locateUserBubble(
            at: idx,
            uiRows: messages.map { ($0.role == .user, $0.role == .user ? $0.historyAnchorId : nil) },
            pending: messages[idx].awaitingHistoryEntry,
            historyRows: agentHistory.map { ($0.anchorId, Self.isUserBubbleEntry($0)) })
        let (uiFrom, historyFrom, keptEntry) = Self.cutPoints(for: span, at: idx, keepBubble: keepBubble,
                                                              historyCount: agentHistory.count)
        if case .unlinked(let entry) = span {
            logger.warning("[BubbleSpan] \(site): bubble idx=\(idx) is UNLINKED — ordinal fallback entry=\(entry.map(String.init) ?? "not found")")
        }
        if uiFrom < messages.count {
            for msg in messages[uiFrom...] where msg.role == .user && msg.awaitingHistoryEntry {
                abandonedPendingSendIds.insert(msg.id)
            }
            messages.removeSubrange(uiFrom...)
        }
        if let historyFrom, historyFrom < agentHistory.count {
            agentHistory.removeSubrange(historyFrom...)
        }
        logger.info("[BubbleSpan] \(site): idx=\(idx) span=\(String(describing: span)) keepBubble=\(keepBubble) → messages=\(messages.count) history=\(agentHistory.count)")
        return (span, keptEntry)
    }
}
