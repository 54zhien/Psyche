//
//  AIChatViewModel+ConcurrentTools.swift
//  Psyche
//

import Foundation
import UIKit

private let ctLogger = AppLogger(category: "AIChatVM")

// MARK: - [T-tool-title-reminder] Gentle one-time nudge for a missing tool_title

/// Some models skip the `tool_title` argument even though the schema marks it required.
enum ToolTitleReminder {
    /// Unique tag inside the reminder, so detection and stripping never touch any other `<system-reminder>`
    /// (cancel notices, offload stubs, …).
    static let marker = "[psyche:tool-title-reminder]"

    static let text = "<system-reminder>\(marker) This is a soft reminder. This tool call has no `tool_title`; please include a short one next time.</system-reminder>"

    /// True when the call has no usable title: absent, not a string, or blank.
    static func isMissingTitle(_ args: [String: Any]) -> Bool {
        guard let title = args["tool_title"] as? String else { return true }
        return title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Only tools whose schema asks for a title (built-in tools); MCP and other tools without the parameter
    /// are never "missing" one.
    static func declaresTitle(_ parameterNames: some Sequence<String>) -> Bool {
        parameterNames.contains("tool_title")
    }

    /// Append the note to a tool result's content, after the real output.
    static func appending(to content: String) -> String {
        content.isEmpty ? text : content + "\n\n" + text
    }

    private static let displayRe = try! NSRegularExpression(
        pattern: "\\n*<system-reminder>\\[psyche:tool-title-reminder\\][\\s\\S]*?</system-reminder>"
    )

    /// The tool output as the user should see it: this note removed, nothing else touched (other reminders,
    /// e.g. a cancel notice, stay).
    static func stripForDisplay(_ text: String) -> String {
        guard text.contains(marker) else { return text }
        let ns = text as NSString
        return displayRe.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }
}
// END ToolTitleReminder

extension AIChatViewModel {

    /// Hard cap on simultaneous in-flight tool executions per agent turn.
    static var maxConcurrentTools: Int { ConcurrencyLimits.toolsPerTurn }

    /// Set-typed view of currently-running shell PIDs.
    var runningCommandPids: Set<Int32> {
        get { runningCommandPid > 0 ? [runningCommandPid] : [] }
        set { runningCommandPid = newValue.first ?? 0 }
    }

    /// Tiny actor wrapping the per-turn image budget so concurrent tool tasks can race-free claim a slot
    /// for their image bytes.
    actor BatchImageBudget {
        private var remaining: Int
        private(set) var strippedCount: Int = 0

        init(initial: Int) { self.remaining = max(0, initial) }

        /// Claim one image slot.
        func reserveSlot() -> Bool {
            if remaining > 0 {
                remaining -= 1
                return true
            }
            strippedCount += 1
            return false
        }

        var strippedSoFar: Int { strippedCount }
    }

    /// Outcome of executing a single tool call.
    struct ToolExecOutcome {
        let toolId: String
        let toolName: String
        let resultPart: AgentContentPart
        let snapshotEntry: (toolName: String, snapshot: ToolSnapshot)?
        let snapshotItem: ToolSnapshotItem?
        let cancelled: Bool
    }

    /// Execute a single tool use, returning a self-contained outcome.
    func executeSingleToolUse(
        tu: StreamResult.ToolEntry,
        msgIdx: Int,
        tools: [AgentToolDefinition],
        batchBudget: BatchImageBudget
    ) async -> ToolExecOutcome {
        let blockIdx = tu.blockIdx

        let perfJobId: String = {
            if let cfg = helperConfig {
                let name = cfg.subAgentName.isEmpty ? "builtin" : cfg.subAgentName
                return "\(name)#\(cfg.jobId.prefix(8))"
            }
            return "main:\(sessionId?.prefix(8) ?? "none")"
        }()
        let perfStarted = PerfProbe.toolBefore(tool: tu.name, job: perfJobId)
        defer { PerfProbe.toolAfter(tool: tu.name, job: perfJobId, started: perfStarted) }
        let crumbTool = String(tu.name.prefix(40))
        CrashBreadcrumbs.record("tool.start", detail: crumbTool)
        defer { CrashBreadcrumbs.record("tool.end", detail: crumbTool) }

        if Task.isCancelled || self.userDidCancel {
            let cancelContent = "<system-reminder>The user cancelled this operation. The returned result may be incomplete.</system-reminder>"
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].toolStatus = .cancelled
                messages[msgIdx].blocks[blockIdx].content = cancelContent
            }
            let cancelSnap = ToolSnapshot(type: .text, text: cancelContent, mediaRef: nil, duration: nil)
            let item = ToolSnapshotItem(
                id: tu.id, toolName: tu.name, snapshot: cancelSnap,
                mediaResolver: await ChatStore.shared.mediaFileURLResolver()
            )
            return ToolExecOutcome(
                toolId: tu.id, toolName: tu.name,
                resultPart: .toolResult(id: tu.id, name: tu.name, content: cancelContent, isError: true),
                snapshotEntry: (toolName: tu.name, snapshot: cancelSnap),
                snapshotItem: item,
                cancelled: true
            )
        }

        var toolOutput: String = ""
        var toolSuccess: Bool = false
        var toolImageData: Data?
        var toolImageMimeType: String?
        var toolImageLinuxPath: String?
        var toolPageURL: String?
        var cancelledHere = false

