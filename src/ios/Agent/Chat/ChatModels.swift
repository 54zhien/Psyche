import Combine
import Foundation
import SwiftUI
import UIKit

// MARK: - Models

/// Structured metadata for a user-attached file (image, document, etc.).
struct AttachmentMeta: Identifiable, Equatable {
    let id = UUID()
    /// Linux path, e.g. `/var/psyche/attachments/uploads/photo.jpg`.
    let path: String
    let size: Int
    let modified: Date
    /// Card label override for files whose on-disk name is an opaque UUID (pasted-text refs).
    var displayName: String? = nil
    /// Set only for pasted-text refs: the `[Pasted#N]` id and the pasted character count.
    var pastedId: Int? = nil
    var pastedCharCount: Int? = nil

    /// Derive a `psyche://` URL from the Linux path.
    var psycheURL: String {
        guard path.hasPrefix("/var/psyche/") else { return path }
        let rel = String(path.dropFirst("/var/psyche/".count))
        return "psyche://\(rel)"
    }

    var fileName: String {
        displayName ?? (path as NSString).lastPathComponent
    }

    var isImage: Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "gif", "webp", "heic"].contains(ext)
    }

    var isVideo: Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        return ["mp4", "mov", "m4v", "avi", "mkv"].contains(ext)
    }
}

final class ChatMessage: Identifiable, ObservableObject {
    let id = UUID()
    let role: ChatMessageRole
    @Published var content: String
    /// For assistant turns: ordered list of content blocks (text + tool calls).
    @Published var blocks: [AssistantBlock] = []
    /// Error that terminated this assistant turn (nil = no error).
    @Published var error: String?
    /// Number of mid-stream auto-retries that completed successfully before this turn finished.
    @Published var streamInterruptCount: Int = 0
    /// Accumulated token usage for this assistant turn.
    @Published var usage: TokenUsage?
    /// Structured metadata for user-attached files (images & documents).
    @Published var attachments: [AttachmentMeta] = []
    /// Raw input attachments for preview before queue drain (cache URLs still valid).
    @Published var inputAttachments: [InputAttachment] = []
    /// True when all tool calls have completed and the implementation're waiting for the model's next
    /// response.
    @Published var isAwaitingModelResponse = false
    /// True when this message is queued but not yet injected into the agent loop.
    @Published var isQueued = false
    /// UI-only disclosure state for a peer-bot handoff card (never persisted; the raw content stays intact
    /// for the model and storage).
    @Published var isBotHandoffExpanded = false
    /// True if this message is from the compacted history zone (read-only, no actions).
    @Published var isCompactedHistory = false
    /// True when this compact divider is still loading (LLM generating summary).
    @Published var isCompactLoading = false
    /// SF Symbol name for systemInfo rows (e.g. "brain.head.profile",
    /// "arrow.down.right.and.arrow.up.left").
    var systemIcon: String?
    /// LLM-generated compact summary (for display in info sheet on compact divider).
    var compactSummary: String?
    /// sort_order of the FIRST raw message that contributed to this UI message.
    var sourceSortOrder: Int?
    /// sort_order of the LAST raw message folded into this UI message.
    var lastSourceSortOrder: Int?
    /// Links back to the QueuedPrompt so the implementation can withdraw it.
    var queuedPromptId: UUID?
    /// `AgentMessage.anchorId` of the agentHistory entry this user bubble became.
    var historyAnchorId: UUID?
    /// True from send()'s bubble append until its agentHistory entry lands. send() appends the entry only
    /// after several awaits, so a Stop + Edit can reach this bubble before it has one.
    var awaitingHistoryEntry = false
    let timestamp = Date()
    /// When this turn FINISHED, for the clock on the usage capsule.
    @Published var completedAt: Date?

    init(role: ChatMessageRole, content: String, blocks: [AssistantBlock] = [], isQueued: Bool = false) {
        self.role = role
        self.content = content
        self.blocks = blocks
        self.isQueued = isQueued
    }

    /// True when this UI message is the internal role-alternation bridge (#579) that must never render as a
    /// chat bubble.
    var agentCallback: AgentCallback? {
        guard role == .user, AgentCallback.isCallbackText(content) else { return nil }
        return AgentCallback.parse(content)
    }

