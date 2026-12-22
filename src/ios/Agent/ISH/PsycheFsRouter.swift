//
//  PsycheFsRouter.swift
//  PsycheApp
//
//  Routes guest paths under /var/psyche/{offloads,attachments,workspace,browser}
//  to per-session host directories via the iSH fakefs path-translate hook.
//
//  Each session gets a unique fs_context token (u64) that is stamped on the
//  task group spawned for that session. When the task (or any of its forked
//  children) touches a path under one of the per-session buckets, the C-level
//  hook looks up the token here and rewrites to ~/Library/.../psyche/<sid>/<bucket>/...
//

import Foundation

/// The Bot a session's filesystem should be scoped to. `isPrivate` adds the
/// Bot's own `private_shared` bucket for `/var/psyche/shared` and forbids
/// falling through to the global memory/shared directories.
struct BotFsBinding: Equatable, Hashable, Sendable {
    let botId: String
    let isPrivate: Bool
}

final class PsycheFsRouter: @unchecked Sendable {
    static let shared = PsycheFsRouter()

    /// Guest path prefixes that route per-session. Anything under one of these
    /// becomes ~/Library/.../psyche/<sid>/<bucket>/<tail>. Paths under
    /// /var/psyche/{memory,skills,shared} stay global and are NOT listed here —
    /// they fall through to the legacy g_bind_mounts[] table.
    private let perSessionBuckets: [(linuxPrefix: String, hostSubdir: String)] = [
        (AIChatViewModel.psycheOffloadsLinuxDir,    "offloads"),
        (AIChatViewModel.psycheAttachmentsLinuxDir, "attachments"),
        (AIChatViewModel.psycheWorkspaceLinuxDir,   "workspace"),
        (AIChatViewModel.psycheBrowserLinuxDir,     "browser"),
    ]

    /// Guest path prefixes that a Bot session routes into its own subtree.
    /// `privateBotBuckets` pre-includes `private_shared` to avoid per-syscall array copies.
    private static let botBuckets: [(linuxPrefix: String, hostSubdir: String)] = [
        (AIChatViewModel.psycheWorkspaceLinuxDir, "workspace"),
        (AIChatViewModel.psycheMemoryLinuxDir,    "memory"),
        (AIChatViewModel.psycheBrowserLinuxDir,   "browser"),
    ]
    private static let privateBotBuckets: [(linuxPrefix: String, hostSubdir: String)] = [
        (AIChatViewModel.psycheWorkspaceLinuxDir, "workspace"),
        (AIChatViewModel.psycheMemoryLinuxDir,    "memory"),
        (AIChatViewModel.psycheBrowserLinuxDir,   "browser"),
        (AIChatViewModel.psycheSharedLinuxDir,    "private_shared"),
    ]

    private let lock = NSLock()
    private var nextContext: UInt64 = 1
    private var contextToSid: [UInt64: String] = [:]
    private var sidToContext: [String: UInt64] = [:]
    /// Sessions bound to a Bot. Absent = legacy session, routed exactly as
    /// before Bot support existed.
    private var sidToBotBinding: [String: BotFsBinding] = [:]
    /// Bot ids ever registered. The reverse hook only translates host paths
    /// for ids in this set, so an unrelated directory under `bots/` cannot
    /// borrow a guest path.
    private var knownBotIds: Set<String> = []

    /// Host base paths captured once at init to avoid per-syscall URL allocations.
    private let psycheBasePath: String
    private let botsBasePath: String

    private init() {
        self.psycheBasePath = AIChatViewModel.psychePersistentBase.path
        self.botsBasePath = BotDirectoryLayout.botsRootURL.path
    }

