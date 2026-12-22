//
//  PsycheFsRouter.swift
//  Psyche
//

import Foundation

/// The Bot a session's filesystem should be scoped to. `isPrivate` adds the Bot's own `private_shared`
/// bucket for `/var/psyche/shared` and forbids falling through to the global memory/shared directories.
struct BotFsBinding: Equatable, Hashable, Sendable {
    let botId: String
    let isPrivate: Bool
}

final class PsycheFsRouter: @unchecked Sendable {
    static let shared = PsycheFsRouter()

    /// Guest path prefixes that route per-session.
    private let perSessionBuckets: [(linuxPrefix: String, hostSubdir: String)] = [
        (AIChatViewModel.psycheOffloadsLinuxDir,    "offloads"),
        (AIChatViewModel.psycheAttachmentsLinuxDir, "attachments"),
        (AIChatViewModel.psycheWorkspaceLinuxDir,   "workspace"),
        (AIChatViewModel.psycheBrowserLinuxDir,     "browser"),
    ]

    /// Guest path prefixes that a Bot session routes into its own subtree. `private_shared` is only added
    /// for Private Bots.
    private static let botBuckets: [(linuxPrefix: String, hostSubdir: String)] = [
        (AIChatViewModel.psycheWorkspaceLinuxDir, "workspace"),
        (AIChatViewModel.psycheMemoryLinuxDir,    "memory"),
        (AIChatViewModel.psycheBrowserLinuxDir,   "browser"),
    ]
    private static let privateSharedBucket =
        (linuxPrefix: AIChatViewModel.psycheSharedLinuxDir, hostSubdir: "private_shared")

    private let lock = NSLock()
    private var nextContext: UInt64 = 1
    private var contextToSid: [UInt64: String] = [:]
    private var sidToContext: [String: UInt64] = [:]
    /// Sessions bound to a Bot.
    private var sidToBotBinding: [String: BotFsBinding] = [:]
    /// Bot ids ever registered.
    private var knownBotIds: Set<String> = []

    /// Host base URL (~/Library/PsycheChat/psyche).
    private let psycheBaseURL: URL
    /// Host base URL for per-Bot directories.
    private let botsRootURL: URL

    private init() {
        self.psycheBaseURL = AIChatViewModel.psychePersistentBase
        self.botsRootURL = BotDirectoryLayout.botsRootURL
    }

    /// Allocate a stable fs_context token for `sid`.
    func context(for sid: String) -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        if let existing = sidToContext[sid] { return existing }
        let ctx = nextContext
        nextContext &+= 1
        if nextContext == 0 { nextContext = 1 }
        contextToSid[ctx] = sid
        sidToContext[sid] = ctx
        return ctx
    }

    /// Bind (or unbind) a session to a Bot.
    func registerBotBinding(sessionId: String, botId: String?, isPrivate: Bool) {
        if let botId {
            guard BotDirectoryLayout.isValidBotId(botId) else { return }
            lock.lock()
            sidToBotBinding[sessionId] = BotFsBinding(botId: botId, isPrivate: isPrivate)
            knownBotIds.insert(botId)
            lock.unlock()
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

    /// Testable entry point for the reverse hook.
    func guestPath(forHostPath hostPath: String) -> String? {
        reverse(hostPath: hostPath)
    }

    /// Convenience used by call sites that know the Bot binding: register it first, then allocate/reuse the
    /// fs_context token.
    func context(for sid: String, botId: String?, isPrivate: Bool) -> UInt64 {
        registerBotBinding(sessionId: sid, botId: botId, isPrivate: isPrivate)
        return context(for: sid)
    }

    /// Reverse lookup.
    func sid(for context: UInt64) -> String? {
        if context == 0 { return nil }
        lock.lock(); defer { lock.unlock() }
        return contextToSid[context]
    }

    /// Install the path-translate hook on ISHKernel.
    func installHook() {
        ISHKernel.shared.installPathTranslateHandler { [weak self] guestPath, fsContext in
            return self?.translate(guestPath: guestPath, fsContext: fsContext)
        }
        ISHKernel.shared.installPathReverseHandler { [weak self] hostPath in
            return self?.reverse(hostPath: hostPath)
        }
    }

    // MARK: - Translation

    /// The hook itself.
    private func translate(guestPath: String, fsContext: UInt64) -> String? {
        guard fsContext != 0, let sid = sid(for: fsContext) else { return nil }
        return hostPath(forGuest: guestPath, sid: sid)
    }

    /// Resolve a guest path under one of the per-session buckets to its host URL for the given sid.
    func hostURL(forGuest guestPath: String, sid: String) -> URL? {
        guard let path = hostPath(forGuest: guestPath, sid: sid) else { return nil }
        return URL(fileURLWithPath: path)
    }

    private func hostPath(forGuest guestPath: String, sid: String) -> String? {
        if let binding = botBinding(for: sid) {
            var botBuckets = Self.botBuckets
            if binding.isPrivate {
                botBuckets.append(Self.privateSharedBucket)
            }
            for bucket in botBuckets {
                let prefix = bucket.linuxPrefix
                guard guestPath.hasPrefix(prefix) else { continue }
                let prefixEnd = guestPath.index(guestPath.startIndex, offsetBy: prefix.count)
                if prefixEnd != guestPath.endIndex && guestPath[prefixEnd] != "/" {
                    continue
                }
                let tail = String(guestPath[prefixEnd...])
                return botsRootURL
                    .appendingPathComponent(binding.botId, isDirectory: true)
                    .appendingPathComponent(bucket.hostSubdir, isDirectory: true)
                    .path + tail
            }
        }

        for bucket in perSessionBuckets {
            let prefix = bucket.linuxPrefix
            guard guestPath.hasPrefix(prefix) else { continue }
            let prefixEnd = guestPath.index(guestPath.startIndex, offsetBy: prefix.count)
            if prefixEnd != guestPath.endIndex && guestPath[prefixEnd] != "/" {
                continue
            }
            let tail = String(guestPath[prefixEnd...])
            return psycheBaseURL
                .appendingPathComponent(sid, isDirectory: true)
                .appendingPathComponent(bucket.hostSubdir, isDirectory: true)
                .path + tail
        }
        return nil
    }

    /// Reverse hook: given a host APFS path under <psycheBaseURL>/<sid>/<bucket>, return the canonical
    /// guest path /var/psyche/<bucket>/<tail>.
    private func reverse(hostPath: String) -> String? {
        let botsBasePath = botsRootURL.path
        var botsStripped = hostPath
        if hostPath.hasPrefix("/private/var/") && botsBasePath.hasPrefix("/var/") {
            botsStripped = String(hostPath.dropFirst("/private".count))
        }
        if botsStripped.hasPrefix(botsBasePath + "/") {
            let rest = botsStripped.dropFirst(botsBasePath.count + 1)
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

        let basePath = psycheBaseURL.path
        var stripped = hostPath
        if hostPath.hasPrefix("/private/var/") && basePath.hasPrefix("/var/") {
            stripped = String(hostPath.dropFirst("/private".count))
        }
        guard stripped.hasPrefix(basePath + "/") else { return nil }
        let rest = stripped.dropFirst(basePath.count + 1)
        let parts = rest.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        let sidPart = String(parts[0])
        let bucketName = String(parts[1])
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