        let loopPreCheck = toolLoopDetector.check(toolName: tu.name, params: tu.args)
        if loopPreCheck.level == .critical, let blockedMsg = loopPreCheck.message {
            toolOutput = blockedMsg
            toolSuccess = false
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = blockedMsg
                messages[msgIdx].blocks[blockIdx].toolStatus = .failed(message: "loop blocked")
            }
            toolLoopDetector.record(
                toolName: tu.name, params: tu.args,
                result: nil, errorMessage: blockedMsg, toolCallId: tu.id
            )
            let blockedSnap = ToolSnapshot(type: .text, text: blockedMsg, mediaRef: nil, duration: nil)
            let item = ToolSnapshotItem(
                id: tu.id, toolName: tu.name, snapshot: blockedSnap,
                mediaResolver: await ChatStore.shared.mediaFileURLResolver()
            )
            return ToolExecOutcome(
                toolId: tu.id, toolName: tu.name,
                resultPart: .toolResult(id: tu.id, name: tu.name, content: blockedMsg, isError: true),
                snapshotEntry: (toolName: tu.name, snapshot: blockedSnap),
                snapshotItem: item,
                cancelled: false
            )
        }

        var toolArgs: [String: Any] = tu.args
        let needsRepair: Bool = {
            guard let toolDef = tools.first(where: { $0.name == tu.name }) else { return false }
            if tu.args.isEmpty && !toolDef.required.isEmpty { return true }
            for field in toolDef.required {
                guard let raw = tu.args[field] else { return true }
                if raw is NSNull { return true }
                if let s = raw as? String,
                   s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
                if !(raw is String) && !(raw is [Any]) && !(raw is [String: Any]) { return true }
            }
            return false
        }()
        var truncationRepairTag: String? = nil
        if needsRepair {
            let rawJoined = tu.inputChunkRing.joined()
            let repairOutcome = Self.repairToolArgs(
                name: tu.name, args: tu.args, rawTail: rawJoined, tools: tools
            )
            if !repairOutcome.repairs.isEmpty {
                AppLogger(category: "ToolPreflight").warning(
                    "[ToolRepair] REPAIRED tool=\(tu.name) id=\(tu.id) strategies=[\(repairOutcome.repairs.joined(separator: ", "))] beforeKeys=[\(tu.args.keys.sorted().joined(separator: ","))] afterKeys=[\(repairOutcome.args.keys.sorted().joined(separator: ","))] rawJoined=<<<\(rawJoined.prefix(500))>>>"
                )
                toolArgs = repairOutcome.args
                truncationRepairTag = repairOutcome.repairs.first { $0.hasPrefix("truncation+") }
            }
        }

        if let tag = truncationRepairTag,
           tu.name == "file_write" || tu.name == "file_edit" {
            let path = (toolArgs["path"] as? String) ?? (toolArgs["file_path"] as? String) ?? ""
            AppLogger(category: "ToolPreflight").warning(
                "[ToolRepair] REFUSED truncated write tool=\(tu.name) id=\(tu.id) strategy=\(tag) path=\(path)"
            )
            let uiMessage = AppLocalized("Blocked: arguments were truncated in transit")
            let modelMessage = """
            Error: This call was NOT executed. Its argument stream was truncated in transit \
            (repair strategy: \(tag)), so the `content` your client sent was cut short and would \
            have written an incomplete file\(path.isEmpty ? "" : " to \(path)"). Nothing was \
            written to disk — the target file is unchanged.

            The most likely cause is the response hitting its output-token limit mid-argument. \
            Re-issue this write in smaller pieces: write the first part, then append the rest \
            with follow-up calls, rather than repeating the same oversized call.
            """
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = uiMessage
                messages[msgIdx].blocks[blockIdx].toolStatus = .failed(message: uiMessage)
            }
            toolLoopDetector.record(
                toolName: tu.name, params: tu.args,
                result: nil, errorMessage: modelMessage, toolCallId: tu.id
            )
            let refusedSnap = ToolSnapshot(type: .text, text: modelMessage, mediaRef: nil, duration: nil)
            let item = ToolSnapshotItem(
                id: tu.id, toolName: tu.name, snapshot: refusedSnap,
                mediaResolver: await ChatStore.shared.mediaFileURLResolver()
            )
            return ToolExecOutcome(
                toolId: tu.id, toolName: tu.name,
                resultPart: .toolResult(id: tu.id, name: tu.name, content: modelMessage, isError: true),
                snapshotEntry: (toolName: tu.name, snapshot: refusedSnap),
                snapshotItem: item,
                cancelled: false
            )
        }

        if tu.name == "file_write" || tu.name == "file_edit" {
            let payloadKeys = tu.name == "file_write" ? ["content"] : ["new_string"]
            if let offendingKey = payloadKeys.first(where: {
                guard let v = toolArgs[$0] as? String else { return false }
                return Self.isOffloadedStub(v)
            }) {
                let path = (toolArgs["path"] as? String) ?? (toolArgs["file_path"] as? String) ?? ""
                AppLogger(category: "ToolPreflight").warning(
                    "[ToolRepair] REFUSED offload-placeholder write tool=\(tu.name) id=\(tu.id) field=\(offendingKey) path=\(path)"
                )
                let uiMessage = AppLocalized("Blocked: content was offloaded from context")
                let modelMessage = """
                Error: This call was NOT executed. Its `\(offendingKey)` is an offload \
                placeholder, not real content — the original text was moved out of context \
                to free tokens, and only a reference notice survived in the conversation. \
                Writing it would have replaced the file\(path.isEmpty ? "" : " at \(path)") \
                with that notice. Nothing was written to disk — the target file is unchanged.

                Use file_read on the path named inside the placeholder to recover the real \
                content, then re-issue this write with it. Do not resend the placeholder.
                """
                if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                    messages[msgIdx].blocks[blockIdx].content = uiMessage
                    messages[msgIdx].blocks[blockIdx].toolStatus = .failed(message: uiMessage)
                }
                toolLoopDetector.record(
                    toolName: tu.name, params: tu.args,
                    result: nil, errorMessage: modelMessage, toolCallId: tu.id
                )
                let refusedSnap = ToolSnapshot(type: .text, text: modelMessage, mediaRef: nil, duration: nil)
                let item = ToolSnapshotItem(
                    id: tu.id, toolName: tu.name, snapshot: refusedSnap,
                    mediaResolver: await ChatStore.shared.mediaFileURLResolver()
                )
                return ToolExecOutcome(
                    toolId: tu.id, toolName: tu.name,
                    resultPart: .toolResult(id: tu.id, name: tu.name, content: modelMessage, isError: true),
                    snapshotEntry: (toolName: tu.name, snapshot: refusedSnap),
                    snapshotItem: item,
                    cancelled: false
                )
            }
        }

        if let preflightError = Self.preflightValidateToolCall(name: tu.name, args: toolArgs, tools: tools) {
            let chunkRing = tu.inputChunkRing
            AppLogger(category: "ToolPreflight").warning(
                "[ToolPreflight] BLOCKED tool=\(tu.name) id=\(tu.id) reason=\"\(preflightError)\" argsKeys=[\(tu.args.keys.sorted().joined(separator: ","))] chunkCount=\(chunkRing.count) lastChunk=<<<\(chunkRing.last?.prefix(500) ?? "")>>>"
            )
            let uiMessage = AppLocalized("Blocked invalid tool call")
            let modelMessage = "Error: Tool call rejected before execution. \(preflightError) The arguments your client sent were empty or missing required fields — re-issue the call with all required parameters filled in. Do not retry with the same empty arguments."
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = uiMessage
                messages[msgIdx].blocks[blockIdx].toolStatus = .failed(message: uiMessage)
            }
            if tu.name == UserAskTool.name { regroupUserAskNotSent(msgIdx: msgIdx) }
            toolLoopDetector.record(
                toolName: tu.name, params: tu.args,
                result: nil, errorMessage: modelMessage, toolCallId: tu.id
            )
            let blockedSnap = ToolSnapshot(type: .text, text: modelMessage, mediaRef: nil, duration: nil)
            let item = ToolSnapshotItem(
                id: tu.id, toolName: tu.name, snapshot: blockedSnap,
                mediaResolver: await ChatStore.shared.mediaFileURLResolver()
            )
            return ToolExecOutcome(
                toolId: tu.id, toolName: tu.name,
                resultPart: .toolResult(id: tu.id, name: tu.name, content: modelMessage, isError: true),
                snapshotEntry: (toolName: tu.name, snapshot: blockedSnap),
                snapshotItem: item,
                cancelled: false
            )
        }

        if let denial = botPolicyDenial(forTool: tu.name, args: toolArgs) {
            ctLogger.warning("[BotPolicy] REFUSED tool=\(tu.name) id=\(tu.id) reason=\(denial)")
            let uiMessage = AppLocalized("Blocked by Bot tool policy")
            let modelMessage: String = tu.name == SubAgentDefinition.toolName
                ? Self.jsonString(["ok": false, "status": "rejected", "reason": "bot_policy",
                                   "detail": "Not executed: \(denial)."])
                : "Error: This call was NOT executed: \(denial). Do not retry it; use a different approach or tell the user the capability is unavailable."
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = tu.name == SubAgentDefinition.toolName ? modelMessage : uiMessage
                messages[msgIdx].blocks[blockIdx].toolStatus = .failed(message: uiMessage)
            }
            toolLoopDetector.record(
                toolName: tu.name, params: tu.args,
                result: nil, errorMessage: modelMessage, toolCallId: tu.id
            )
            let deniedSnap = ToolSnapshot(type: .text, text: modelMessage, mediaRef: nil, duration: nil)
            let item = ToolSnapshotItem(
                id: tu.id, toolName: tu.name, snapshot: deniedSnap,
                mediaResolver: await ChatStore.shared.mediaFileURLResolver()
            )
            return ToolExecOutcome(
                toolId: tu.id, toolName: tu.name,
                resultPart: .toolResult(id: tu.id, name: tu.name, content: modelMessage, isError: true),
                snapshotEntry: (toolName: tu.name, snapshot: deniedSnap),
                snapshotItem: item,
                cancelled: false
            )
        }

        switch await botApprovalGate(toolName: tu.name, args: toolArgs, toolUseId: tu.id) {
        case .proceed:
            break
        case .denied(let uiMessage, let modelMessage, let logReason):
            ctLogger.warning("[BotApproval] REFUSED tool=\(tu.name) id=\(tu.id) reason=\(logReason)")
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = tu.name == SubAgentDefinition.toolName ? modelMessage : uiMessage
                messages[msgIdx].blocks[blockIdx].toolStatus = .failed(message: uiMessage)
            }
            toolLoopDetector.record(
                toolName: tu.name, params: tu.args,
                result: nil, errorMessage: modelMessage, toolCallId: tu.id
            )
            let approvalDeniedSnap = ToolSnapshot(type: .text, text: modelMessage, mediaRef: nil, duration: nil)
            let approvalDeniedItem = ToolSnapshotItem(
                id: tu.id, toolName: tu.name, snapshot: approvalDeniedSnap,
                mediaResolver: await ChatStore.shared.mediaFileURLResolver()
            )
            return ToolExecOutcome(
                toolId: tu.id, toolName: tu.name,
                resultPart: .toolResult(id: tu.id, name: tu.name, content: modelMessage, isError: true),
                snapshotEntry: (toolName: tu.name, snapshot: approvalDeniedSnap),
                snapshotItem: approvalDeniedItem,
                cancelled: false
            )
        case .cancelled(let content):
            ctLogger.warning("[BotApproval] CANCELLED tool=\(tu.name) id=\(tu.id)")
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].toolStatus = .cancelled
                messages[msgIdx].blocks[blockIdx].content = content
            }
            let approvalCancelSnap = ToolSnapshot(type: .text, text: content, mediaRef: nil, duration: nil)
            let approvalCancelItem = ToolSnapshotItem(
                id: tu.id, toolName: tu.name, snapshot: approvalCancelSnap,
                mediaResolver: await ChatStore.shared.mediaFileURLResolver()
            )
            return ToolExecOutcome(
                toolId: tu.id, toolName: tu.name,
                resultPart: .toolResult(id: tu.id, name: tu.name, content: content, isError: true),
                snapshotEntry: (toolName: tu.name, snapshot: approvalCancelSnap),
                snapshotItem: approvalCancelItem,
                cancelled: true
            )
        }

        let argsJson: String = {
            if let data = try? JSONSerialization.data(withJSONObject: toolArgs),
               let str = String(data: data, encoding: .utf8) {
                return str
            }
            return "{}"
        }()

        do {
        switch tu.name {
        case "shell_execute":
            let (command, timeout, delay) = parseToolInput(from: argsJson)

            if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ctLogger.warning("[ToolArgsProbe] shell_execute called with empty command — argsJson=<<<\(argsJson)>>>")
                toolOutput = "Error: Missing required 'command' parameter. Please call shell_execute again with a non-empty `command` field."
                toolSuccess = false
                if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                    messages[msgIdx].blocks[blockIdx].content = toolOutput
                }
                break
            }

            ctLogger.info("[OffloadPerm] shell command: \(command)")
            if let offloadCmd = OffloadPermissionManager.extractOffloadCommand(from: command) {
                ctLogger.info("[OffloadPerm] matched offload: \(offloadCmd), level: \(OffloadPermissionManager.shared.permissionLevel(for: offloadCmd).rawValue)")
                let permResult = await OffloadPermissionManager.shared.checkPermission(
                    for: offloadCmd, sessionId: self.sessionId, fullCommand: command
                )
                if case .denied(let msg) = permResult {
                    ctLogger.info("[OffloadPerm] DENIED: \(offloadCmd)")
                    toolOutput = msg
                    toolSuccess = false
                    if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                        messages[msgIdx].blocks[blockIdx].content = msg
                    }
                    break
                }
                ctLogger.info("[OffloadPerm] ALLOWED: \(offloadCmd)")
            } else {
                ctLogger.info("[OffloadPerm] no offload match for first token")
            }

            if delay > 0 {
                toolDelayWaitCount += 1
                defer { toolDelayWaitCount -= 1 }
                let totalSeconds = Int(delay)
                let tickNanos: UInt64 = 100_000_000
                let ticksPerSecond = 10
                var lastShownRemaining = -1
                for tick in 0..<(totalSeconds * ticksPerSecond) {
                    if commandCancelledByUser || Task.isCancelled {
                        throw CancellationError()
                    }
                    let remaining = totalSeconds - (tick / ticksPerSecond)
                    if remaining != lastShownRemaining,
                       msgIdx < self.messages.count, blockIdx < self.messages[msgIdx].blocks.count {
                        lastShownRemaining = remaining
                        let mm = remaining / 60
                        let ss = remaining % 60
                        let countdown = mm > 0 ? String(format: "%d:%02d", mm, ss) : "\(ss)s"
                        self.messages[msgIdx].blocks[blockIdx].content = "⏳ Waiting \(countdown) before executing..."
                        self.scrollToBottomSignal.send()
                    }
                    try await Task.sleep(nanoseconds: tickNanos)
                }
                if commandCancelledByUser || Task.isCancelled {
                    throw CancellationError()
                }
            }

            let aojitToken = await AOJITShellStats.begin()
            let preSnapshot = snapshotPsycheFiles()
            let result: CommandResult
            do {
                var lineBuffer: [String] = []
                var lastFlush = Date.distantPast
                let kMaxStreamingDisplayChars = 30_000
                // [T-ios-flushlines-mainactor] Hop to the main actor before
                // touching `messages`.
                //
                // This closure runs on ISHShellExecutor's reader queue (it is
                // `executeCommand`'s per-line callback), but `messages` is
                // @Published on a @MainActor view model and
                // `scrollToBottomSignal` drives UI. Writing both from a
                // background queue is a data race on SwiftUI state — the kind
                // that corrupts the view graph rather than failing cleanly.
                //
                // The buffer drain stays OUTSIDE the hop and remains
                // synchronous: `lineBuffer` and `lastFlush` belong to the
                // reader queue, and deferring their reset would let the next
                // callback re-read lines this flush already claimed. So the
                // lines are taken here, and only the UI write is hopped.
                //
                // The bounds check moves inside the hop with the access it
                // guards — checking on the reader queue and using the value on
                // the main actor would be checking a snapshot that could have
                // changed by the time it is used.
                let flushLines: () -> Void = { [weak self] in
                    guard let self, !lineBuffer.isEmpty else { return }
                    let joined = lineBuffer.joined(separator: "\n")
                    lineBuffer.removeAll()
                    lastFlush = Date()
                    Task { @MainActor in
                        guard msgIdx < self.messages.count,
                              blockIdx < self.messages[msgIdx].blocks.count else { return }
                        let current = self.messages[msgIdx].blocks[blockIdx].content
                        var newContent: String
                        if current.hasSuffix("Executing...") {
                            newContent = joined
                        } else {
                            newContent = current + "\n" + joined
                        }
                        if newContent.count > kMaxStreamingDisplayChars {
                            newContent = "…[output truncated]…\n" + String(newContent.suffix(kMaxStreamingDisplayChars))
                        }
                        self.messages[msgIdx].blocks[blockIdx].content = newContent
                        self.scrollToBottomSignal.send()
                    }
                }
                #if DEBUG
                CrashReporter.writeToolBreadcrumb(
                    "[ToolExec] STARTING shell_execute id=\(tu.id.prefix(20)) sid=\(sessionId?.prefix(8) ?? "nil") timeout=\(timeout)s command=\"\(command.prefix(500))\""
                )
                #endif
                result = try await executeCommand(command, timeout: timeout) { [weak self] line in
                    guard let self else { return }
                    let (cleanedLine, capturedURLs) = PsycheURLMarker.extract(from: line)
                    if !capturedURLs.isEmpty {
                        Task { @MainActor in
                            for raw in capturedURLs {
                                if let u = URL(string: raw),
                                   PsycheOpenURLBroker.isSupportedScheme(u.scheme) {
                                    PsycheOpenURLBroker.shared.offer(u)
                                }
                            }
                        }
                    }
                    if cleanedLine.isEmpty && !line.isEmpty { return }
                    lineBuffer.append(cleanedLine)
                    if Date().timeIntervalSince(lastFlush) >= 0.2 {
                        flushLines()
                    }
                }
                flushLines()
            } catch {
                result = CommandResult(output: "Error: \(error.localizedDescription)", exitCode: -1)
            }
            await AOJITShellStats.end(aojitToken, command: command, exitCode: result.exitCode)
            #if DEBUG
            CrashReporter.writeToolBreadcrumb(
                "[ToolExec] FINISHED shell_execute id=\(tu.id.prefix(20)) exit=\(result.exitCode)"
            )
            #endif
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                let existingContent = messages[msgIdx].blocks[blockIdx].content
                let hasStreamedContent = !existingContent.isEmpty
                    && !existingContent.hasSuffix("Executing...")
                if !hasStreamedContent {
                    let (cleaned, capturedURLs) = PsycheURLMarker.extract(from: result.output)
                    for raw in capturedURLs {
                        if let u = URL(string: raw),
                           PsycheOpenURLBroker.isSupportedScheme(u.scheme) {
                            PsycheOpenURLBroker.shared.offer(u)
                        }
                    }
                    let resultTrimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !resultTrimmed.isEmpty {
                        messages[msgIdx].blocks[blockIdx].content = resultTrimmed
                    }
                }
            }
            if commandCancelledByUser {
                toolOutput = "<system-reminder>The user cancelled this operation. The returned result may be incomplete.</system-reminder>\n" + result.output
                cancelledHere = true
            } else {
                toolOutput = result.output
            }
            toolSuccess = result.exitCode == 0

            let postSnapshot = snapshotPsycheFiles()
            let newOrModified = postSnapshot.filter { key, date in
                preSnapshot[key] == nil || preSnapshot[key]! < date
            }
            if !newOrModified.isEmpty {
                for (path, _) in newOrModified {
                    var isDir: ObjCBool = false
                    if let hostURL = resolveHostPath(path) {
                        FileManager.default.fileExists(atPath: hostURL.path, isDirectory: &isDir)
                    }
                    ensureParentDirsInMetaDB(for: path)
                    ensureFakefsMetadata(for: path, isDirectory: isDir.boolValue)
                }
                toolOutput += "\n\n[psyche] New/modified files:"
                for path in newOrModified.keys.sorted() {
                    if let url = linuxPathToPsycheURL(path) {
                        toolOutput += "\n  \(url)"
                    }
                }
            }

            let (redactedOut, redactHits) = EnvVarRedactor.redactIfEnabled(toolOutput)
            if redactHits > 0 {
                ctLogger.info("[EnvVarRedact] shell_execute: masked \(redactHits) env-var value(s) in tool result")
            }
            toolOutput = redactedOut

        case "file_read":
            let fileResult: FileToolResult
            do {
                fileResult = try await executeFileRead(from: argsJson)
            } catch {
                fileResult = FileToolResult(output: "Error: \(error.localizedDescription)", success: false)
            }
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = fileResult.output
            }
            toolOutput = fileResult.output
            toolSuccess = fileResult.success
            if fileResult.success,
               let data = argsJson.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let readPath = dict["path"] as? String,
               let skillId = SkillStore.shared.skillIdFromPath(readPath) {
                await MainActor.run { SkillStore.shared.recordSkillUse(skillId) }
            }

        case "file_write":
            let fileResult: FileToolResult
            do {
                fileResult = try await executeFileWrite(from: argsJson)
            } catch {
                fileResult = FileToolResult(output: "Error: \(error.localizedDescription)", success: false)
            }
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = fileResult.output
            }
            toolOutput = fileResult.output
            toolSuccess = fileResult.success
            if fileResult.success,
               let data = argsJson.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let writtenPath = dict["path"] as? String,
               writtenPath.contains("/skills/") && writtenPath.hasSuffix("SKILL.md") {
                await MainActor.run { SkillStore.shared.reload() }
            }

        case "file_edit":
            let fileResult: FileToolResult
            do {
                fileResult = try await executeFileEdit(from: argsJson)
            } catch {
                fileResult = FileToolResult(output: "Error: \(error.localizedDescription)", success: false)
            }
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = fileResult.output
            }
            toolOutput = fileResult.output
            toolSuccess = fileResult.success
            if fileResult.success,
               let data = argsJson.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let editedPath = dict["path"] as? String,
               editedPath.contains("/skills/") && editedPath.hasSuffix("SKILL.md") {
                await MainActor.run { SkillStore.shared.reload() }
            }

        case "browser_use":
            guard AgentToolSwitch.isToolEnabled(tu.name) else {
                toolOutput = Self.toolsDisabledMessage
                toolSuccess = false
                break
            }
            var browserResult: BrowserActionResult
            if let input = BrowserActionInput.parse(from: argsJson) {
                do {
                    browserResult = try await browserTabPool.execute(action: input, owner: sessionId)
                } catch {
                    browserResult = .error(error.localizedDescription)
                }
            } else {
                browserResult = .error("Invalid browser_use input. Required: 'action' parameter.")
            }

            if browserTakeoverActive {
                if let freshResult = await waitForMidActionTakeover() {
                    let originalText = browserResult.text
                    let takeoverNote = "\n[Browser takeover] User manually operated the browser. Screenshot updated."
                    browserResult = BrowserActionResult(
                        text: originalText + takeoverNote,
                        success: browserResult.success,
                        base64Image: freshResult.base64Image,
                        imageFilePath: freshResult.imageFilePath,
                        pageURL: freshResult.pageURL ?? browserResult.pageURL
                    )
                }
            }
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = browserResult.text
                messages[msgIdx].blocks[blockIdx].imageFilePath = browserResult.imageFilePath
                if let pageURL = browserResult.pageURL {
                    messages[msgIdx].blocks[blockIdx].browserURL = pageURL
                }
            }
            toolOutput = browserResult.text
            toolSuccess = browserResult.success
            toolPageURL = browserResult.pageURL
            if let b64 = browserResult.base64Image, let data = Data(base64Encoded: b64) {
                let inference = Self.browserUseInferenceImage(data)
                toolImageData = inference.data
                toolImageMimeType = inference.mimeType

                let linuxPath = Self.writeBrowserScreenshotCopy(data, sessionId: sessionId)
                toolImageLinuxPath = linuxPath

                if let psycheURL = linuxPathToPsycheURL(linuxPath) {
                    toolOutput += "\npsyche_url: \(psycheURL)"
                }
            }

            if let fetchData = browserResult.fetchedFileData,
               let fetchName = browserResult.fetchedFileName {
                let sid = sessionId ?? "unknown"
                let persistDir = Self.psycheBrowserPersistentDir(for: sid)
                try? FileManager.default.createDirectory(at: persistDir, withIntermediateDirectories: true)
                let persistPath = persistDir.appendingPathComponent(fetchName)
                try? fetchData.write(to: persistPath)

                let linuxPath = "\(Self.psycheBrowserLinuxDir)/\(fetchName)"
                if let psycheURL = linuxPathToPsycheURL(linuxPath) {
                    toolOutput += "\npsyche_url: \(psycheURL)"
                }
            }

            if let sid = sessionId {
                var downloadReport = BrowserDownloadCenter.shared.agentReport(for: sid)
                if downloadReport == nil,
                   browserTabPool.activeManager?.hasInflightDownloads == true {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    downloadReport = BrowserDownloadCenter.shared.agentReport(for: sid)
                        ?? "[browser_downloads] This action triggered a native browser file "
                         + "download that is still starting (filename not yet resolved). It will "
                         + "be saved into /var/psyche/workspace/ — do NOT re-download it with "
                         + "curl/wget; check the workspace or the next browser_use result instead."
                }
                if let downloadReport {
                    toolOutput += "\n\n" + downloadReport
                }
            }

        case "read_image":
            let pathArg = toolArgs["path"] as? String ?? ""
            let resolvedURL = await resolvePsychePath(pathArg)
            ctLogger.info("[read_image] pathArg=\(pathArg) resolvedURL=\(resolvedURL?.path ?? "nil") exists=\(resolvedURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false)")
            if let resolvedURL {
                let dataOK = (try? Data(contentsOf: resolvedURL)) != nil
                let uiOK = (try? Data(contentsOf: resolvedURL)).flatMap { UIImage(data: $0) } != nil
                ctLogger.info("[read_image] dataReadable=\(dataOK) uiImageDecodable=\(uiOK) fileSize=\((try? FileManager.default.attributesOfItem(atPath: resolvedURL.path)[.size]) ?? "?")")
            }

            if let fileURL = resolvedURL,
               let fileData = try? Data(contentsOf: fileURL),
               let uiImage = UIImage(data: fileData) {
                let originalSize = fileData.count
                let inference = Self.readImageInference(fileData: fileData, image: uiImage)
                let originalW = inference.originalW
                let originalH = inference.originalH
                let inferenceData = inference.data
                let resizedW = inference.resizedW
                let resizedH = inference.resizedH

                if pathArg.hasPrefix("/var/psyche/") {
                    toolImageLinuxPath = pathArg
                } else if pathArg.hasPrefix("psyche://") {
                    let tail = String(pathArg.dropFirst("psyche://".count))
                    if !tail.isEmpty {
                        toolImageLinuxPath = "/var/psyche/\(tail)"
                    }
                }

                var meta = "Image loaded successfully."
                meta += "\nPath: \(pathArg)"
                meta += "\nOriginal: \(originalW)x\(originalH), \(formatBytes(originalSize))"
                if resizedW != originalW || resizedH != originalH {
                    meta += "\nResized for analysis: \(resizedW)x\(resizedH)"
                }
                meta += "\nMIME: \(inference.mimeType)"

                let visionPrompt = (toolArgs["prompt"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                let nativeVision = self.activeModelHasNativeVision
                if nativeVision {
                    toolImageData = inferenceData
                    toolImageMimeType = inference.mimeType
                    if let p = visionPrompt, !p.isEmpty {
                        toolOutput = meta + "\nRequested focus: \(p)"
                    } else {
                        toolOutput = meta
                    }
                    toolSuccess = true
                } else {
                    do {
                        let groupLabel = VisionGroupResolver.groupName()
                        let pathForUI = pathArg
                        let outcome = try await VisionGroupResolver.describe(
                            imageData: inferenceData,
                            mimeType: "image/jpeg",
                            customPrompt: visionPrompt,
                            seed: abs(tu.id.hashValue),
                            onAttempt: { [weak self] attempt in
                                guard let self,
                                      msgIdx < self.messages.count,
                                      blockIdx < self.messages[msgIdx].blocks.count else { return }
                                let via = groupLabel.map { " (\($0))" } ?? ""
                                let retry = attempt.index > 1
                                    ? " — attempt \(attempt.index)/\(attempt.total)" : ""
                                self.messages[msgIdx].blocks[blockIdx].content =
                                    "Reading image \(pathForUI) via \(attempt.modelName)\(via)\(retry)…"
                            }
                        )
                        let framed = VisionGroupResolver.framedDescription(
                            outcome,
                            groupName: groupLabel,
                            question: visionPrompt
                        )
                        toolOutput = meta + "\n\n" + framed
                        toolSuccess = true
                        ctLogger.info("[read_image] vision-group described image (\(outcome.description.count) chars) via \(outcome.modelName), priorFailures=\(outcome.priorFailures.count)")
                    } catch {
                        let reason = (error as? VisionGroupResolver.VisionError)?.errorDescription
                            ?? error.localizedDescription
                        toolOutput = meta + "\n\n" + VisionGroupResolver.failureText(reason)
                        toolSuccess = true
                        ctLogger.error("[read_image] vision-group describe FAILED: \(reason)")
                    }
                }

                if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                    messages[msgIdx].blocks[blockIdx].imageFilePath = fileURL.path
                    messages[msgIdx].blocks[blockIdx].content = toolOutput
                }
            } else {
                ctLogger.error("[read_image] FAILED pathArg=\(pathArg) resolvedURL=\(resolvedURL?.path ?? "nil")")
                let fileSize: Int? = resolvedURL.flatMap {
                    (try? FileManager.default.attributesOfItem(atPath: $0.path)[.size]) as? Int
                }
                toolOutput = Self.readImageFailureText(pathArg: pathArg,
                                                      resolved: resolvedURL != nil,
                                                      fileSize: fileSize)
                toolSuccess = false
                if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                    messages[msgIdx].blocks[blockIdx].content = toolOutput
                }
            }

        case "memory_write":
            let memResult = executeMemoryWrite(from: argsJson)
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = memResult.output
            }
            toolOutput = memResult.output
            toolSuccess = memResult.success

        case "memory_get":
            let memResult = executeMemoryGet(from: argsJson)
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = memResult.output
            }
            toolOutput = memResult.output
            toolSuccess = memResult.success

        case Self.readOwnChatToolName:
            let threadResult = await executeReadOwnChat(args: toolArgs)
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = threadResult.output
            }
            toolOutput = threadResult.output
            toolSuccess = threadResult.success

        case Self.listBotsToolName:
            let botResult = await executeListBots(args: toolArgs)
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = botResult.output
            }
            toolOutput = botResult.output
            toolSuccess = botResult.success

        case Self.createBotToolName:
            let botResult = await executeCreateBot(args: toolArgs)
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = botResult.output
            }
            toolOutput = botResult.output
            toolSuccess = botResult.success

        case Self.updateBotProfileToolName:
            let botResult = await executeUpdateBotProfile(args: toolArgs)
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = botResult.output
            }
            toolOutput = botResult.output
            toolSuccess = botResult.success

        case Self.coordinateBotsToolName:
            let coordResult = await executeCoordinateBots(args: toolArgs)
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = coordResult.output
            }
            toolOutput = coordResult.output
            toolSuccess = coordResult.success

        case Self.handoffStatusToolName:
            let statusResult = await executeHandoffStatus(args: toolArgs)
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = statusResult.output
            }
            toolOutput = statusResult.output
            toolSuccess = statusResult.success

        case Self.listRoomsToolName:
            let roomResult = await executeListRooms(args: toolArgs)
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = roomResult.output
            }
            toolOutput = roomResult.output
            toolSuccess = roomResult.success

        case Self.postToRoomToolName:
            let roomResult = await executePostToRoom(args: toolArgs)
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = roomResult.output
            }
            toolOutput = roomResult.output
            toolSuccess = roomResult.success

        case Self.createRoomToolName:
            let roomResult = await executeCreateRoom(args: toolArgs)
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = roomResult.output
            }
            toolOutput = roomResult.output
            toolSuccess = roomResult.success

        case BotGuides.toolName:
            let topic = (toolArgs["topic"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let guide = BotGuides.readGuide(topic: topic, computer: true)
            toolOutput = guide.text
            toolSuccess = !guide.isError
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = toolOutput
            }

        case UserAskTool.name:
            guard userAskExposed else {
                toolOutput = "Error: user_ask is not available in this run."
                toolSuccess = false
                if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                    messages[msgIdx].blocks[blockIdx].content = toolOutput
                }
                break
            }
            userAskAskedThisRun = true  // [T-user-ask-fallback]
            let askResult = await executeUserAsk(args: toolArgs, toolUseId: tu.id, msgIdx: msgIdx, blockIdx: blockIdx)
            toolOutput = askResult.output
            toolSuccess = askResult.success

        case SubAgentDefinition.toolName:
            guard AgentToolSwitch.isToolEnabled(tu.name) else {
                toolOutput = Self.jsonString(["ok": false, "status": "rejected", "reason": "tools_disabled",
                                              "detail": Self.toolsDisabledMessage])
                toolSuccess = false
                if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                    messages[msgIdx].blocks[blockIdx].content = toolOutput
                }
                break
            }
            switch (toolArgs["action"] as? String)?.lowercased() ?? "delegate" {
            case "resume":
                let r = await executeResumeAgents(args: toolArgs)
                if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                    messages[msgIdx].blocks[blockIdx].content = r.output
                }
                toolOutput = r.output
                toolSuccess = r.success
            case "status", "steer", "cancel":
                let statusResult = executeAgentStatus(args: toolArgs)
                if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                    messages[msgIdx].blocks[blockIdx].content = statusResult.output
                }
                toolOutput = statusResult.output
                toolSuccess = statusResult.success
            default:
                let helperResult = await executeDelegateTask(args: toolArgs, toolUseId: tu.id,
                                                             msgIdx: msgIdx, blockIdx: blockIdx)
                toolOutput = helperResult.output
                toolSuccess = helperResult.success
            }

        default:
            if let extra = await executeBotExtraTool(name: tu.name, args: toolArgs) {
                toolOutput = extra.output
                toolSuccess = extra.success
                if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                    messages[msgIdx].blocks[blockIdx].content = extra.output
                }
            } else {
                toolOutput = "Error: Unknown tool '\(tu.name)'"
                toolSuccess = false
            }
        }
        } catch is CancellationError {
            let cancelContent = "<system-reminder>The user cancelled this operation. The returned result may be incomplete.</system-reminder>"
            let existing = (msgIdx < messages.count && blockIdx < messages[msgIdx].blocks.count)
                ? messages[msgIdx].blocks[blockIdx].content : ""
            toolOutput = existing.isEmpty ? cancelContent : existing + "\n" + cancelContent
            toolSuccess = false
            cancelledHere = true
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].toolStatus = .cancelled
            }
        } catch {
            ctLogger.error("Tool execution threw non-cancellation error: \(error)")
            toolOutput = "Error: \(error.localizedDescription)"
            toolSuccess = false
        }

        if !cancelledHere && Task.isCancelled && self.userDidCancel {
            cancelledHere = true
            toolOutput += "\n<system-reminder>The user cancelled this operation. The returned result may be incomplete.</system-reminder>"
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
                messages[msgIdx].blocks[blockIdx].content = toolOutput
                messages[msgIdx].blocks[blockIdx].toolStatus = .cancelled
            }
        }

        let toolDuration: TimeInterval? = {
            if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count,
               let start = messages[msgIdx].blocks[blockIdx].toolStartTime {
                return Date().timeIntervalSince(start)
            }
            return nil
        }()

        let snapshot: ToolSnapshot
        switch tu.name {
        case "browser_use":
            if let imagePath = (msgIdx < messages.count && blockIdx < messages[msgIdx].blocks.count)
                ? messages[msgIdx].blocks[blockIdx].imageFilePath : nil,
               let imageData = toolImageData ?? (try? Data(contentsOf: URL(fileURLWithPath: imagePath))),
               let sid = sessionId {
                let ref = await Self.saveBrowserSnapshotMedia(
                    imageData: imageData, sessionId: sid, linuxPath: toolImageLinuxPath,
                    mimeType: toolImageData != nil ? (toolImageMimeType ?? "image/jpeg") : "image/jpeg"
                )
                snapshot = ToolSnapshot(type: .image, text: nil, mediaRef: ref, duration: toolDuration)
            } else {
                let lines = toolOutput.components(separatedBy: "\n")
                let lastLines = lines.suffix(20).joined(separator: "\n")
                snapshot = ToolSnapshot(type: .text, text: lastLines, mediaRef: nil, duration: toolDuration)
            }
        case "read_image":
            if let imagePath = (msgIdx < messages.count && blockIdx < messages[msgIdx].blocks.count)
                ? messages[msgIdx].blocks[blockIdx].imageFilePath : nil,
               let imageData = toolImageData ?? (try? Data(contentsOf: URL(fileURLWithPath: imagePath))),
               let sid = sessionId {
                let ref = await Self.saveReadImageSnapshotMedia(
                    imagePath: imagePath, imageData: imageData, sessionId: sid,
                    linuxPath: toolImageLinuxPath
                )
                snapshot = ToolSnapshot(type: .image, text: nil, mediaRef: ref, duration: toolDuration)
            } else {
                snapshot = ToolSnapshot(type: .text, text: toolOutput, mediaRef: nil, duration: toolDuration)
            }
        case "file_write", "file_edit":
            if let path = toolArgs["path"] as? String,
               let hostURL = await resolvePathForDirectRead(path),
               let fileContent = try? String(contentsOf: hostURL, encoding: .utf8) {
                let lines = fileContent.components(separatedBy: "\n")
                let preview = lines.prefix(200).joined(separator: "\n")
                snapshot = ToolSnapshot(type: .text, text: preview, mediaRef: nil, duration: toolDuration)
            } else {
                snapshot = ToolSnapshot(type: .text, text: toolOutput, mediaRef: nil, duration: toolDuration)
            }
        default:
            snapshot = ToolSnapshot(type: .text, text: toolOutput, mediaRef: nil, duration: toolDuration)
        }

        let snapshotResolver = await ChatStore.shared.mediaFileURLResolver()
        let snapshotItem = ToolSnapshotItem(
            id: tu.id, toolName: tu.name, snapshot: snapshot, mediaResolver: snapshotResolver
        )

        if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
            let blk = messages[msgIdx].blocks[blockIdx]
            blk.toolDuration = toolDuration
            if cancelledHere {
                blk.toolStatus = .cancelled
            } else if toolSuccess, truncationRepairTag != nil {
                blk.toolStatus = .failed(
                    message: AppLocalized("Arguments truncated in transit — result may be incomplete")
                )
            } else {
                blk.toolStatus = toolSuccess
                    ? .success
                    : .failed(message: toolOutput.components(separatedBy: "\n").first ?? "Failed")
            }
            if tu.name == SubAgentDefinition.toolName,
               let obj = AIChatViewModel.parseDelegateResult(toolOutput),
               (obj["status"] as? String) == "running" {
                blk.toolStatus = .running
            }
            ctLogger.info("[ToolLifecycle] COMPLETED toolId=\(tu.id.prefix(20)) tool=\(tu.name) sid=\(sessionId?.prefix(8) ?? "nil") appState=\(UIApplication.shared.applicationState == .active ? "fg" : "bg") suspended=\(streamingUIUpdatesSuspended) isProcessing=\(isProcessing) success=\(toolSuccess) duration=\(String(format: "%.1f", toolDuration ?? 0))s")
            scrollToBottomSignal.send()
        }

        let isOffloadReadback: Bool = {
            guard tu.name == "file_read",
                  let path = toolArgs["path"] as? String else { return false }
            return AIChatViewModel.isOffloadStorePath(path)
        }()

        let maxToolResultLength = Self.kMaxToolResultChars
        var finalOutput: String
        if toolOutput.isEmpty {
            finalOutput = "(no output)"
        } else if toolOutput.count > maxToolResultLength && isOffloadReadback {
            finalOutput = String(toolOutput.prefix(maxToolResultLength))
                + "\n\n[OUTPUT TRUNCATED] Showing the first \(maxToolResultLength) of \(toolOutput.count) chars. "
                + "This content is already stored at the path you just read — it has not been copied "
                + "anywhere new. To see more, call file_read on that same path again with the "
                + "`offset` from the `next_offset=` value in the header above."
            ctLogger.info("♻️[OffloadReadback] file_read id:\(tu.id.prefix(8)) returned offload-store content — truncated WITHOUT writing a second copy")
        } else if toolOutput.count > maxToolResultLength {
            let offloadResult = offloadToolOutput(toolOutput, toolName: tu.name, toolId: tu.id)
            let offloadPsycheURL = linuxPathToPsycheURL(offloadResult.linuxPath)
            let truncatedBody: String
            if tu.name == "shell_execute" || tu.name == "browser_use" {
                let halfLen = maxToolResultLength / 2
                truncatedBody = String(toolOutput.prefix(halfLen))
                    + "\n\n...\n\n"
                    + String(toolOutput.suffix(halfLen))
            } else {
                truncatedBody = String(toolOutput.prefix(maxToolResultLength))
            }
            finalOutput = truncatedBody
                + "\n\n[OUTPUT TRUNCATED] Full output (\(toolOutput.count) chars) saved to: \(offloadResult.linuxPath)"
                + (offloadPsycheURL.map { "\npsyche_url: \($0)" } ?? "")
                + "\nUse file_read tool to read the complete output."
        } else {
            finalOutput = toolOutput
        }

        if let imgData = toolImageData {
            let granted = await batchBudget.reserveSlot()
            if !granted {
                let placeholder = Self.imagePlaceholderText(data: imgData, originalPath: toolArgs["path"] as? String, snapshotPath: nil)
                if finalOutput.isEmpty || !toolSuccess {
                    finalOutput = placeholder
                } else {
                    finalOutput += "\n\n" + placeholder
                }
                toolImageData = nil
                toolImageMimeType = nil
                ctLogger.info("🖼️ Tool image budget exhausted, stripped image from \(tu.name) id:\(tu.id.prefix(8))")
            }
        }

        let postCheck = toolLoopDetector.record(
            toolName: tu.name, params: toolArgs,
            result: toolSuccess ? finalOutput : nil,
            errorMessage: toolSuccess ? nil : finalOutput,
            toolCallId: tu.id
        )
        if postCheck.level == .warning, let warningMsg = postCheck.message {
            if finalOutput.isEmpty {
                finalOutput = warningMsg
            } else {
                finalOutput += "\n\n" + warningMsg
            }
        }
        let titleDeclared = tools.first(where: { $0.name == tu.name })
            .map { ToolTitleReminder.declaresTitle($0.parameters.keys) } ?? false
        if toolLoopDetector.recordToolTitle(params: toolArgs, titleDeclared: titleDeclared) != nil {
            finalOutput = ToolTitleReminder.appending(to: finalOutput)
            ctLogger.info("[ToolTitleReminder] \(tu.name) came back without tool_title — soft reminder appended")
        }

        if let tag = truncationRepairTag {
            finalOutput += "\n\n<system-reminder>The argument stream for this call was truncated in "
                + "transit and auto-closed by the client (repair strategy: \(tag)) before execution. "
                + "The arguments actually used may be incomplete — verify the result and re-issue "
                + "the call with complete arguments if anything is missing.</system-reminder>"
        }

        let resultPart = AgentContentPart.toolResult(
            id: tu.id, name: tu.name, content: finalOutput, isError: !toolSuccess,
            imageData: toolImageData, imageMimeType: toolImageMimeType,
            pageURL: toolPageURL, imageLinuxPath: toolImageLinuxPath,
            isOffloadReadback: isOffloadReadback
        )

        #if DEBUG
        let head = String(finalOutput.prefix(200))
        let tail = finalOutput.count > 400 ? "...\(String(finalOutput.suffix(200)))" : ""
        ctLogger.debug("🔧 Tool result [\(tu.name)] id:\(tu.id.prefix(8)) success:\(toolSuccess) len:\(finalOutput.count) head=\"\(head)\" \(tail)")
        #endif

        return ToolExecOutcome(
            toolId: tu.id, toolName: tu.name,
            resultPart: resultPart,
            snapshotEntry: (toolName: tu.name, snapshot: snapshot),
            snapshotItem: snapshotItem,
            cancelled: cancelledHere
        )
    }
}

