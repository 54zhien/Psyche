#if DEBUG
import Foundation
import WebKit
import UIKit
import CloudKit
import AVFoundation
import SQLite3

extension DebugJSONRPC {
    #if DEBUG
    // MARK: - Markdown Snapshot handlers (DEBUG only)

    func handleMarkdownSnapshotSetEnabled(params: [String: Any]) throws -> Any {
        guard let enabled = params["enabled"] as? Bool else {
            throw RPCError(code: -32602, message: "Missing required 'enabled' (bool).")
        }
        MarkdownSnapshotCollector.isEnabled = enabled
        return ["enabled": enabled]
    }

    func handleMarkdownSnapshotList() -> Any {
        let brief = MarkdownSnapshotCollector.shared.listBrief()
        return ["count": brief.count, "snapshots": brief]
    }

    func handleMarkdownSnapshotGet(params: [String: Any]) throws -> Any {
        guard let id = params["id"] as? String else {
            throw RPCError(code: -32602, message: "Missing required 'id' (string).")
        }
        guard let snapshot = MarkdownSnapshotCollector.shared.getFull(id: id) else {
            throw RPCError(code: -32004, message: "Snapshot '\(id)' not found (may have been evicted from ring buffer).")
        }
        return snapshot
    }

    func handleMarkdownSnapshotClear() -> Any {
        MarkdownSnapshotCollector.shared.clear()
        return ["cleared": true]
    }

    // MARK: - Message-list snapshot handlers (DEBUG only)

    func handleMessageListSnapshotSetEnabled(params: [String: Any]) throws -> Any {
        guard let enabled = params["enabled"] as? Bool else {
            throw RPCError(code: -32602, message: "Missing required 'enabled' (bool).")
        }
        MessageListSnapshotCollector.isEnabled = enabled
        return ["enabled": enabled]
    }

    func handleMessageListSnapshotList() -> Any {
        let brief = MessageListSnapshotCollector.shared.listBrief()
        return ["count": brief.count, "snapshots": brief]
    }

    func handleMessageListSnapshotGet(params: [String: Any]) throws -> Any {
        guard let id = params["id"] as? String else {
            throw RPCError(code: -32602, message: "Missing required 'id' (string).")
        }
        guard let snapshot = MessageListSnapshotCollector.shared.getFull(id: id) else {
            throw RPCError(code: -32004, message: "Snapshot '\(id)' not found.")
        }
        return snapshot
    }

    func handleMessageListSnapshotClear() -> Any {
        MessageListSnapshotCollector.shared.clear()
        return ["cleared": true]
    }

    // MARK: - Debug View Overlay handlers (DEBUG only)

    func handleDebugOverlaySetEnabled(params: [String: Any]) async throws -> Any {
        guard let enabled = params["enabled"] as? Bool else {
            throw RPCError(code: -32602, message: "Missing required 'enabled' (bool).")
        }
        await MainActor.run { DebugViewOverlay.shared.setEnabled(enabled) }
        return ["enabled": enabled]
    }

    func handleDebugOverlaySetMode(params: [String: Any]) async throws -> Any {
        // mode = "all" | "byType" | "byTypePrefix" | "byAddress"
        guard let modeStr = params["mode"] as? String else {
            throw RPCError(code: -32602, message: "Missing required 'mode' (string: 'all'|'byType'|'byTypePrefix'|'byAddress').")
        }
        let mode: DebugViewOverlay.Mode
        switch modeStr {
        case "all":
            mode = .all
        case "byType":
            guard let t = params["type"] as? String else {
                throw RPCError(code: -32602, message: "'byType' requires 'type' (string class name).")
            }
            mode = .byType(t)
        case "byTypePrefix":
            guard let t = params["type"] as? String else {
                throw RPCError(code: -32602, message: "'byTypePrefix' requires 'type' (string class-name prefix).")
            }
            mode = .byTypePrefix(t)
        case "byAddress":
            guard let a = params["address"] as? String else {
                throw RPCError(code: -32602, message: "'byAddress' requires 'address' (string '0x...').")
            }
            mode = .byAddress(a)
        default:
            throw RPCError(code: -32602, message: "Unknown mode '\(modeStr)'. Expected 'all'|'byType'|'byTypePrefix'|'byAddress'.")
        }
        await MainActor.run { DebugViewOverlay.shared.setMode(mode) }
        return ["mode": modeStr]
    }

