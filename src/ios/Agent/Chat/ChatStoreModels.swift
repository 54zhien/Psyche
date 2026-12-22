//
//  ChatStoreModels.swift
//  Psyche
//

import Foundation
import SQLite3
import SwiftAnthropic
import UIKit
import os.log

// MARK: - Sync Data Types

struct SyncDevice: Identifiable {
    let id: String
    var deviceName: String
    var zoneName: String
    var lastSeen: Date
    var osVersion: String
    /// Content types this device is uploading.
    var uploadTypes: [String]
}

struct RemoteMemory: Identifiable {
    let id: String
    let deviceId: String
    var fileName: String
    var content: String
    var updatedAt: Date
}

enum SyncStatus: Equatable {
    case idle
    case syncing
    case error(String)
    case disabled
}

// MARK: - Data Model

/// A chat session (conversation thread).
struct ChatSession: Identifiable, Codable, Hashable {
    let id: String
    var title: String?
    var category: String?
    let modelId: String
    let createdAt: Date
    var updatedAt: Date
    var lastMessage: String?
    var source: String?
    var lastSyncedAt: Date?
    var remoteDeviceId: String?
    var remoteDeviceName: String?
    var pinnedAt: Date?
    var folderId: String?
    /// Non-nil ⇒ this is a hidden CHILD session (a helper run spawned by `delegate_task`, later also
    /// `psyche-scheduled --target child-of-current`).
    var parentSessionId: String?
    /// The parent's `delegate_task` tool_use id that spawned this child, or nil for a child created without
    /// a tool block (scheduled, P2).
    var parentToolUseId: String?
    /// Non-nil ⇒ this session is a continuous conversation segment owned by a Bot.
    var botId: String? = nil
    /// 1-based segment counter for a Bot's continuous thread (incremented on /new-part).
    var segmentIndex: Int? = nil
    /// True once superseded by a newer segment via /new-part.
    var isArchivedSegment: Bool? = nil

    /// Whether this session is a hidden child of another session.
    var isChild: Bool { parentSessionId != nil }

    /// Whether this session is from a remote device (read-only).
    var isRemote: Bool { remoteDeviceId != nil }

    /// Whether this session is pinned to the top of the list.
    var isPinned: Bool { pinnedAt != nil }

    /// Whether this session belongs to a folder.
    var isFiled: Bool { folderId != nil }

    /// Whether this session is a continuous segment owned by a Bot.
    var isBotSession: Bool { botId != nil }

    /// 1-based segment counter; rows written before the column existed read as 1.
    var effectiveSegmentIndex: Int { segmentIndex ?? 1 }

    /// Whether /new-part superseded this segment.
    var isArchivedBotSegment: Bool { isArchivedSegment ?? false }

    // MARK: - Equatable / Hashable (cheap, content-via-proxy)
    static func == (lhs: ChatSession, rhs: ChatSession) -> Bool {
        lhs.id == rhs.id
            && lhs.updatedAt == rhs.updatedAt
            && lhs.pinnedAt == rhs.pinnedAt
            && lhs.folderId == rhs.folderId
            && lhs.parentSessionId == rhs.parentSessionId
            && lhs.title == rhs.title
            && lhs.category == rhs.category
            && lhs.source == rhs.source
            && lhs.lastSyncedAt == rhs.lastSyncedAt
            && lhs.remoteDeviceId == rhs.remoteDeviceId
            && lhs.remoteDeviceName == rhs.remoteDeviceName
            && lhs.botId == rhs.botId
            && lhs.segmentIndex == rhs.segmentIndex
            && lhs.isArchivedSegment == rhs.isArchivedSegment
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(updatedAt)
    }
}

/// A user-created folder that groups sessions on the home list.
struct ChatFolder: Identifiable, Codable, Hashable {
    let id: String
    var name: String
    var icon: String?
    var color: String?
    var origin: String
    var sortIndex: Int
    var pinnedAt: Date?
    /// One-sentence description (≤100 chars).
    var desc: String?
    let createdAt: Date
    var updatedAt: Date