// MARK: - [T-image-seams] Tool-image steps, callable on their own

/// Moved verbatim out of `executeSingleToolUse` so tests can run the exact code the tool path runs.
extension AIChatViewModel {

    /// browser_use: the screenshot bytes the live turn hands the model - ModelImageGate's output, which the
    /// tool snapshot also stores, so a restart resends these same bytes (#412).
    static func browserUseInferenceImage(_ data: Data) -> (data: Data, mimeType: String) {
        let gated = ModelImageGate.prepare(data, maxBytes: Self.rawBytesForBase64Budget(Self.kPerImageMaxBytes))
        return (gated.data ?? data, gated.mimeType ?? "image/jpeg")
    }

    /// browser_use: writes the ORIGINAL screenshot to the session's browser dir (the file `psyche_url`
    /// points at) and returns its Linux path.
    static func writeBrowserScreenshotCopy(_ data: Data, sessionId: String?) -> String {
        let timestamp = Int(Date().timeIntervalSince1970)
        let screenshotFilename = "screenshot_\(timestamp).jpg"
        let sid = sessionId ?? "unknown"
        let persistDir = Self.psycheBrowserPersistentDir(for: sid)
        let fm = FileManager.default
        try? fm.createDirectory(at: persistDir, withIntermediateDirectories: true)
        let persistPath = persistDir.appendingPathComponent(screenshotFilename)
        try? data.write(to: persistPath)
        return "\(Self.psycheBrowserLinuxDir)/\(screenshotFilename)"
    }