    /// Force one manual capture of the currently visible message list. Useful
    /// to grab a snapshot AFTER a layout has settled / after a bug repro,
    /// independently of the in-code capture sites.
    func handleMessageListSnapshotCaptureNow() async throws -> Any {
        await MainActor.run {
            // Walk every window to find a NoAnimationCollectionView.
            for scene in UIApplication.shared.connectedScenes {
                guard let ws = scene as? UIWindowScene else { continue }
                for w in ws.windows {
                    var found: UICollectionView?
                    func dfs(_ v: UIView) {
                        if found != nil { return }
                        if let cv = v as? UICollectionView,
                           String(describing: type(of: cv)) == "NoAnimationCollectionView" {
                            found = cv; return
                        }
                        for s in v.subviews { dfs(s); if found != nil { return } }
                    }
                    dfs(w)
                    if let cv = found {
                        MessageListSnapshotCollector.captureManually(collectionView: cv)
                        return
                    }
                }
            }
        }
        return ["ok": true]
    }
    #endif

    // MARK: - Handlers

    func handleViewTree(params: [String: Any]) async throws -> Any {
        let maxDepth = params["maxDepth"] as? Int ?? 50
        return await MainActor.run {
            let trees = inspector.buildTree(maxDepth: maxDepth)
            if trees.count == 1 { return trees[0] }
            return trees
        }
    }

    func handleSearch(params: [String: Any]) async throws -> Any {
        guard let keyword = params["keyword"] as? String, !keyword.isEmpty else {
            throw RPCError(code: -32602, message: "Invalid params: 'keyword' is required")
        }
        let scope = params["scope"] as? String ?? "all"
        return await MainActor.run {
            inspector.search(keyword: keyword, scope: scope)
        }
    }

    func handleInspect(params: [String: Any]) async throws -> Any {
        guard let address = params["address"] as? String, !address.isEmpty else {
            throw RPCError(code: -32602, message: "Invalid params: 'address' is required")
        }
        return await MainActor.run {
            guard let result = inspector.inspect(address: address) else {
                return ["error": "View not found at address \(address)"] as [String: Any]
            }
            return result
        }
    }

    func handleHighlight(params: [String: Any]) async throws -> Any {
        guard let address = params["address"] as? String, !address.isEmpty else {
            throw RPCError(code: -32602, message: "Invalid params: 'address' is required")
        }
        let color = params["color"] as? String ?? "red"
        let duration = params["duration"] as? Double ?? 2.0
        return await MainActor.run {
            let ok = inspector.highlight(address: address, color: color, duration: duration)
            return ["ok": ok]
        }
    }

    func handleAgentTrace(params: [String: Any]) -> Any {
        let last = params["last"] as? Bool ?? false
        if last {
            return AgentRequestTrace.shared.getLast() ?? ["traces": []]
        }
        return ["traces": AgentRequestTrace.shared.getAll()]
    }

    /// [T-debug-trace-pause-clear] Drop recorded traces and free their memory.
    ///
    /// Clears BOTH in-memory recorders by default, because they are two halves
    /// of the same capture and clearing only one leaves the heap held by the
    /// other: `AgentRequestTrace` holds the step timeline, while
    /// `LastAPIRequestBody` holds the request/response BODIES — the latter is
    /// where the bulk actually sits (bodies are capped at 512KB each across a
    /// 5-entry ring plus per-tag sticky slots). Pass `llmRequests: false` to
    /// clear the step traces alone.
    func handleAgentTraceClear(params: [String: Any]) -> Any {
        let alsoLLM = params["llmRequests"] as? Bool ?? true
        let freedTraces = AgentRequestTrace.shared.clear()
        var result: [String: Any] = [
            "clearedTraces": freedTraces,
            "clearedLLMRequests": false,
        ]
        if alsoLLM {
            let before = LastAPIRequestBody.shared.getAll().count
            LastAPIRequestBody.shared.clear()
            result["clearedLLMRequests"] = true
            result["clearedLLMRequestCount"] = before
        }
        return result
    }

    /// [T-debug-trace-pause-clear] Stop/resume recording, so a captured state
    /// can be inspected without later requests overwriting or growing it.
    ///
    /// Applies to both recorders for the same reason as clear. Omitting
    /// `paused` reports the current state without changing it, so a client can
    /// poll before deciding.
    func handleAgentTracePause(params: [String: Any]) -> Any {
        let alsoLLM = params["llmRequests"] as? Bool ?? true
        if let paused = params["paused"] as? Bool {
            AgentRequestTrace.shared.setPaused(paused)
            if alsoLLM { LastAPIRequestBody.shared.setPaused(paused) }
        }
        return [
            "paused": AgentRequestTrace.shared.isPaused,
            "llmRequestsPaused": LastAPIRequestBody.shared.isPaused,
        ]
    }

