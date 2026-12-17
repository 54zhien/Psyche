#if DEBUG
import Foundation
import WebKit
import UIKit
import CloudKit
import AVFoundation
import SQLite3

/// In-memory ring buffer of screenshots for time-correlated debugging.
/// Captures are tagged with timestamp and optional label. Max 20 entries (~2MB at 0.5x scale).
final class DebugScreenshotBuffer: @unchecked Sendable {
    static let shared = DebugScreenshotBuffer()

    struct Entry {
        let id: Int
        let label: String
        let date: Date
        let pngData: Data

        var iso: String {
            Self.formatter.string(from: date)
        }
        private static let formatter: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()
    }

    var entries: [Entry] = []
    var nextId = 1
    let maxEntries = 20
    let lock = NSLock()

    @MainActor
    func capture(label: String = "", scale: Double = 0.5) throws -> Entry {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first, let window = scene.windows.first else {
            throw NSError(domain: "DebugScreenshotBuffer", code: -1, userInfo: [NSLocalizedDescriptionKey: "No window"])
        }

        let fmt = UIGraphicsImageRendererFormat()
        fmt.scale = CGFloat(scale)
        let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: fmt)
        let image = renderer.image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        guard let data = image.pngData() else {
            throw NSError(domain: "DebugScreenshotBuffer", code: -2, userInfo: [NSLocalizedDescriptionKey: "PNG encode failed"])
        }

        lock.lock()
        let entry = Entry(id: nextId, label: label, date: Date(), pngData: data)
        nextId += 1
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        lock.unlock()

        return entry
    }

    func captureAsync(label: String = "", scale: Double = 0.5) {
        Task { @MainActor in
            _ = try? capture(label: label, scale: scale)
        }
    }

    func list() -> [Entry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    func get(id: Int) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return entries.first(where: { $0.id == id })
    }

    func latest() -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return entries.last
    }

    func clear() -> Int {
        lock.lock()
        defer { lock.unlock() }
        let count = entries.count
        entries.removeAll()
        return count
    }
}

final class DebugJSONRPC: @unchecked Sendable {

    let inspector: DebugViewInspector

    /// Static meta included in every JSON-RPC response.
    static let responseMeta: [String: Any] = {
        let info = Bundle.main.infoDictionary ?? [:]
        return [
            "app": "PsycheApp",
            "version": info["CFBundleShortVersionString"] as? String ?? "?",
            "build": info["CFBundleVersion"] as? String ?? "?",
            "device": DeviceIdentity.deviceName,
        ]
    }()

    init(inspector: DebugViewInspector) {
        self.inspector = inspector
    }

    // MARK: - Public

    func handle(json: String) async -> String {
        guard let data = json.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return errorResponse(code: -32700, message: "Parse error", id: nil)
        }

        let id = parsed["id"]
        let jsonrpc = parsed["jsonrpc"] as? String

        guard jsonrpc == "2.0" else {
            return errorResponse(code: -32600, message: "Invalid Request: missing jsonrpc 2.0", id: id)
        }

        guard let method = parsed["method"] as? String else {
            return errorResponse(code: -32600, message: "Invalid Request: missing method", id: id)
        }

        let params = parsed["params"] as? [String: Any] ?? [:]

