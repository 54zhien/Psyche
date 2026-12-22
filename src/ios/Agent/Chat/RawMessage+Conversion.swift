//
//  RawMessage+Conversion.swift
//  Psyche
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

// MARK: - UI Conversion

extension RawMessage {
    private static let attachmentISO8601Formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let attachmentFileRegex = try? NSRegularExpression(
        pattern: #"<file\s+path="([^"]*)"(?:\s+url="([^"]*)")?(?:\s+size="([^"]*)")?(?:\s+modified="([^"]*)")?\s*/>"#
    )

    /// Convert to ChatMessage for UI display.
    func toChatMessage(mediaResolver: (MediaRef) -> URL, showThinking: Bool = true) -> ChatMessage {
        let uiRole: ChatMessageRole = role == .user ? .user : .assistant

        var textContent = ""
        var blocks: [AssistantBlock] = []
        var userAttachments: [AttachmentMeta] = []

        /// Track the last known browser URL across tool blocks so actions like get_readable (which do not carry
        /// a url arg) can inherit it.
        var lastBrowserURL: String?

        for part in parts {
            switch part {
            case .text(let s):
                if role == .assistant, Self.isInternalBridgeText(s) { continue }
                if role == .assistant {
                    let visible = Self.stripSystemReminders(s)
                    if !visible.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        for segment in Self.splitLongAssistantText(visible) {
                            blocks.append(AssistantBlock(kind: .text, content: segment))
                        }
                    }
                }
                var displayStr = s
                if role == .user, s.contains("<user-attached-files>") {
                    let openTag = "<user-attached-files>"
                    let closeTag = "</user-attached-files>"
                    if let range = s.range(of: openTag) {
                        let endBound: String.Index
                        if let endRange = s.range(of: closeTag) {
                            endBound = endRange.upperBound
                            let body = String(s[range.upperBound..<endRange.lowerBound])

                            if body.contains("<file ") {
                                let nsBody = body as NSString
                                let matches = Self.attachmentFileRegex?.matches(in: body, range: NSRange(location: 0, length: nsBody.length)) ?? []
                                for match in matches {
                                    let path = match.range(at: 1).location != NSNotFound ? nsBody.substring(with: match.range(at: 1)) : ""
                                    let sizeStr = match.range(at: 3).location != NSNotFound ? nsBody.substring(with: match.range(at: 3)) : "0"
                                    let modStr = match.range(at: 4).location != NSNotFound ? nsBody.substring(with: match.range(at: 4)) : ""
                                    if !path.isEmpty {
                                        userAttachments.append(AttachmentMeta(
                                            path: path,
                                            size: Int(sizeStr) ?? 0,
                                            modified: Self.attachmentISO8601Formatter.date(from: modStr) ?? self.createdAt
                                        ))
                                    }
                                }
                            } else {
                                var currentPath: String?
                                var currentSize: Int?
                                var currentModified: Date?
                                for line in body.components(separatedBy: "\n") {
                                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                                    if trimmed.hasPrefix("- path: ") {
                                        if let path = currentPath {
                                            userAttachments.append(AttachmentMeta(
                                                path: path,
                                                size: currentSize ?? 0,
                                                modified: currentModified ?? self.createdAt
                                            ))
                                        }
                                        currentPath = String(trimmed.dropFirst("- path: ".count))
                                        currentSize = nil
                                        currentModified = nil
                                    } else if trimmed.hasPrefix("size: ") {
                                        currentSize = Int(trimmed.dropFirst("size: ".count))
                                    } else if trimmed.hasPrefix("modified: ") {
                                        currentModified = Self.attachmentISO8601Formatter.date(from: String(trimmed.dropFirst("modified: ".count)))
                                    }
                                }
                                if let path = currentPath {
                                    userAttachments.append(AttachmentMeta(
                                        path: path,
                                        size: currentSize ?? 0,
                                        modified: currentModified ?? self.createdAt
                                    ))
                                }
                            }
                        } else {
                            endBound = s.endIndex
                        }
                        displayStr = String(s[s.startIndex..<range.lowerBound] + s[endBound...])
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                if role == .user && !displayStr.isEmpty {
                    displayStr = Self.stripSystemReminders(displayStr)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if role == .user && !displayStr.isEmpty {
                    displayStr = Self.stripAttachmentMarkers(displayStr)
                }
                if !displayStr.isEmpty {
                    if !textContent.isEmpty { textContent += "\n" }
                    textContent += displayStr
                }

            case .mediaRef(let ref):
                let fileURL = mediaResolver(ref)
                if role == .user {
                    if PastePlaceholder.isPastedTextRef(ref) {
                        let size = ((try? FileManager.default
                            .attributesOfItem(atPath: fileURL.path)[.size]) as? Int) ?? 0
                        let pastedId = PastePlaceholder.idFromMediaRefFileName(ref.originalFileName)
                        let charCount = (try? String(contentsOf: fileURL, encoding: .utf8).count) ?? size
                        if let pastedId {
                            if !textContent.isEmpty { textContent += "\n" }
                            textContent += PastePlaceholder.literal(for: pastedId)
                        }
                        let rel = ref.relativePath as NSString
                        let realName = rel.lastPathComponent
                        let host = (rel.deletingLastPathComponent as NSString).lastPathComponent
                        userAttachments.append(AttachmentMeta(
                            path: "/var/psyche/\(host)/\(realName)",
                            size: size,
                            modified: Date(),
                            displayName: ref.originalFileName,
                            pastedId: pastedId,
                            pastedCharCount: charCount
                        ))
                    }
                } else {
                    let block = AssistantBlock(kind: .text, content: "")
                    block.imageFilePath = fileURL.path
                    blocks.append(block)
                }

            case .toolUse(let tu):
                let kind: AssistantBlockKind
                let content: String
                switch tu.name {
                case "shell_execute":
                    let cmd = extractCommandFromJSON(tu.input)
                    kind = .shellTool(command: cmd)
                    content = "$ \(cmd)"
                case "file_read":
                    let path = extractStringParam("path", from: tu.input)
                    kind = .fileReadTool(path: path)
                    content = "Reading \(path)..."
                case "file_write":
                    let path = extractStringParam("path", from: tu.input)
                    kind = .fileWriteTool(path: path)
                    content = "Writing \(path)..."
                case "file_edit":
                    let path = extractStringParam("path", from: tu.input)
                    kind = .fileEditTool(path: path)
                    content = "Editing \(path)..."
                case "browser_use":
                    let action = extractStringParam("action", from: tu.input)
                    kind = .browserTool(action: action)
                    content = "Browser: \(action)"
                    let argURL = extractStringParam("url", from: tu.input)
                    if !argURL.isEmpty {
                        lastBrowserURL = argURL
                    }
                case "read_image":
                    let path = extractStringParam("path", from: tu.input)
                    kind = .readImageTool(path: path)
                    content = "Reading image \(path)..."
                case "memory_write", "memory_get":
                    kind = .memoryTool(action: tu.name)
                    content = tu.name == "memory_write" ? "Writing memory..." : "Reading memory..."
                case AIChatViewModel.readOwnChatToolName:
                    kind = .memoryTool(action: tu.name)
                    content = "Searching my earlier chats..."
                case AIChatViewModel.listBotsToolName:
                    kind = .memoryTool(action: tu.name)
                    content = "Listing bots..."
                case AIChatViewModel.createBotToolName:
                    kind = .memoryTool(action: tu.name)
                    content = "Creating bot..."
                case AIChatViewModel.updateBotProfileToolName:
                    kind = .memoryTool(action: tu.name)
                    content = "Updating bot profile..."
                case AIChatViewModel.coordinateBotsToolName:
                    kind = .memoryTool(action: tu.name)
                    content = "Coordinating teammate bots..."
                case AIChatViewModel.handoffStatusToolName:
                    kind = .memoryTool(action: tu.name)
                    content = "Checking handoff status..."
                case AIChatViewModel.listRoomsToolName:
                    kind = .memoryTool(action: tu.name)
                    content = "Listing group rooms..."
                case AIChatViewModel.postToRoomToolName:
                    kind = .memoryTool(action: tu.name)
                    content = "Posting to group room..."
                case AIChatViewModel.createRoomToolName:
                    kind = .memoryTool(action: tu.name)
                    content = "Creating group room..."
                case BotGuides.toolName:
                    let topic = extractStringParam("topic", from: tu.input)
                    kind = .memoryTool(action: tu.name)
                    content = topic.isEmpty ? "Reading guide..." : "Reading guide: \(topic)"
                case SubAgentDefinition.toolName:
                    kind = .delegateTool(title: tu.description ?? "")
                    content = "Delegating..."
                case UserAskTool.name:
                    kind = .userAskTool
                    content = ""
                default:
                    kind = .shellTool(command: tu.name)
                    content = tu.name
                }
                let block = AssistantBlock(kind: kind, content: content, toolStatus: .running, toolUseId: tu.toolUseId)
                block.toolSummary = tu.description
                block.toolInputArgs = tu.input
                if case .browserTool = kind {
                    block.browserURL = lastBrowserURL
                }
                blocks.append(block)

            case .toolResult(let tr):
                if let blockIdx = blocks.lastIndex(where: { $0.toolUseId == tr.toolUseId }) {
                    blocks[blockIdx].content = ToolTitleReminder.stripForDisplay(tr.output)
                    switch tr.status {
                    case "cancelled": blocks[blockIdx].toolStatus = .cancelled
                    case "failed":    blocks[blockIdx].toolStatus = .failed(message: "")
                    case "success":   blocks[blockIdx].toolStatus = .success
                    default:          blocks[blockIdx].toolStatus = tr.success ? .success : .failed(message: "")
                    }
                    let ref = tr.mediaRef ?? tr.snapshot?.mediaRef
                    if let ref {
                        blocks[blockIdx].imageFilePath = mediaResolver(ref).path
                    }
                    if let pageURL = tr.pageURL, !pageURL.isEmpty {
                        blocks[blockIdx].browserURL = pageURL
                        lastBrowserURL = pageURL
                    }
                } else {
                    if !textContent.isEmpty { textContent += "\n" }
                    textContent += ToolTitleReminder.stripForDisplay(tr.output)
                }
            }
        }

        if showThinking, role == .assistant, let rc = reasoningContent, !rc.isEmpty {
            blocks.insert(AssistantBlock(kind: .thinking, content: rc), at: 0)
        }

        let msg = ChatMessage(role: uiRole, content: textContent, blocks: blocks)
        var seenPaths = Set<String>()
        msg.attachments = userAttachments.filter { seenPaths.insert($0.path).inserted }
        if let usage = tokenUsage {
            msg.usage = TokenUsage(
                inputTokens: usage.inputTokens,
                outputTokens: usage.outputTokens,
                cacheCreationTokens: usage.cacheCreationTokens,
                cacheReadTokens: usage.cacheReadTokens,
                latestContextTokens: usage.latestContextTokens ?? 0,
                estimatedRequestTokens: usage.estimatedRequestTokens ?? 0,
                estimatedFixedTokens: usage.estimatedFixedTokens ?? 0,
                calibrationModelId: usage.calibrationModelId,
                estimatorVersion: usage.estimatorVersion ?? 0
            )
            msg.completedAt = createdAt
        }
        msg.streamInterruptCount = streamInterruptCount
        if let e = errorInfo, !e.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            msg.error = e
        }
        return msg
    }

    /// Strip model-facing attachment markers from user display text.
    private static let attachmentMarkerRes: [NSRegularExpression] = [
        #"\[attached [A-Za-z]+:[^\]]*\]"#,
        #"\[image omitted to save context[^\]]*\]"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    static func stripAttachmentMarkers(_ s: String) -> String {
        var out = s
        if out.utf8.contains(UInt8(ascii: "[")) {
            for re in attachmentMarkerRes {
                let range = NSRange(out.startIndex..., in: out)
                out = re.stringByReplacingMatches(in: out, range: range, withTemplate: "")
            }
        }
        let lines = out.components(separatedBy: "\n")
        var cleaned: [String] = []
        var lastBlank = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let blank = trimmed.isEmpty
            if blank && lastBlank { continue }
            cleaned.append(line)
            lastBlank = blank
        }
        return cleaned.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Remove `<system-reminder>...</system-reminder>` segments from display text before display.
    static func splitLongAssistantText(_ text: String) -> [String] {
        guard text.count > longTextSplitThreshold else { return [text] }
        let segments = splitMarkdownIntoSegments(text, targetSize: longTextSegmentTarget)
        let rejoinedCount = segments.reduce(0) { $0 + $1.count }
        guard !segments.isEmpty, rejoinedCount >= text.count / 2 else { return [text] }
        return segments
    }

    /// Replies longer than this are split.
    private static let longTextSplitThreshold = 4000
    /// Target size per segment; the splitter overshoots to the next paragraph break, and never cuts inside
    /// a fenced code block.
    private static let longTextSegmentTarget = 4000

    /// Display only: see SystemReminderStripper.
    static func stripSystemReminders(_ text: String) -> String {
        SystemReminderStripper.strip(text)
    }
}

// BEGIN SystemReminderStripper
/// `<system-reminder>…</system-reminder>` is a reserved, model-only tag: the app and the model put
/// notes for the model in it (the answer to a deferred user_ask arrives as a user message ending in
/// one).
enum SystemReminderStripper {
    private static let name = Array("system-reminder".utf8)