    /// Allocate a stable fs_context token for `sid`. Repeated calls with the
    /// same sid return the same token, so workers can be respawned without
    /// invalidating prior routing.
    func context(for sid: String) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        if let existing = sidToContext[sid] { return existing }
        let ctx = nextContext
        nextContext &+= 1
        if nextContext == 0 { nextContext = 1 }   // never hand out 0 (= "no override")
        contextToSid[ctx] = sid
        sidToContext[sid] = ctx
        return ctx
    }

    /// Bind (or unbind) a session to a Bot. Passing `nil` restores the legacy
    /// per-session routing for that session. Directory creation happens
    /// strictly OUTSIDE the lock: the hook must never wait on disk I/O.
    func registerBotBinding(sessionId: String, botId: String?, isPrivate: Bool) {
        if let botId {
            guard BotDirectoryLayout.isValidBotId(botId) else { return }
            lock.lock()
            sidToBotBinding[sessionId] = BotFsBinding(botId: botId, isPrivate: isPrivate)
            knownBotIds.insert(botId)
            lock.unlock()
            // Filesystem work outside the lock.
            BotDirectoryLayout.ensureDirectories(for: botId)
        } else {
            lock.lock()
            sidToBotBinding.removeValue(forKey: sessionId)
            lock.unlock()
        }
    }

    /// The Bot currently bound to `sid`, if any.
    func botBinding(for sid: String) -> BotFsBinding? {
        lock.lock(); defer { lock.unlock() }
        return sidToBotBinding[sid]
    }

    /// Testable entry point for the reverse hook. The iSH bridge calls the
    /// private `reverse` directly on the hot path; unit tests need the same
    /// normalization without installing the C hook.
    func guestPath(forHostPath hostPath: String) -> String? {
        reverse(hostPath: hostPath)
    }

    /// Convenience used by call sites that know the Bot binding: register it
    /// first, then allocate/reuse the fs_context token.
    func context(for sid: String, botId: String?, isPrivate: Bool) -> UInt64 {
        registerBotBinding(sessionId: sid, botId: botId, isPrivate: isPrivate)
        return context(for: sid)
    }

    /// Reverse lookup. Returns nil if the token was never issued or has been
    /// freed. Hot-path: keep this branchless.
    func sid(for context: UInt64) -> String? {
        if context == 0 { return nil }
        lock.lock(); defer { lock.unlock() }
        return contextToSid[context]
    }

    /// Install the path-translate hook on ISHKernel. Idempotent; call once
    /// at boot before any session task is spawned. Installs both the
    /// forward hook (guest→host) and the reverse hook (host→guest) — the
    /// reverse hook is needed by readdir/getpath when fakefs has resolved
    /// a hook-routed path through F_GETPATH and needs to map it back so
    /// meta.db inode lookup works.
    func installHook() {
        ISHKernel.shared.installPathTranslateHandler { [weak self] guestPath, fsContext in
            return self?.translate(guestPath: guestPath, fsContext: fsContext)
        }
        ISHKernel.shared.installPathReverseHandler { [weak self] hostPath in
            return self?.reverse(hostPath: hostPath)
        }
    }

    // MARK: - Translation

    /// The hook itself. Called on iSH worker threads, on the fakefs hot path.
    /// MUST stay non-blocking — single lock lookup + direct string concat.
    private func translate(guestPath: String, fsContext: UInt64) -> String? {
        guard fsContext != 0 else { return nil }
        lock.lock()
        guard let sid = contextToSid[fsContext] else {
            lock.unlock()
            return nil
        }
        let binding = sidToBotBinding[sid]
        lock.unlock()
        return resolveHostPath(forGuest: guestPath, sid: sid, binding: binding)
    }

    /// Resolve a guest path under one of the per-session buckets to its host
    /// URL for the given sid. Returns nil if the path is not under any
    /// per-session bucket (caller should fall back to the static mount table).
    /// Used by Swift call sites that need the host path without going through
    /// iSH (e.g. NSFileCoordinator on attachments).
    func hostURL(forGuest guestPath: String, sid: String) -> URL? {
        let binding = botBinding(for: sid)
        guard let path = resolveHostPath(forGuest: guestPath, sid: sid, binding: binding) else { return nil }
        return URL(fileURLWithPath: path)
    }

    private func resolveHostPath(forGuest guestPath: String, sid: String, binding: BotFsBinding?) -> String? {
        // A Bot-bound session gets its own workspace/memory/browser (and, for
        // Private Bots, private_shared) before the legacy per-session buckets
        // are consulted. `offloads` / `attachments` still fall through to the
        // session buckets below.
        if let binding {
            let buckets = binding.isPrivate ? Self.privateBotBuckets : Self.botBuckets
            for bucket in buckets {
                let prefix = bucket.linuxPrefix
                guard guestPath.hasPrefix(prefix) else { continue }
                let prefixEnd = guestPath.index(guestPath.startIndex, offsetBy: prefix.count)
                if prefixEnd != guestPath.endIndex && guestPath[prefixEnd] != "/" {
                    continue
                }
                let tail = guestPath[prefixEnd...]
                return "\(botsBasePath)/\(binding.botId)/\(bucket.hostSubdir)\(tail)"
            }
        }

        for bucket in perSessionBuckets {
            let prefix = bucket.linuxPrefix
            guard guestPath.hasPrefix(prefix) else { continue }
            let prefixEnd = guestPath.index(guestPath.startIndex, offsetBy: prefix.count)
            if prefixEnd != guestPath.endIndex && guestPath[prefixEnd] != "/" {
                continue
            }
            let tail = guestPath[prefixEnd...]
            return "\(psycheBasePath)/\(sid)/\(bucket.hostSubdir)\(tail)"
        }
        return nil
    }

    /// Reverse hook: given a host APFS path under <psycheBasePath>/<sid>/<bucket>,
    /// return the canonical guest path /var/psyche/<bucket>/<tail>.
    /// Returns nil if the path doesn't live under any per-session bucket
    /// (caller falls back to the static bind_mount_resolve table).
    private func reverse(hostPath: String) -> String? {
        // Per-Bot directories are checked first. F_GETPATH on iOS may resolve
        // /var → /private/var; normalize that the same way as the legacy base.
        var botsStripped = hostPath
        if hostPath.hasPrefix("/private/var/") && botsBasePath.hasPrefix("/var/") {
            botsStripped = String(hostPath.dropFirst("/private".count))
        }
        if botsStripped.hasPrefix(botsBasePath + "/") {
            let rest = botsStripped.dropFirst(botsBasePath.count + 1)  // "<botId>/<bucket>[/tail]"
            let parts = rest.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
            if parts.count >= 2 {
                let botId = String(parts[0])
                let bucketName = String(parts[1])
                lock.lock()
                let known = knownBotIds.contains(botId)
                lock.unlock()
                if known, BotDirectoryLayout.isValidBotId(botId) {
                    let linuxPrefix: String?
                    switch bucketName {
                    case "workspace":       linuxPrefix = AIChatViewModel.psycheWorkspaceLinuxDir
                    case "memory":          linuxPrefix = AIChatViewModel.psycheMemoryLinuxDir
                    case "browser":         linuxPrefix = AIChatViewModel.psycheBrowserLinuxDir
                    case "private_shared":  linuxPrefix = AIChatViewModel.psycheSharedLinuxDir
                    default:                linuxPrefix = nil
                    }
                    if let linuxPrefix {
                        let tail = parts.count == 3 ? "/" + parts[2] : ""
                        return linuxPrefix + tail
                    }
                }
            }
        }

        // F_GETPATH on iOS may resolve /var → /private/var; normalize that
        // so a single prefix compare suffices.
        var stripped = hostPath
        if hostPath.hasPrefix("/private/var/") && psycheBasePath.hasPrefix("/var/") {
            stripped = String(hostPath.dropFirst("/private".count))
        }
        guard stripped.hasPrefix(psycheBasePath + "/") else { return nil }
        let rest = stripped.dropFirst(psycheBasePath.count + 1)  // "<sid>/<bucket>[/tail]"
        // Split into sid / bucket / tail
        let parts = rest.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        let sidPart = String(parts[0])
        let bucketName = String(parts[1])
        // Only translate sids we've actually issued a context for. Without this
        // guard, any path that happens to live under <basePath>/<X>/<known-bucket>/
        // would be reverse-translated even when <X> is a stale or unrelated
        // directory — harmless today but masks the cause of bugs.
        lock.lock()
        let known = sidToContext[sidPart] != nil
        lock.unlock()
        guard known else { return nil }
        guard let bucket = perSessionBuckets.first(where: { $0.hostSubdir == bucketName })
        else { return nil }
        let tail = parts.count == 3 ? "/" + parts[2] : ""
        return bucket.linuxPrefix + tail
    }
}