    /// [bot-handoff-card] A user-role message that is really a peer-bot handoff envelope
    /// (`BotHandoffLedger.composeEnvelope`); rendered as a delegation card instead of a user bubble.
    var botHandoffEnvelope: BotHandoffEnvelope? {
        guard role == .user, content.hasPrefix("[From @") else { return nil }
        return BotHandoffEnvelope.parse(content)
    }

    /// A turn the USER actually started, and can still see - what "jump to the previous turn" should land
    /// on.
    var isUserTurnAnchor: Bool {
        role == .user && agentCallback == nil && botHandoffEnvelope == nil && !isQueued && !isCompactedHistory
    }

    var isInternalBridge: Bool {
        guard role == .assistant else { return false }
        if RawMessage.isInternalBridgeText(content) { return true }
        if content.isEmpty, blocks.count == 1,
           case .text = blocks[0].kind,
           RawMessage.isInternalBridgeText(blocks[0].content) {
            return true
        }
        return false
    }

    /// Whether the typing indicator should be drawn for this message, given it is the active (last,
    /// still-processing) one.
    var shouldShowTypingIndicator: Bool {
        if blocks.isEmpty { return true }
        guard isAwaitingModelResponse else { return false }
        return !blocks.contains { block in
            switch block.toolStatus {
            case .streaming, .running: return true
            default: return false
            }
        }
    }
}

/// A user prompt queued while the agent is processing.
struct QueuedPrompt: Identifiable {
    let id = UUID()
    let text: String
    let attachments: [InputAttachment]
    let timestamp = Date()
    /// Pre-planned media file ids (paste id → storage uuid) chosen at ENQUEUE time so the queued bubble is
    /// born with its paste cards.
    var pastePlan: [Int: String] = [:]
    /// True for prompts injected by a background job (helper completion, psyche-scheduled fire).
    var deferUntilIdle: Bool = false
    /// True once the running loop has told the model this queued sub-agent result exists
    /// (QueuedCallbackReminder).
    var reminderSent: Bool = false
}

/// Token usage for the current assistant turn.
// MARK: - Context usage [T-ios-context-usage-hint]

/// How much of the active model's context window the conversation occupies, taken from the most recent
/// assistant turn that reported usage.
struct ContextUsage: Equatable {
    static let warningFraction: Double = 0.7
    static let criticalFraction: Double = 0.8

    let usedTokens: Int
    let windowTokens: Int

    var fraction: Double {
        windowTokens > 0 ? Double(usedTokens) / Double(windowTokens) : 0
    }
    var percent: Int { Int((fraction * 100).rounded()) }

    enum Tier: Equatable {
        /// Below 70%: no highlight, no glow.
        case normal
        /// 70 - 80%: orange numbers, amber glow.
        case warning
        /// 80%+: red numbers, red glow.
        case critical
    }
    var tier: Tier {
        if fraction >= Self.criticalFraction { return .critical }
        if fraction >= Self.warningFraction { return .warning }
        return .normal
    }
}

/// One request to show the usage line in the composer placeholder after a turn.
struct ContextUsageHint: Equatable {
    let generation: Int
    let text: String
    let highlights: [String]
    let tier: ContextUsage.Tier
    /// The quota figure inside `text`, if a quota segment was appended; tinted by `quotaTier`,
    /// independently of the context tier (a nearly full context says nothing about the balance).
    var quotaHighlight: String? = nil
    var quotaTier: ContextUsage.Tier = .normal
    /// What the composer placeholder shows in turn, one line each, every 2 s: the context figures, then the
    /// quota (when known). `text` stays the whole line for the voice panel and the logs.
    var pages: [Page] = []

    /// One placeholder line and the figures in it to tint.
    struct Page: Equatable {
        let text: String
        let highlights: [String]
        let tier: ContextUsage.Tier
    }

    /// The current model's quota, already worded ("Balance CN¥36.51"), appended after the context figures.
    struct QuotaPart: Equatable {
        let text: String
        let highlight: String
        let tier: ContextUsage.Tier
    }

