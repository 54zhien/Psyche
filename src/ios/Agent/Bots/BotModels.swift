//
//  BotModels.swift
//  Psyche - bot domain model (Agent/Bots)
//
//  The first-class Bot entity: where a Bot executes its agent loop (Phase 1
//  local iOS, Phase 3 remote psyche-host), its capability allowlist, and the
//  persisted profile stored in the SQLite `bots` table.
//
//  Foundation-only on purpose: this file must typecheck on its own via
//  `xcrun swiftc src/ios/Agent/Bots/BotModels.swift`, so it may not reference
//  UIKit / SwiftUI / SQLite3 / Providers (LLMTypes) anywhere.
//

import Foundation

/// Where a Bot executes its agent loop and tool calls.
/// Phase 1 ships `.localIOS`; `.remoteHost` reserves the wire-compatible slot
/// for Phase 3 Windows/macOS `psyche-host`.
enum BotExecutionTarget: Codable, Equatable, Hashable, Sendable {
    case localIOS
    case remoteHost(hostId: String, agentKind: String)

    private enum CodingKeys: String, CodingKey {
        case kind
        case hostId
        case agentKind
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .kind)
        switch kind {
        case "remoteHost":
            let hostId = try c.decode(String.self, forKey: .hostId)
            let agentKind = try c.decode(String.self, forKey: .agentKind)
            self = .remoteHost(hostId: hostId, agentKind: agentKind)
        default:
            self = .localIOS
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .localIOS:
            try c.encode("localIOS", forKey: .kind)
        case .remoteHost(let hostId, let agentKind):
            try c.encode("remoteHost", forKey: .kind)
            try c.encode(hostId, forKey: .hostId)
            try c.encode(agentKind, forKey: .agentKind)
        }
    }

    var isLocal: Bool {
        if case .localIOS = self { return true }
        return false
    }
}

/// Per-Bot capability allowlist / toggles.
/// `allowedMCPServerIds == nil` means inherit globally enabled MCP servers;
/// non-nil means restrict strictly to the listed server IDs.
/// Same rule for `allowedSkillIds`.
struct BotToolPolicy: Codable, Equatable, Hashable, Sendable {
    var shellEnabled: Bool
    var browserEnabled: Bool
    var memoryEnabled: Bool
    var subAgentsEnabled: Bool
    var allowedMCPServerIds: [String]?
    var allowedSkillIds: [String]?

    static let `default` = BotToolPolicy(
        shellEnabled: true,
        browserEnabled: true,
        memoryEnabled: true,
        subAgentsEnabled: true,
        allowedMCPServerIds: nil,
        allowedSkillIds: nil
    )

    init(
        shellEnabled: Bool = true,
        browserEnabled: Bool = true,
        memoryEnabled: Bool = true,
        subAgentsEnabled: Bool = true,
        allowedMCPServerIds: [String]? = nil,
        allowedSkillIds: [String]? = nil
    ) {
        self.shellEnabled = shellEnabled
        self.browserEnabled = browserEnabled
        self.memoryEnabled = memoryEnabled
        self.subAgentsEnabled = subAgentsEnabled
        self.allowedMCPServerIds = allowedMCPServerIds
        self.allowedSkillIds = allowedSkillIds
    }
}

/// Per-Bot approval level. Raw values and ordering mirror the upstream
/// OpenMausBot `APPROVAL_MODES` wire choices. `defaultMode` matches upstream's
/// `DEFAULT_APPROVAL_MODE` (Full access). Unknown persisted values fail closed
/// to `.ask` in `init(from:)`.
enum BotApprovalMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case ask
    case edits
    case auto
    case full
    case custom

    /// Upstream `DEFAULT_APPROVAL_MODE` for a Bot that has never chosen a level.
    static let defaultMode: BotApprovalMode = .full

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = BotApprovalMode(rawValue: raw) ?? .ask
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var displayName: String {
        switch self {
        case .ask: return "Ask every time"
        case .edits: return "Auto-accept edits"
        case .auto: return "Approve for me"
        case .full: return "Full access"
        case .custom: return "Custom"
        }
    }

    var detail: String {
        switch self {
        case .ask:
            return "Ask before every action except safe reads of this Bot's own files."
        case .edits:
            return "Automatically approves file writes and edits. Other actions follow the safe read rules below and otherwise ask."
        case .auto:
            return "Automatically approve only the safe read-only operations enabled below. Writes, destructive shell commands, and network sends still ask unless always allowed."
        case .full:
            return "Approves every tool call automatically, including writes, destructive actions, network sends, and sandbox widening. Questions to a person still reach you, and tools turned off for this Bot stay disabled."
        case .custom:
            return "Apply the safe read rules below. Every other action asks unless explicitly always allowed."
        }
    }

    /// Rank matches upstream `APPROVAL_RANK` (greater is more permissive).
    var rank: Int {
        switch self {
        case .ask: return 0
        case .edits: return 1
        case .auto: return 2
        case .full: return 3
        case .custom: return 4
        }
    }
}