    var isPinned: Bool { pinnedAt != nil }

    init(
        id: String = UUID().uuidString,
        name: String,
        icon: String? = nil,
        color: String? = nil,
        origin: String = "manual",
        sortIndex: Int = 0,
        pinnedAt: Date? = nil,
        desc: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.color = color
        self.origin = origin
        self.sortIndex = sortIndex
        self.pinnedAt = pinnedAt
        self.desc = desc
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

struct SessionMenuExcerpt: Sendable {
    let isUser: Bool
    let text: String
}

/// Role for a raw message turn.
enum MessageRole: String, Codable {
    case user
    case assistant
}

/// Reference to a media file stored in Library/PsycheChat/psyche/<sessionId>/.
struct MediaRef: Codable, Hashable {
    let id: String
    let relativePath: String
    let mimeType: String
    let originalFileName: String?
    /// iSH-visible linux path the file is mirrored to.
    let linuxPath: String?

    init(id: String, relativePath: String, mimeType: String, originalFileName: String?, linuxPath: String? = nil) {
        self.id = id
        self.relativePath = relativePath
        self.mimeType = mimeType
        self.originalFileName = originalFileName
        self.linuxPath = linuxPath
    }
}

/// A tool call requested by the assistant.
struct ToolUse: Codable, Hashable {
    let toolUseId: String
    let name: String
    let input: String
    let description: String?
    let thoughtSignature: String?
}

/// A snapshot captured from a tool execution result.
struct ToolSnapshot: Codable, Hashable {
    enum SnapshotType: String, Codable, Hashable {
        case text
        case image
    }
    let type: SnapshotType
    let text: String?
    let mediaRef: MediaRef?
    let duration: TimeInterval?
}

/// Result of executing a tool.
struct ToolResult: Codable, Hashable {
    let toolUseId: String
    let output: String
    let success: Bool
    let mediaRef: MediaRef?
    let snapshot: ToolSnapshot?
    /// Final page URL after browser tool execution (for display in tool detail sheet).
    let pageURL: String?
    /// Terminal execution status: "success" | "failed" | "cancelled".
    let status: String?

    /// Truncate a URL to at most `maxLength` characters by eliding the middle.
    static func truncateURL(_ url: String, maxLength: Int = 512) -> String {
        guard url.count > maxLength else { return url }
        let marker = "…[truncated]…"
        let keep = (maxLength - marker.count) / 2
        let head = String(url.prefix(keep))
        let tail = String(url.suffix(keep))
        return head + marker + tail
    }
}

/// A single content part within a message - the atomic unit.
enum ContentPart: Codable, Hashable {
    case text(String)
    case mediaRef(MediaRef)
    case toolUse(ToolUse)
    case toolResult(ToolResult)

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case type
        case value
    }

    private enum PartType: String, Codable {
        case text
        case mediaRef
        case toolUse
        case toolResult
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .text(let s):
            try container.encode(PartType.text, forKey: .type)
            try container.encode(s, forKey: .value)
        case .mediaRef(let ref):
            try container.encode(PartType.mediaRef, forKey: .type)
            try container.encode(ref, forKey: .value)
        case .toolUse(let tu):
            try container.encode(PartType.toolUse, forKey: .type)
            try container.encode(tu, forKey: .value)
        case .toolResult(let tr):
            try container.encode(PartType.toolResult, forKey: .type)
            try container.encode(tr, forKey: .value)
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let partType = try container.decode(PartType.self, forKey: .type)
        switch partType {
        case .text:
            self = .text(try container.decode(String.self, forKey: .value))
        case .mediaRef:
            self = .mediaRef(try container.decode(MediaRef.self, forKey: .value))
        case .toolUse:
            self = .toolUse(try container.decode(ToolUse.self, forKey: .value))
        case .toolResult:
            self = .toolResult(try container.decode(ToolResult.self, forKey: .value))
        }
    }
}

/// A compact boundary marker in a session's message history.
struct CompactMarker: Identifiable, Codable {
    let id: String
    let sessionId: String
    /// LLM-generated summary of the compacted messages.
    let summary: String
    /// LEGACY: sort_order of the first message AFTER the compacted range.
    let firstKeptSortOrder: Int
    /// Number of raw messages that were compacted.
    let compactedCount: Int
    let createdAt: Date
    /// LEGACY: sort_order of the UI boundary message.
    let uiBoundarySortOrder: Int?
    /// LEGACY: DB message ID of the boundary message (pre-Phase A name for firstKeptMessageId).
    let boundaryMessageId: String?
    /// PRIMARY: DB message ID of the first kept (active-region) message.
    let firstKeptMessageId: String?
    /// PRIMARY: DB message ID of the last compacted message (right edge of the compacted range).
    let lastCompactedMessageId: String?
    /// Marker schema version. 1 = legacy multi-field model (firstKept/boundary/ sortOrder fallback chain).
    var version: Int = 1
}

/// Token usage stats stored with a message.
struct StoredTokenUsage: Codable, Hashable {
    var inputTokens: Int
    var outputTokens: Int
    var cacheCreationTokens: Int
    var cacheReadTokens: Int
    var latestContextTokens: Int?
    /// See TokenUsage.estimatedRequestTokens.
    var estimatedRequestTokens: Int? = nil
    var estimatedFixedTokens: Int? = nil
    var calibrationModelId: String? = nil
    /// ContextSizeMeter.estimatorVersion at the time `estimatedRequestTokens` was taken.
    var estimatorVersion: Int? = nil
}

/// A single message in the conversation (one "turn").
struct RawMessage: Identifiable, Codable, Hashable {
    let id: String
    let sessionId: String
    let role: MessageRole
    let parts: [ContentPart]
    let createdAt: Date
    var tokenUsage: StoredTokenUsage?
    /// Reasoning content from thinking models (Kimi, DeepSeek, QwQ, etc.) - must be echoed back.
    var reasoningContent: String?
    /// Number of mid-stream auto-retries that occurred before this message completed successfully. 0 means
    /// no interruption.
    var streamInterruptCount: Int = 0
    /// Database sort_order value.
    var sortOrder: Int = 0
    /// Device-local error string for a failed assistant turn.
    var errorInfo: String? = nil

