//
//  BrowserUseOffloadBridge.swift
//  Psyche
//

import Foundation

@objc public class BrowserUseOffloadBridge: NSObject {

    private static let logger = AppLogger(category: "BrowserUseOffloadBridge")

    /// Fallback pools keyed by session id - used only when the corresponding `AIChatViewModel` is not
    /// currently cached.
    @MainActor
    private static var fallbackPools: [String: BrowserTabPool] = [:]

    /// Sentinel session id for invocations with no active mount.
    private static let unmountedSentinel = "__unmounted__"

    /// Psyche#245.
    private struct InFlight {
        let sid: String
        let tabId: Int?
        var task: Task<Void, Never>?
    }
    private static let inFlightLock = NSLock()
    nonisolated(unsafe) private static var inFlight: [UInt64: InFlight] = [:]
    /// Starts at 1 so 0 can mean "no execution was registered" (the early rejections in `execute`);
    /// `cancelAndReclaim(invocation: 0)` is a no-op.
    nonisolated(unsafe) private static var nextInvocation: UInt64 = 1

    /// Synchronous so the lock is never held across a suspension point.
    private static func endInvocation(_ invocation: UInt64) {
        inFlightLock.lock()
        inFlight.removeValue(forKey: invocation)
        inFlightLock.unlock()
    }

    /// Psyche#245.
    @objc public static func cancelAndReclaim(invocation: UInt64) {
        inFlightLock.lock()
        let hit = inFlight.removeValue(forKey: invocation)
        inFlightLock.unlock()

        guard let hit else {
            logger.info("[BridgeTiming] cancelAndReclaim invocation=\(invocation): nothing in flight")
            return
        }
        logger.warning("[BridgeTiming] cancelAndReclaim invocation=\(invocation) sid=\(hit.sid.prefix(8)) tab=\(hit.tabId.map(String.init) ?? "nil"): cancelling the abandoned execution — tab will be rebuilt and its slot released")
        hit.task?.cancel()
    }

    /// Resolve the tab pool for the given session id.
    @MainActor
    private static func pool(for sid: String) async -> BrowserTabPool? {
        if sid == Self.unmountedSentinel {
            return sentinelPool()
        }
        if let vm = ViewModelCache.shared.get(for: sid) {
            return vm.browserTabPool
        }
        if let existing = fallbackPools[sid] {
            return existing
        }
        let exists = await ChatStore.shared.getSession(sid) != nil
        guard exists else {
            logger.warning("psyche-browser-use invoked for deleted session \(sid.prefix(8))")
            return nil
        }
        let p = BrowserTabPool()
        p.sessionId = sid
        fallbackPools[sid] = p
        logger.info("Allocated fallback browser pool for session \(sid.prefix(8)) (no cached vm)")
        return p
    }

    @MainActor
    private static func sentinelPool() -> BrowserTabPool {
        if let p = fallbackPools[Self.unmountedSentinel] { return p }
        let p = BrowserTabPool()
        p.sessionId = Self.unmountedSentinel
        fallbackPools[Self.unmountedSentinel] = p
        logger.info("Allocated sentinel browser pool (no mounted session)")
        return p
    }

    /// Release the fallback pool for a session.
    @objc public static func releasePool(forSession sessionId: String) {
        Task { @MainActor in
            if fallbackPools.removeValue(forKey: sessionId) != nil {
                logger.info("Released fallback browser pool for session \(sessionId.prefix(8))")
            }
        }
    }

    /// Execute a browser action given a JSON payload matching the `browser_use` tool schema.
    @discardableResult
    @objc public static func execute(
        withJson json: String,
        withBase64: Bool,
        fsContext: UInt64,
        completion: @escaping (NSDictionary) -> Void
    ) -> UInt64 {
        let bridgeStart = CFAbsoluteTimeGetCurrent()

        guard AgentToolSwitch.browser.isEnabled else {
            completion([
                "text": "Error: Browser Use is turned off in Settings › Agent Tools. Ask the user to enable it there.",
                "success": false,
            ] as NSDictionary)
            return 0
        }

        guard let input = BrowserActionInput.parse(from: json) else {
            completion([
                "text": "Error: Invalid browser_use input. Required: 'action' parameter.",
                "success": false,
            ] as NSDictionary)
            return 0
        }

        let caller = ISHExecutionCoordinator.callerSessionId(fsContext: fsContext)
        let sid = caller.sid ?? Self.unmountedSentinel
        logger.info("[BridgeTiming] enter action=\(input.action.rawValue) tab_id=\(input.tabId.map(String.init) ?? "nil") url=\(input.url?.prefix(80) ?? "nil") sid=\(sid.prefix(8)) via=\(caller.source)")

        inFlightLock.lock()
        let invocation = nextInvocation
        nextInvocation &+= 1
        inFlight[invocation] = InFlight(sid: sid, tabId: input.tabId, task: nil)
        inFlightLock.unlock()

        let task = Task { @MainActor in
            defer { endInvocation(invocation) }
            guard let pool = await Self.pool(for: sid) else {
                let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - bridgeStart) * 1000)
                logger.info("[BridgeTiming] pool_not_found elapsed=\(elapsedMs)ms sid=\(sid.prefix(8))")
                completion([
                    "text": "Error: session \(sid) no longer exists — cannot run browser_use.",
                    "success": false,
                ] as NSDictionary)
                return
            }