    struct ReadImageInference {
        let data: Data
        let mimeType: String
        let originalW: Int
        let originalH: Int
        let resizedW: Int
        let resizedH: Int
    }

    /// read_image: the bytes the live turn hands the model, plus the sizes the tool output reports.
    static func readImageInference(fileData: Data, image uiImage: UIImage) -> ReadImageInference {
        let originalW = uiImage.cgImage.map { $0.width } ?? Int(uiImage.size.width)
        let originalH = uiImage.cgImage.map { $0.height } ?? Int(uiImage.size.height)

        let gated = ModelImageGate.prepare(fileData, maxBytes: Self.rawBytesForBase64Budget(Self.kPerImageMaxBytes))
        guard let data = gated.data, let mime = gated.mimeType else {
            return ReadImageInference(data: fileData, mimeType: "image/jpeg",
                                      originalW: originalW, originalH: originalH,
                                      resizedW: originalW, resizedH: originalH)
        }
        return ReadImageInference(data: data, mimeType: mime,
                                  originalW: originalW, originalH: originalH,
                                  resizedW: gated.width, resizedH: gated.height)
    }

    /// browser_use: the tool snapshot's media file (its mediaRef is what a reload resends when the result
    /// carried an image) - the model image.
    static func saveBrowserSnapshotMedia(imageData: Data, sessionId sid: String, linuxPath: String?,
                                         mimeType: String = "image/jpeg") async -> MediaRef {
        await ChatStore.shared.saveMedia(
            data: imageData, mimeType: mimeType, sessionId: sid,
            originalFileName: "browser_snapshot.jpg", subdir: "browser",
            linuxPath: linuxPath
        )
    }

