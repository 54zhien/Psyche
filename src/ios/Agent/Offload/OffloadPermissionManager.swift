import Foundation
import SwiftUI

// MARK: - Types

enum OffloadPermissionLevel: Int, CaseIterable {
    case bypass = 0
    case askOnce = 1
    case notAllowed = 2

    var displayName: String {
        switch self {
        case .bypass: return "Bypass"
        case .askOnce: return "Ask Once"
        case .notAllowed: return "Not Allowed"
        }
    }
}

enum PermissionResult {
    case allowed
    case denied(String)
}

struct PermissionRequest: Identifiable {
    let id: String
    let commandName: String
    let displayLabel: String
    let description: String
    /// The full shell command string, e.g. "apple-healthkit query --type steps"
    let fullCommand: String
    let continuation: CheckedContinuation<Bool, Never>

    /// Parse the command arguments into displayable key-value pairs.
    /// Handles patterns like: `command subcommand --key value --flag`.
    ///
    /// Only the FIRST shell command's tokens are surfaced — anything past a
    /// pipe / chain operator (`&&`, `||`, `;`, `|`) or a redirect (`>`,
    /// `>>`, `<`) belongs to a separate process or is plumbing the user
    /// shouldn't have to skim through to grant a permission. Without this
    /// gate the previous parser dumped the redirect target, the chained
    /// `python3 -c "..."` blob, and every word inside the quoted python
    /// snippet as `arg` rows, pushing the Allow / Deny buttons below the
    /// sheet's bottom edge.
    var parsedArguments: [(key: String, value: String)] {
        let parts = Self.firstCommandTokens(fullCommand)
        guard parts.count > 1 else { return [] }

        var result: [(key: String, value: String)] = []
        // First non-command token is the subcommand
        var idx = 1
        if idx < parts.count && !parts[idx].hasPrefix("-") {
            result.append((key: "Action", value: parts[idx]))
            idx += 1
        }
        while idx < parts.count {
            let token = parts[idx]
            if token.hasPrefix("--") || token.hasPrefix("-") {
                let key = token.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
                if idx + 1 < parts.count && !parts[idx + 1].hasPrefix("-") {
                    result.append((key: key, value: parts[idx + 1]))
                    idx += 2
                } else {
                    result.append((key: key, value: "true"))
                    idx += 1
                }
            } else {
                result.append((key: "arg", value: token))
                idx += 1
            }
        }
        return result
    }

    /// Whitespace-split the command but stop at the first shell separator so
    /// only the head command's tokens are returned. This is permissive about
    /// quoting (we don't try to honour `'...'` / `"..."` boundaries) — good
    /// enough for the permission-row preview where we just want to suppress
    /// the long tail past `&&`, redirects, etc. that confused users.
    private static let shellSeparators: Set<String> = [
        "&&", "||", ";", "|", ">", ">>", "<", "<<", "&",
    ]

    private static func firstCommandTokens(_ command: String) -> [String] {
        let raw = command.split(separator: " ").map(String.init)
        var head: [String] = []
        for token in raw {
            if shellSeparators.contains(token) { break }
            head.append(token)
        }
        return head
    }
}

// MARK: - Command Definitions

enum OffloadCommandCategory: String, CaseIterable {
    case privacy = "Privacy"
    case media = "Media"
    case system = "System"
}

struct OffloadCommandInfo {
    let name: String
    let displayLabel: String
    let description: String
    let category: OffloadCommandCategory
    /// Only privacy-sensitive commands appear in Settings
    let showInSettings: Bool
}

// MARK: - Manager

/// Fallback session id used when an offload permission check has no chat session
/// context (e.g. invocations outside the chat flow, or before a session id has
/// been assigned). Mirrors the Android constant `OFFLOAD_GLOBAL_SESSION_ID`
/// (commit 20d8e68) so per-session grants stay wire-compatible across platforms.
let OFFLOAD_GLOBAL_SESSION_ID = "offload-global"

@MainActor
final class OffloadPermissionManager: ObservableObject {
    static let shared = OffloadPermissionManager()