    /// The model that actually produced this message, snapshotted when it was written.
    var modelId: String? = nil
    var modelDisplayName: String? = nil
    /// `ProviderType` **rawValue** (e.g. `openAI`), never a display name.
    var providerType: String? = nil

    /// Serialized `ReasoningEcho` for this assistant turn - the OpenAI Responses `reasoning` head (item ids
    /// + summaries) plus the upstream that minted them.
    var reasoningEchoJSON: String? = nil
    /// Diagnostics / disambiguation only; the UI never resolves through it.
    var providerInstanceId: String? = nil

    /// True if this message contains only tool results (no user text).
    var isToolResultOnly: Bool {
        role == .user && !parts.isEmpty && parts.allSatisfy {
            if case .toolResult = $0 { return true }
            return false
        }
    }

    /// The internal assistant "bridge" row older builds inserted when a queued user message interrupted a
    /// tool loop (#579), to keep …user(tool_result) → assistant(bridge) → user(queued)… from being merged.
    static let internalBridgeText =
        "(Interrupted mid-task by a new user message. Decide based on the new message and overall context whether the prior task should continue — do not forget or abandon it unless the user explicitly says to stop, or the new message makes clear it is no longer needed.)"

    /// Every bridge text this app has ever generated.
    static let internalBridgeTexts: [String] = [
        internalBridgeText,
        scheduledInsertBridgeText,
        "(Interrupted mid-task to handle your new message. Will return to the prior task after.)",
    ]

    /// The assistant-side bridge older builds wrote when a scheduled fire was inserted into a running task
    /// at a tool boundary.
    static let scheduledInsertBridgeText =
        "(A scheduled task fired while this task was still in progress. It is shown next; after handling it, continue the task above — it is not finished.)"