    /// Removes every reminder region; text without one is returned as is.
    static func strip(_ text: String) -> String {
        guard text.utf8.contains(UInt8(ascii: "<")) else { return text }
        let bytes = Array(text.utf8)
        guard firstTag(bytes) != nil else { return text }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var depth = 0
        var i = 0
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "<"), let t = tag(in: bytes, at: i) {
                if t.closing {
                    if depth > 0 { depth -= 1 }
                } else {
                    depth += 1
                }
                i = t.end
                continue
            }
            if depth == 0 { out.append(bytes[i]) }
            i += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The text a user bubble shows: the message minus the attached-files metadata block and every
    /// reminder, trimmed.
    static func userBubbleText(_ content: String) -> String {
        var text = content
        if let start = text.range(of: "<user-attached-files>") {
            let end = text.range(of: "</user-attached-files>")
            let endBound = end?.upperBound ?? text.endIndex
            text = String(text[text.startIndex..<start.lowerBound] + text[endBound...])
        }
        return strip(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstTag(_ bytes: [UInt8]) -> Int? {
        var i = 0
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "<"), tag(in: bytes, at: i) != nil { return i }
            i += 1
        }
        return nil
    }

    /// `<system-reminder>` or `</system-reminder>` (any case, optional spaces before `>`) starting at `i`:
    /// whether it closes, and the index after it.
    private static func tag(in bytes: [UInt8], at i: Int) -> (closing: Bool, end: Int)? {
        guard i >= 0, i < bytes.count, bytes[i] == UInt8(ascii: "<") else { return nil }
        var j = i + 1
        var closing = false
        if j < bytes.count, bytes[j] == UInt8(ascii: "/") { closing = true; j += 1 }
        guard j + name.count <= bytes.count else { return nil }
        for k in 0..<name.count {
            var b = bytes[j + k]
            if b >= 65, b <= 90 { b += 32 }
            if b != name[k] { return nil }
        }
        j += name.count
        while j < bytes.count, bytes[j] == UInt8(ascii: " ") { j += 1 }
        guard j < bytes.count, bytes[j] == UInt8(ascii: ">") else { return nil }
        return (closing, j + 1)
    }
}
// END SystemReminderStripper

// MARK: - AgentMessage Conversion

extension RawMessage {
    /// Convert to an AgentMessage for rebuilding agent history on session load.
    func toAgentMessage(mediaResolver: (MediaRef) -> URL) -> AgentMessage {
        let agentRole: AgentMessage.Role = role == .user ? .user : .assistant
        var agentParts: [AgentContentPart] = []

        for part in parts {
            switch part {
            case .text(let s):
                agentParts.append(.text(s))
            case .mediaRef(let ref):
                if PastePlaceholder.isPastedTextRef(ref) {
                    if let data = try? Data(contentsOf: mediaResolver(ref)),
                       let s = String(data: data, encoding: .utf8) {
                        agentParts.append(.text(s))
                    } else {
                        agentParts.append(.text(PastePlaceholder.unavailableMarker))
                    }
                } else if let image = Self.rebuiltImagePart(ref, mediaResolver: mediaResolver) {
                    agentParts.append(image)
                }
            case .toolUse(let tu):
                let input = parseJSONToDict(tu.input)
                agentParts.append(.toolUse(id: tu.toolUseId, name: tu.name, input: input))
            case .toolResult(let tr):
                let (imgData, imgMime) = Self.rebuiltToolResultImage(tr.mediaRef, mediaResolver: mediaResolver)
                agentParts.append(.toolResult(id: tr.toolUseId, name: "", content: tr.output, isError: !tr.success, imageData: imgData, imageMimeType: imgMime, imageLinuxPath: tr.mediaRef?.linuxPath))
            }
        }

        var msg = AgentMessage(role: agentRole, parts: agentParts)
        msg.reasoningContent = reasoningContent
        msg.reasoningEcho = ReasoningEcho(persistedJSON: reasoningEchoJSON)
        return msg
    }
}

// MARK: - Images on session reload [T-image-real-seams]

// BEGIN RebuildImageParts
extension RawMessage {
    /// A user-message image ref read back as `.imageData`, or nil when the media file is gone -
    /// toAgentMessage then drops it without a trace.
    static func rebuiltImagePart(_ ref: MediaRef, mediaResolver: (MediaRef) -> URL) -> AgentContentPart? {
        var agentParts: [AgentContentPart] = []
        if let data = try? Data(contentsOf: mediaResolver(ref)) {
            agentParts.append(.imageData(data: data, mimeType: ref.mimeType, linuxPath: ref.linuxPath))
        }
        return agentParts.first
    }

