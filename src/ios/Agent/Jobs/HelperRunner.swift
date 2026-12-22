import Foundation
import Combine

private let logger = AppLogger(category: "HelperRunner")


/// Set on a child (helper) view model before its first turn.
struct HelperConfig {
    let parentSessionId: String
    let parentToolUseId: String
    let jobId: String
    /// Hard cap on the child's agent-loop turns (design §4.3: 25).
    let maxTurns: Int
    let title: String
    let modelOrigin: HelperModelOrigin
    /// Which sub agent definition this run uses.
    var subAgentId: String = SubAgentDefinition.builtInId
    var subAgentName: String = ""
    /// Standing instructions from that definition, appended to the child brief.
    var subAgentInstructions: String = ""
}

extension AIChatViewModel {

    enum HelperWrapUpReason { case turns, budget }

    /// Extra seconds a helper gets after its budget expires to answer the wrap-up prompt before it is
    /// cancelled outright.
    static let helperWrapUpGraceSeconds: TimeInterval = 90

    /// Give the child session a thinking level.
    @discardableResult
    static func seedChildThinkingLevel(childId: String,
                                       parentSessionId: String?,
                                       resolution: HelperModelResolution,
                                       subAgent: SubAgentDefinition? = nil) -> ThinkingLevel? {
        let store = ProviderConfigStore.shared

        /// The group the child actually runs on, when it runs on one.
        let resolvedGroup: ModelGroup? = {
            if case .group(let gid, _) = resolution.source { return store.group(for: gid) }
            return nil
        }()

        var level: ThinkingLevel = {
            if let override = subAgent?.thinkingLevelOverride { return override }
            if resolution.origin == .pinned, let g = resolvedGroup, let lvl = g.defaultThinkingLevel {
                return lvl
            }
            if let parentSessionId, let cfg = store.inferenceConfig(for: parentSessionId) {
                return cfg.thinkingLevel
            }
            return resolvedGroup?.defaultThinkingLevel ?? .off
        }()

        level = min(level, resolution.entry.effectiveMaxThinkingLevel)
        guard level.isEnabled else { return nil }

        var cfg = store.inferenceConfig(for: childId) ?? SessionInferenceConfig()
        cfg.thinkingLevel = level
        store.setInferenceConfig(cfg, for: childId)
        logger.info("[subagent_task] child \(childId.prefix(8)) thinking=\(level.rawValue) (origin=\(resolution.origin.rawValue) override=\(subAgent?.thinkingLevelOverride?.rawValue ?? "none"))")
        return level
    }

    /// The "time's up, write it up" message.
    static func helperWrapUpPrompt(reason: HelperWrapUpReason) -> String {
        let why = reason == .turns
            ? "You have used all of your tool rounds."
            : "Your time budget is up."
        return """
        [\(why) Tools are no longer available for this turn.]
        Write your final answer NOW from what you already have. It must contain the complete deliverable itself — the full report, document, list or answer the task asked for — not a description of what you did, not a pointer to a file, not a request for more time. Mark anything you could not verify as unverified. This message is returned to the parent agent verbatim.
        """
    }

    /// What the parent reads when the child really ended without any text (cancelled mid-tool, crashed, or
    /// cut off after the grace period).
    static func emptyResultNote(status: String) -> String {
        "(the agent ended with status \(status) before writing a final answer; there is no deliverable — re-delegate with a narrower task or a larger budget rather than reading its transcript)"
    }

    /// The wire status for "the loop ended cleanly but produced nothing".
    nonisolated static let noDeliverableStatus = "no_deliverable"

    /// A few words naming WHY a run failed, from the child's error text.
    nonisolated static func errorKind(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let s = raw.lowercased()
        if s.contains("context") && (s.contains("length") || s.contains("window") || s.contains("too long")) {
            return AppLocalized("Context limit")
        }
        if s.contains("rate limit") || s.contains("429") || s.contains("too many requests") {
            return AppLocalized("Rate limited")
        }
        if s.contains("quota") || s.contains("insufficient") || s.contains("credit") || s.contains("billing") {
            return AppLocalized("Quota exhausted")
        }
        if s.contains("overload") || s.contains("529") || s.contains("503") || s.contains("unavailable") {
            return AppLocalized("Provider overloaded")
        }
        if s.contains("timed out") || s.contains("timeout") { return AppLocalized("Timed out") }
        if s.contains("unauthor") || s.contains("401") || s.contains("403")
            || s.contains("api key") || s.contains("credential") {
            return AppLocalized("Auth failed")
        }
        if s.contains("offline") || s.contains("network") || s.contains("connection")
            || s.contains("host") || s.contains("internet") {
            return AppLocalized("Network error")
        }
        if s.contains("cancel") { return AppLocalized("Cancelled") }
        return nil
    }

    /// Whether a finished run actually produced a deliverable.
    nonisolated static func resolvedStatus(_ status: String, result: String) -> String {
        guard status == "completed" else { return status }
        return isFinalAnswer(result) ? status : noDeliverableStatus
    }

