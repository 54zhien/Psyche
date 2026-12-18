//
//  BotApprovalPolicy.swift
//  Psyche - per-Bot tool approval policy
//
//  Foundation-only pure policy: no SwiftUI/SQLite/Providers dependencies so it
//  can be typechecked and exercised by standalone checks.
//
//  Mirrors upstream OpenMausBot's approval levels:
//  - a Bot's questions (`user_ask` / `ask_user` / `AskUserQuestion`) always
//    reach a person and can never be auto-approved;
//  - tools turned off for a Bot are always denied;
//  - Full access (`.full`) is upstream's literal grant: it auto-approves every
//    residual tool call, including writes, destructive commands, network sends
//    and sandbox widening;
//  - saved always-allow grants match tool names or `*` / `?` glob patterns,
//    are normalized (trimmed, lowercased, deduplicated), and capped at 200;
//  - below Full access, auto-accept edits approves file writes/edits, and the
//    remaining safe rules cover the Bot's own file reads, opt-in read-only
//    shell commands, opt-in read-only browser actions, web search, and safe
//    local reads;
//  - below Full access, writes, destructive shell commands, unknown tools, and
//    network sends ask unless the person explicitly added an always-allow
//    entry for that tool/pattern.
//

import Foundation

enum BotApprovalDecision: String, Codable, Equatable, Hashable, Sendable {
    case allow
    case ask
    case deny
}

enum BotApprovalReason: String, Codable, Equatable, Hashable, Sendable {
    case asksPerson = "asks-a-person"
    case toolDisabled = "tool-off"
    case explicitApprovalRequired = "explicit-approval-required"
    case fullAccess = "full-access"
    case fileEdit = "file-edit"
    case alwaysAllowed = "always-allow"
    case ownFilesRead = "own-files-read"
    case readOnlyShell = "read-only-shell"
    case readOnlyBrowser = "read-only-browser"
    case webSearch = "web-search"
    case safeRead = "safe-read"
    case requiresApproval = "requires-approval"
}

struct BotApprovalAssessment: Equatable, Sendable {
    let decision: BotApprovalDecision
    let reason: BotApprovalReason
    let message: String

    var isAllowed: Bool { decision == .allow }
}

/// Extra call-site context the policy cannot infer from the tool name/args
/// alone (for example, the realpath-checked roots a tool may read).
struct BotApprovalContext: Equatable, Sendable {
    /// The caller already verified this call only reads the Bot's own files.
    var ownFilesRead: Bool
    /// Absolute workspace roots belonging to this Bot. When present, absolute
    /// paths in read tools/shell commands must resolve inside one of them.
    var workspaceRoots: [String]
    /// The provider requires an explicit approval (for example, a sandbox
    /// widening). Only Full access answers it automatically; every lower level
    /// asks a person, and always-allow grants do not answer it.
    var requiresExplicitApproval: Bool

    init(
        ownFilesRead: Bool = false,
        workspaceRoots: [String] = [],
        requiresExplicitApproval: Bool = false
    ) {
        self.ownFilesRead = ownFilesRead
        self.workspaceRoots = workspaceRoots
        self.requiresExplicitApproval = requiresExplicitApproval
    }
}

enum BotAlwaysAllowError: String, Error, Equatable, Sendable {
    case empty
    case invalidCharacters
    case tooLong
    case duplicate
    case capReached

    var message: String {
        switch self {
        case .empty:
            return "Enter a tool name or pattern."
        case .invalidCharacters:
            return "Use a single tool name or pattern without spaces or control characters."
        case .tooLong:
            return "Keep entries to 128 characters or fewer."
        case .duplicate:
            return "That tool or pattern is already always allowed."
        case .capReached:
            return "Always allow is limited to 200 entries."
        }
    }
}

enum BotApprovalPolicy {
    /// Upstream OpenMausBot MAX_ALWAYS_ALLOW.
    static let maxAlwaysAllowEntries = 200
    static let maxAlwaysAllowEntryLength = 128

    static let askPersonToolNames: Set<String> = [
        "askuserquestion",
        "ask_user",
        "user_ask"
    ]

    static let webSearchToolNames: Set<String> = [
        "websearch",
        "web_search",
        "web-search",
        "search_web"
    ]