    func handleLLMRequests(params: [String: Any]) -> Any {
        let requests = LastAPIRequestBody.shared.getAll()
        let last = params["last"] as? Int
        let formatted = params["formatted"] as? Bool ?? false

        let selected: [CapturedAPIRequest]
        if let last, last > 0 {
            selected = Array(requests.suffix(last))
        } else {
            selected = requests
        }

        if formatted {
            let text = selected.enumerated().map { idx, req in
                req.formatted(index: idx + 1)
            }.joined(separator: "\n\n")
            return ["count": selected.count, "text": text]
        }

        let tf = ISO8601DateFormatter()
        tf.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let items: [[String: Any]] = selected.map { req in
            var dict: [String: Any] = [
                "provider": req.provider,
                "timestamp": tf.string(from: req.timestamp),
                "requestBody": req.requestBody,
            ]
            if let url = req.requestURL { dict["requestURL"] = url }
            if let method = req.requestMethod { dict["requestMethod"] = method }
            if let rh = req.requestHeaders { dict["requestHeaders"] = rh }
            if let d = req.durationMs { dict["durationMs"] = d }
            if let u = req.usage {
                dict["usage"] = [
                    "inputTokens": u.inputTokens,
                    "outputTokens": u.outputTokens,
                    "cacheCreationTokens": u.cacheCreationTokens,
                    "cacheReadTokens": u.cacheReadTokens,
                ] as [String: Any]
            }
            if let sc = req.responseStatusCode { dict["responseStatusCode"] = sc }
            if let rh = req.responseHeaders { dict["responseHeaders"] = rh }
            if let rb = req.responseBody { dict["responseBody"] = rb }
            if let tag = req.tag { dict["tag"] = tag }
            return dict
        }
        return ["count": items.count, "requests": items]
    }

    // MARK: - Voice Input Capture Handler

    /// [T-debug-voice-input-capture] Return the last ≤5 audio payloads that were
    /// actually sent to the ASR model, for diagnosing VAD trimming/drops.
    ///   params:
    ///     last          Int?   — return only the most recent N (default: all)
    ///     includeAudio  Bool?  — include base64 WAV per entry (default true)
    func handleVoiceInputs(params: [String: Any]) -> Any {
        let includeAudio = params["includeAudio"] as? Bool ?? true
        var items = VoiceInputCapture.shared.getAll(includeAudio: includeAudio)
        if let last = params["last"] as? Int, last > 0 {
            items = Array(items.suffix(last))
        }
        return ["count": items.count, "voiceInputs": items]
    }

    /// debug.voice.panel — drive the inline voice-input panel for on-device
    /// e2e audio tests (synthetic debug.tap cannot reach SwiftUI buttons).
    ///   action  "open" | "close" | "mic"
    ///     open  → switch the composer into voice mode (panel appears, idle)
    ///     close → back to keyboard mode
    ///     mic   → same as tapping the panel's main mic button (start
    ///             recording / pause+flush to transcription / cancel)
    func handleVoicePanel(params: [String: Any]) async throws -> Any {
        guard let action = params["action"] as? String else {
            throw RPCError(code: -32602, message: "Invalid params: 'action' is required (open|close|mic)")
        }
        switch action {
        case "open", "close":
            await MainActor.run {
                VoiceModePreference.shared.isVoiceActive = (action == "open")
            }
        case "mic":
            await MainActor.run {
                NotificationCenter.default.post(name: Notification.Name("PsycheDebugVoiceMicTap"), object: nil)
            }
        default:
            throw RPCError(code: -32602, message: "Unknown action '\(action)' (open|close|mic)")
        }
        let active = await MainActor.run { VoiceModePreference.shared.isVoiceActive }
        return ["action": action, "voiceActive": active]
    }