/// Granular safe-operation auto-approval rules for a Bot. Mirrors upstream's
/// conservative grants: own-file reads and web search are on by default;
/// shell and browser read-only rules are opt-in because they can reach data
/// outside the Bot's workspace.
struct BotAutoApproveRules: Codable, Equatable, Hashable, Sendable {
    var ownFileReads: Bool
    var readOnlyShell: Bool
    var readOnlyBrowser: Bool
    var webSearch: Bool

    static let `default` = BotAutoApproveRules(
        ownFileReads: true,
        readOnlyShell: false,
        readOnlyBrowser: false,
        webSearch: true
    )

    init(
        ownFileReads: Bool = true,
        readOnlyShell: Bool = false,
        readOnlyBrowser: Bool = false,
        webSearch: Bool = true
    ) {
        self.ownFileReads = ownFileReads
        self.readOnlyShell = readOnlyShell
        self.readOnlyBrowser = readOnlyBrowser
        self.webSearch = webSearch
    }

    private enum CodingKeys: String, CodingKey {
        case ownFileReads
        case readOnlyShell
        case readOnlyBrowser
        case webSearch
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ownFileReads = try c.decodeIfPresent(Bool.self, forKey: .ownFileReads) ?? true
        readOnlyShell = try c.decodeIfPresent(Bool.self, forKey: .readOnlyShell) ?? false
        readOnlyBrowser = try c.decodeIfPresent(Bool.self, forKey: .readOnlyBrowser) ?? false
        webSearch = try c.decodeIfPresent(Bool.self, forKey: .webSearch) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(ownFileReads, forKey: .ownFileReads)
        try c.encode(readOnlyShell, forKey: .readOnlyShell)
        try c.encode(readOnlyBrowser, forKey: .readOnlyBrowser)
        try c.encode(webSearch, forKey: .webSearch)
    }
}

/// Sharing level for profile metadata. Derived from the existing `isPrivate`
/// flag so old records stay single-source-of-truth; upstream uses the same
/// `public` / `private` wire choices.
enum BotVisibility: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case `private`
    case `public`
}

/// First-class persistent Bot entity persisted in SQLite `bots` table.
struct BotProfile: Identifiable, Codable, Equatable, Hashable, Sendable {
    /// Stable ID of the auto-migrated default Main Bot (Chief).
    static let defaultMainId = "default-main"

    let id: String
    var name: String
    /// Emoji literal or `data:image/png;base64,...` URI (mirrors SoulMetadata.icon).
    var icon: String
    /// Optional hex accent color string (e.g. "#7C5CFF") for UI tinting.
    var accentHex: String?
    /// One-line role description used in sidebar subtitle and Phase 2 group routing.
    var roleSummary: String
    /// Main Bot (Chief) cannot be deleted and has elevated team-management role in Phase 2.
    var isMain: Bool
    /// Private Bot: isolated workspace/memory, never reads global GLOBAL.md or /var/psyche/shared,
    /// cannot join group chats in Phase 2.
    var isPrivate: Bool
    var pinnedAt: Date?
    var executionTarget: BotExecutionTarget
    var modelGroupId: String?
    var modelIdOverride: String?
    /// Stores `ThinkingLevel.rawValue` ("off", "low", "medium", "high", "xhigh") so
    /// BotModels stays Foundation-only with zero dependency on Providers/LLMTypes.
    var thinkingLevelOverrideRaw: String?
    var toolPolicy: BotToolPolicy
    /// The Bot's current active ChatSession ID (latest continuous segment).
    var activeSessionId: String?
    let createdAt: Date
    var updatedAt: Date