    static let localFileReadToolNames: Set<String> = [
        "file_read",
        "read_file",
        "read_image",
        "notebook_read",
        "list_dir",
        "list_files",
        "ls",
        "grep",
        "glob"
    ]

    static let shellToolNames: Set<String> = [
        "shell_execute",
        "shell",
        "bash",
        "terminal"
    ]

    static let browserToolNames: Set<String> = [
        "browser_use",
        "browser"
    ]

    static let fileEditToolNames: Set<String> = [
        "file_write",
        "file_edit"
    ]

    static let safeLocalReadToolNames: Set<String> = [
        "memory_get"
    ]

    static let readOnlyBrowserActions: Set<String> = [
        "navigate",
        "screenshot",
        "get_text",
        "get_readable",
        "find_elements",
        "get_page_info",
        "get_backbone",
        "list_tabs",
        "scroll",
        "scroll_and_collect",
        "wait_for_dom_stable"
    ]

    // MARK: - Always-allow normalization and matching

    static func normalizedToolName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Strips an `mcp__<server>__` prefix so `mcp__claude_ai_Gmail__send_message`
    /// reads as `send_message`, matching upstream bareToolName.
    static func bareToolName(_ raw: String) -> String {
        let lower = normalizedToolName(raw)
        guard lower.hasPrefix("mcp__") else { return lower }
        let afterPrefix = lower.index(lower.startIndex, offsetBy: 5)
        guard let separator = lower.range(of: "__", range: afterPrefix..<lower.endIndex) else {
            return lower
        }
        return String(lower[separator.upperBound...])
    }

    private static func toolNameCandidates(_ raw: String) -> [String] {
        let full = normalizedToolName(raw)
        let bare = bareToolName(raw)
        if bare == full || bare.isEmpty { return [full] }
        return [full, bare]
    }