    /// debug.rootfs.reset — delete the rootfs so the next COLD launch reinstalls
    /// a clean copy. Used by test harnesses to recover an iSH mount wedged by
    /// heavy apk churn (processCreationFailed). Reset while the kernel is booted
    /// poisons the current session; the RPC returns `relaunchRequired: true` and
    /// the caller must kill + relaunch the app to get a working shell again.
    func handleRootfsReset(params: [String: Any]) async throws -> Any {
        let keepUserData = params["keepUserData"] as? Bool ?? true
        do {
            let backup = try await MainActor.run { try RootfsManager.shared.reset(keepUserData: keepUserData) }
            return [
                "reset": true,
                "keepUserData": keepUserData,
                "backupPath": backup?.path as Any,
                "relaunchRequired": true,
                "note": "Rootfs deleted. Kill + cold-launch the app; installIfNeeded() will reinstall a clean rootfs.",
            ]
        } catch {
            throw RPCError(code: -32000, message: "rootfs reset failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Log Handlers

    func handleLogsList() -> Any {
        let mgr = LoggingManager.shared
        let iso = ISO8601DateFormatter()
        let files = mgr.logFiles().map { file -> [String: Any] in
            [
                "name": file.name,
                "size": file.size,
                "modified": iso.string(from: file.date),
                "type": file.type,
            ]
        }
        return [
            "enabled": mgr.isEnabled,
            "logDirectory": mgr.logDirectory.path,
            "totalSize": mgr.totalLogSize(),
            "files": files,
        ] as [String: Any]
    }

    /// Synchronously flush the in-memory log buffer to disk so a subsequent
    /// `debug.logs.read` sees the very latest lines (the writer batches +
    /// fsyncs lazily, so without this the freshest entries can lag on disk).
    /// Returns today's log name + post-flush size for an immediate tail read.
    func handleLogsFlush() -> Any {
        let mgr = LoggingManager.shared
        mgr.flushSync()
        // Surface the current (post-flush) file so the caller can read its tail
        // immediately: read from offset = max(0, size - N).
        let iso = ISO8601DateFormatter()
        let newest = mgr.logFiles().max(by: { $0.date < $1.date })
        return [
            "ok": true,
            "enabled": mgr.isEnabled,
            "name": newest?.name as Any,
            "size": newest?.size as Any,
            "modified": newest.map { iso.string(from: $0.date) } as Any,
        ] as [String: Any]
    }

    func handleLogsRead(params: [String: Any]) throws -> Any {
        guard let name = params["name"] as? String, !name.isEmpty else {
            throw RPCError(code: -32602, message: "Invalid params: 'name' is required")
        }
        // Sanitize: only allow filenames, no path separators
        guard !name.contains("/"), !name.contains("..") else {
            throw RPCError(code: -32602, message: "Invalid params: 'name' must be a filename, not a path")
        }

        let mgr = LoggingManager.shared
        let fileURL = mgr.logDirectory.appendingPathComponent(name)

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw RPCError(code: -32602, message: "Log file not found: \(name)")
        }

        // Cap response size hard so a multi-MB log never floods the
        // single-shot HTTP response and stalls the connection.
        let requestedLimit = params["limit"] as? Int ?? 262_144 // 256KB default
        let limit = min(max(requestedLimit, 0), 1_048_576)      // 1MB ceiling
        let offset = params["offset"] as? Int

        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { handle.closeFile() }

        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let fileSize = attrs[.size] as? Int ?? 0

        let startOffset = offset.map { max(0, $0) } ?? 0
        if startOffset > 0 {
            handle.seek(toFileOffset: UInt64(startOffset))
        }

        let data = handle.readData(ofLength: limit)
        let content = String(data: data, encoding: .utf8) ?? data.base64EncodedString()

        var result: [String: Any] = [
            "name": name,
            "size": fileSize,
            "offset": startOffset,
            "bytesRead": data.count,
            "content": content,
        ]
        let endOffset = startOffset + data.count
        if endOffset < fileSize {
            result["truncated"] = true
            result["nextOffset"] = endOffset
        }
        return result
    }

    func handleLogsSetEnabled(params: [String: Any]) async throws -> Any {
        guard let enabled = params["enabled"] as? Bool else {
            throw RPCError(code: -32602, message: "Invalid params: 'enabled' (bool) is required")
        }
        await MainActor.run {
            LoggingManager.shared.isEnabled = enabled
        }
        return ["enabled": enabled]
    }

    // MARK: - Tool-exec Breadcrumb Handlers

    /// Flip the durable `[ToolExec]` breadcrumb on/off at runtime. The state is
    /// persisted, so it survives the Jetsam/SIGKILL restarts this breadcrumb
    /// exists to investigate.
    func handleToolExecSetEnabled(params: [String: Any]) throws -> Any {
        guard let enabled = params["enabled"] as? Bool else {
            throw RPCError(code: -32602, message: "Invalid params: 'enabled' (bool) is required")
        }
        CrashReporter.toolBreadcrumbEnabled = enabled
        return CrashReporter.toolBreadcrumbStatus()
    }

    /// Current switch state plus the breadcrumb file's path/size, so a caller
    /// can decide whether to follow up with `debug.readFile`. No dedicated read
    /// method: the file is a plain text file under Application Support and
    /// `debug.readFile` already handles it — the `path` returned here is what
    /// you feed it.
    func handleToolExecGetStatus() -> Any {
        CrashReporter.toolBreadcrumbStatus()
    }

    // MARK: - Crash diagnostics [T-crash-diag-export]

    func handleCrashDiagList() -> Any {
        let iso = ISO8601DateFormatter()
        return ["items": CrashDiagnostics.items().map { item -> [String: Any] in
            var d: [String: Any] = ["id": item.id, "kind": item.kind.rawValue, "title": item.title, "size": item.size]
            if let m = item.modified { d["modified"] = iso.string(from: m) }
            return d
        }]
    }

    /// Same sanitised text the Settings view shows; capped like logs.read.
    func handleCrashDiagRead(params: [String: Any]) throws -> Any {
        guard let id = params["id"] as? String else {
            throw DebugRPCErr(-32602, "Missing required param: id (from debug.crashDiag.list)")
        }
        guard let text = CrashDiagnostics.read(id: id) else {
            throw DebugRPCErr(-32602, "Unknown id: \(id) - call debug.crashDiag.list")
        }
        let cap = (params["limit"] as? Int).map { max(1, min($0, 1_048_576)) } ?? 524_288
        let utf8 = Array(text.utf8)
        let truncated = utf8.count > cap
        let body = truncated ? String(decoding: utf8.prefix(cap), as: UTF8.self) : text
        return ["id": id, "text": body, "bytes": utf8.count, "truncated": truncated]
    }

    // MARK: - Screenshot Handler

    func handleScreenshot(params: [String: Any]) async throws -> Any {
        let scale = params["scale"] as? Double ?? 1.0
        let windowIndex = params["window"] as? Int ?? 0

        let pngData: Data = try await MainActor.run {
            let scenes = UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .sorted { ($0.windows.first?.windowLevel.rawValue ?? 0) < ($1.windows.first?.windowLevel.rawValue ?? 0) }

            guard let scene = scenes.first,
                  windowIndex < scene.windows.count else {
                throw RPCError(code: -32000, message: "No window available (index: \(windowIndex))")
            }

            let window = scene.windows[windowIndex]
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = CGFloat(scale)
            let renderer = UIGraphicsImageRenderer(bounds: window.bounds, format: fmt)
            let image = renderer.image { ctx in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
            }
            guard let data = image.pngData() else {
                throw RPCError(code: -32000, message: "Failed to encode screenshot")
            }
            return data
        }

        return [
            "base64": pngData.base64EncodedString(),
            "size": pngData.count,
            "encoding": "png",
        ] as [String: Any]
    }

    // MARK: - Screenshot Buffer Handlers

    func handleScreenshotCapture(params: [String: Any]) async throws -> Any {
        let label = params["label"] as? String ?? ""
        let scale = params["scale"] as? Double ?? 0.5
        let entry = try await MainActor.run {
            try DebugScreenshotBuffer.shared.capture(label: label, scale: scale)
        }
        return [
            "id": entry.id,
            "label": entry.label,
            "timestamp": entry.iso,
            "size": entry.pngData.count,
        ] as [String: Any]
    }

    func handleScreenshotList() -> Any {
        let entries = DebugScreenshotBuffer.shared.list()
        return [
            "count": entries.count,
            "entries": entries.map { [
                "id": $0.id,
                "label": $0.label,
                "timestamp": $0.iso,
                "size": $0.pngData.count,
            ] as [String: Any] },
        ] as [String: Any]
    }

    func handleScreenshotGet(params: [String: Any]) throws -> Any {
        if let id = params["id"] as? Int {
            guard let entry = DebugScreenshotBuffer.shared.get(id: id) else {
                throw RPCError(code: -32602, message: "Screenshot not found: \(id)")
            }
            return [
                "id": entry.id,
                "label": entry.label,
                "timestamp": entry.iso,
                "base64": entry.pngData.base64EncodedString(),
                "size": entry.pngData.count,
                "encoding": "png",
            ] as [String: Any]
        }
        // Return the latest
        guard let entry = DebugScreenshotBuffer.shared.latest() else {
            throw RPCError(code: -32000, message: "No screenshots captured")
        }
        return [
            "id": entry.id,
            "label": entry.label,
            "timestamp": entry.iso,
            "base64": entry.pngData.base64EncodedString(),
            "size": entry.pngData.count,
            "encoding": "png",
        ] as [String: Any]
    }

    func handleScreenshotClear() -> Any {
        let count = DebugScreenshotBuffer.shared.clear()
        return ["cleared": count]
    }

    // MARK: - Sync v2 Diagnostics

}
#endif