    static func make(usage: ContextUsage, generation: Int, quota: QuotaPart? = nil) -> ContextUsageHint {
        let pct = "\(usage.percent)%"
        let size = "\(TokenCountFormatter.short(usage.usedTokens)) / \(TokenCountFormatter.short(usage.windowTokens))"
        let contextText = AppLocalized("Context \(pct) used · \(size)")
        var pages = [Page(text: contextText, highlights: [pct, size], tier: usage.tier)]
        var text = contextText
        if let quota {
            text += " · " + quota.text
            pages.append(Page(text: quota.text, highlights: [quota.highlight], tier: quota.tier))
        }
        return ContextUsageHint(generation: generation, text: text, highlights: [pct, size], tier: usage.tier,
                                quotaHighlight: quota?.highlight, quotaTier: quota?.tier ?? .normal,
                                pages: pages)
    }
}

extension ContextUsage.Tier {
    /// Ordering for "crossed upward" comparisons: normal < warning < critical.
    var rank: Int {
        switch self {
        case .normal: return 0
        case .warning: return 1
        case .critical: return 2
        }
    }
}

/// Decides whether a usage update is a "first crossing" worth an immediate hint while a turn is still
/// running.
struct ContextTierCrossingTracker: Equatable {
    static let minInterval: TimeInterval = 4.0

    private(set) var lastTier: ContextUsage.Tier = .normal
    private(set) var lastFiredAt: Date? = nil
    private(set) var lastFiredTier: ContextUsage.Tier? = nil

    /// Session load / switch: adopt the loaded tier without treating it as a crossing, and forget any
    /// rate-limit state from the previous session.
    mutating func reset(to tier: ContextUsage.Tier) {
        lastTier = tier
        lastFiredAt = nil
        lastFiredTier = nil
    }

    /// Records the observation and returns true when it is an upward crossing that is not rate-limited.
    mutating func observe(_ tier: ContextUsage.Tier, now: Date) -> Bool {
        let previous = lastTier
        lastTier = tier
        guard tier.rank > previous.rank else { return false }
        if let firedAt = lastFiredAt, now.timeIntervalSince(firedAt) < Self.minInterval,
           tier.rank <= (lastFiredTier?.rank ?? -1) { return false }
        return true
    }

    mutating func markFired(_ tier: ContextUsage.Tier, now: Date) {
        lastFiredAt = now
        lastFiredTier = tier
    }

    /// True when a hint for this same tier fired less than `minInterval` ago.
    func recentlyFired(for tier: ContextUsage.Tier, now: Date) -> Bool {
        guard let firedAt = lastFiredAt, lastFiredTier == tier else { return false }
        return now.timeIntervalSince(firedAt) < Self.minInterval
    }
}

/// Short token counts ("850", "1.2k", "124k") - the one formatter shared by the message-footer usage
/// capsule and the composer usage line, so the two can never disagree on rounding.
enum TokenCountFormatter {
    static func short(_ count: Int) -> String {
        if count >= 1000 {
            let k = Double(count) / 1000.0
            return k.truncatingRemainder(dividingBy: 1) == 0
                ? "\(Int(k))k"
                : String(format: "%.1fk", k)
        }
        return "\(count)"
    }
}

struct TokenUsage {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var cacheCreationTokens: Int = 0
    var cacheReadTokens: Int = 0
    /// Context size of the latest API call (input + cache_read + cache_creation).
    var latestContextTokens: Int = 0
    /// Our estimate of that same request (history + system prompt + tools), and the
    /// system-prompt-plus-tools share of it.
    var estimatedRequestTokens: Int = 0
    var estimatedFixedTokens: Int = 0
    /// The model that served the request the pair describes.
    var calibrationModelId: String? = nil
    /// ContextSizeMeter.estimatorVersion behind `estimatedRequestTokens`; 0 on rows that predate it (see
    /// StoredTokenUsage.estimatorVersion).
    var estimatorVersion: Int = 0

    mutating func add(_ u: LLMUsage) {
        let cacheNewlyReported = (u.cacheReadInputTokens ?? 0) > cacheReadTokens
        inputTokens = cacheNewlyReported ? u.inputTokens : max(inputTokens, u.inputTokens)
        outputTokens = max(outputTokens, u.outputTokens)
        cacheCreationTokens = (u.cacheCreationInputTokens ?? 0)
        cacheReadTokens = (u.cacheReadInputTokens ?? 0)
        latestContextTokens = u.inputTokens
            + (u.cacheReadInputTokens ?? 0)
            + (u.cacheCreationInputTokens ?? 0)
    }
}