    /// read_image: the tool snapshot's media file - the model image when one was sent, else a copy of the
    /// file that was read.
    static func saveReadImageSnapshotMedia(imagePath: String, imageData: Data, sessionId sid: String, linuxPath: String?) async -> MediaRef {
        let fileURL = URL(fileURLWithPath: imagePath)
        let mime = Self.detectImageMime(imageData)
        return await ChatStore.shared.saveMedia(
            data: imageData, mimeType: mime, sessionId: sid,
            originalFileName: fileURL.lastPathComponent, subdir: "images",
            linuxPath: linuxPath
        )
    }
}

// BEGIN ReadImageFailureText
extension AIChatViewModel {
    /// The tool result (and card text) for a read_image that could not load its file. `resolved` is false
    /// when the path does not map into the sandbox at all; `fileSize` is nil when nothing exists there.
    nonisolated static func readImageFailureText(pathArg: String, resolved: Bool, fileSize: Int?) -> String {
        guard resolved else {
            return "Error: '\(pathArg)' is not a readable Psyche path. Use a path under /var/psyche/ (e.g. /var/psyche/workspace/chart.png) or a psyche:// URL."
        }
        guard let size = fileSize else {
            return "Error: No file at '\(pathArg)'. If a command in this same turn creates it, read it in the next turn after that command has finished."
        }
        if size == 0 {
            return "Error: '\(pathArg)' exists but is empty (0 bytes) - it may still be being written."
        }
        return "Error: '\(pathArg)' exists (\(size) bytes) but is not a decodable image. Supported: PNG, JPEG, HEIC, GIF, WebP, BMP, TIFF."
    }
}
// END ReadImageFailureText

// BEGIN BatchToolOrder
/// Which calls of one tool batch must wait for which.
enum BatchToolOrder {
    static let writers: Set<String> = ["shell_execute", "file_write", "file_edit"]
    static let readers: Set<String> = ["read_image", "file_read"]

    /// Indices of the writers a call at `index` must wait for (empty when it is not a reader, or no writer
    /// precedes it).
    static func writersBefore(index: Int, in names: [String]) -> [Int] {
        guard names.indices.contains(index), readers.contains(names[index]) else { return [] }
        return names[..<index].indices.filter { writers.contains(names[$0]) }
    }
}
// END BatchToolOrder
