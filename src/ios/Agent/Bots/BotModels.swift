//
//  BotModels.swift
//  Psyche - bot domain model (Agent/Bots)
//
//
//  Foundation-only on purpose: this file must typecheck on its own via
//  `xcrun swiftc src/ios/Agent/Bots/BotModels.swift`, so it may not reference
//  UIKit / SwiftUI / SQLite3 / Providers (LLMTypes) anywhere.
//

import Foundation

enum BotAvatarShape: String, CaseIterable, Codable, Sendable {
    case nephele, poseidon, hermes, helios, iris, nyx, hestia
    case psyche, eros, persephone, atlas, chronos
    case asteria, thetis, callisto, dionysus, gaia, zeus, ariadne, orpheus

    // Keep the stored identifiers readable in existing profiles, rooms and backups.
    case circle, pebble, squircle, capsule, triangle, hexagon, cloud
    case droplet, square, diamond, pentagon, ghost, jellyfish, octopus

    static let olympusChoices = allCases.filter { $0.olympusShape == $0 }

    var olympusShape: Self? {
        switch self {
        case .cloud: return .nephele
        case .droplet: return .iris
        case .jellyfish: return .poseidon
        case .octopus: return .hermes
        // Resolve every legacy shape at display time. Keep the stored value
        // intact until the user explicitly selects a new portrait.
        case .circle: return .helios
        case .pebble: return .gaia
        case .squircle: return .atlas
        case .capsule: return .chronos
        case .triangle: return .zeus
        case .hexagon: return .asteria
        case .square: return .hestia
        case .diamond: return .eros
        case .pentagon: return .nyx
        case .ghost: return .psyche
        default: return self
        }
    }
}

enum BotAvatarExpression: String, CaseIterable, Codable, Sendable {
    case neutral, attentive, surprised, excited, happy, laughing, angry, sad
    case scared, wary, confused, curious, proud, shy, unimpressed, sleepy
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

/// New Bots require a configured chat model. Existing Bots can keep their
/// inherited or unavailable model selection while other settings are edited.
enum BotCreationRules {
    static func canSave(isNew: Bool, selectedID: String?, availableIDs: [String]) -> Bool {
        guard isNew else { return true }
        guard let selectedID, !selectedID.isEmpty else { return false }
        return availableIDs.contains(selectedID)
    }
}

/// Retain the pending permission flow for Bots created by earlier versions.
enum BotFirstRunAccess: String, CaseIterable {
    case ask
    case full

    static let pendingKey = "psyche.bootstrap.mainBotAccessPending"

    static func shouldRequest(existingBots: Int, existingSessions: Int, hasLegacySoul: Bool) -> Bool {
        existingBots == 0 && existingSessions == 0 && !hasLegacySoul
    }

    var approvalMode: BotApprovalMode {
        switch self {
        case .ask: .ask
        case .full: .full
        }
    }
}

struct BotAccessChoiceRequired: LocalizedError {
    var errorDescription: String? { "Choose the Main Bot's model and permissions in its chat before running it." }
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
    /// Optional hex accent color string (e.g. "#7C5CFF") for UI tinting.
    var flatColor: String?
    /// One-line role description used in sidebar subtitle and Phase 2 group routing.
    var roleSummary: String
    /// Main Bot (Chief) cannot be deleted and has elevated team-management role in Phase 2.
    var isMain: Bool
    /// Private Bot: isolated workspace/memory, never reads global GLOBAL.md or /var/psyche/shared,
    /// cannot join group chats in Phase 2.
    var isPrivate: Bool
    var pinnedAt: Date?
    var flatShape: BotAvatarShape
    var flatExpression: BotAvatarExpression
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

    /// Short subtitle under the Bot's name (may be empty).
    var title: String
    /// Longer profile description distinct from the one-line `roleSummary`.
    var description: String
    /// Named playbooks this Bot may run; empty means none configured.
    var playbooks: [String]
    /// Optional cap on concurrent threads; nil means the app default.
    var maxThreads: Int?