    /// Wait until the child stops processing, or `seconds` pass.
    static func awaitChildIdle(_ child: AIChatViewModel, seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while child.isProcessing, Date() < deadline {
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return !child.isProcessing
    }

    /// Seconds a running tool gets to return on its own after the budget expires before it is interrupted
    /// so the wrap-up turn can start.
    static let helperWrapUpToolPatience: TimeInterval = 20

    /// Budget over: ask the child for its deliverable and wait for it.
    static func awaitHelperWrapUp(_ child: AIChatViewModel, childId: String) async -> Bool {
        child.helperWrapUpRequested = true
        if await awaitChildIdle(child, seconds: helperWrapUpToolPatience) { return true }
        if child.isProcessing {
            logger.warning("[delegate_task] child \(childId.prefix(8)) still inside a tool after \(Int(helperWrapUpToolPatience))s — stopping the tool so the wrap-up turn can start")
            child.stopCurrentCommand()
        }
        return await awaitChildIdle(child, seconds: helperWrapUpGraceSeconds - helperWrapUpToolPatience)
    }

    /// True for a helper (child) vm.
    var isHelper: Bool { helperConfig != nil }

    /// The session whose `/var/psyche` bucket this vm's shell and file tools operate in.
    var fsSessionId: String? { helperConfig?.parentSessionId ?? sessionId }

    // MARK: - Limits (design §4.3, all enforced in code, not prompt)

    /**
     * [T-subagent-turn-parity] Tool-round ceiling for a child, matched to the
     * main chat's own cap (`AIChatViewModel.maxAgentTurns`).
     *
     * Was 25. In the field that proved too tight for the work children are
     * actually given: testers hit it repeatedly, and 13 of 14 recorded child
     * sessions ended at exactly the cap rather than because the task was done.
     * A child asked to survey something and then write the deliverable spent
     * its rounds on the survey and had none left to produce the artifact.
     *
     * There is no principled reason for a delegated task to get 8x fewer
     * rounds than the same work done inline in the parent conversation, so the
     * two ceilings are now the same number. The minutes budget is what actually
     * bounds a runaway child and is unchanged; this cap is the backstop.
     */
    static let helperMaxTurns = 200

    /**
     * [T-subagent-turn-countdown] How many rounds before the cliff the child is
     * warned that its tool budget is nearly gone.
     *
     * The cap itself is deliberate (design §4.3) and unchanged. What was
     * missing is any FEEDBACK on the way to it: the child is told "you have at
     * most N tool rounds" once, in the system prompt, then has to count its own
     * turns across a long run — which models reliably fail to do. The reported
     * symptom is the consequence: a child spends its budget investigating and
     * first learns it is out of rounds on the wrap-up turn, when tools are
     * already gone and it can no longer write the file it was asked to produce.
     *
     * 3 leaves room to act: one round to close out the current thread, one to
     * write the artifact, one spare — still before the tools-withdrawn turn.
     */
    static let turnWarningLead = 3

    /**
     * [T-subagent-turn-countdown] The nudge injected at `turnWarningLead`
     * rounds remaining.
     *
     * Deliberately NOT the wrap-up text: tools still work here, and the point
     * is to spend the remainder finishing rather than investigating. States the
     * number because that is exactly the fact the child cannot derive itself.
     */
    static func turnBudgetWarning(remaining: Int) -> String {
        "[Budget check: \(remaining) tool \(remaining == 1 ? "round" : "rounds") left before tools are withdrawn.] "
            + "Stop investigating now and spend what is left on finishing: if the task asked you to write a file or produce an artifact, do it in the next round, then write your final answer. "
            + "Remember the final message must contain the complete deliverable itself, not a pointer to it."
    }
    static let helperMaxPerAssistantTurn = 3
    /// Marker put into a queued delegation's args so the re-entry knows the per-turn allowance has already
    /// been served.
    static let queuedReentryKey = "__from_queue"

    /// Restarts an idle child's loop so the pending steer is delivered.
    static let steerNudgePrompt =
        "The delegating agent has sent you a course correction. Read it and continue."
    static let helperDefaultMinutes = 10
    static let helperMaxMinutes = 60

    // MARK: - Tool entry point

    /// Execute one `delegate_task` call.
    func executeDelegateTask(args: [String: Any],
                             toolUseId: String,
                             msgIdx: Int,
                             blockIdx: Int) async -> (output: String, success: Bool) {
        let title = (args["tool_title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let task = (args["task"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let context = (args["context"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let requestedAgentName = (args["agent"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedMinutes = (args["max_minutes"] as? Int)
            ?? (args["max_minutes"] as? Double).map(Int.init)
            ?? Self.helperDefaultMinutes
        let minutes = max(1, min(Self.helperMaxMinutes, requestedMinutes))
        let wait = (args["wait"] as? Bool) ?? false
        let progressLevel: String = {
            let raw = ((args["progress_report"] as? String) ?? "none").lowercased()
            return ["none", "frequent", "moderate"].contains(raw) ? raw : "none"
        }()

        func reject(_ reason: String, _ detail: String) -> (String, Bool) {
            let json = Self.jsonString(["ok": false, "status": "rejected", "reason": reason, "detail": detail])
            logger.warning("[delegate_task] REJECTED \(reason): \(detail)")
            writeParentBlock(msgIdx: msgIdx, blockIdx: blockIdx, content: json)
            return (json, false)
        }

        guard !task.isEmpty else { return reject("empty_task", "`task` is required and must describe the whole job.") }
        guard !isHelper else {
            return reject("depth_limit", "Helpers cannot delegate further (max delegation depth is 1). Do the work yourself.")
        }
        guard remoteDeviceId == nil, let parentSid = sessionId else {
            return reject("no_parent_session", "This session cannot spawn helpers.")
        }
        let fromQueue = (args[Self.queuedReentryKey] as? Bool) == true
        var overTurnAllowance = false
        if !fromQueue, msgIdx < messages.count {
            let delegateBlocks = messages[msgIdx].blocks.enumerated().filter {
                if case .delegateTool = $0.element.kind { return true }
                return false
            }
            if let myPos = delegateBlocks.firstIndex(where: { $0.offset == blockIdx }) {
                overTurnAllowance = myPos >= Self.helperMaxPerAssistantTurn
            }
        }
        let registry = AgentJobRegistry.shared
        if overTurnAllowance || !registry.canStartChildJob(parent: parentSid, excludingReservation: toolUseId) {
            let queued = registry.enqueueDelegation(
                .init(parentSessionId: parentSid, args: args, toolUseId: toolUseId))
            guard queued else {
                return reject("helper_limit",
                              "This conversation already has \(AgentJobRegistry.maxChildJobsPerParent) sub agents running and \(AgentJobRegistry.maxQueuedDelegationsPerParent) more queued. Wait for some to finish, then delegate this task again — it was NOT queued.")
            }
            let json = Self.jsonString([
                "ok": true, "status": "queued",
                "queued_behind": registry.runningChildJobCount(parent: parentSid) + registry.queuedCount(parent: parentSid) - 1,
                "detail": overTurnAllowance
                    ? "More than \(Self.helperMaxPerAssistantTurn) delegations in one turn. This task is QUEUED and will start automatically as slots free; its result arrives as a new message like any other. Do not re-delegate it."
                    : "All \(AgentJobRegistry.maxChildJobsPerParent) sub agent slots of this conversation are busy. This task is QUEUED and will start automatically when one frees; its result arrives as a new message like any other. Do not re-delegate it.",
            ])
            writeParentBlock(msgIdx: msgIdx, blockIdx: blockIdx, content: json)
            logger.info("[subagent_task] QUEUED tool=\(toolUseId.prefix(12)) behind \(registry.runningChildJobCount(parent: parentSid)) running in \(parentSid.prefix(8))")
            return (json, true)
        }
        registry.reserveChildStart(key: toolUseId, parent: parentSid)
        defer { registry.releaseChildStart(key: toolUseId) }
        let roster = SubAgentStore.shared.subAgents
        guard let subAgent = SubAgentRoster.resolve(name: requestedAgentName, in: roster) else {
            let known = roster.map(\.name).joined(separator: ", ")
            return reject("unknown_agent", "No sub agent named \"\(requestedAgentName ?? "")\". Available: \(known). Omit `agent` to use the general one.")
        }
        let modelChoice = SubAgentModelChoice.parse(args["model_choice"] as? String)
        guard let resolution = SubAgentModelResolver.resolve(subAgent: subAgent, parent: self,
                                                            choice: modelChoice) else {
            return reject("no_model", "No model is configured for a helper to run on.")
        }

        let displayTitle = title.isEmpty ? String(task.prefix(40)) : title
        let session = await ChatStore.shared.createSession(
            modelId: resolution.entry.model.id,
            title: AgentJobRegistry.childSessionTitle(displayTitle, subAgentName: subAgent.isBuiltIn ? nil : subAgent.name),
            source: sessionSource,
            parentSessionId: parentSid,
            parentToolUseId: toolUseId
        )
        let childId = session.id
        ProviderConfigStore.shared.setBinding(
            SessionModelBinding(sessionId: childId, primarySource: resolution.source), for: childId)
        let appliedThinking = Self.seedChildThinkingLevel(
            childId: childId, parentSessionId: parentSid,
            resolution: resolution, subAgent: subAgent)

        let job = registry.register(title: displayTitle, origin: .tool, trigger: .immediate,
                                    target: .childOfCurrent(parentSessionId: parentSid, parentToolUseId: toolUseId),
                                    prompt: task, then: wait ? AgentJobThen.none : .followUpParent(template: nil))
        job.modelOrigin = resolution.origin.rawValue
        job.subAgentName = subAgent.name
        job.progressLevel = progressLevel
        job.modelIdentity = HelperModelIdentity.make(resolution: resolution)

        let (child, _) = ViewModelCache.shared.getOrCreate(for: childId, kind: .child)
        await child.loadSession()
        child.sessionSource = sessionSource
        child.helperConfig = HelperConfig(parentSessionId: parentSid, parentToolUseId: toolUseId,
                                          jobId: job.id, maxTurns: Self.helperMaxTurns,
                                          title: displayTitle, modelOrigin: resolution.origin,
                                          subAgentId: subAgent.id,
                                          subAgentName: subAgent.name,
                                          subAgentInstructions: subAgent.instructions)
        child.memoryEnabled = false
        child.suppressGeneralCompletionNotification = true
        child.browserTabPool = browserTabPool

        if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
            messages[msgIdx].blocks[blockIdx].helperChildSessionId = childId
            messages[msgIdx].blocks[blockIdx].helperModel = job.modelIdentity
            if messages[msgIdx].blocks[blockIdx].toolSummary?.isEmpty ?? true {
                messages[msgIdx].blocks[blockIdx].toolSummary = displayTitle
            }
        }

        var prompt = task
        if !context.isEmpty { prompt += "\n\n--- Context from the delegating agent ---\n" + context }

        let startedAt = Date()
        logger.info("[delegate_task] START job=\(job.id.prefix(8)) child=\(childId.prefix(8)) parent=\(parentSid.prefix(8)) model_origin=\(resolution.origin.rawValue) model=\(resolution.modelLabel) budget=\(minutes)m")
        writeParentBlock(msgIdx: msgIdx, blockIdx: blockIdx,
                         content: Self.progressLine(title: displayTitle, tool: "", status: AppLocalized("starting"), elapsed: 0))

        child.helperStoppedForTimeout = false   // [T-subagent-timeout-reason] fresh run
        let outcome = child.submitProgrammaticPrompt(prompt, origin: .job(jobId: job.id), silent: true)
        guard outcome == .sent else {
            job.then = .none
            registry.finish(job.id, state: .failed, result: nil)
            return reject("child_start_failed", "The helper session did not start (\(String(describing: outcome))).")
        }
        registry.markRunning(job.id, sessionId: childId)
        registry.releaseChildStart(key: toolUseId)   // [T-limits-per-parent] counted as running now
        SubAgentTerminationStore.shared.begin(sessionId: childId, jobId: job.id, parentSessionId: parentSid)
        if msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count {
            messages[msgIdx].blocks[blockIdx].helperAgentName = subAgent.name
        }

        if !wait {
            return startBackgroundHelper(job: job, child: child, childId: childId, toolUseId: toolUseId,
                                         resolution: resolution, modelOrigin: resolution.origin, minutes: minutes,
                                         title: displayTitle, startedAt: startedAt,
                                         msgIdx: msgIdx, blockIdx: blockIdx, converted: false)
        }

        var finalStatus = "completed"
        var tick = 0
        var wrapUpAskedAt: Date? = nil
        var wrapUpToolStopped = false
        while child.isProcessing {
            if Task.isCancelled { break }
            if Date().timeIntervalSince(startedAt) >= TimeInterval(minutes * 60) {
                if let asked = wrapUpAskedAt {
                    let waited = Date().timeIntervalSince(asked)
                    if waited >= Self.helperWrapUpGraceSeconds {
                        finalStatus = "timeout"
                        logger.warning("[delegate_task] TIMEOUT after \(minutes)m (+grace) — cancelling child \(childId.prefix(8))")
                        child.helperStoppedForTimeout = true
                        child.cancel()
                        break
                    }
                    if waited >= Self.helperWrapUpToolPatience, !wrapUpToolStopped {
                        wrapUpToolStopped = true
                        logger.warning("[delegate_task] child \(childId.prefix(8)) still inside a tool — stopping it for the wrap-up turn")
                        child.stopCurrentCommand()
                    }
                } else {
                    wrapUpAskedAt = Date()
                    child.helperWrapUpRequested = true
                    logger.warning("[delegate_task] budget over after \(minutes)m — asking child \(childId.prefix(8)) to wrap up")
                }
            }
            if promptQueue.contains(where: { !$0.deferUntilIdle }) {
                logger.info("[delegate_task] user follow-up queued while waiting — converting job \(job.id.prefix(8)) to background")
                job.then = .followUpParent(template: nil)
                return startBackgroundHelper(job: job, child: child, childId: childId, toolUseId: toolUseId,
                                             resolution: resolution, modelOrigin: resolution.origin, minutes: minutes,
                                             title: displayTitle, startedAt: startedAt,
                                             msgIdx: msgIdx, blockIdx: blockIdx, converted: true)
            }
            tick += 1
            if tick % 2 == 0 {
                syncHelperModel(job: job, child: child, toolUseId: toolUseId)
                reattachHelperBlock(toolUseId: toolUseId, childId: childId, agentName: job.subAgentName)
                let info = SessionActivityTracker.shared.sessionToolInfo[childId]
                writeParentBlock(msgIdx: msgIdx, blockIdx: blockIdx,
                                 content: Self.progressLine(title: displayTitle,
                                                            tool: info?.toolName ?? "",
                                                            status: info?.toolStatus ?? "",
                                                            elapsed: Date().timeIntervalSince(startedAt)))
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        if Task.isCancelled, child.isProcessing {
            child.cancel()
        }
        var settle = 0
        while child.isProcessing, settle < 20 { try? await Task.sleep(nanoseconds: 100_000_000); settle += 1 }

        let childError = child.errorMessage
        if finalStatus == "completed" {
            if child.userDidCancel || Task.isCancelled { finalStatus = "cancelled" }
            else if childError != nil { finalStatus = "failed" }
        }
        let elapsed = Date().timeIntervalSince(startedAt)
        let resultText = await AgentJobRegistry.lastAssistantText(sessionId: childId) ?? ""
        let raws = await ChatStore.shared.loadMessages(sessionId: childId)
        let turns = raws.filter { $0.role == .assistant }.count
        let escalationRequested = resultText.contains("[ESCALATE]")

        let termination = Self.recordHelperTermination(
            child: child, childId: childId, jobId: job.id, parentSessionId: parentSid,
            loopStatus: finalStatus, budgetExpired: wrapUpAskedAt != nil || child.helperWrapUpRequested,
            resultText: resultText, delivery: .inline)
        var reportedStatus = Self.resolvedStatus(finalStatus, result: resultText)
        if reportedStatus == "completed", termination.reason != .completed {
            reportedStatus = Self.noDeliverableStatus
        }
        let jobState: AgentJobState = switch reportedStatus {
        case "completed": .done
        case "cancelled": .cancelled
        case "timeout": .timeout
        default: .failed
        }
        registry.finish(job.id, state: jobState, result: resultText)
        syncHelperModel(job: job, child: child, toolUseId: toolUseId)

        var payload: [String: Any] = [
            "ok": reportedStatus == "completed",
            "status": reportedStatus,
            "result": Self.helperResultText(resultText, termination: termination),
            "model_used": resolution.modelLabel,
            "model_origin": resolution.origin.rawValue,
            "agent": subAgent.name,
            "thinking_level": appliedThinking?.rawValue ?? NSNull(),
            "model_group_unavailable": resolution.modelGroupUnavailable ? true : NSNull(),
            "escalation_requested": escalationRequested,
            "error_kind": Self.errorKind(childError) ?? NSNull(),
            "error_detail": childError ?? NSNull(),
            "turns": turns,
            "elapsed_s": Int(elapsed),
            "child_session_id": childId,
            "job_id": job.id,
            "summary": Self.runSummaryLine(child: child),
        ]
        if let identity = job.modelIdentity {
            payload.merge(identity.payload()) { _, new in new }
        }
        payload.merge(termination.payload()) { _, new in new }
        let json = Self.jsonString(payload)
        logger.info("[delegate_task] END job=\(job.id.prefix(8)) status=\(finalStatus) turns=\(turns) elapsed=\(Int(elapsed))s result=\(resultText.count)ch")
        writeParentBlock(msgIdx: msgIdx, blockIdx: blockIdx, content: json)
        return (json, finalStatus == "completed")
    }

    // MARK: - agent_status tool (T-p2-background-default)

    /// Let the parent model look at (or cancel) its delegated agents without waiting for the completion
    /// message.
    func executeAgentStatus(args: [String: Any]) -> (output: String, success: Bool) {
        guard let sid = sessionId else { return (Self.jsonString(["ok": false, "error": "no_session"]), false) }
        let registry = AgentJobRegistry.shared
        let action = ((args["action"] as? String) ?? "status").lowercased()
        let jobIdArg = (args["job_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var jobs = registry.list().filter { $0.target.parentSessionId == sid }
        if let jid = jobIdArg, !jid.isEmpty {
            jobs = jobs.filter { $0.id == jid || $0.id.hasPrefix(jid) }
            if jobs.isEmpty {
                return (Self.jsonString(["ok": false, "error": "job_not_found", "job_id": jid]), false)
            }
        }
        if action == "cancel" {
            guard let jid = jobIdArg, !jid.isEmpty else {
                return (Self.jsonString(["ok": false, "error": "job_id_required_for_cancel"]), false)
            }
            for job in jobs where job.state == .running || job.state == .pending {
                registry.cancel(jobId: job.id, reason: "subagent_task cancel by parent model")
            }
        }
        if action == "steer" {
            guard let jid = jobIdArg, !jid.isEmpty else {
                return (Self.jsonString(["ok": false, "error": "job_id_required_for_steer"]), false)
            }
            let message = (args["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !message.isEmpty else {
                return (Self.jsonString(["ok": false, "error": "message_required_for_steer"]), false)
            }
            guard let job = jobs.first else {
                return (Self.jsonString(["ok": false, "error": "job_not_found", "job_id": jid]), false)
            }
            guard job.state == .running || job.state == .pending else {
                return (Self.jsonString([
                    "ok": false, "status": "rejected", "job_id": job.id,
                    "reason": "already_finished", "state": job.state.rawValue,
                    "detail": "That sub agent has already finished — its result stands. Delegate a new task instead.",
                ]), false)
            }
            guard let cid = job.runSessionId, let child = ViewModelCache.shared.get(for: cid) else {
                return (Self.jsonString([
                    "ok": false, "status": "rejected", "job_id": job.id,
                    "reason": "child_not_running",
                    "detail": "That sub agent has no live session to steer.",
                ]), false)
            }
            child.pendingSteerMessages.append(message)
            if !child.isProcessing {
                logger.info("[subagent_task] steer arrived while child \(cid.prefix(8)) was idle — nudging its loop")
                _ = child.submitProgrammaticPrompt(Self.steerNudgePrompt,
                                                   origin: .job(jobId: job.id), silent: true)
            }
            logger.info("[subagent_task] steer queued job=\(job.id.prefix(8)) child=\(cid.prefix(8)) chars=\(message.count)")
            return (Self.jsonString([
                "ok": true, "status": "queued", "job_id": job.id,
                "agent": job.subAgentName ?? NSNull(),
                "detail": "Queued. The sub agent reads it at its next turn; a tool call already running is not interrupted. It may finish before consuming it.",
            ]), true)
        }
        let queuedWaiting = registry.queuedCount(parent: sid)
        let entries: [[String: Any]] = jobs.map { job in
            var d: [String: Any] = [
                "job_id": job.id,
                "title": job.title,
                "state": job.state.rawValue,
                "model_origin": job.modelOrigin ?? NSNull(),
                "agent": job.subAgentName ?? NSNull(),
                "elapsed_s": Int(job.elapsed ?? 0),
                "child_session_id": job.runSessionId ?? NSNull(),
                "delivery": job.then == .none ? "tool_result" : "new_message_when_done",
            ]
            if !job.missedSteers.isEmpty {
                d["missed_steer"] = job.missedSteers
                d["missed_steer_note"] = "The run ended before reading these — the result does not reflect them."
            }
            if let cid = job.runSessionId, job.state == .running,
               let vm = ViewModelCache.shared.get(for: cid) {
                job.modelIdentity?.merge(vm.lastEffectiveModel)
            }
            if let identity = job.modelIdentity {
                d["tier_requested"] = identity.tierRequested ?? NSNull()
                d["model_resolved"] = identity.resolvedLabel ?? NSNull()
                d["model_effective"] = identity.effectiveModel ?? NSNull()
            }
            if let cid = job.runSessionId, let info = SessionActivityTracker.shared.sessionToolInfo[cid],
               job.state == .running {
                d["current_tool"] = info.toolName
                d["current_status"] = String(info.toolStatus.prefix(120))
                d["loop_iteration"] = info.loopIteration
            }
            if job.state != .running && job.state != .pending, let r = job.resultText {
                d["result"] = String(r.prefix(2000))
            }
            return d
        }
        let out: [String: Any] = [
            "ok": true,
            "action": action,
            "count": entries.count,
            "agents": entries,
            "queued": queuedWaiting,
            "note": "Running agents deliver their final result automatically as a new message in this conversation; you do not need to poll for it."
                + (queuedWaiting > 0 ? " \(queuedWaiting) more are queued and will start as slots free — do not re-delegate them." : ""),
        ]
        return (Self.jsonString(out), true)
    }

    // MARK: - Background mode (T-p2-background-helper)

    /// The parent turn ends immediately; the child keeps running.
    private func startBackgroundHelper(job: AgentJob, child: AIChatViewModel, childId: String,
                                       toolUseId: String, resolution: HelperModelResolution,
                                       modelOrigin: HelperModelOrigin, minutes: Int, title: String,
                                       startedAt: Date, msgIdx: Int, blockIdx: Int,
                                       converted: Bool) -> (output: String, success: Bool) {
        let registry = AgentJobRegistry.shared

        let mirror = Task { @MainActor [weak self] in
            while !Task.isCancelled, child.isProcessing {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, child.isProcessing, let self else { return }
                self.syncHelperModel(job: job, child: child, toolUseId: toolUseId)
                self.reattachHelperBlock(toolUseId: toolUseId, childId: childId, agentName: job.subAgentName)
                let info = SessionActivityTracker.shared.sessionToolInfo[childId]
                job.summaryLine = Self.runSummaryLine(child: child)
                self.writeParentBlock(toolUseId: toolUseId,
                                      content: Self.progressLine(title: title,
                                                                 tool: info?.toolName ?? "",
                                                                 status: info?.toolStatus ?? AppLocalized("running in background"),
                                                                 elapsed: Date().timeIntervalSince(startedAt)),
                                      status: .running)
            }
        }

        job.completionHook = { [weak self] finished in
            mirror.cancel()
            finished.summaryLine = Self.runSummaryLine(child: child)
            guard let self else { return }
            self.syncHelperModel(job: finished, child: child, toolUseId: toolUseId)
            let result = finished.resultText ?? ""
            let loopStatus = finished.state == .done ? "completed" : finished.state.rawValue
            let termination = Self.recordHelperTermination(
                child: child, childId: childId, jobId: finished.id,
                parentSessionId: finished.target.parentSessionId,
                loopStatus: loopStatus, budgetExpired: child.helperWrapUpRequested,
                resultText: result, delivery: .pending)
            var reportedStatus = Self.resolvedStatus(loopStatus, result: result)
            if reportedStatus == "completed", termination.reason != .completed {
                reportedStatus = Self.noDeliverableStatus
            }
            var payload: [String: Any] = [
                "ok": reportedStatus == "completed",
                "resumed": finished.wasResumed ? true : NSNull(),
                "resumed_note": finished.wasResumed
                    ? "This run was interrupted and resumed; its tool context was lost at that point, and the elapsed/turn counts cover only the resumed part. Verify anything that depended on a page or process staying open."
                    : NSNull(),
                "status": reportedStatus,
                "result": Self.helperResultText(result, termination: termination),
                "model_used": resolution.modelLabel,
                "model_origin": resolution.origin.rawValue,
                "agent": finished.subAgentName ?? NSNull(),
                "model_group_unavailable": resolution.modelGroupUnavailable ? true : NSNull(),
                "escalation_requested": result.contains("[ESCALATE]"),
                "thinking_level": ProviderConfigStore.shared
                    .inferenceConfig(for: childId)?.thinkingLevel.rawValue ?? NSNull(),
                "error_kind": Self.errorKind(child.errorMessage) ?? NSNull(),
                "error_detail": child.errorMessage ?? NSNull(),
                "elapsed_s": Int(finished.elapsed ?? 0),
                "child_session_id": childId,
                "job_id": finished.id,
                "delivered_as": "new turn in this conversation",
                "summary": finished.summaryLine ?? "",
            ]
            if let identity = finished.modelIdentity {
                payload.merge(identity.payload()) { _, new in new }
            }
            payload.merge(termination.payload()) { _, new in new }
            let finalStatus: ToolBlockStatus = switch finished.state {
            case .done: .success
            case .cancelled: .cancelled
            case .timeout: .failed(message: AppLocalized("Timed out"))
            default: .failed(message: AppLocalized("Failed"))
            }
            let finalJSON = Self.jsonString(payload)
            self.writeParentBlock(toolUseId: toolUseId, content: finalJSON, status: finalStatus)
            self.persistFinalDelegateResult(toolUseId: toolUseId, content: finalJSON, status: finalStatus)
            logger.info("[delegate_task] BACKGROUND END job=\(finished.id.prefix(8)) state=\(finished.state.rawValue)")
        }

        job.task = Task { @MainActor in
            let watcher = Task { @MainActor in
                if !child.isProcessing { return }
                for await processing in child.$isProcessing.values where !processing { break }
            }
            let budget = Task { @MainActor () -> Bool in
                do { try await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000); return true }
                catch { return false }
            }
            let timedOut: Bool = await withTaskGroup(of: Bool.self) { group -> Bool in
                group.addTask { await watcher.value; return false }
                group.addTask { await budget.value }
                let first = await group.next() ?? false
                budget.cancel(); watcher.cancel(); group.cancelAll()
                return first
            }
            var cancelledForTimeout = false
            if timedOut, child.isProcessing {
                logger.warning("[delegate_task] BACKGROUND budget over after \(minutes)m — asking child \(childId.prefix(8)) to wrap up")
                if await !Self.awaitHelperWrapUp(child, childId: childId) {
                    logger.warning("[delegate_task] BACKGROUND TIMEOUT (+grace) — cancelling child \(childId.prefix(8))")
                    cancelledForTimeout = true
                    child.helperStoppedForTimeout = true
                    child.cancel()
                    if await !Self.awaitChildIdle(child, seconds: Self.helperWrapUpGraceSeconds) {
                        logger.warning("[delegate_task] child \(childId.prefix(8)) still processing after cancel — closing the job anyway")
                    }
                }
            }
            let text = await AgentJobRegistry.lastAssistantText(sessionId: childId)
            let state: AgentJobState = cancelledForTimeout ? .timeout : (child.userDidCancel ? .cancelled : .done)
            registry.finish(job.id, state: state, result: text)
        }

        startProgressReporter(job: job, child: child, childId: childId, title: title, startedAt: startedAt)

        JobInsuranceNotification.schedule(
            jobId: job.id,
            at: startedAt.addingTimeInterval(TimeInterval(minutes * 60 + 60)),
            title: AppLocalized("Psyche agent"),
            body: String(format: AppLocalized("The agent \"%@\" may have finished or been interrupted. Open to check."), title),
            userInfo: ["sessionId": job.target.parentSessionId ?? "", "childSessionId": childId, "helperJobId": job.id])

        var payload: [String: Any] = [
            "ok": true,
            "status": "running",
            "job_id": job.id,
            "child_session_id": childId,
            "agent": job.subAgentName ?? NSNull(),
            "model_used": resolution.modelLabel,
            "model_origin": resolution.origin.rawValue,
            "budget_minutes": minutes,
            "converted_from_wait": converted,
            "note": converted
                ? "The user sent a new message while you were waiting, so this delegation was moved to the background. Answer the user now; the agent's result will arrive as a NEW MESSAGE in this conversation (prefixed [Background task finished …]) when it is done. Use agent_status if you need its current state."
                : "The agent is running in the background. Its result will arrive as a NEW MESSAGE in this conversation (prefixed [Background task finished …]) when it is done — end this turn when you have nothing else to do. Use agent_status to check on it or cancel it; do not poll in a loop.",
        ]
        syncHelperModel(job: job, child: child, toolUseId: toolUseId)
        if let identity = job.modelIdentity {
            payload.merge(identity.payload()) { _, new in new }
        }
        let json = Self.jsonString(payload)
        writeParentBlock(msgIdx: msgIdx, blockIdx: blockIdx,
                         content: Self.progressLine(title: title, tool: "", status: AppLocalized("running in background"), elapsed: 0))
        logger.info("[delegate_task] BACKGROUND START job=\(job.id.prefix(8)) child=\(childId.prefix(8)) budget=\(minutes)m")
        return (json, true)
    }

    // MARK: - Run summary (tools · turns · tokens)

    /// One line the parent model can read at a glance, built from the child vm's in-memory transcript (tool
    /// blocks) and its token counters.
    static func runSummaryLine(child: AIChatViewModel) -> String {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for msg in child.messages where msg.role == .assistant {
            for block in msg.blocks where block.toolStatus != nil {
                let name = toolWireName(block.kind)
                if counts[name] == nil { order.append(name) }
                counts[name, default: 0] += 1
            }
        }
        let tools = order.isEmpty ? "none yet" : order.map { "\($0)×\(counts[$0] ?? 0)" }.joined(separator: ", ")
        let stats = child.sessionTokenStats
        func k(_ n: Int) -> String { n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }
        var tokens = "in \(k(stats.input)) / out \(k(stats.output))"
        if stats.cacheRead > 0 { tokens += " (cache read \(k(stats.cacheRead)))" }
        return "Summary: tools \(tools) · turns \(stats.loopCount) · tokens \(tokens)"
    }

    // MARK: - Progress reports (T-p2-progress-report)

    static let progressIntervalFrequent: TimeInterval = 15
    static let progressIntervalModerate: TimeInterval = 60
    static let progressLastMessageMaxChars = 800

    /// Periodically inject a `[Background task progress · …]` user message into the parent so the parent
    /// model can react mid-run.
    private func startProgressReporter(job: AgentJob, child: AIChatViewModel, childId: String,
                                       title: String, startedAt: Date) {
        let interval: TimeInterval
        switch job.progressLevel {
        case "frequent": interval = Self.progressIntervalFrequent
        case "moderate": interval = Self.progressIntervalModerate
        default: return
        }
        let onlyOnChange = job.progressLevel == "frequent"
        job.progressTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                guard !Task.isCancelled, let self, child.isProcessing,
                      job.state == .running else { return }
                let info = SessionActivityTracker.shared.sessionToolInfo[childId]
                let lastMessage = SendPromptIntent.extractResponseText(from: child)
                let signature = "\(info?.toolName ?? "")|\(info?.toolStatus ?? "")|\(info?.loopIteration ?? 0)|\(lastMessage.prefix(200))"
                if onlyOnChange, signature == job.lastProgressSignature {
                    logger.info("[delegate_task] progress \(job.id.prefix(8)) unchanged — skipped")
                    continue
                }
                job.lastProgressSignature = signature
                let elapsed = Int(Date().timeIntervalSince(startedAt))
                let clock = elapsed >= 60 ? "\(elapsed / 60)m\(String(format: "%02d", elapsed % 60))s" : "\(elapsed)s"
                let body = lastMessage.isEmpty || lastMessage == "No response."
                    ? "(no message from the agent yet)"
                    : String(lastMessage.prefix(Self.progressLastMessageMaxChars))
                let summary = Self.runSummaryLine(child: child)
                job.summaryLine = summary
                self.syncHelperModel(job: job, child: child, toolUseId: nil)
                let text = AgentCallback(kind: .progress,
                                         jobId: job.id,
                                         childSessionId: childId,
                                         title: title,
                                         status: "running",
                                         tier: job.modelOrigin,
                                         elapsed: clock,
                                         tool: info?.toolName,
                                         activity: (info?.toolStatus).map { String($0.prefix(80)) },
                                         turn: info?.loopIteration,
                                         summary: summary.hasPrefix("Summary: ") ? String(summary.dropFirst(9)) : summary,
                                         body: body,
                                         siblings: job.target.parentSessionId.flatMap {
                                             AgentJobRegistry.siblingSummary(parentSessionId: $0, excluding: job.id)
                                         },
                                         modelIdentity: job.modelIdentity,
                                         agent: job.subAgentName).xml

                if let pending = job.pendingProgressPromptId,
                   self.promptQueue.contains(where: { $0.id == pending }) {
                    self.removeQueuedPrompt(id: pending)
                }
                job.pendingProgressPromptId = nil
                let outcome = self.submitProgrammaticPrompt(text, origin: .job(jobId: job.id), silent: true)
                if outcome == .queued { job.pendingProgressPromptId = self.promptQueue.last?.id }
                logger.info("[delegate_task] progress \(job.id.prefix(8)) level=\(job.progressLevel) elapsed=\(elapsed)s outcome=\(String(describing: outcome))")
            }
        }
    }

    /// True when this parent turn has been stopped by the user, so a sibling delegation that finishes
    /// afterwards must not be allowed to drive the conversation forward.
    var delegationResultsAreMuted: Bool {
        !Self.delegationResultMayDriveParent(parentCancelled: userDidCancel,
                                             delegationsMuted: delegationResultsMuted)
    }

    /// Whether a sub agent result that has just arrived may drive the parent's loop on to another turn.
    static func delegationResultMayDriveParent(parentCancelled: Bool,
                                               delegationsMuted: Bool) -> Bool {
        !parentCancelled && !delegationsMuted
    }

    /// The user's Stop from this conversation's own page (composer Stop, "Stop & New Chat", the debug RPC).
    func stopByUser() {
        if isHelper, let sid = sessionId,
           AgentJobRegistry.shared.stopSubAgentByUser(
               childSessionId: sid, reason: "user stopped this sub agent from its own page") > 0 {
            return
        }
        cancel()
    }

    /// Stop this turn from being driven by sub agent results, without cancelling the turn itself.
    func muteDelegationResults(reason: String) {
        guard !delegationResultsMuted else { return }
        delegationResultsMuted = true
        logger.info("[delegate_task] parent \(self.sessionId?.prefix(8) ?? "nil") muted for sub agent results — \(reason)")
    }

    /// Locate a block by tool_use id across the message list (background completion happens long after the
    /// dispatch indices went stale).
    private func persistFinalDelegateResult(toolUseId: String, content: String, status: ToolBlockStatus) {
        let success: Bool = { if case .success = status { return true }; return false }()
        let statusText: String = {
            switch status {
            case .success: return "success"
            case .cancelled: return "cancelled"
            default: return "failed"
            }
        }()
        if delegationResultsAreMuted {
            logger.info("[delegate_task] parent stopped — result for \(toolUseId.prefix(12)) kept for display, withheld from agentHistory")
        } else {
            for i in agentHistory.indices {
                for j in agentHistory[i].parts.indices {
                    if case .toolResult(let id, let name, _, _, let img, let mime, let url, let path, _) = agentHistory[i].parts[j],
                       id == toolUseId {
                        agentHistory[i].parts[j] = .toolResult(id: id, name: name, content: content, isError: !success,
                                                               imageData: img, imageMimeType: mime, pageURL: url, imageLinuxPath: path)
                    }
                }
            }
        }
        guard let sid = sessionId else { return }
        Task { @MainActor in
            let raws = await ChatStore.shared.loadMessages(sessionId: sid)
            for raw in raws where raw.role == .user {
                guard raw.parts.contains(where: { if case .toolResult(let tr) = $0 { return tr.toolUseId == toolUseId }; return false }) else { continue }
                let parts: [ContentPart] = raw.parts.map { part in
                    guard case .toolResult(let tr) = part, tr.toolUseId == toolUseId else { return part }
                    return .toolResult(ToolResult(toolUseId: tr.toolUseId, output: content, success: success,
                                                  mediaRef: tr.mediaRef, snapshot: tr.snapshot,
                                                  pageURL: tr.pageURL, status: statusText))
                }
                await ChatStore.shared.updateMessageParts(messageId: raw.id, parts: parts)
                await ChatStore.shared.markDirty(recordType: "Message", recordId: raw.id)
                logger.info("[delegate_task] persisted final result into message \(raw.id.prefix(8)) tool=\(toolUseId.prefix(12))")
                return
            }
            logger.warning("[delegate_task] final result NOT persisted — no stored tool_result for \(toolUseId.prefix(12))")
        }
    }

    /// Fold the child's latest served turn into the job's identity and mirror it onto the parent block
    /// (located by tool_use id - indices go stale across the parent's later turns).
    func syncHelperModel(job: AgentJob, child: AIChatViewModel, toolUseId: String?) {
        guard var identity = job.modelIdentity else { return }
        identity.merge(child.lastEffectiveModel)
        if identity != job.modelIdentity { job.modelIdentity = identity }
        guard let toolUseId else { return }
        for msg in messages where msg.role == .assistant {
            if let block = msg.blocks.first(where: { $0.toolUseId == toolUseId }) {
                if block.helperModel != identity { block.helperModel = identity }
                return
            }
        }
    }

    /// Put the child link back on the parent block while the child runs.
    func reattachHelperBlock(toolUseId: String, childId: String, agentName: String?) {
        for msg in messages where msg.role == .assistant {
            if let block = msg.blocks.first(where: { $0.toolUseId == toolUseId }) {
                if block.helperChildSessionId != childId {
                    block.helperChildSessionId = childId
                    logger.info("[delegate_task] re-attached child \(childId.prefix(8)) to block \(toolUseId.prefix(12)) after a parent reload")
                }
                if let agentName, block.helperAgentName != agentName { block.helperAgentName = agentName }
                return
            }
        }
    }

    private func writeParentBlock(toolUseId: String, content: String, status: ToolBlockStatus? = nil) {
        for msg in messages where msg.role == .assistant {
            if let block = msg.blocks.first(where: { $0.toolUseId == toolUseId }) {
                block.content = content
                if let status, block.toolStatus != status { block.toolStatus = status }
                return
            }
        }
    }

    // MARK: - Helpers

    private func writeParentBlock(msgIdx: Int, blockIdx: Int, content: String) {
        guard msgIdx < messages.count, blockIdx < messages[msgIdx].blocks.count else { return }
        messages[msgIdx].blocks[blockIdx].content = content
    }

    static func progressLine(title: String, tool: String, status: String, elapsed: TimeInterval) -> String {
        let s = Int(elapsed)
        let clock = String(format: "%d:%02d", s / 60, s % 60)
        var parts = ["◐ \(AppLocalized("Agent")) · \(title)"]
        if !tool.isEmpty { parts.append(tool) }
        if !status.isEmpty { parts.append(String(status.prefix(80))) }
        parts.append(clock)
        return parts.joined(separator: " · ")
    }

    static func jsonString(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let s = String(data: data, encoding: .utf8) else { return "{}" }
        return s
    }

    /// Recover the sub agent's name from the PERSISTED tool_result for this delegation.
    static func persistedAgentName(toolUseId: String, sessionId: String) async -> String? {
        let raws = await ChatStore.shared.loadMessages(sessionId: sessionId)
        for raw in raws where raw.role == .user {
            for part in raw.parts {
                guard case .toolResult(let tr) = part, tr.toolUseId == toolUseId else { continue }
                guard let obj = parseDelegateResult(tr.output),
                      let name = obj["agent"] as? String,
                      !name.isEmpty else { continue }
                return name
            }
        }
        return nil
    }

    /// Parsed `delegate_task` result for the parent block's completed rendering and the history entry point
    /// (block content is the JSON).
    nonisolated static func parseDelegateResult(_ content: String) -> [String: Any]? {
        guard content.hasPrefix("{"), let data = content.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    /// System-prompt preamble for a helper vm - replaces the SOUL identity section.
    var helperIdentitySection: String {
        guard let cfg = helperConfig else { return "" }
        return """
        You are running as a helper (sub-agent) inside an app called Psyche, on an iOS device with a fully functional iSH Linux shell (Alpine Linux, aarch64). This is the calling environment, not your identity — keep your own model identity unchanged.
        A parent agent delegated ONE focused task to you: "\(cfg.title)". You cannot see the parent conversation and it cannot see yours; everything you need is in the task text. Work the task to completion using your tools, then finish with a single clear final answer — that final message is returned verbatim to the parent agent as the result, and it is the ONLY thing the parent receives. So the final message must contain the complete deliverable itself: the full report, document, list, code or answer the task asked for, in full — never a summary of what you did, a pointer to a file you wrote, or "see above". If you produced a file, paste its full content into the final message as well. Do not ask the parent or the user questions; make reasonable assumptions and state them. Do not restate the task or add meta-commentary.
        Browser: the browser is shared with the parent and with other agents. You may only use your own tabs (up to \(BrowserTabPool.agentTabQuota)); list_tabs shows just yours. To open a page, navigate (a tab of yours is picked or created) or use new_tab; never guess tab ids you did not receive, and reuse your tabs by navigating them instead of opening more.
        You have at most \(cfg.maxTurns) tool rounds; on the last one tools are withdrawn and you are asked to write the deliverable from what you have, so start writing before you run out. If the task genuinely exceeds what you can do at your capability level, end your final message with a line `[ESCALATE] <one-line reason>` so the parent can rerun it on a stronger model.
        \(Self.subAgentInstructionsSection(cfg.subAgentInstructions))
        """
    }

    /// The user's standing instructions for the sub agent running this task.
    static func subAgentInstructionsSection(_ instructions: String) -> String {
        let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return """

        --- Sub agent instructions (set by the user) ---
        \(trimmed)
        """
    }
}

extension AIChatViewModel {
    /// Start a delegation that had been waiting for a slot.
    @discardableResult
    func executeDelegateTaskQueued(args: [String: Any], toolUseId: String) async -> Bool {
        if let childId = args["__resume_child"] as? String {
            let failure = await resumeInterruptedHelper(childSessionId: childId)
            if let failure {
                logger.warning("[subagent_task] queued resume failed — \(failure)")
            }
            return failure == nil
        }
        guard let (msgIdx, blockIdx) = blockIndices(forToolUseId: toolUseId) else {
            logger.warning("[subagent_task] queued start abandoned — block \(toolUseId.prefix(12)) is gone")
            return false
        }
        var args = args
        args[Self.queuedReentryKey] = true
        let r = await executeDelegateTask(args: args, toolUseId: toolUseId,
                                          msgIdx: msgIdx, blockIdx: blockIdx)
        return r.success
    }

    /// Current position of a tool block, looked up by its stable id.
    func blockIndices(forToolUseId toolUseId: String) -> (Int, Int)? {
        for (m, msg) in messages.enumerated() where msg.role == .assistant {
            if let b = msg.blocks.firstIndex(where: { $0.toolUseId == toolUseId }) {
                return (m, b)
            }
        }
        return nil
    }
}

// MARK: - Resuming an interrupted run  [T-sub-agents-resume]

extension AIChatViewModel {

    /// Prefix injected before a resumed child's next turn.
    static let helperResumeNotice = """
    [This run was interrupted and has been resumed. The tool results above are still valid, but all live state is gone: browser tabs are closed, shell processes have ended, and anything unsaved is lost. Files in the workspace are still there. Continue from what the transcript already establishes — reopen pages or re-run commands when you need them, and do not assume anything is still open.]
    """

    /// Restart an interrupted sub agent from its own transcript, reporting back into the same parent block.
    func executeResumeAgents(args: [String: Any]) async -> (output: String, success: Bool) {
        guard let sid = sessionId else {
            return (Self.jsonString(["ok": false, "error": "no_session"]), false)
        }
        var targets: [String] = []
        if let one = (args["child_session_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !one.isEmpty {
            targets = [one]
        } else {
            targets = Self.interruptedChildIds(in: self)
        }
        guard !targets.isEmpty else {
            return (Self.jsonString([
                "ok": true, "resumed": 0,
                "detail": "No interrupted sub agents in this conversation.",
            ]), true)
        }
        var ok: [String] = []
        var failed: [[String: Any]] = []
        for childId in targets {
            if let why = await resumeInterruptedHelper(childSessionId: childId) {
                failed.append(["child_session_id": childId, "reason": why])
            } else {
                ok.append(childId)
            }
        }
        logger.info("[subagent_task] RESUME action requested=\(targets.count) started=\(ok.count) failed=\(failed.count)")
        return (Self.jsonString([
            "ok": !ok.isEmpty,
            "resumed": ok.count,
            "child_session_ids": ok,
            "failed": failed.isEmpty ? NSNull() : failed,
            "detail": ok.isEmpty
                ? "None could be resumed."
                : "\(ok.count) sub agent(s) restarted; each reports back as a new message when it finishes. Do not re-delegate them.",
        ]), !ok.isEmpty)
    }

    /// Child session ids of this conversation's interrupted sub agents: their block still holds a "running"
    /// payload but no job backs it.
    func markLostQueuedDelegations() {
        let registry = AgentJobRegistry.shared
        var lost = 0
        for msg in messages where msg.role == .assistant {
            for block in msg.blocks {
                guard case .delegateTool = block.kind, !block.helperQueueLost,
                      !HelperBlockInfo.isControlOnly(block),
                      let obj = AIChatViewModel.parseDelegateResult(block.content),
                      (obj["status"] as? String) == "queued",
                      let tid = block.toolUseId,
                      !registry.isQueued(toolUseId: tid) else { continue }
                block.helperQueueLost = true
                lost += 1
            }
        }
        if lost > 0 {
            logger.warning("[subagent_task] \(lost) queued delegation(s) lost with the previous process — flagged as never started")
        }
    }

    static func interruptedChildIds(in vm: AIChatViewModel) -> [String] {
        var out: [String] = []
        for msg in vm.messages {
            for b in msg.blocks {
                guard case .delegateTool = b.kind,
                      let obj = AIChatViewModel.parseDelegateResult(b.content),
                      (obj["status"] as? String) == "running",
                      let child = obj["child_session_id"] as? String else { continue }
                let alive = AgentJobRegistry.shared.list().contains {
                    $0.runSessionId == child && ($0.state == .running || $0.state == .pending)
                }
                if !alive, !out.contains(child) { out.append(child) }
            }
        }
        return out
    }

    @discardableResult
    func resumeInterruptedHelper(childSessionId childId: String) async -> String? {
        guard !isHelper else { return "a sub agent cannot resume another" }
        guard let parentSid = sessionId else { return "no session" }
        guard await ChatStore.shared.sessionExists(id: childId) else {
            return "that sub agent's session no longer exists"
        }
        let registry = AgentJobRegistry.shared
        if registry.list().contains(where: { $0.runSessionId == childId
            && ($0.state == .running || $0.state == .pending) }) {
            return nil
        }

        guard let childSession = await ChatStore.shared.getSession(childId),
              let toolUseId = childSession.parentToolUseId,
              childSession.parentSessionId == parentSid else {
            return "that sub agent is not part of this conversation"
        }
        var parentBlock: AssistantBlock?
        for msg in messages {
            if let b = msg.blocks.first(where: { $0.toolUseId == toolUseId }) {
                parentBlock = b
                break
            }
        }
        var payload: [String: Any]?
        if let parentBlock {
            payload = AIChatViewModel.parseDelegateResult(parentBlock.content)
        }
        var title = AppLocalized("Agent")
        if let t = payload?["title"] as? String, !t.isEmpty {
            title = t
        } else if let t = childSession.title, !t.isEmpty {
            title = t
        }
        var agentName = payload?["agent"] as? String
        if agentName?.isEmpty ?? true {
            agentName = await Self.persistedAgentName(toolUseId: toolUseId, sessionId: parentSid)
        }
        let roster = SubAgentStore.shared.subAgents
        var subAgent = roster.first { $0.isBuiltIn } ?? SubAgentDefinition.makeBuiltIn()
        var namedAgentMissing: String?
        if let agentName, !agentName.isEmpty {
            if let named = roster.first(where: { $0.name == agentName }) {
                subAgent = named
            } else {
                namedAgentMissing = agentName
                logger.warning("[subagent_task] RESUME agent \"\(agentName)\" no longer exists — falling back to the built-in")
            }
        }

        guard let resolution = SubAgentModelResolver.resolve(subAgent: subAgent, parent: self) else {
            return "no model is configured to run it on"
        }

        guard registry.canStartChildJob(parent: parentSid, excludingReservation: toolUseId) else {
            let args: [String: Any] = ["__resume_child": childId, "tool_title": title]
            guard registry.enqueueDelegation(.init(parentSessionId: parentSid, args: args, toolUseId: toolUseId)) else {
                return "this conversation already has \(AgentJobRegistry.maxChildJobsPerParent) sub agents running and \(AgentJobRegistry.maxQueuedDelegationsPerParent) queued; it was NOT queued - resume it again once some finish"
            }
            writeParentBlock(toolUseId: toolUseId,
                             content: Self.jsonString([
                                "ok": true, "status": "queued",
                                "detail": "All \(AgentJobRegistry.maxChildJobsPerParent) sub agent slots of this conversation are busy; this resume is queued and starts when one frees.",
                             ]),
                             status: .running)
            return nil
        }
        registry.reserveChildStart(key: toolUseId, parent: parentSid)
        defer { registry.releaseChildStart(key: toolUseId) }

        let (child, fresh) = ViewModelCache.shared.getOrCreate(for: childId, kind: .child)
        if fresh || child.messages.isEmpty { await child.loadSession() }
        child.sessionSource = sessionSource
        child.memoryEnabled = false
        child.suppressGeneralCompletionNotification = true
        child.browserTabPool = browserTabPool

        let job = registry.register(title: title, origin: .tool, trigger: .immediate,
                                    target: .childOfCurrent(parentSessionId: parentSid,
                                                            parentToolUseId: toolUseId),
                                    prompt: nil, then: .followUpParent(template: nil))
        job.modelOrigin = resolution.origin.rawValue
        job.subAgentName = subAgent.name
        job.modelIdentity = HelperModelIdentity.make(resolution: resolution)
        job.wasResumed = true

        child.helperConfig = HelperConfig(parentSessionId: parentSid,
                                          parentToolUseId: toolUseId,
                                          jobId: job.id,
                                          maxTurns: Self.helperMaxTurns,
                                          title: title,
                                          modelOrigin: resolution.origin,
                                          subAgentId: subAgent.id,
                                          subAgentName: subAgent.name,
                                          subAgentInstructions: subAgent.instructions)
        ProviderConfigStore.shared.setBinding(
            SessionModelBinding(sessionId: childId, primarySource: resolution.source), for: childId)
        Self.seedChildThinkingLevel(childId: childId, parentSessionId: parentSid,
                                    resolution: resolution, subAgent: subAgent)

        for msg in messages where msg.role == .assistant {
            if let block = msg.blocks.first(where: { $0.toolUseId == toolUseId }) {
                block.helperChildSessionId = childId
                block.helperModel = job.modelIdentity
                if block.toolSummary?.isEmpty ?? true { block.toolSummary = title }
                break
            }
        }

        child.helperStoppedForTimeout = false   // [T-subagent-timeout-reason] fresh run
        let outcome = child.submitProgrammaticPrompt(Self.helperResumeNotice,
                                                     origin: .job(jobId: job.id), silent: true)
        guard outcome == .sent else {
            job.then = AgentJobThen.none
            registry.finish(job.id, state: .failed, result: nil)
            return "the sub agent session did not restart (\(String(describing: outcome)))"
        }
        registry.markRunning(job.id, sessionId: childId)
        registry.releaseChildStart(key: toolUseId)   // [T-limits-per-parent] counted as running now
        SubAgentTerminationStore.shared.begin(sessionId: childId, jobId: job.id, parentSessionId: parentSid)
        for msg in messages where msg.role == .assistant {
            if let block = msg.blocks.first(where: { $0.toolUseId == toolUseId }) {
                block.helperAgentName = subAgent.name
                break
            }
        }
        if let missing = namedAgentMissing {
            transientNotice = String(format: AppLocalized("Sub agent \"%@\" no longer exists — resumed with the built-in agent"), missing)
        }
        logger.info("[subagent_task] RESUME job=\(job.id.prefix(8)) child=\(childId.prefix(8)) parent=\(parentSid.prefix(8)) agent=\(subAgent.name) recovered=\(agentName ?? "nil")")

        _ = startBackgroundHelper(job: job, child: child, childId: childId,
                                  toolUseId: toolUseId, resolution: resolution,
                                  modelOrigin: resolution.origin,
                                  minutes: Self.helperDefaultMinutes, title: title,
                                  startedAt: Date(), msgIdx: 0, blockIdx: 0, converted: false)
        return nil
    }
}