enum ChatMessageRole {
    case user
    case assistant
    /// A visual separator showing where context was compacted.
    case compactDivider
    /// Ephemeral UI-only info message (not sent to LLM, not persisted).
    case systemInfo
}

/// Execution status of a tool block.
enum ToolBlockStatus: Equatable {
    case streaming(bytes: Int)
    case running
    case success
    case failed(message: String)
    case cancelled
}

/// A single block within an assistant turn.
final class AssistantBlock: Identifiable, ObservableObject {
    let id = UUID()
    @Published var kind: AssistantBlockKind
    @Published var content: String

    // MARK: Thinking block performance (T-thinking-render-perf-ios)

    /// O(1) change counter - incremented on every thinking delta.
    var contentUpdateSeq: Int = 0

    /// Non-published buffer for thinking content.
    var thinkingContentBuffer: String = ""


    func appendThinkingDelta(_ delta: String) {
        thinkingContentBuffer += delta
        contentUpdateSeq += 1
    }

    static let thinkingFlushTiers: [(maxLength: Int, interval: TimeInterval)] = [
        (1_000, 0.3),
        (3_000, 0.6),
        (Int.max, 1.0),
    ]

    /// Flush interval for a thinking buffer of `length` chars (see tier table).
    static func thinkingFlushInterval(forLength length: Int) -> TimeInterval {
        for tier in thinkingFlushTiers where length < tier.maxLength {
            return tier.interval
        }
        return thinkingFlushTiers[thinkingFlushTiers.count - 1].interval
    }

    func flushThinkingBuffer() {
        guard kind == .thinking, thinkingContentBuffer.count > content.count else { return }
        content = thinkingContentBuffer
    }
    /// Status for tool blocks (nil for text blocks).
    @Published var toolStatus: ToolBlockStatus?
    /// Local file path for an image (e.g. browser screenshot).
    @Published var imageFilePath: String?
    /// URL associated with browser tool calls (for display in preview).
    @Published var browserURL: String?
    /// LLM-generated concise description of what this tool call does (5-10 words).
    @Published var toolSummary: String?
    /// Child session spawned by this `delegate_task` block, set by HelperRunner while it runs; after a
    /// reload it is parsed from the persisted result JSON instead.
    @Published var helperChildSessionId: String?
    /// Live tier / resolved / effective model of the agent this `delegate_task` block spawned.
    @Published var helperModel: HelperModelIdentity?
    /// Which sub agent definition is running this block, set once the child has actually started.
    @Published var helperAgentName: String?
    /// This block was persisted as `status: queued`, but the in-memory queue that would have started it is
    /// gone - the app restarted.
    @Published var helperQueueLost: Bool = false
    /// Wall-clock execution duration (display only, not sent to model).
    @Published var toolDuration: TimeInterval?
    /// Timestamp when tool execution started (internal, for computing duration).
    var toolStartTime: Date?
    /// True when this tool block was force-finalized because the app was suspended in the background.
    @Published var wasBackgroundSuspended: Bool = false
    /// Cached parsed markdown for completed text blocks.
    @Published var cachedMarkdown: MarkdownContent?
    /// Cached rendered NSAttributedString for completed text blocks.
    @Published var cachedAttributedString: NSAttributedString?
    /// The tool_use ID from the provider, used to match with snapshots.
    var toolUseId: String?
    /// Serialized JSON of the tool input arguments (for introspection in SessionMemoryView, etc.).
    var toolInputArgs: String?
    /// Streaming file content for file_write tool (live content as it arrives).
    @Published var streamingFileContent: String?
    /// Whether a thinking block is expanded (persisted across cell reuse).
    @Published var isThinkingExpanded: Bool = false
    /// True once the user has manually tapped this thinking block's header.
    @Published var thinkingUserToggled: Bool = false

    init(kind: AssistantBlockKind, content: String, toolStatus: ToolBlockStatus? = nil, toolUseId: String? = nil) {
        self.kind = kind
        self.content = content
        self.toolStatus = toolStatus
        self.toolUseId = toolUseId
    }