    static let allCommands: [OffloadCommandInfo] = [
        // Privacy — user-configurable
        .init(name: "apple-healthkit", displayLabel: "HealthKit", description: "Steps, heart rate, sleep, and other health records", category: .privacy, showInSettings: true),
        .init(name: "apple-calendar", displayLabel: "Calendar", description: "Events, schedules, and calendar details", category: .privacy, showInSettings: true),
        .init(name: "apple-reminders", displayLabel: "Reminders", description: "Tasks, due dates, and reminder lists", category: .privacy, showInSettings: true),
        .init(name: "apple-photos", displayLabel: "Photos", description: "Photos, videos, and album metadata", category: .privacy, showInSettings: true),
        .init(name: "apple-location", displayLabel: "Location", description: "Current GPS coordinates and location history", category: .privacy, showInSettings: true),
        .init(name: "apple-homekit", displayLabel: "HomeKit", description: "Smart home devices, rooms, and scenes", category: .privacy, showInSettings: true),
        .init(name: "apple-clipboard", displayLabel: "Clipboard", description: "Text and images copied to the clipboard", category: .privacy, showInSettings: true),
        // Media — no personal data, always bypass
        .init(name: "apple-speak", displayLabel: "Speak", description: "", category: .media, showInSettings: false),
        .init(name: "apple-speech", displayLabel: "Speech", description: "", category: .media, showInSettings: false),
        .init(name: "apple-player", displayLabel: "Player", description: "", category: .media, showInSettings: false),
        .init(name: "apple-media", displayLabel: "Media", description: "", category: .media, showInSettings: false),
        // System — no personal data, always bypass
        .init(name: "apple-device", displayLabel: "Device", description: "", category: .system, showInSettings: false),
        .init(name: "apple-notification", displayLabel: "Notification", description: "", category: .system, showInSettings: false),
        .init(name: "apple-alarm", displayLabel: "Alarm", description: "", category: .system, showInSettings: false),
        .init(name: "apple-open", displayLabel: "Open URL", description: "", category: .system, showInSettings: false),
        .init(name: "apple-maps", displayLabel: "Maps", description: "", category: .system, showInSettings: false),
        .init(name: "apple-weather", displayLabel: "Weather", description: "", category: .system, showInSettings: false),
        .init(name: "apple-nlp", displayLabel: "NLP", description: "", category: .system, showInSettings: false),
        .init(name: "apple-vision", displayLabel: "Vision", description: "", category: .system, showInSettings: false),
    ]

    @Published var pendingRequest: PermissionRequest?

    private struct QueuedPrompt {
        let request: PermissionRequest
        let sessionId: String
    }

    /// FIFO queue for concurrent `.askOnce` prompts so overlapping tool calls
    /// never overwrite `pendingRequest` and leak a CheckedContinuation.
    private var pendingQueue: [QueuedPrompt] = []
    private var activePrompt: QueuedPrompt?
    private var timedOutRequestIds: Set<String> = []

    /// Per-session "Ask Once" grants: [sessionId: Set<commandName>]
    private var sessionGrants: [String: Set<String>] = [:]

    private let defaults = UserDefaults.standard
    private let logger = AppLogger(category: "OffloadPermission")

    /// [T-offload-dispatch-gate] One-shot marker for the default-level
    /// migration. See `migrateUnsetDefaultsIfNeeded()`.
    private static let defaultsMigrationKey = "offloadPermission.defaultsMigratedToAskOnce"

    private init() {
        migrateUnsetDefaultsIfNeeded()
    }

    // MARK: - Storage

    private func defaultsKey(for command: String) -> String {
        "offloadPermission.\(command)"
    }

    /// The level a privacy-sensitive command starts at when the user has never
    /// chosen one. [T-offload-dispatch-gate] This used to be `.bypass` for
    /// everything, so an unconfigured install let any command read HealthKit /
    /// Photos / Location / clipboard with no prompt. Privacy commands now start
    /// at `.askOnce`; media/system commands keep `.bypass` (they carry no
    /// personal data and were never surfaced in Settings), and unknown
    /// offloads (psyche-config, ffmpeg, debug helpers) stay `.bypass`.
    static func defaultLevel(for command: String) -> OffloadPermissionLevel {
        guard let info = allCommands.first(where: { $0.name == command }) else {
            return .bypass
        }
        return info.showInSettings ? .askOnce : .bypass
    }