    static func validateAlwaysAllowEntry(_ raw: String) -> BotAlwaysAllowError? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        if trimmed.count > maxAlwaysAllowEntryLength { return .tooLong }
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar)
                || CharacterSet.controlCharacters.contains(scalar) {
                return .invalidCharacters
            }
        }
        return nil
    }

    /// Lowercased, trimmed entry, or nil when invalid.
    static func normalizeAlwaysAllowEntry(_ raw: String) -> String? {
        guard validateAlwaysAllowEntry(raw) == nil else { return nil }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Deduplicated, normalized list capped at `maxAlwaysAllowEntries`,
    /// preserving first-seen order like upstream `withAlwaysAllowKey`.
    static func normalizedAlwaysAllowList(_ entries: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in entries {
            guard let entry = normalizeAlwaysAllowEntry(raw) else { continue }
            guard seen.insert(entry).inserted else { continue }
            result.append(entry)
            if result.count >= maxAlwaysAllowEntries { break }
        }
        return result
    }

    /// Adds one entry without ever dropping an existing grant. Refuses invalid,
    /// duplicate, or over-cap additions so the editor can show a reason.
    static func addAlwaysAllowEntry(
        _ raw: String,
        to existing: [String]
    ) -> Result<[String], BotAlwaysAllowError> {
        if let error = validateAlwaysAllowEntry(raw) {
            return .failure(error)
        }
        guard let entry = normalizeAlwaysAllowEntry(raw) else {
            return .failure(.invalidCharacters)
        }
        var list = normalizedAlwaysAllowList(existing)
        if list.contains(entry) { return .failure(.duplicate) }
        guard list.count < maxAlwaysAllowEntries else { return .failure(.capReached) }
        list.append(entry)
        return .success(list)
    }

    static func encodeAlwaysAllow(_ entries: [String]) throws -> Data {
        try JSONEncoder().encode(normalizedAlwaysAllowList(entries))
    }

    static func decodeAlwaysAllow(_ data: Data) throws -> [String] {
        let decoded = try JSONDecoder().decode([String].self, from: data)
        return normalizedAlwaysAllowList(decoded)
    }

    /// Matches a stored tool/pattern entry against a tool name. Supports `*`
    /// (any run) and `?` (one character) and matches both the full tool name
    /// and its bare MCP name so `send_*` covers `mcp__gmail__send_message`.
    static func matchesToolPattern(_ pattern: String, toolName: String) -> Bool {
        guard let normalizedPattern = normalizeAlwaysAllowEntry(pattern) else { return false }
        let candidates = toolNameCandidates(toolName)
        return candidates.contains { globMatches(pattern: normalizedPattern, candidate: $0) }
    }

    static func matchesAny(_ patterns: [String], toolName: String) -> Bool {
        patterns.contains { matchesToolPattern($0, toolName: toolName) }
    }

    private static func globMatches(pattern: String, candidate: String) -> Bool {
        let p = Array(pattern)
        let c = Array(candidate)
        if p.isEmpty { return c.isEmpty }
        if c.isEmpty { return p.allSatisfy { $0 == "*" } }
        var dp = Array(
            repeating: Array(repeating: false, count: c.count + 1),
            count: p.count + 1
        )
        dp[0][0] = true
        for i in 1...p.count {
            if p[i - 1] == "*" { dp[i][0] = dp[i - 1][0] }
        }
        for i in 1...p.count {
            for j in 1...c.count {
                if p[i - 1] == "*" {
                    dp[i][j] = dp[i - 1][j] || dp[i][j - 1]
                } else if p[i - 1] == "?" || p[i - 1] == c[j - 1] {
                    dp[i][j] = dp[i - 1][j - 1]
                }
            }
        }
        return dp[p.count][c.count]
    }

    // MARK: - Classification

    static func isAsksPersonTool(_ toolName: String) -> Bool {
        let candidates = toolNameCandidates(toolName)
        return candidates.contains { askPersonToolNames.contains($0) }
    }

    static func isWebSearchTool(_ toolName: String) -> Bool {
        let candidates = toolNameCandidates(toolName)
        return candidates.contains { webSearchToolNames.contains($0) }
    }

    static func isSafeLocalReadTool(_ toolName: String) -> Bool {
        let candidates = toolNameCandidates(toolName)
        return candidates.contains { safeLocalReadToolNames.contains($0) }
    }

    private static func isLocalFileReadTool(_ toolName: String) -> Bool {
        let candidates = toolNameCandidates(toolName)
        return candidates.contains { localFileReadToolNames.contains($0) }
    }

    static func isFileEditTool(_ toolName: String) -> Bool {
        let candidates = toolNameCandidates(toolName)
        return candidates.contains { fileEditToolNames.contains($0) }
    }

    private static func isShellTool(_ toolName: String) -> Bool {
        let candidates = toolNameCandidates(toolName)
        return candidates.contains { shellToolNames.contains($0) }
    }

    private static func isBrowserTool(_ toolName: String) -> Bool {
        let candidates = toolNameCandidates(toolName)
        return candidates.contains { browserToolNames.contains($0) }
    }

    private static func pathArgument(in args: [String: Any]) -> String? {
        for key in ["path", "file_path", "notebook_path", "directory", "dir", "file"] {
            if let value = args[key] as? String { return value }
        }
        return nil
    }

    static func isOwnFileRead(
        toolName: String,
        args: [String: Any],
        context: BotApprovalContext
    ) -> Bool {
        guard isLocalFileReadTool(toolName) else { return false }
        if let path = pathArgument(in: args), !path.isEmpty {
            return isSafeOwnPath(path, context: context)
        }
        return context.ownFilesRead
    }

    private static func isSafeOwnPath(_ path: String, context: BotApprovalContext) -> Bool {
        if path.isEmpty || path.hasPrefix("~") || path.contains("\\") || containsTraversal(path) {
            return false
        }
        if path.hasPrefix("/") {
            guard !context.workspaceRoots.isEmpty else { return false }
            return isPathInsideRoots(path, roots: context.workspaceRoots)
        }
        if context.workspaceRoots.isEmpty {
            // A relative path resolves inside the Bot's own working directory,
            // so it is an own-file read even without an explicit root list.
            return true
        }
        return isPathInsideRoots(path, roots: context.workspaceRoots)
    }

    private static func containsTraversal(_ path: String) -> Bool {
        path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).contains("..")
    }

    static func isPathInsideRoots(_ path: String, roots: [String]) -> Bool {
        if path.isEmpty || path.hasPrefix("~") || containsTraversal(path) { return false }
        let standardized: String
        if path.hasPrefix("/") {
            standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        } else {
            guard let root = roots.first(where: { !$0.isEmpty }) else { return false }
            standardized = URL(fileURLWithPath: root)
                .appendingPathComponent(path)
                .standardizedFileURL
                .path
        }
        for root in roots where !root.isEmpty {
            let standardizedRoot = URL(fileURLWithPath: root).standardizedFileURL.path
            if standardized == standardizedRoot { return true }
            let prefix = standardizedRoot.hasSuffix("/") ? standardizedRoot : standardizedRoot + "/"
            if standardized.hasPrefix(prefix) { return true }
        }
        return false
    }

    // MARK: - Read-only shell classification

    private static let shellForbiddenCharacters: Set<Character> = [
        ";", "|", "&", ">", "<", "`", "$", "(", ")", "{", "}", "[", "]",
        "\n", "\r", "\u{0}", "#", "\\"
    ]

    static func isReadOnlyShellCall(
        toolName: String,
        args: [String: Any],
        context: BotApprovalContext
    ) -> Bool {
        guard isShellTool(toolName) else { return false }
        guard let command = (args["command"] as? String) ?? (args["cmd"] as? String) else {
            return false
        }
        return isReadOnlyShellCommand(command, context: context)
    }

    static func isReadOnlyShellCommand(
        _ command: String,
        context: BotApprovalContext = BotApprovalContext()
    ) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 4096 else { return false }
        if trimmed.contains(where: { shellForbiddenCharacters.contains($0) }) { return false }
        guard let tokens = tokenizeShell(trimmed), let rawCommand = tokens.first else {
            return false
        }
        let cmd = rawCommand.lowercased()
        let args = Array(tokens.dropFirst())
        switch cmd {
        case "pwd":
            let parsed = parseOptions(args, allowed: ["L", "P"])
            return parsed.ok && parsed.operands.isEmpty && parsed.longs.isEmpty
        case "ls":
            return validatePathCommand(
                args,
                allowed: ["l", "a", "A", "h", "R", "t", "r", "1", "S", "d", "F", "p", "G"],
                requireOperands: false,
                context: context
            )
        case "cat":
            return validatePathCommand(
                args,
                allowed: ["n", "b", "s", "v", "A", "E", "T"],
                requireOperands: true,
                context: context
            )
        case "head", "tail":
            let parsed = parseOptions(args, allowed: ["q", "v"], valued: ["n", "c"])
            guard parsed.ok, parsed.longs.isEmpty, !parsed.operands.isEmpty else { return false }
            for option in parsed.options {
                if option.flag == "n" || option.flag == "c" {
                    guard let value = option.value, isDigits(value) else { return false }
                }
            }
            return parsed.operands.allSatisfy { isSafeOperandPath($0, context: context) }
        case "wc":
            return validatePathCommand(
                args,
                allowed: ["l", "w", "c", "m", "L"],
                requireOperands: true,
                context: context
            )
        case "stat":
            return validatePathCommand(
                args,
                allowed: ["L"],
                requireOperands: true,
                context: context
            )
        case "file":
            return validatePathCommand(
                args,
                allowed: ["b", "L"],
                requireOperands: true,
                context: context
            )
        case "basename", "dirname", "realpath":
            return validatePathCommand(
                args,
                allowed: [],
                requireOperands: true,
                context: context
            )
        case "grep":
            let parsed = parseOptions(
                args,
                allowed: ["n", "i", "l", "c", "r", "v", "w", "x", "H", "h", "E", "F", "s", "o", "q"],
                valued: ["m", "A", "B", "C"]
            )
            guard parsed.ok, parsed.longs.isEmpty else { return false }
            guard validateNumericOptionValues(parsed.options) else { return false }
            guard parsed.operands.count >= 2 else { return false }
            let pattern = parsed.operands[0]
            guard !pattern.isEmpty else { return false }
            return parsed.operands.dropFirst().allSatisfy {
                isSafeOperandPath($0, context: context)
            }
        case "rg":
            let parsed = parseOptions(
                args,
                allowed: ["n", "i", "l", "c", "v", "w", "x", "H", "h", "F", "s", "S"],
                valued: ["A", "B", "C", "m", "g"],
                longExact: ["--no-heading", "--color=never"]
            )
            guard parsed.ok else { return false }
            guard validateNumericOptionValues(parsed.options, stringFlags: ["g"]) else { return false }
            guard parsed.operands.count >= 2 else { return false }
            guard !parsed.operands[0].isEmpty else { return false }
            return parsed.operands.dropFirst().allSatisfy {
                isSafeOperandPath($0, context: context)
            }
        case "sed":
            guard args.count >= 3, args[0] == "-n" else { return false }
            guard isPrintOnlySedScript(args[1]) else { return false }
            return args.dropFirst(2).allSatisfy { isSafeOperandPath($0, context: context) }
        case "which":
            let parsed = parseOptions(args, allowed: ["a"])
            guard parsed.ok, parsed.longs.isEmpty, !parsed.operands.isEmpty else { return false }
            return parsed.operands.allSatisfy { operand in
                !operand.isEmpty && !operand.contains("/") && !operand.contains("\\")
                    && !operand.hasPrefix("~")
            }
        case "uname":
            let parsed = parseOptions(args, allowed: ["a", "s", "r", "m", "n", "v", "p"])
            return parsed.ok && parsed.longs.isEmpty && parsed.operands.isEmpty
        case "whoami":
            let parsed = parseOptions(args, allowed: [])
            return parsed.ok && parsed.longs.isEmpty && parsed.operands.isEmpty
        default:
            return false
        }
    }

    private static func validatePathCommand(
        _ args: [String],
        allowed: Set<Character>,
        requireOperands: Bool,
        context: BotApprovalContext
    ) -> Bool {
        let parsed = parseOptions(args, allowed: allowed)
        guard parsed.ok, parsed.longs.isEmpty else { return false }
        if requireOperands && parsed.operands.isEmpty { return false }
        return parsed.operands.allSatisfy { isSafeOperandPath($0, context: context) }
    }

    private struct ParsedOption {
        let flag: Character
        let value: String?
    }

    private static func parseOptions(
        _ tokens: [String],
        allowed: Set<Character>,
        valued: Set<Character> = [],
        longExact: Set<String> = []
    ) -> (options: [ParsedOption], longs: [String], operands: [String], ok: Bool) {
        var options: [ParsedOption] = []
        var longs: [String] = []
        var operands: [String] = []
        var i = 0
        var endOfOptions = false
        while i < tokens.count {
            let token = tokens[i]
            if !endOfOptions && token == "--" {
                endOfOptions = true
                i += 1
                continue
            }
            if !endOfOptions && token.hasPrefix("--") {
                guard longExact.contains(token) else { return ([], [], [], false) }
                longs.append(token)
                i += 1
                continue
            }
            if !endOfOptions && token.hasPrefix("-") && token != "-" && token.count > 1 {
                let chars = Array(token.dropFirst())
                var j = 0
                var consumedNext = false
                while j < chars.count {
                    let ch = chars[j]
                    if valued.contains(ch) {
                        let rest = String(chars[(j + 1)...])
                        if rest.isEmpty {
                            guard i + 1 < tokens.count else { return ([], [], [], false) }
                            options.append(ParsedOption(flag: ch, value: tokens[i + 1]))
                            consumedNext = true
                        } else {
                            options.append(ParsedOption(flag: ch, value: rest))
                        }
                        j = chars.count
                    } else if allowed.contains(ch) {
                        options.append(ParsedOption(flag: ch, value: nil))
                        j += 1
                    } else {
                        return ([], [], [], false)
                    }
                }
                if consumedNext {
                    i += 2
                } else {
                    i += 1
                }
                continue
            }
            operands.append(token)
            i += 1
        }
        return (options, longs, operands, true)
    }

    private static func validateNumericOptionValues(
        _ options: [ParsedOption],
        stringFlags: Set<Character> = []
    ) -> Bool {
        for option in options {
            guard let value = option.value else { continue }
            if stringFlags.contains(option.flag) {
                if value.isEmpty { return false }
                continue
            }
            guard isDigits(value) else { return false }
        }
        return true
    }

    private static func isDigits(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { $0.isNumber }
    }

    private static func isSafeOperandPath(_ path: String, context: BotApprovalContext) -> Bool {
        if path.isEmpty || path == "-" { return false }
        if path == "." { return true }
        if path.hasPrefix("~") || path.contains("\\") || containsTraversal(path) { return false }
        if path.hasPrefix("/") {
            guard !context.workspaceRoots.isEmpty else { return false }
            return isPathInsideRoots(path, roots: context.workspaceRoots)
        }
        return true
    }

    private static func isPrintOnlySedScript(_ script: String) -> Bool {
        guard script.hasSuffix("p") else { return false }
        let body = String(script.dropLast())
        let parts = body.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 1 || parts.count == 2 else { return false }
        return parts.allSatisfy { part in
            if part == "$" { return true }
            return isDigits(part)
        }
    }

    private static func tokenizeShell(_ command: String) -> [String]? {
        var tokens: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var hasToken = false
        for ch in command {
            if ch == "'" {
                if inDouble { return nil }
                inSingle.toggle()
                hasToken = true
                continue
            }
            if ch == "\"" {
                if inSingle { return nil }
                inDouble.toggle()
                hasToken = true
                continue
            }
            if !inSingle && !inDouble && ch.isWhitespace {
                if hasToken {
                    tokens.append(current)
                    current = ""
                    hasToken = false
                }
                continue
            }
            current.append(ch)
            hasToken = true
        }
        if inSingle || inDouble { return nil }
        if hasToken { tokens.append(current) }
        return tokens
    }

    // MARK: - Read-only browser classification

    static func isReadOnlyBrowserCall(
        toolName: String,
        args: [String: Any],
        context: BotApprovalContext = BotApprovalContext()
    ) -> Bool {
        guard isBrowserTool(toolName) else { return false }
        let rawAction = (args["action"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        guard readOnlyBrowserActions.contains(rawAction) else { return false }
        if rawAction == "navigate" {
            guard let urlString = args["url"] as? String,
                  let url = URL(string: urlString),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else {
                return false
            }
        }
        return true
    }

    // MARK: - Evaluation

    /// Returns the full assessment with a reason and user/admin-readable note.
    static func assess(
        toolName: String,
        args: [String: Any] = [:],
        profile: BotProfile,
        context: BotApprovalContext = BotApprovalContext()
    ) -> BotApprovalAssessment {
        let normalized = normalizedToolName(toolName)
        guard !normalized.isEmpty else {
            return assessment(.ask, .requiresApproval, toolName: toolName)
        }

        // Explicit per-Bot tool-off wins over every grant.
        if matchesAny(profile.toolsOff, toolName: toolName) {
            return assessment(.deny, .toolDisabled, toolName: toolName)
        }

        // Questions always reach a person; no mode or grant answers them.
        if isAsksPersonTool(toolName) {
            return assessment(.ask, .asksPerson, toolName: toolName)
        }

        let mode = profile.approvalMode

        // Upstream Full access is a literal grant: it answers every residual
        // permission request, including writes, destructive commands, network
        // sends, and sandbox widening. Only questions to a person and tools
        // turned off for the Bot still stop it.
        if mode == .full {
            return assessment(.allow, .fullAccess, toolName: toolName)
        }

        // Provider-requested sandbox widening needs a person below Full
        // access; saved always-allow grants do not answer it.
        if context.requiresExplicitApproval {
            return assessment(.ask, .explicitApprovalRequired, toolName: toolName)
        }

        // Saved explicit grants let lower levels skip asking.
        let grants = normalizedAlwaysAllowList(profile.alwaysAllow)
        if matchesAny(grants, toolName: toolName) {
            return assessment(.allow, .alwaysAllowed, toolName: toolName)
        }

        let rules = profile.autoApproveRules

        if isOwnFileRead(toolName: toolName, args: args, context: context),
           rules.ownFileReads {
            return assessment(.allow, .ownFilesRead, toolName: toolName)
        }

        if mode == .ask {
            return assessment(.ask, .requiresApproval, toolName: toolName)
        }

        // Auto-accept edits approves file writes and edits only; shell and
        // other side effects still follow the safe rules or ask.
        if mode == .edits, isFileEditTool(toolName) {
            return assessment(.allow, .fileEdit, toolName: toolName)
        }

        if isReadOnlyShellCall(toolName: toolName, args: args, context: context),
           rules.readOnlyShell {
            return assessment(.allow, .readOnlyShell, toolName: toolName)
        }

        if isReadOnlyBrowserCall(toolName: toolName, args: args, context: context),
           rules.readOnlyBrowser {
            return assessment(.allow, .readOnlyBrowser, toolName: toolName)
        }

        if isWebSearchTool(toolName), rules.webSearch {
            return assessment(.allow, .webSearch, toolName: toolName)
        }

        if isSafeLocalReadTool(toolName) {
            return assessment(.allow, .safeRead, toolName: toolName)
        }

        return assessment(.ask, .requiresApproval, toolName: toolName)
    }

    /// Decision-only convenience API for tool execution/interception wiring.
    static func evaluate(
        toolName: String,
        args: [String: Any] = [:],
        profile: BotProfile,
        context: BotApprovalContext = BotApprovalContext()
    ) -> BotApprovalDecision {
        assess(toolName: toolName, args: args, profile: profile, context: context).decision
    }

    private static func assessment(
        _ decision: BotApprovalDecision,
        _ reason: BotApprovalReason,
        toolName: String
    ) -> BotApprovalAssessment {
        let message: String
        switch decision {
        case .allow:
            message = "Approved \(toolName) (\(reason.rawValue))."
        case .ask:
            switch reason {
            case .asksPerson:
                message = "This asks the person a question, so it always waits for a human."
            case .explicitApprovalRequired:
                message = "The operation requires explicit approval."
            default:
                message = "This action needs your approval."
            }
        case .deny:
            message = "This tool is turned off for this Bot."
        }
        return BotApprovalAssessment(decision: decision, reason: reason, message: message)
    }

    // MARK: - Approval prompt copy

    /// Compact, secret-redacted summary of a tool call's arguments for the
    /// approval prompt card. Prefers the values a person recognizes (command,
    /// path, url, query, …), falls back to sorted key/value pairs, and caps
    /// the result so a huge payload cannot swallow the screen.
    ///
    /// Foundation-only on purpose: the runtime gate passes it straight to the
    /// card, and the standalone checks can exercise it without UIKit.
    static func argumentSummary(
        args: [String: Any],
        maxLength: Int = 240
    ) -> String {
        guard !args.isEmpty else { return "" }

        let preferredKeys = [
            "command", "cmd", "path", "file_path", "url", "query", "pattern",
            "prompt", "message", "text", "title", "description", "name",
            "action", "server", "to", "recipient", "body"
        ]
        let sensitiveMarkers = [
            "password", "passwd", "secret", "token", "api_key", "apikey",
            "api-key", "authorization", "cookie", "credential"
        ]
        func isSensitive(_ key: String) -> Bool {
            let lower = key.lowercased()
            return sensitiveMarkers.contains { lower.contains($0) }
        }
        func rendered(_ value: Any) -> String? {
            if value is NSNull { return nil }
            if let string = value as? String {
                return string.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let number = value as? NSNumber {
                return number.stringValue
            }
            if JSONSerialization.isValidJSONObject(value),
               let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
               let string = String(data: data, encoding: .utf8) {
                return string
            }
            return nil
        }

        var lines: [String] = []
        var consumed = Set<String>()
        for key in preferredKeys where args[key] != nil {
            guard let value = args[key] else { continue }
            consumed.insert(key)
            if isSensitive(key) {
                lines.append("\(key): [redacted]")
            } else if let text = rendered(value), !text.isEmpty {
                lines.append("\(key): \(text)")
            }
            if lines.count >= 3 { break }
        }
        if lines.isEmpty {
            for key in args.keys.sorted() where !consumed.contains(key) {
                guard let value = args[key] else { continue }
                if isSensitive(key) {
                    lines.append("\(key): [redacted]")
                } else if let text = rendered(value), !text.isEmpty {
                    lines.append("\(key): \(text)")
                }
                if lines.count >= 4 { break }
            }
        }
        guard !lines.isEmpty else { return "" }
        let joined = lines.joined(separator: "\n")
        if maxLength > 0, joined.count > maxLength {
            return String(joined.prefix(maxLength)) + "…"
        }
        return joined
    }
}