    var isPinned: Bool { pinnedAt != nil }

    var visibility: BotVisibility {
        get { isPrivate ? .private : .public }
        set { isPrivate = (newValue == .private) }
    }

    init(
        id: String = UUID().uuidString,
        name: String,
        flatColor: String? = nil,
        roleSummary: String = "",
        isMain: Bool = false,
        isPrivate: Bool = false,
        pinnedAt: Date? = nil,
        flatShape: BotAvatarShape = .nephele,
        flatExpression: BotAvatarExpression = .curious,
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
        title: String = "",
        description: String = "",
        playbooks: [String] = [],
        maxThreads: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.flatColor = flatColor
        self.roleSummary = roleSummary
        self.isMain = isMain
        self.isPrivate = isPrivate
        self.pinnedAt = pinnedAt
        self.flatShape = flatShape
        self.flatExpression = flatExpression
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
        self.title = title
        self.description = description
        self.playbooks = playbooks
        self.maxThreads = maxThreads
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case flatColor
        case roleSummary
        case isMain
        case isPrivate
        case pinnedAt
        case flatShape, flatExpression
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
        case title
        case description
        case playbooks
        case maxThreads
    }

    /// Custom decoding keeps old persisted JSON (missing avatar/approval/profile
    /// metadata keys) source-compatible by filling in defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        flatColor = try c.decodeIfPresent(String.self, forKey: .flatColor)
        roleSummary = try c.decodeIfPresent(String.self, forKey: .roleSummary) ?? ""
        isMain = try c.decodeIfPresent(Bool.self, forKey: .isMain) ?? false
        isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        pinnedAt = try c.decodeIfPresent(Date.self, forKey: .pinnedAt)
        flatShape = (try? c.decode(BotAvatarShape.self, forKey: .flatShape)) ?? .ghost
        flatExpression = (try? c.decode(BotAvatarExpression.self, forKey: .flatExpression)) ?? .curious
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
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        playbooks = try c.decodeIfPresent([String].self, forKey: .playbooks) ?? []
        maxThreads = try c.decodeIfPresent(Int.self, forKey: .maxThreads)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(flatColor, forKey: .flatColor)
        try c.encode(roleSummary, forKey: .roleSummary)
        try c.encode(isMain, forKey: .isMain)
        try c.encode(isPrivate, forKey: .isPrivate)
        try c.encodeIfPresent(pinnedAt, forKey: .pinnedAt)
        try c.encode(flatShape, forKey: .flatShape)
        try c.encode(flatExpression, forKey: .flatExpression)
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
        try c.encode(title, forKey: .title)
        try c.encode(description, forKey: .description)
        try c.encode(playbooks, forKey: .playbooks)
        try c.encodeIfPresent(maxThreads, forKey: .maxThreads)
    }

    // Cheap Equatable/Hashable following [T-ios-session-list-equatable-jank]:
    // compare identity + short metadata fields and use updatedAt as the change proxy.
    static func == (lhs: BotProfile, rhs: BotProfile) -> Bool {
        lhs.id == rhs.id
            && lhs.updatedAt == rhs.updatedAt
            && lhs.name == rhs.name
            && lhs.roleSummary == rhs.roleSummary
            && lhs.isMain == rhs.isMain
            && lhs.isPrivate == rhs.isPrivate
            && lhs.pinnedAt == rhs.pinnedAt
            && lhs.flatColor == rhs.flatColor
            && lhs.flatShape == rhs.flatShape
            && lhs.flatExpression == rhs.flatExpression
            && lhs.modelIdOverride == rhs.modelIdOverride
            && lhs.thinkingLevelOverrideRaw == rhs.thinkingLevelOverrideRaw
            && lhs.toolPolicy == rhs.toolPolicy
            && lhs.activeSessionId == rhs.activeSessionId
            && lhs.approvalMode == rhs.approvalMode
            && lhs.autoApproveRules == rhs.autoApproveRules
            && lhs.alwaysAllow == rhs.alwaysAllow
            && lhs.toolsOff == rhs.toolsOff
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