    /// Concise one-line description for compact tool card display.
    var toolDescription: String {
        switch kind {
        case .text, .thinking:
            return ""
        case .shellTool(let command):
            if !command.isEmpty { return command }
            if content.hasPrefix("$ ") {
                let firstLine = content.prefix(while: { $0 != "\n" })
                return String(firstLine.dropFirst(2))
            }
            return "Shell command"
        case .browserTool(let action):
            if !action.isEmpty { return action }
            if content.hasPrefix("Browser: ") {
                let firstLine = content.prefix(while: { $0 != "\n" })
                return String(firstLine.dropFirst(9))
            }
            return "Browser action"
        case .fileReadTool(let path):
            let name = (path as NSString).lastPathComponent
            return (!path.isEmpty && name != "/" && name.contains(".")) ? name : "Read file"
        case .fileWriteTool(let path):
            let name = (path as NSString).lastPathComponent
            return (!path.isEmpty && name != "/" && name.contains(".")) ? name : "Write file"
        case .delegateTool(let title):
            return title.isEmpty ? (ToolDisplayTitle.fixed(forToolName: SubAgentDefinition.toolName) ?? "") : title
        case .userAskTool:
            return ToolDisplayTitle.fixed(forToolName: UserAskTool.name) ?? ""
        case .fileEditTool(let path):
            let name = (path as NSString).lastPathComponent
            return (!path.isEmpty && name != "/" && name.contains(".")) ? name : "Edit file"
        case .readImageTool(let path):
            let name = (path as NSString).lastPathComponent
            return (!path.isEmpty && name != "/" && name.contains(".")) ? name : "Read image"
        case .memoryTool(let action):
            return action.isEmpty ? "Memory" : action
        case .info:
            return ""
        }
    }
}

enum AssistantBlockKind: Equatable {
    case text
    case thinking
    case shellTool(command: String)
    case fileReadTool(path: String)
    case fileWriteTool(path: String)
    case fileEditTool(path: String)
    case browserTool(action: String)
    case readImageTool(path: String)
    case memoryTool(action: String)
    /// A `delegate_task` call: `title` is the helper's tool_title.
    case delegateTool(title: String)
    /// A `user_ask` call: the interactive question card.
    case userAskTool
    case info
}

// BEGIN ToolDisplayTitle
/// Titles for tools whose label does not come from their arguments, shared by the chat (tool card /
/// status bar, via `AssistantBlock.toolDescription`) and the session list preview
/// (`ChatStore.summarizeToolUse`).
enum ToolDisplayTitle {
    static func fixed(forToolName name: String) -> String? {
        switch name {
        case UserAskTool.name: return AppLocalized("Question for you")
        case SubAgentDefinition.toolName: return AppLocalized("Agent")
        default: return nil
        }
    }
}
// END ToolDisplayTitle

enum KernelStatus: Equatable {
    case notBooted
    case booting
    case booted
    case failed(String)
}

/// A tool snapshot item for UI display in the snapshot bar.
struct ToolSnapshotItem: Identifiable {
    let id: String
    let toolName: String
    let snapshot: ToolSnapshot
    let mediaResolver: (MediaRef) -> URL
}

/// An attachment queued for the next message (stored in Caches).
struct InputAttachment: Identifiable {
    let id: UUID
    var fileName: String
    /// URL in the app's Caches directory.
    var cacheURL: URL
    var kind: Kind
    /// Load lifecycle.
    var loadState: LoadState

    enum Kind {
        case image
        case video
        case document
    }

    enum LoadState: Equatable {
        case ready
        case loading
        case failed
    }

    init(id: UUID = UUID(), fileName: String, cacheURL: URL, kind: Kind, loadState: LoadState = .ready) {
        self.id = id
        self.fileName = fileName
        self.cacheURL = cacheURL
        self.kind = kind
        self.loadState = loadState
    }

    /// A loading placeholder shown the instant photos are picked, before bytes finish loading. `id` is
    /// supplied so the async load can find & replace it.
    static func loadingPlaceholder(id: UUID, kind: Kind) -> InputAttachment {
        InputAttachment(
            id: id,
            fileName: "",
            cacheURL: URL(fileURLWithPath: "/dev/null"),
            kind: kind,
            loadState: .loading
        )
    }
}