    /// A tool result's image read back from its mediaRef: the file's bytes and their sniffed MIME (falling
    /// back to the stored one), or (nil, nil) when there is no ref or the file is gone.
    static func rebuiltToolResultImage(_ mediaRef: MediaRef?, mediaResolver: (MediaRef) -> URL) -> (data: Data?, mimeType: String?) {
        var imgData: Data? = nil
        var imgMime: String? = nil
        if let ref = mediaRef {
            let fileURL = mediaResolver(ref)
            if let data = try? Data(contentsOf: fileURL) {
                imgData = data
                imgMime = Self.sniffImageMimeType(data) ?? ref.mimeType
            }
        }
        return (imgData, imgMime)
    }

    /// Detect actual image format from file magic bytes.
    private static func sniffImageMimeType(_ data: Data) -> String? {
        guard data.count >= 3 else { return nil }
        let bytes = [UInt8](data.prefix(4))
        if bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF {
            return "image/jpeg"
        }
        if data.count >= 4 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47 {
            return "image/png"
        }
        if data.count >= 4 && bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38 {
            return "image/gif"
        }
        if data.count >= 4 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 {
            return "image/webp"
        }
        return nil
    }
}
// END RebuildImageParts

// MARK: - JSON Helpers for UI Conversion

private func extractCommandFromJSON(_ json: String) -> String {
    extractStringParam("command", from: json)
}

private func extractStringParam(_ key: String, from json: String) -> String {
    guard let data = json.data(using: .utf8),
          let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let value = dict[key] as? String else {
        return ""
    }
    return value
}