        do {
            let result = try await dispatch(method: method, params: params)
            return successResponse(result: result, id: id)
        } catch let error as RPCError {
            return errorResponse(code: error.code, message: error.message, id: id)
        } catch let error as DebugRPCErr {
            return errorResponse(code: error.code, message: error.message, id: id)
        } catch {
            return errorResponse(code: -32000, message: error.localizedDescription, id: id)
        }
    }

    // MARK: - Dispatch

    func dispatch(method: String, params: [String: Any]) async throws -> Any {
        switch method {
        case "rpc.discover":
            return DebugMethodRegistry.discover()
        case "debug.viewTree":
            return try await handleViewTree(params: params)
        case "debug.search":
            return try await handleSearch(params: params)
        case "debug.inspect":
            return try await handleInspect(params: params)
        case "debug.highlight":
            return try await handleHighlight(params: params)
        case "debug.agentTrace":
            return handleAgentTrace(params: params)
        case "debug.agentTrace.clear":
            return handleAgentTraceClear(params: params)
        case "debug.agentTrace.pause":
            return handleAgentTracePause(params: params)
        case "debug.ls":
            return try handleLS(params: params)
        case "debug.readFile":
            return try handleReadFile(params: params)
        case "debug.writeFile":
            return try handleWriteFile(params: params)
        case "debug.shellExecute":
            return try await handleShellExecute(params: params)
        case "debug.appInfo":
            return handleAppInfo(params: params)
        case "debug.ish.memStats":
            return handleISHMemStats()
        case "debug.loadtest.getLimits":
            return await Self.loadTestLimits()
        case "debug.loadtest.setLimits":
            // [T-loadtest-limits] Any subset; a value <= 0 or "default" restores
            // the shipping limit. In memory only (a relaunch restores defaults).
            func pick(_ k: String) -> Int?? {
                guard let v = params[k] else { return .none }
                if let n = v as? Int, n > 0 { return .some(n) }
                return .some(nil)
            }
            // [T-limits-per-parent] `childJobs` / `queuedDelegations` keep their
            // names for the existing load-test scripts but are now PER PARENT;
            // the `...PerParent` spellings are accepted as aliases.
            if let v = pick("sessions") { LoadTestLimits.sessionSlots = v }
            if let v = pick("childJobs") ?? pick("childJobsPerParent") { LoadTestLimits.childJobs = v }
            if let v = pick("queuedDelegations") ?? pick("queuedDelegationsPerParent") { LoadTestLimits.queuedDelegations = v }
            if let v = pick("tools") { LoadTestLimits.toolsPerTurn = v }
            return await Self.loadTestLimits()
        case "debug.loadtest.sample":
            return await Self.loadTestSample()
        case "debug.backup.export":
            return try await DebugRPCBackup.export(params: params)
        case "debug.backup.inspect":
            return try await DebugRPCBackup.inspect(params: params)
        case "debug.backup.cleanup":
            return try await DebugRPCBackup.cleanup(params: params)
        case "debug.backup.open":
            return try await DebugRPCBackup.open(params: params)
        case "debug.backup.destinations":
            return try await DebugRPCBackup.destinations(params: params)
        case "debug.backup.rescue":
            return try await DebugRPCBackup.rescue(params: params)
        case "debug.rclone.info":
            return try await DebugRPCBackup.rcloneInfo(params: params)
        case "debug.rclone.remote":
            return try await DebugRPCBackup.rcloneRemote(params: params)
        case "debug.backup.restore":
            return try await DebugRPCBackup.restore(params: params)
        case "debug.auth.list":
            return ["tokens": DebugAuthenticator.shared.listTokens(),
                    "authRequired": DebugAuthenticator.shared.authRequired]
        case "debug.auth.revoke":
            guard let tok = params["tok"] as? String else {
                throw RPCError(code: -32602, message: "Missing required param: tok")
            }
            return ["revoked": DebugAuthenticator.shared.revoke(tokId: tok)]
        case "debug.auth.revokeAll":
            return ["revoked": DebugAuthenticator.shared.revokeAll()]
        case "debug.auth.setRequired":
            guard let required = params["required"] as? Bool else {
                throw RPCError(code: -32602, message: "Missing required param: required")
            }
            DebugAuthenticator.shared.setAuthRequired(required)
            return ["authRequired": required]
        case "debug.chatSearch":
            // [T-in-chat-search] Drive / inspect "Search in Chat" on the chat on screen.
            return try await ChatSearchDebugRPC.handle(params)
        case "debug.scrollMetrics":
            // [T-ios-scroll-metrics-ring] Recording is OFF by default; pass
            // enabled=true/false to arm/disarm (disarming empties the ring).
            // clear=true empties the ring after reading.
            if let enabled = params["enabled"] as? Bool {
                ScrollMetricsRecorder.shared.setEnabled(enabled)
                return ["enabled": enabled]
            }
            let clear = params["clear"] as? Bool ?? false
            let events = ScrollMetricsRecorder.shared.snapshot(clear: clear)
            return ["count": events.count, "enabled": ScrollMetricsRecorder.shared.isEnabled, "events": events]
        case "debug.browser.cancelTest":
            return try await handleBrowserCancelTest(params: params)
        case "debug.browser.concurrentTest":
            return try await handleBrowserConcurrentTest(params: params)
        case "debug.browser.agentNav":
            // One navigate through the agent path (singleTab:false) — lets tests
            // exercise implicit-tab fan-out / idle-tab reuse exactly as the agent
            // does. [T-browser-tab-reuse-silent-switch]
            let url = params["url"] as? String ?? "about:blank"
            let pool = try await getBrowserPool()
            guard let input = BrowserActionInput.parse(from: "{\"action\":\"navigate\",\"url\":\"\(url)\"}") else {
                throw RPCError(code: -32602, message: "bad url")
            }
            let r = try await pool.execute(action: input, singleTab: false)
            return ["tabId": r.tabId as Any, "success": r.success, "text": r.text]
        case "debug.browser.setDeadTimeout":
            let secs = params["seconds"] as? Double
            await MainActor.run { BrowserTabPool.actionDeadTimeoutOverride = secs }
            return ["actionDeadTimeout": secs ?? 300, "note": secs == nil ? "reset to default 300s" : "override active"]
        case "debug.db.list":
            return try handleDBList()
        case "debug.db.tables":
            return try handleDBTables(params: params)
        case "debug.db.schema":
            return try handleDBSchema(params: params)
        case "debug.db.query":
            return try handleDBQuery(params: params)
        case "debug.browser.listTabs":
            return try await handleBrowserListTabs()
        case "debug.browser.pageInfo":
            return try await handleBrowserPageInfo(params: params)
        case "debug.browser.executeJS":
            return try await handleBrowserExecuteJS(params: params)
        case "debug.browser.getReadable":
            return try await handleBrowserGetReadable(params: params)
        case "debug.browser.getText":
            return try await handleBrowserGetText(params: params)
        case "debug.browser.screenshot":
            return try await handleBrowserScreenshot(params: params)
        case "debug.llmRequests":
            return handleLLMRequests(params: params)
        case "debug.voiceInputs":
            return handleVoiceInputs(params: params)
        case "debug.voice.panel":
            return try await handleVoicePanel(params: params)
        case "debug.rootfs.reset":
            return try await handleRootfsReset(params: params)
        case "debug.logs.list":
            return handleLogsList()
        case "debug.logs.read":
            return try handleLogsRead(params: params)
        case "debug.logs.flush":
            return handleLogsFlush()
        case "debug.logs.setEnabled":
            return try await handleLogsSetEnabled(params: params)
        case "debug.toolExec.setEnabled":
            return try handleToolExecSetEnabled(params: params)
        case "debug.toolExec.getStatus":
            return handleToolExecGetStatus()
        case "debug.crashDiag.list":
            return handleCrashDiagList()
        case "debug.crashDiag.read":
            return try handleCrashDiagRead(params: params)
        case "debug.screenshot":
            return try await handleScreenshot(params: params)
        case "debug.screenshot.capture":
            return try await handleScreenshotCapture(params: params)
        case "debug.screenshot.list":
            return handleScreenshotList()
        case "debug.screenshot.get":
            return try handleScreenshotGet(params: params)
        case "debug.screenshot.clear":
            return handleScreenshotClear()
        case "debug.sync.transports":
            return await handleSyncTransports()
        case "debug.sync.tombstones":
            return await handleSyncTombstones(params: params)
        case "debug.sync.dirtyByType":
            return await handleSyncDirtyByType()
        case "debug.sync.providerV3.status":
            return await handleProviderV3Status()
        case "debug.sync.providerV3.setEnabled":
            return await handleProviderV3SetEnabled(params: params)
        case "debug.sync.ckQuery":
            return await handleSyncCKQuery(params: params)
        case "debug.sync.allZones":
            return await handleSyncAllZones()
        case "debug.sync.deviceId":
            return await handleSyncDeviceId()
        case "debug.sync.zoneStats":
            return await handleSyncZoneStats(params: params)
        case "debug.envvar.list":
            return await handleEnvVarList(params: params)
        case "debug.envvar.set":
            return await handleEnvVarSet(params: params)
        case "debug.envvar.delete":
            return await handleEnvVarDelete(params: params)
        case "debug.tap":
            return try await handleTap(params: params)
        case "debug.inputText":
            return try await handleInputText(params: params)
        case "debug.scroll":
            return try await handleScroll(params: params)
        case "debug.scrollOffset":
            return try await handleScrollOffset(params: params)
        case "debug.openSession":
            return try await handleOpenSession(params: params)
        case "debug.helper.openSheet":
            return try await handleOpenHelperSheet(params: params)
        case "debug.agentCallback.openSheet":
            return try await handleOpenAgentCallbackSheet(params: params)
        case "debug.agent.openToolSheet":
            return try await handleOpenAgentToolSheet(params: params)
        // MARK: Hang detector
        case "debug.hangDetector.start":
            return DebugRPCHangDetector.start(params: params)
        case "debug.hangDetector.stop":
            return DebugRPCHangDetector.stop()
        case "debug.hangDetector.dump":
            return DebugRPCHangDetector.dump(params: params)
        case "debug.hangDetector.clear":
            return DebugRPCHangDetector.clear()
        // MARK: PerfTrace
        case "debug.perfTrace.start":
            return DebugRPCPerfTrace.start(params: params)
        case "debug.perfTrace.stop":
            return DebugRPCPerfTrace.stop()
        case "debug.perfTrace.status":
            return DebugRPCPerfTrace.status()
        case "debug.perfTrace.flush":
            return DebugRPCPerfTrace.flush()
        // MARK: Provider methods
        case "provider.types":
            return await MainActor.run { DebugRPCProvider.types() }
        case "provider.instances.list":
            let includeDisabled = (params["includeDisabled"] as? Bool) ?? true
            return await MainActor.run { DebugRPCProvider.instancesList(includeDisabled: includeDisabled) }
        case "provider.instances.create":
            return try await MainActor.run { try DebugRPCProvider.instancesCreate(params: params) }
        case "provider.instances.update":
            return try await MainActor.run { try DebugRPCProvider.instancesUpdate(params: params) }
        case "provider.instances.delete":
            return try await MainActor.run { try DebugRPCProvider.instancesDelete(params: params) }
        case "provider.models.list":
            return try await MainActor.run { try DebugRPCProvider.modelsList(params: params) }
        case "provider.thinkingRules.list":
            return try await DebugRPCProvider.thinkingRulesList(params: params)
        case "provider.thinkingRules.add":
            return try await DebugRPCProvider.thinkingRulesAdd(params: params)
        case "provider.thinkingRules.delete":
            return try await DebugRPCProvider.thinkingRulesDelete(params: params)
        case "provider.thinkingRules.resolve":
            return try await DebugRPCProvider.thinkingRulesResolve(params: params)
        // [T-config-debug-rpc] psyche-config, driven remotely through the same
        // ConfigOffloadBridge entry points the in-guest CLI binary calls.
        case "config.get":
            return try await DebugRPCConfig.get(params: params)
        case "config.set":
            return try await DebugRPCConfig.set(params: params)
        case "config.topics":
            return try await DebugRPCConfig.topics(params: params)
        case "config.topicHelp":
            return try await DebugRPCConfig.topicHelp(params: params)
        case "config.audit":
            return try await DebugRPCConfig.audit(params: params)
        case "provider.models.add":
            return try await MainActor.run { try DebugRPCProvider.modelsAdd(params: params) }
        case "provider.models.update":
            return try await MainActor.run { try DebugRPCProvider.modelsUpdate(params: params) }
        case "provider.models.delete":
            return try await MainActor.run { try DebugRPCProvider.modelsDelete(params: params) }
        case "provider.models.refresh":
            return try await DebugRPCProvider.modelsRefresh(params: params)
        case "provider.export":
            return try await MainActor.run { try DebugRPCProvider.exportInstance(params: params) }
        case "provider.import":
            return try await MainActor.run { try DebugRPCProvider.importInstance(params: params) }
        case "provider.models.setAgentLoop":
            return try await MainActor.run { try DebugRPCProvider.modelsSetAgentLoop(params: params) }
        case "provider.models.setModality":
            return try await MainActor.run { try DebugRPCProvider.modelsSetModality(params: params) }
        case "provider.groups.list":
            return await MainActor.run { DebugRPCProvider.groupsList(params: params) }
        case "provider.groups.create":
            return try await MainActor.run { try DebugRPCProvider.groupsCreate(params: params) }
        case "provider.groups.update":
            return try await MainActor.run { try DebugRPCProvider.groupsUpdate(params: params) }
        case "provider.groups.delete":
            return try await MainActor.run { try DebugRPCProvider.groupsDelete(params: params) }
        case "provider.groups.setDefault":
            return try await MainActor.run { try DebugRPCProvider.groupsSetDefault(params: params) }
        case "provider.groups.setAgentLoop":
            return try await MainActor.run { try DebugRPCProvider.groupsSetAgentLoop(params: params) }
        // MARK: MCP methods
        case "debug.mcp.list":
            return await MainActor.run { DebugRPCMCP.list() }
        case "debug.mcp.import":
            return try await MainActor.run { try DebugRPCMCP.importJSON(params: params) }
        case "debug.mcp.delete":
            return try await MainActor.run { try DebugRPCMCP.delete(params: params) }
        // MARK: Chat methods
        case "chat.models.list":
            return try await MainActor.run { try DebugRPCChat.modelsList(params: params) }
        case "chat.sessions.list":
            return await DebugRPCChat.sessionsList(params: params)
        case "chat.sessions.get":
            return try await DebugRPCChat.sessionsGet(params: params)
        case "chat.messages.list":
            return try await DebugRPCChat.messagesList(params: params)
        case "chat.prompt":
            return try await DebugRPCChat.prompt(params: params)
        case "chat.session.status":
            return try await DebugRPCChat.sessionStatus(params: params)
        case "chat.session.blocksDiff":
            return try await DebugRPCChat.blocksDiff(params: params)
        case "debug.measureCompare":
            return try await DebugRPCChat.measureCompare(params: params)
        case "chat.session.cancel":
            return try await MainActor.run { try DebugRPCChat.sessionCancel(params: params) }
        case "chat.thinking.setExpanded":
            return try await MainActor.run { try DebugRPCChat.thinkingSetExpanded(params: params) }
        case "chat.session.delete":
            return try await DebugRPCChat.sessionDelete(params: params)
        case "debug.folders.list":
            return try await DebugRPCChat.foldersList(params: params)
        case "debug.folders.create":
            return try await DebugRPCChat.foldersCreate(params: params)
        case "debug.folders.move":
            return try await DebugRPCChat.foldersMove(params: params)
        case "debug.folders.dissolve":
            return try await DebugRPCChat.foldersDissolve(params: params)
        case "debug.folders.get":
            return try await DebugRPCChat.foldersGet(params: params)
        case "debug.folders.rename":
            return try await DebugRPCChat.foldersRename(params: params)
        case "debug.sessions.badge":
            return try await DebugRPCChat.sessionsBadge(params: params)
        case "debug.location.setAutoRetract":
            // [T-bka-orphan-retract-exp] true = automatic orphan retracts run (the default).
            let enabled = (params["enabled"] as? Bool) ?? true
            UserDefaults.standard.set(!enabled, forKey: BackgroundKeepAliveManager.debugAutoRetractDisabledKey)
            return ["autoRetract": enabled]
        case "debug.bka.getProfile":
            // [T-bka-debug-profile]
            return await BackgroundKeepAliveManager.shared.debugProfile()
        case "debug.bka.setProfile":
            do {
                return try await BackgroundKeepAliveManager.shared.debugApplyProfile(params)
            } catch let e as BackgroundKeepAliveManager.DebugProfileError {
                throw DebugRPCErr(-32602, e.description)
            }
        case "debug.bka.setLocationMode":
            // [T-bka-loc-pulse] continuous | off | default (clear override)
            let mode = (params["mode"] as? String) ?? "default"
            if mode == "default" {
                UserDefaults.standard.removeObject(forKey: BackgroundKeepAliveManager.locationLAModeKey)
            } else {
                guard BackgroundKeepAliveManager.LocationLAMode(rawValue: mode) != nil else {
                    throw DebugRPCErr(-32602, "mode must be continuous / off / default")
                }
                UserDefaults.standard.set(mode, forKey: BackgroundKeepAliveManager.locationLAModeKey)
            }
            return ["mode": BackgroundKeepAliveManager.locationLAMode.rawValue]
        case "debug.bka.setContinuedMode":
            // [T-bka-continued-preferred-switch] preferred (default) | fallback | off
            let mode = (params["mode"] as? String) ?? "preferred"
            guard BackgroundKeepAliveManager.ContinuedMode(rawValue: mode) != nil else {
                throw DebugRPCErr(-32602, "mode must be preferred / fallback / off")
            }
            UserDefaults.standard.set(mode, forKey: BackgroundKeepAliveManager.continuedModeKey)
            return ["mode": mode]
        case "debug.location.retractExperiment":
            let strategy = (params["strategy"] as? String) ?? ""
            return await BackgroundKeepAliveManager.shared.debugRetractExperiment(strategy: strategy)
        case "debug.appearance.set":
            return try await DebugRPCChat.appearanceSet(params: params)
        case "debug.sessions.pin":
            return try await DebugRPCChat.sessionsPin(params: params)
        case "debug.folders.pin":
            return try await DebugRPCChat.foldersPin(params: params)
        case "debug.folders.setAutoGrouping":
            return try await DebugRPCChat.foldersSetAutoGrouping(params: params)
        case "chat.title.regenerate":
            return try await DebugRPCChat.titleRegenerate(params: params)
        case "chat.compact.markers.list":
            return try await DebugRPCChat.compactMarkersList(params: params)
        case "chat.compact.before":
            return try await DebugRPCChat.compactBefore(params: params)
        case "chat.compact.revert":
            return try await DebugRPCChat.compactRevert(params: params)
        case "chat.simulateLongMessage":
            return try await DebugRPCChat.simulateLongMessage(params: params)
        case "chat.debugRemoveMessages":
            return try await DebugRPCChat.debugRemoveMessages(params: params)
        case "chat.deleteFromMessage":
            return try await DebugRPCChat.deleteFromMessage(params: params)
        #if DEBUG
        // MARK: Voice correction (design §10) — DEBUG-only, like the rest of this block.
        case "debug.voiceCorrection.confusionList":
            return try await VoiceCorrectionDebugRPC.confusionList(params: params)
        case "debug.voiceCorrection.vocabularyList":
            return try await VoiceCorrectionDebugRPC.vocabularyList(params: params)
        case "debug.voiceCorrection.lookup":
            return try await VoiceCorrectionDebugRPC.lookup(params: params)
        case "debug.voiceCorrection.stats":
            return try await VoiceCorrectionDebugRPC.stats(params: params)
        case "debug.voiceCorrection.dryRunCorrection":
            return try await VoiceCorrectionDebugRPC.dryRunCorrection(params: params)
        case "debug.voiceCorrection.runCorrection":
            return try await VoiceCorrectionDebugRPC.runCorrection(params: params)
        case "debug.voiceCorrection.simulateVocabularyFilter":
            return try await VoiceCorrectionDebugRPC.simulateVocabularyFilter(params: params)
        case "debug.voiceCorrection.rebuildVocabulary":
            return try await VoiceCorrectionDebugRPC.rebuildVocabulary(params: params)
        case "debug.voiceCorrection.metrics":
            return try await VoiceCorrectionDebugRPC.metrics(params: params)
        case "debug.voiceCorrection.vocabularyStats":
            return try await VoiceCorrectionDebugRPC.vocabularyStats(params: params)
        case "debug.voiceCorrection.traceList":
            return try await VoiceCorrectionDebugRPC.traceList(params: params)
        case "debug.voiceCorrection.viewportContext":
            return try await VoiceCorrectionDebugRPC.viewportContext(params: params)
        case "debug.chatExport.render":
            return try await ChatExportDebugRPC.render(params: params)
        case "debug.chatShare.openPicker":
            return try await ChatExportDebugRPC.openPicker(params: params)
        case "debug.voiceCorrection.traceManualEdits":
            return try await VoiceCorrectionDebugRPC.traceManualEdits(params: params)
        case "debug.voiceCorrection.traceClear":
            return try await VoiceCorrectionDebugRPC.traceClear(params: params)
        case "debug.voiceCorrection.injectConfusionRecord":
            return try await VoiceCorrectionDebugRPC.injectConfusionRecord(params: params)
        case "debug.voiceCorrection.recordManualEdit":
            return try await VoiceCorrectionDebugRPC.recordManualEdit(params: params)
        case "debug.voiceCorrection.clearTable":
            return try await VoiceCorrectionDebugRPC.clearTable(params: params)
        case "debug.markdownSnapshot.setEnabled":
            return try handleMarkdownSnapshotSetEnabled(params: params)
        case "debug.markdownSnapshot.list":
            return handleMarkdownSnapshotList()
        case "debug.markdownSnapshot.get":
            return try handleMarkdownSnapshotGet(params: params)
        case "debug.markdownSnapshot.clear":
            return handleMarkdownSnapshotClear()
        case "debug.messageListSnapshot.setEnabled":
            return try handleMessageListSnapshotSetEnabled(params: params)
        case "debug.messageListSnapshot.list":
            return handleMessageListSnapshotList()
        case "debug.messageListSnapshot.get":
            return try handleMessageListSnapshotGet(params: params)
        case "debug.messageListSnapshot.clear":
            return handleMessageListSnapshotClear()
        case "debug.messageListSnapshot.captureNow":
            return try await handleMessageListSnapshotCaptureNow()
        case "debug.debugOverlay.setEnabled":
            return try await handleDebugOverlaySetEnabled(params: params)
        case "debug.debugOverlay.setMode":
            return try await handleDebugOverlaySetMode(params: params)
        case "debug.providers.quickTest":
            return try await handleProvidersQuickTest(params: params)
        #endif
        default:
            throw RPCError(code: -32601, message: "Method not found: \(method). Call 'rpc.discover' to list available methods.")
        }
    }
}
#endif