            let poolResolvedMs = Int((CFAbsoluteTimeGetCurrent() - bridgeStart) * 1000)
            logger.info("[BridgeTiming] pool_resolved elapsed=\(poolResolvedMs)ms sid=\(sid.prefix(8))")

            do {
                let result = try await pool.execute(action: input, singleTab: true)
                let poolDoneMs = Int((CFAbsoluteTimeGetCurrent() - bridgeStart) * 1000)
                logger.info("[BridgeTiming] pool_execute_done elapsed=\(poolDoneMs)ms action=\(input.action.rawValue)")

                let encoded = Self.encode(result, withBase64: withBase64, sid: sid)
                let totalMs = Int((CFAbsoluteTimeGetCurrent() - bridgeStart) * 1000)
                logger.info("[BridgeTiming] completion elapsed=\(totalMs)ms action=\(input.action.rawValue) success=\(result.success)")
                completion(encoded)
            } catch {
                let totalMs = Int((CFAbsoluteTimeGetCurrent() - bridgeStart) * 1000)
                logger.info("[BridgeTiming] error elapsed=\(totalMs)ms action=\(input.action.rawValue) error=\(error.localizedDescription.prefix(120))")
                completion([
                    "text": "Error: \(error.localizedDescription)",
                    "success": false,
                ] as NSDictionary)
            }
        }
        inFlightLock.lock()
        inFlight[invocation]?.task = task
        inFlightLock.unlock()
        return invocation
    }

    private static func encode(_ r: BrowserActionResult, withBase64: Bool, sid: String) -> NSDictionary {
        let out = NSMutableDictionary()
        out["text"] = r.text
        out["success"] = r.success
        if let url = r.pageURL, !url.isEmpty { out["page_url"] = url }

        let browserHostDir: URL? = (sid == Self.unmountedSentinel)
            ? nil
            : AIChatViewModel.psycheBrowserPersistentDir(for: sid)

        var persistedImagePath: String? = nil
        if let b64 = r.base64Image, !b64.isEmpty, let data = Data(base64Encoded: b64) {
            let filename = "screenshot_\(Int(Date().timeIntervalSince1970 * 1000)).jpg"
            if let hostDir = browserHostDir {
                try? FileManager.default.createDirectory(at: hostDir, withIntermediateDirectories: true)
                let dest = hostDir.appendingPathComponent(filename)
                do {
                    try data.write(to: dest)
                    let linuxPath = "\(AIChatViewModel.psycheBrowserLinuxDir)/\(filename)"
                    persistedImagePath = linuxPath
                    out["image_path"] = linuxPath
                    out["psyche_url"] = "psyche://browser/\(filename)"
                } catch {
                    logger.warning("Failed to persist screenshot to \(dest.path): \(error.localizedDescription)")
                }
            } else {
                logger.warning("No /var/psyche/browser mount — falling back to base64-only output")
            }
        }

        if persistedImagePath == nil, let p = r.imageFilePath, !p.isEmpty {
            out["image_path"] = p
        }

        if withBase64, let b = r.base64Image, !b.isEmpty {
            out["image_base64"] = b
        }

        if let name = r.fetchedFileName, !name.isEmpty {
            out["fetched_file"] = name
            if let data = r.fetchedFileData {
                out["fetched_bytes"] = data.count
                if let hostDir = browserHostDir {
                    try? FileManager.default.createDirectory(at: hostDir, withIntermediateDirectories: true)
                    let dest = hostDir.appendingPathComponent(name)
                    do {
                        try data.write(to: dest)
                        let linuxPath = "\(AIChatViewModel.psycheBrowserLinuxDir)/\(name)"
                        out["fetched_path"] = linuxPath
                        out["fetched_psyche_url"] = "psyche://browser/\(name)"
                    } catch {
                        logger.warning("Failed to persist fetched file to \(dest.path): \(error.localizedDescription)")
                    }
                }
            }
        }

        return out
    }
}