    func permissionLevel(for command: String) -> OffloadPermissionLevel {
        // An explicit choice always wins — including an explicit Bypass.
        if let raw = defaults.object(forKey: defaultsKey(for: command)) as? Int,
           let level = OffloadPermissionLevel(rawValue: raw) {
            return level
        }
        return Self.defaultLevel(for: command)
    }

    /// Existing installs never wrote a value for commands the user left alone,
    /// so the new `.askOnce` default applies to them without touching an
    /// explicit choice. Persisting it once also keeps the Settings picker and
    /// the runtime decision provably identical afterwards.
    private func migrateUnsetDefaultsIfNeeded() {
        guard !defaults.bool(forKey: Self.defaultsMigrationKey) else { return }
        for cmd in Self.allCommands where cmd.showInSettings {
            if defaults.object(forKey: defaultsKey(for: cmd.name)) == nil {
                defaults.set(OffloadPermissionLevel.askOnce.rawValue, forKey: defaultsKey(for: cmd.name))
            }
        }
        defaults.set(true, forKey: Self.defaultsMigrationKey)
    }

    func setPermissionLevel(_ level: OffloadPermissionLevel, for command: String) {
        guard permissionLevel(for: command) != level else { return }
        objectWillChange.send()
        defaults.set(level.rawValue, forKey: defaultsKey(for: command))
    }

    func setAllBypass() {
        objectWillChange.send()
        for cmd in Self.allCommands where cmd.showInSettings {
            defaults.set(OffloadPermissionLevel.bypass.rawValue, forKey: defaultsKey(for: cmd.name))
        }
        sessionGrants.removeAll()
    }

    // MARK: - Command Extraction

    /// The offload command a shell invocation will actually run, or nil.
    ///
    /// [GH#242] Matched on the first token's BASENAME, because that is what the
    /// guest kernel dispatches on: `native_offload_lookup()` →
    /// `offload_find()` takes `strrchr(guest_path, '/')` and compares the
    /// trailing component against the registry
    /// (deps/ish/kernel/native_offload.c:186-196).
    ///
    /// This function used to compare the raw first token, so
    /// `/usr/local/bin/apple-healthkit` matched nothing and returned nil — and
    /// the caller reads nil as "not an offload command" and runs it unchecked
    /// (AIChatViewModel+ConcurrentTools.swift). The kernel then dispatched it
    /// anyway on basename, so an absolute path reached HealthKit / HomeKit /
    /// Photos / Location with no prompt, regardless of Bypass / Ask Once /
    /// Not Allowed. Verified on device: `/usr/local/bin/apple-clipboard` is a
    /// ZERO-byte placeholder yet returned real clipboard JSON, which is only
    /// possible via that native dispatch.
    ///
    /// Two matchers over one decision will drift again, so the rule here is
    /// deliberately the kernel's rule and nothing else. Registered names are
    /// bare (no slashes), so normalising the caller's side is sufficient.
    ///
    /// Scope: this closes path-based spellings (absolute, `./`, `../`, any
    /// prefix). It does NOT cover indirection where the first token is a
    /// different program — `sh -c '…'`, `env …`, a script, a subprocess —
    /// because the name never appears as argv[0] here. [T-offload-dispatch-gate]
    /// That gap is closed AT THE DISPATCH SITE: every registered handler now
    /// runs behind the trampoline in `NativeOffloadUtils.m`, which asks
    /// `OffloadDispatchGate` with the invoked basename before it dispatches.
    /// This function is the early hint (prompt before the command starts), not
    /// the security boundary.
    static func extractOffloadCommand(from shellCommand: String) -> String? {
        let trimmed = shellCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstToken = trimmed.split(separator: " ", maxSplits: 1).first.map(String.init) ?? trimmed
        return dispatchCommandName(fromArgv0: firstToken)
    }

    /// The registered offload a dispatch of `argv[0]` runs, or nil.
    ///
    /// [T-offload-dispatch-gate] This is the rule the guest kernel applies
    /// (`offload_find` basenames the guest path), and the dispatch-time gate in
    /// `NativeOffloadUtils.m` passes the handler's real `argv[0]` through it.
    /// The tool-path check above uses it too, but only as an early hint.
    static func dispatchCommandName(fromArgv0 argv0: String) -> String? {
        let trimmed = argv0.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let basename = (trimmed as NSString).lastPathComponent
        // Return the REGISTERED name, not the caller's spelling: every consumer
        // (permissionLevel, sessionGrants, the prompt's display label) keys off
        // the registry, and handing back "/usr/local/bin/apple-healthkit" would
        // look up nothing and silently degrade to the default level.
        if allCommands.contains(where: { $0.name == basename }) {
            return basename
        }
        return nil
    }