    // MARK: Per-Bot approval policy (defaults preserve old Codable/init call sites)

    /// Approval level for tool calls; raw values mirror upstream APPROVAL_MODES.
    var approvalMode: BotApprovalMode
    /// Safe-operation auto-approval rules (own-file reads, read-only shell/browser, web search).
    var autoApproveRules: BotAutoApproveRules
    /// Explicit tool-name / glob-pattern grants. Normalized and capped at 200
    /// by `BotApprovalPolicy` (upstream MAX_ALWAYS_ALLOW).
    var alwaysAllow: [String]
    /// Tool names / patterns that are turned off for this Bot; evaluated as deny.
    var toolsOff: [String]

    // MARK: Pause and conservative profile metadata

    /// Non-nil while the Bot is paused. Resume clears it; assigning a new pause
    /// preserves the original timestamp until resumed.
    var pausedAt: Date?
    /// Short subtitle under the Bot's name (may be empty).
    var title: String
    /// Longer profile description distinct from the one-line `roleSummary`.
    var description: String
    /// Named playbooks this Bot may run; empty means none configured.
    var playbooks: [String]
    /// Optional cap on concurrent threads; nil means the app default.
    var maxThreads: Int?

    var isPinned: Bool { pinnedAt != nil }

    var isPaused: Bool { pausedAt != nil }

    var visibility: BotVisibility {
        get { isPrivate ? .private : .public }
        set { isPrivate = (newValue == .private) }
    }

    var displayIcon: String { icon.isEmpty ? "✨" : icon }

    init(
        id: String = UUID().uuidString,
        name: String,
        icon: String = "",
        accentHex: String? = nil,
        roleSummary: String = "",
        isMain: Bool = false,
        isPrivate: Bool = false,
        pinnedAt: Date? = nil,
        executionTarget: BotExecutionTarget = .localIOS,
        modelGroupId: String? = nil,
        modelIdOverride: String? = nil,
        thinkingLevelOverrideRaw: String? = nil,
        toolPolicy: BotToolPolicy = .default,
        activeSessionId: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        approvalMode: BotApprovalMode = .defaultMode,
        autoApproveRules: BotAutoApproveRules = .default,
        alwaysAllow: [String] = [],
        toolsOff: [String] = [],
        pausedAt: Date? = nil,
        title: String = "",
        description: String = "",
        playbooks: [String] = [],
        maxThreads: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.accentHex = accentHex
        self.roleSummary = roleSummary
        self.isMain = isMain
        self.isPrivate = isPrivate
        self.pinnedAt = pinnedAt
        self.executionTarget = executionTarget
        self.modelGroupId = modelGroupId
        self.modelIdOverride = modelIdOverride
        self.thinkingLevelOverrideRaw = thinkingLevelOverrideRaw
        self.toolPolicy = toolPolicy
        self.activeSessionId = activeSessionId
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.approvalMode = approvalMode
        self.autoApproveRules = autoApproveRules
        self.alwaysAllow = alwaysAllow
        self.toolsOff = toolsOff
        self.pausedAt = pausedAt
        self.title = title
        self.description = description
        self.playbooks = playbooks
        self.maxThreads = maxThreads
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case icon
        case accentHex
        case roleSummary
        case isMain
        case isPrivate
        case pinnedAt
        case executionTarget
        case modelGroupId
        case modelIdOverride
        case thinkingLevelOverrideRaw
        case toolPolicy
        case activeSessionId
        case createdAt
        case updatedAt
        case approvalMode
        case autoApproveRules
        case alwaysAllow
        case toolsOff
        case pausedAt
        case title
        case description
        case playbooks
        case maxThreads
    }