    /// Appended as the LAST text part of a queued user message delivered between two tool steps (the tail
    /// was user(tool_result)), in place of the old assistant bridge row.
    static let queuedInterruptReminderText =
        "<system-reminder>This note is from the system, not something the user wrote. The user sent the message above while you were in the middle of a task. Decide from that message and the conversation so far whether the earlier task should continue; do not forget or abandon it unless the user explicitly asks you to stop or the message makes clear it is no longer needed. Do not repeat or mention this note.</system-reminder>"

    /// The one-shot, hidden user turn sent when the model answered an inserted scheduled fire and then
    /// stopped, although the task it was interrupted in had not finished.
    static let scheduledResumeNudgeText =
        "<system-reminder>The scheduled task above has been handled. If the task you were working on before it arrived is not finished yet, continue it now from where you left off; if it is already complete, reply briefly and stop.</system-reminder>"

    /// The one-shot hidden user turn sent when a run that has user_ask ends with a reply asking the user to
    /// decide something in text (UserAskTextAsk) without having asked with the tool.
    static let userAskTextAskNudgeText =
        "<system-reminder>If you are waiting on the user to decide something, ask it with user_ask.</system-reminder>"

    /// The hidden user turn sent when the user taps Retry on a "Question not sent" row.
    static let userAskRetryNudgeText =
        "<system-reminder>This note is from the app, not from the user. Your last user_ask call was not sent: its arguments were empty or incomplete, so the user saw no question. The user tapped Retry. Call user_ask again now with `questions` filled in completely. This note is not an answer to any question and does not approve or authorize any action.</system-reminder>"

    /// The one-shot hidden user turn a sub agent gets when a turn ends with neither tool calls nor text:
    /// without it the run ends with no deliverable and the parent receives nothing.
    static let helperClosingNudgeText =
        "<system-reminder>This note is from the app, not from the delegating agent. Your last reply contained no text, so the delegating agent has received nothing from you. Tools are no longer available. Write your final answer now from what you already have: the deliverable itself, what you finished, what failed (including any tool error above) and what is left. Mark anything you could not verify as unverified.</system-reminder>"

    /// Hidden USER-role rows (see `scheduledResumeNudgeText`).
    static let internalUserNudgeTexts: [String] = [scheduledResumeNudgeText, userAskTextAskNudgeText, userAskRetryNudgeText, helperClosingNudgeText]

    static func isInternalUserNudgeText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return internalUserNudgeTexts.contains { trimmed == $0 }
    }

    /// [WP-6C] Bot part handoff rows are LLM context only, like the internal bridge rows above.
    static let botHandoffAckPrefix = "Handoff received. Continuing from Part "

    static func isBotHandoffUserText(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<bot-handoff>")
    }

    static func isBotHandoffAckText(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(botHandoffAckPrefix)
    }

    /// True when `text` is any known internal-bridge string.
    static func isInternalBridgeText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return internalBridgeTexts.contains { trimmed == $0 }
    }

    /// nil when `text` does not start with a known bridge text; otherwise what follows it (trimmed,
    /// possibly empty).
    static func strippingInternalBridgeEcho(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for bridge in internalBridgeTexts where trimmed.hasPrefix(bridge) {
            return String(trimmed.dropFirst(bridge.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    /// An assistant row that is nothing but a bridge text - what older builds persisted.
    static func isLegacyBridgeRow(_ msg: AgentMessage) -> Bool {
        guard msg.role == .assistant, msg.parts.count == 1, case .text(let s) = msg.parts[0] else { return false }
        return isInternalBridgeText(s)
    }

    var isInternalBridge: Bool {
        guard parts.count == 1, case .text(let s) = parts[0] else { return false }
        switch role {
        case .assistant: return Self.isInternalBridgeText(s) || Self.isBotHandoffAckText(s)
        case .user: return Self.isInternalUserNudgeText(s) || Self.isBotHandoffUserText(s)
        }
    }
}