    // MARK: - Permission Check

    func checkPermission(for command: String, sessionId: String?, fullCommand: String = "") async -> PermissionResult {
        // Mirror Android: prefer the caller-supplied session id; fall back to the
        // global bucket when the chat hasn't bound a session yet (or when invoked
        // outside chat). This keeps `Ask Once` grants per-session when possible
        // while still working for non-chat callers.
        let trimmed = sessionId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let sessionId = trimmed.isEmpty ? OFFLOAD_GLOBAL_SESSION_ID : trimmed
        let level = permissionLevel(for: command)

        switch level {
        case .bypass:
            return .allowed

        case .notAllowed:
            logger.info("Permission denied (Not Allowed): \(command)")
            return .denied("Permission denied: the user has disabled '\(command)'. To enable it, go to Settings > Permissions or tap: [Open Permissions](psyche://settings/permissions)")

        case .askOnce:
            // Check session grant
            if sessionGrants[sessionId]?.contains(command) == true {
                return .allowed
            }

            let cmdInfo = Self.allCommands.first(where: { $0.name == command })
            let displayLabel = cmdInfo?.displayLabel ?? command
            let description = cmdInfo?.description ?? ""

            let requestId = UUID().uuidString
            let allowed = await withCheckedContinuation { continuation in
                let request = PermissionRequest(
                    id: requestId,
                    commandName: command,
                    displayLabel: displayLabel,
                    description: description,
                    fullCommand: fullCommand,
                    continuation: continuation
                )
                self.pendingQueue.append(QueuedPrompt(request: request, sessionId: sessionId))
                self.advanceQueueIfNeeded()
            }

            let didTimeout = timedOutRequestIds.remove(requestId) != nil
            if allowed {
                sessionGrants[sessionId, default: []].insert(command)
                logger.info("Permission granted (Ask Once): \(command)")
                return .allowed
            } else {
                logger.info("Permission denied (Ask Once): \(command)")
                if didTimeout {
                    return .denied("Permission denied: authorization for '\(command)' timed out. To change permissions: [Open Permissions](psyche://settings/permissions)")
                }
                return .denied("Permission denied: the user declined '\(command)' for this session. To change permissions: [Open Permissions](psyche://settings/permissions)")
            }
        }
    }

    private func advanceQueueIfNeeded() {
        while pendingRequest == nil, !pendingQueue.isEmpty {
            let next = pendingQueue.removeFirst()
            let command = next.request.commandName
            let level = permissionLevel(for: command)
            if level == .bypass || sessionGrants[next.sessionId]?.contains(command) == true {
                next.request.continuation.resume(returning: true)
                continue
            }
            if level == .notAllowed {
                next.request.continuation.resume(returning: false)
                continue
            }
            let request = next.request
            activePrompt = next
            pendingRequest = request

            // 30s timeout starts once this prompt is actually visible.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard let self, self.pendingRequest?.id == request.id else { return }
                self.pendingRequest = nil
                self.activePrompt = nil
                self.timedOutRequestIds.insert(request.id)
                request.continuation.resume(returning: false)
                self.advanceQueueIfNeeded()
            }
        }
    }

    // MARK: - UI Response

    func respond(to requestId: String, allowed: Bool) {
        guard let request = pendingRequest, request.id == requestId else { return }
        let grantedSessionId = activePrompt?.sessionId
        pendingRequest = nil
        activePrompt = nil
        if allowed, let grantedSessionId {
            // Record the grant before advancing the queue so any queued
            // duplicate prompts for the same (session, command) auto-approve.
            sessionGrants[grantedSessionId, default: []].insert(request.commandName)
        }
        request.continuation.resume(returning: allowed)
        advanceQueueIfNeeded()
    }

    // MARK: - Session Reset

    func resetSessionGrants(for sessionId: String) {
        sessionGrants.removeValue(forKey: sessionId)
    }
}