    /// Custom decoding keeps old persisted JSON (missing approval/pause/profile
    /// metadata keys) source-compatible by filling in defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? ""
        accentHex = try c.decodeIfPresent(String.self, forKey: .accentHex)
        roleSummary = try c.decodeIfPresent(String.self, forKey: .roleSummary) ?? ""
        isMain = try c.decodeIfPresent(Bool.self, forKey: .isMain) ?? false
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        pinnedAt = try c.decodeIfPresent(Date.self, forKey: .pinnedAt)
        executionTarget = try c.decodeIfPresent(BotExecutionTarget.self, forKey: .executionTarget) ?? .localIOS
        modelGroupId = try c.decodeIfPresent(String.self, forKey: .modelGroupId)
        modelIdOverride = try c.decodeIfPresent(String.self, forKey: .modelIdOverride)
        thinkingLevelOverrideRaw = try c.decodeIfPresent(String.self, forKey: .thinkingLevelOverrideRaw)
        toolPolicy = try c.decodeIfPresent(BotToolPolicy.self, forKey: .toolPolicy) ?? .default
        activeSessionId = try c.decodeIfPresent(String.self, forKey: .activeSessionId)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        approvalMode = try c.decodeIfPresent(BotApprovalMode.self, forKey: .approvalMode) ?? .defaultMode
        autoApproveRules = try c.decodeIfPresent(BotAutoApproveRules.self, forKey: .autoApproveRules) ?? .default
        alwaysAllow = try c.decodeIfPresent([String].self, forKey: .alwaysAllow) ?? []
        toolsOff = try c.decodeIfPresent([String].self, forKey: .toolsOff) ?? []
        pausedAt = try c.decodeIfPresent(Date.self, forKey: .pausedAt)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        playbooks = try c.decodeIfPresent([String].self, forKey: .playbooks) ?? []
        maxThreads = try c.decodeIfPresent(Int.self, forKey: .maxThreads)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(icon, forKey: .icon)
        try c.encodeIfPresent(accentHex, forKey: .accentHex)
        try c.encode(roleSummary, forKey: .roleSummary)
        try c.encode(isMain, forKey: .isMain)
        try c.encode(isPrivate, forKey: .isPrivate)
        try c.encodeIfPresent(pinnedAt, forKey: .pinnedAt)
        try c.encode(executionTarget, forKey: .executionTarget)
        try c.encodeIfPresent(modelGroupId, forKey: .modelGroupId)
        try c.encodeIfPresent(modelIdOverride, forKey: .modelIdOverride)
        try c.encodeIfPresent(thinkingLevelOverrideRaw, forKey: .thinkingLevelOverrideRaw)
        try c.encode(toolPolicy, forKey: .toolPolicy)
        try c.encodeIfPresent(activeSessionId, forKey: .activeSessionId)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(approvalMode, forKey: .approvalMode)
        try c.encode(autoApproveRules, forKey: .autoApproveRules)
        try c.encode(alwaysAllow, forKey: .alwaysAllow)
        try c.encode(toolsOff, forKey: .toolsOff)
        try c.encodeIfPresent(pausedAt, forKey: .pausedAt)
        try c.encode(title, forKey: .title)
        try c.encode(description, forKey: .description)
        try c.encode(playbooks, forKey: .playbooks)
        try c.encodeIfPresent(maxThreads, forKey: .maxThreads)
    }

    // Cheap Equatable/Hashable following [T-ios-session-list-equatable-jank]:
    // compare identity + short metadata fields and use updatedAt as proxy for heavy icon data URIs.
    static func == (lhs: BotProfile, rhs: BotProfile) -> Bool {
        lhs.id == rhs.id
            && lhs.updatedAt == rhs.updatedAt
            && lhs.name == rhs.name
            && lhs.roleSummary == rhs.roleSummary
            && lhs.isMain == rhs.isMain
            && lhs.isPrivate == rhs.isPrivate
            && lhs.pinnedAt == rhs.pinnedAt
            && lhs.accentHex == rhs.accentHex
            && lhs.executionTarget == rhs.executionTarget
            && lhs.modelGroupId == rhs.modelGroupId
            && lhs.modelIdOverride == rhs.modelIdOverride
            && lhs.thinkingLevelOverrideRaw == rhs.thinkingLevelOverrideRaw
            && lhs.toolPolicy == rhs.toolPolicy
            && lhs.activeSessionId == rhs.activeSessionId
            && lhs.approvalMode == rhs.approvalMode
            && lhs.autoApproveRules == rhs.autoApproveRules
            && lhs.alwaysAllow == rhs.alwaysAllow
            && lhs.toolsOff == rhs.toolsOff
            && lhs.pausedAt == rhs.pausedAt
            && lhs.title == rhs.title
            && lhs.description == rhs.description
            && lhs.playbooks == rhs.playbooks
            && lhs.maxThreads == rhs.maxThreads
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(updatedAt)
    }
}
