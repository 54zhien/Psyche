import Foundation

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Context Compaction

extension AIChatViewModel {

    // MARK: - Context Compaction

    /// Before the first provider response, the prompt estimate has no local calibration.
    func canTryFirstRequest(for model: LLMModel) -> Bool {
        guard !sentPastExtrapolatedLimitThisLoop, cachedLatestMarker == nil,
              agentHistory.count <= 1, agentHistory.first?.role != .assistant,
              !resolvedContextWindow(for: model).isUserCap else { return false }
        return true
    }

    /// Check context usage against the model's policy thresholds.
    func checkContextBeforeSend(site: String = "pre-send") -> ContextPolicy.CheckResult {
        guard let entry = resolveCurrentEntry() else { return .ok }
        let resolved = resolvedContextWindow(for: entry.model)
        let contextWindow = resolved.window
        guard contextWindow > 0 else { return .ok }

        let policy = ContextPolicy(contextWindow: contextWindow, isUserCap: resolved.isUserCap)
        ensureContextFixedTokens()
        let m = contextMeasurement()
        let measured = m.measured
        let result = policy.check(estimatedTokens: measured, contextWindow: contextWindow)
        let inputBoundary = ContextPolicy.lastResortInputBoundary(
            window: contextWindow, maxOutput: entry.model.maxOutputTokens ?? contextProviderMaxOutput
        )
        if result == .exhausted, max(measured, m.history + m.fixed) < inputBoundary {
            logger.info("[CtxMeter] advisory limit reached site=\(site) model=\(entry.model.id) measured=\(measured) inputBoundary=\(inputBoundary) - rechecking outbound request")
            return .ok
        }
        if result != .ok, canTryFirstRequest(for: entry.model) {
            logger.info("[CtxMeter] first-request overflow site=\(site) model=\(entry.model.id) history=\(m.history) fixed=\(m.fixed) window=\(contextWindow) boundary=\(inputBoundary) → \(String(describing: result)) - sending once for the provider to decide")
            return .ok
        }
        logger.info("[CtxMeter] decide site=\(site) model=\(entry.model.id) history=\(m.history) fixed=\(m.fixed) ratio=\(String(format: "%.3f", m.ratio))(\(m.source)) echo=\(self.contextEchoesReasoning) measured=\(measured) threshold=\(policy.compactThreshold) window=\(contextWindow) userCap=\(resolved.isUserCap) → \(String(describing: result))")
        let markerInfo: String
        if let m = cachedLatestMarker {
            let ageSec = Int(Date().timeIntervalSince(m.createdAt))
            markerInfo = "marker=\(m.id.prefix(8)) ageSec=\(ageSec) summaryChars=\(m.summary.count)"
        } else {
            markerInfo = "marker=nil"
        }
        logger.verbose("[CompactDiag] checkContextBeforeSend: model=\(entry.model) window=\(contextWindow) userCap=\(resolved.isUserCap) measured=\(measured) fixed=\(self.contextFixedTokens) ratio=\(String(format: "%.2f", self.contextCalibrationRatio())) compactThreshold=\(policy.compactThreshold) offloadThreshold=\(policy.offloadThreshold) exhaustedOnly=\(policy.exhaustedOnly) → \(String(describing: result)) | \(markerInfo) | agentHistory.count=\(self.agentHistory.count)")
        return result
    }

    // MARK: - Outbound context measurement [T-ctx-measure-outbound]

    /// The model the next request is judged for - the same resolution the send path and the capacity check
    /// use.
    func currentContextModelId() -> String? { resolveCurrentEntry()?.model.id }

    /// Calibration ratio for `modelId` (default: the current model).
    func contextCalibrationRatio(for modelId: String? = nil) -> Double {
        ContextSizeMeter.ratio(for: modelId ?? currentContextModelId(),
                               known: contextCalibrationRatios, lastLearned: lastLearnedCalibration)
    }

    /// Estimated size of the next request: the compaction-aware outbound history plus system prompt and
    /// tool schemas, scaled by the calibration ratio for the model that will serve it.
    func measureOutboundContextTokens(ratio: Double? = nil) -> Int {
        contextMeasurement(ratio: ratio).measured
    }

    /// The measurement with its parts, for the [CtxMeter] logs.
    struct ContextMeasurement {
        let history: Int, fixed: Int, ratio: Double, source: String, measured: Int
    }
    func contextMeasurement(ratio override: Double? = nil) -> ContextMeasurement {
        let history = ContextSizeMeter.estimateTokens(effectiveAgentHistoryUncounted(),
                                                      includeReasoning: contextEchoesReasoning)
        let model = currentContextModelId()
        let ratio = override ?? contextCalibrationRatio(for: model)
        let source = override != nil ? "forced"
            : ContextSizeMeter.ratioSource(for: model, known: contextCalibrationRatios, lastLearned: lastLearnedCalibration)
        return ContextMeasurement(history: history, fixed: contextFixedTokens, ratio: ratio, source: source,
                                  measured: ContextSizeMeter.calibrated(history + contextFixedTokens, ratio: ratio))
    }

    /// Record the estimate of the request being dispatched, so the provider's count for it can calibrate
    /// the meter.
    @discardableResult
    func recordContextDispatch(history: [AgentMessage], model: LLMModel) -> Int {
        let modelId = model.id
        lastDispatchEstimate = ContextSizeMeter.estimateTokens(history, includeReasoning: contextEchoesReasoning)
            + contextFixedTokens
        lastDispatchModelId = modelId
        lastDispatchWindow = resolvedContextWindow(for: model).window
        lastDispatchRatio = contextCalibrationRatio(for: modelId)
        lastDispatchPredicted = ContextSizeMeter.calibrated(lastDispatchEstimate, ratio: lastDispatchRatio)
        return lastDispatchPredicted
    }

    /// Fold in the provider's count for the request recorded by `recordContextDispatch`, for the model that
    /// actually served it (a group fallback may have switched).
    @discardableResult
    func calibrateContextSize(reportedTokens: Int, servedModelId: String?) -> Bool {
        guard let sample = ContextSizeMeter.calibrationRatio(reported: reportedTokens,
                                                             estimated: lastDispatchEstimate) else { return false }
        let own = servedModelId.flatMap { contextCalibrationRatios[$0] }
        let updated = ContextSizeMeter.smoothed(previous: own, sample: sample)
        if let servedModelId { contextCalibrationRatios[servedModelId] = updated }
        lastLearnedCalibration = updated
        let err = lastDispatchPredicted > 0
            ? Double(lastDispatchPredicted - reportedTokens) / Double(reportedTokens) * 100 : 0
        logger.info("[CtxMeter] actual model=\(servedModelId ?? "?") predicted=\(self.lastDispatchPredicted) reported=\(reportedTokens) err=\(String(format: "%+.1f", err))% estimate=\(self.lastDispatchEstimate) sample=\(String(format: "%.3f", sample)) ratio=\(String(format: "%.3f", self.lastDispatchRatio))→\(String(format: "%.3f", updated))\(own == nil ? " (first own sample)" : "")")
        return true
    }

    /// A provider rejected the request as too long.
    @discardableResult
    func noteContextOverflow(errorText: String, modelId: String?) -> Bool {
        guard ContextSizeMeter.isContextOverflow(errorText) else { return false }
        let model = modelId ?? lastDispatchModelId ?? currentContextModelId()
        let window = lastDispatchWindow > 0
            ? lastDispatchWindow
            : (resolveCurrentEntry().map { resolvedContextWindow(for: $0.model).window } ?? 0)
        let current = contextCalibrationRatio(for: model)
        let requested = ContextSizeMeter.requestedTokens(inOverflowMessage: errorText)
        let raised = ContextSizeMeter.ratioAfterOverflow(current: current, estimated: lastDispatchEstimate,
                                                         requested: requested, window: window)
        if let model { contextCalibrationRatios[model] = raised }
        lastLearnedCalibration = raised
        sentPastExtrapolatedLimitThisLoop = true
        logger.warning("[CtxMeter] rejected predicted=\(self.lastDispatchPredicted) — provider rejected the request as too long — calibration model=\(model ?? "?") \(String(format: "%.2f", current)) → \(String(format: "%.2f", raised)) (estimated=\(self.lastDispatchEstimate) statedTokens=\(requested.map(String.init) ?? "none") window=\(window)); the next attempt will compact")
        publishMeasuredContextUsage()
        return true
    }

    /// Re-derive calibration from the loaded transcript: for each model, the newest turn that recorded BOTH
    /// its report and our estimate of the same request.
    @discardableResult
    func seedContextCalibration() -> Bool {
        let learned: ContextSizeMeter.CalibrationState? = sessionId != nil && calibrationSessionId == sessionId
            ? .init(ratios: contextCalibrationRatios, lastLearned: lastLearnedCalibration, fixedTokens: contextFixedTokens)
            : nil
        let samples = messages.compactMap { msg -> ContextSizeMeter.CalibrationSample? in
            guard msg.role == .assistant, let usage = msg.usage else { return nil }
            return .init(reported: usage.latestContextTokens, estimated: usage.estimatedRequestTokens,
                         fixedTokens: usage.estimatedFixedTokens, modelId: usage.calibrationModelId,
                         estimatorVersion: usage.estimatorVersion > 0 ? usage.estimatorVersion : nil)
        }
        let seeded = ContextSizeMeter.replayCalibration(samples)
        let state = learned.map { seeded.carryingOver($0) } ?? seeded
        contextCalibrationRatios = state.ratios
        lastLearnedCalibration = state.lastLearned
        contextFixedTokens = state.fixedTokens
        lastDispatchEstimate = 0
        lastDispatchModelId = nil
        lastDispatchWindow = 0
        if calibrationSessionId != sessionId { sentPastExtrapolatedLimitThisLoop = false }
        calibrationSessionId = sessionId
        logger.info("[CtxMeter] seed session=\(self.sessionId?.prefix(8) ?? "nil") samples=\(seeded.samples) keptInMemory=\(learned?.ratios.count ?? 0) ratios=\(state.ratios.map { "\($0.key)=\(String(format: "%.3f", $0.value))" }.sorted().joined(separator: ","))")
        return seeded.samples > 0
    }

    /// Trim a compaction's warm-up turns so the request fits under the compact line.
    func trimWarmUpToFit(_ warmUp: [AgentMessage], rest: [AgentMessage], summaryText: String) -> (kept: [AgentMessage], decided: Bool) {
        guard !warmUp.isEmpty else { return (warmUp, true) }
        guard let entry = resolveCurrentEntry() else { return (warmUp, false) }
        let resolved = resolvedContextWindow(for: entry.model)
        guard resolved.window > 0, contextFixedTokens > 0 else { return (warmUp, false) }
        let policy = ContextPolicy(contextWindow: resolved.window, isUserCap: resolved.isUserCap)
        let line = policy.compactThreshold > 0 ? policy.compactThreshold : resolved.window
        let budget = Int(Double(line) / contextCalibrationRatio(for: entry.model.id)) - contextFixedTokens
        let echo = contextEchoesReasoning
        let restTokens = ContextSizeMeter.estimateTokens(rest, includeReasoning: echo) + ContextSizeMeter.estimateTokens(summaryText)
        guard ContextSizeMeter.estimateTokens(warmUp, includeReasoning: echo) + restTokens >= budget else { return (warmUp, true) }

        let drop = ContextSizeMeter.warmUpDrop(
            sizes: warmUp.map { ContextSizeMeter.estimateTokens(message: $0, includeReasoning: echo) },
            startsTurn: warmUp.map { m in
                m.role == .user && !m.parts.contains { if case .toolResult = $0 { return true }; return false }
            },
            restTokens: restTokens, budget: budget)
        logger.info("[CtxMeter] warmup trimmed to fit: kept \(warmUp.count - drop)/\(warmUp.count) message(s) (budget=\(budget) raw tokens)")
        return (Array(warmUp.dropFirst(drop)), true)
    }

    /// Compaction can do no more for this request (budget spent, no progress, or no anchor).
    func settleWithoutCompacting() -> (step: ContextPolicy.InLoopStep, measurement: ContextMeasurement) {
        let m = contextMeasurement()
        let model = resolveCurrentEntry()?.model
        let window = model.map { resolvedContextWindow(for: $0).window } ?? 0
        let inputBoundary = ContextPolicy.lastResortInputBoundary(
            window: window, maxOutput: model?.maxOutputTokens ?? contextProviderMaxOutput
        )
        let step = ContextPolicy.inLoopStep(verdict: .needsCompact, measured: m.measured, rawTokens: m.history + m.fixed,
                                            window: inputBoundary, canCompact: false, ratio: m.ratio,
                                            uncalibratedSendUsed: sentPastExtrapolatedLimitThisLoop)
        return (step, m)
    }

    // MARK: - Trim ladder wiring [T-ctx-trim-ladder]

    /// The policy and window of the model that will serve the next request.
    func currentContextPolicy() -> (policy: ContextPolicy, window: Int)? {
        guard let entry = resolveCurrentEntry() else { return nil }
        let resolved = resolvedContextWindow(for: entry.model)
        guard resolved.window > 0 else { return nil }
        return (ContextPolicy(contextWindow: resolved.window, isUserCap: resolved.isUserCap), resolved.window)
    }

    /// False for the exhausted-only tiers (windows under 64K), where a model summary never runs
    /// automatically and the ladder may collapse at once.
    func contextPolicyAllowsAutoCompact() -> Bool {
        guard let policy = currentContextPolicy()?.policy else { return false }
        return !policy.exhaustedOnly && policy.compactThreshold > 0
    }

    /// Watermarks for the live model, in measured tokens; nil when the window is unknown.
    func currentWatermarks() -> ContextTrimPlanner.Watermarks? {
        guard let entry = resolveCurrentEntry() else { return nil }
        let window = resolvedContextWindow(for: entry.model).window
        guard window > 0 else { return nil }
        ensureContextFixedTokens()
        let fixed = ContextTrimPlanner.calibratedFixed(contextFixedTokens, ratio: contextCalibrationRatio(for: entry.model.id))
        let maxOutput = min(Self.globalMaxTokensCeiling, entry.model.maxOutputTokens ?? contextProviderMaxOutput)
        return ContextTrimPlanner.watermarks(window: window, fixed: fixed, maxOutput: maxOutput)
    }

    /// Measured size of a history, with the ratio, the echo flag and the fixed share captured once so every
    /// candidate of one plan is judged alike.
    func trimMeasure() -> ([AgentMessage]) -> Int {
        let ratio = contextCalibrationRatio()
        let echo = contextEchoesReasoning
        let fixed = contextFixedTokens
        return { ContextSizeMeter.calibrated(ContextSizeMeter.estimateTokens($0, includeReasoning: echo) + fixed, ratio: ratio) }
    }

    /// Disk writer for the planner: the existing offload store, with the path remembered per tool call so a
    /// re-applied plan writes nothing.
    func trimOffloader() -> ContextTrimPlanner.Offloader {
        { [self] content, toolId, toolName in
            let key = "\(sessionId ?? "unknown")|\(toolName)|\(toolId)"
            if let known = trimOffloadPaths[key] { return known }
            let path = offloadContextContent(content, toolId: toolId, toolName: toolName)
            guard !path.isEmpty else { return nil }
            trimOffloadPaths[key] = path
            return path
        }
    }

    /// The frozen trim applied to a compacted history.
    func applyFrozenTrim(_ compacted: [AgentMessage]) -> [AgentMessage] {
        guard let state = trimState else { return compacted }
        guard trimStateSessionId == sessionId, trimStateMarkerId == cachedLatestMarker?.id,
              let applied = ContextTrimPlanner.apply(compacted, state: state, offloader: trimOffloader()) else {
            logger.info("[ctx-trim] frozen plan no longer matches the history - dropped, will re-plan")
            trimState = nil
            trimReplanPending = true
            return compacted
        }
        return applied
    }

    /// Re-plans the trim when the frozen one no longer keeps the request under the trigger (or after a
    /// compaction, or always on a tight window), down to the target watermark.
    @discardableResult
    func replanTrim(site: String, allowCollapse: Bool) -> ContextTrimPlanner.Result? {
        guard let wm = currentWatermarks() else { return nil }
        if trimState != nil, !ContextTrimPlanner.planFitsWindow(planWindow: trimStateWindow, window: wm.window) {
            logger.info("[ctx-trim] the frozen plan was made for a \(self.trimStateWindow ?? 0) window, now \(wm.window) - dropped, will re-plan")
            trimState = nil
            trimCollapseUnlock = nil
            trimReplanPending = true
        }
        let compacted = compactedAgentHistory()
        let measure = trimMeasure()
        let size = measure(applyFrozenTrim(compacted))
        let policyLine = currentContextPolicy().flatMap { $0.policy.compactThreshold > 0 ? $0.policy.compactThreshold : nil }
        let trigger = ContextTrimPlanner.trigger(policyLine: policyLine, watermarks: wm)
        let tight = wm.mode != .normal
        lastTrimPlanEscalates = false
        if !tight, !trimReplanPending, size <= trigger { return nil }
        trimReplanPending = false
        if !tight, size <= wm.target { return nil }
        let collapse = ContextTrimPlanner.collapseAllowed(requested: allowCollapse, tight: tight, unlock: trimCollapseUnlock,
                                                          sessionId: sessionId, markerId: cachedLatestMarker?.id)
        if collapse { trimCollapseUnlock = .init(sessionId: sessionId, markerId: cachedLatestMarker?.id) }
        let options = ContextTrimPlanner.Options(stripReasoning: contextEchoesReasoning,
                                                 reasoningFloor: tight ? 0 : 1,
                                                 keepRecentIterations: tight ? 1 : 3,
                                                 allowCollapse: collapse)
        let result = ContextTrimPlanner.plan(compacted, target: wm.target, options: options,
                                             measure: measure, offloader: trimOffloader())
        trimState = result.state.isEmpty ? nil : result.state
        trimStateSessionId = sessionId
        trimStateMarkerId = cachedLatestMarker?.id
        trimStateWindow = wm.window
        lastTrimPlanEscalates = !collapse && ContextTrimPlanner.shouldEscalate(after: result.after, target: wm.target, trigger: trigger)
        logger.info("[ctx-trim] site=\(site) mode=\(wm.mode.rawValue) window=\(wm.window) fixed=\(wm.fixed) hard=\(wm.hard) trigger=\(trigger) target=\(wm.target) current=\(size) before=\(result.before) after=\(result.after) steps=[\(result.steps.joined(separator: ", "))] collapse=\(options.allowCollapse) reached=\(result.reachedTarget) echo=\(options.stripReasoning) state=\(result.state)")
        return result
    }

    /// Estimated raw tokens an in-loop compaction would remove from the request now (negative when the
    /// summary costs more than it frees), without a model call.
    static func simulatedSummaryGain(history: [AgentMessage], current: CompactMarker?,
                                     warmUpDrop: [String: Int], summaryTokens: Int) -> Int? {
        guard let anchorId = history.last?.dbMessageId else { return nil }
        let helpers = EffectiveHistoryHelpers(
            walkBack: { walkBackUserTurnsBounded(in: history, anchorIdx: $0, maxUserTextTurns: $1, maxMessages: $2) },
            nthFromLastUserText: { indexOfNthFromLastUserText($0, upToIncluding: history.count - 1, in: history) },
            trimWarmUp: { warmUp, _, _ in (warmUp, true) })
        let simulated = CompactMarker(id: "simulated", sessionId: current?.sessionId ?? "",
                                      summary: String(repeating: "\u{6458}", count: summaryTokens),
                                      firstKeptSortOrder: 0, compactedCount: 0, createdAt: Date(timeIntervalSince1970: 0),
                                      uiBoundarySortOrder: nil, boundaryMessageId: nil, firstKeptMessageId: nil,
                                      lastCompactedMessageId: anchorId, version: 2)
        var dropNow = warmUpDrop, dropAfter: [String: Int] = [:]
        let now = effectiveHistory(history, marker: current, warmUpDrop: &dropNow, helpers: helpers)
        let after = effectiveHistory(history, marker: simulated, warmUpDrop: &dropAfter, helpers: helpers)
        return ContextSizeMeter.estimateTokens(now) - ContextSizeMeter.estimateTokens(after)
    }

    /// Whether a model summary would free less than half of what this request must lose to reach the target
    /// (see ContextTrimPlanner.summaryFreesLittle).
    func summaryWouldFreeLittle(measured: Int) -> Bool {
        guard let wm = currentWatermarks(),
              let raw = Self.simulatedSummaryGain(history: agentHistory, current: cachedLatestMarker,
                                                  warmUpDrop: warmUpDropByMarker,
                                                  summaryTokens: ContextTrimPlanner.simulatedSummaryTokens) else { return false }
        let gain = ContextSizeMeter.calibrated(raw, ratio: contextCalibrationRatio())
        let needed = measured - wm.target
        let little = ContextTrimPlanner.summaryFreesLittle(gain: gain, measured: measured, target: wm.target)
        logger.info("[ctx-trim] summary would free ~\(gain) of \(needed) needed - \(little ? "collapse first" : "compact")")
        return little
    }

    /// True when even the trimmed request would not fit under the hard watermark - by the calibrated size
    /// AND by the raw estimate.
    func trimmedOverHard() -> Bool {
        guard let wm = currentWatermarks() else { return false }
        let trimmed = effectiveAgentHistoryUncounted()
        let calibrated = trimMeasure()(trimmed)
        let raw = ContextSizeMeter.estimateTokens(trimmed, includeReasoning: contextEchoesReasoning) + contextFixedTokens
        return ContextTrimPlanner.isOverHard(calibrated: calibrated, raw: raw, hard: wm.hard)
    }

    /// Refresh the composer's context glow from the measurement.
    func publishMeasuredContextUsage() {
        ensureContextFixedTokens()
        let measured = measureOutboundContextTokens()
        guard measured > 0 else { return }
        publishContextUsage(liveContextTokens: measured)
    }

    /// Legacy compatibility - returns true if any intervention is needed before send.
    func needsCompactBeforeSend() -> Bool {
        checkContextBeforeSend() != .ok
    }

    /// The transient status rows a compaction attempt leaves behind ("Compacting conversation…",
    /// "Compaction failed: …", "Compaction cancelled.").
    func clearCompactStatusRows() {
        messages.removeAll { msg in
            msg.role == .systemInfo
                && msg.systemIcon == "arrow.down.right.and.arrow.up.left"
        }
    }

    /// Compact then send the pending message.
    func compactAndSend() {
        showCompactBeforeSendPrompt = false
        let text = pendingSendText ?? ""
        let atts = pendingSendAttachments
        let fromComposer = pendingSendIsFromComposer
        pendingSendText = nil
        pendingSendAttachments = []
        pendingSendIsFromComposer = false

        let pastePlanned = planPastedCards(for: text)
        let queuedPrompt = QueuedPrompt(text: text, attachments: atts,
                                        pastePlan: pastePlanned.plan)
        promptQueue.append(queuedPrompt)
        let chatMsg = ChatMessage(role: .user, content: text, isQueued: true)
        chatMsg.queuedPromptId = queuedPrompt.id
        chatMsg.inputAttachments = atts
        chatMsg.attachments = pastePlanned.metas
        messages.append(chatMsg)
        scrollToBottomSignal.send()

        let activeMessages = messages.filter {
            $0.role != .compactDivider && $0.role != .systemInfo && !$0.isCompactedHistory && !$0.isQueued
        }
        guard activeMessages.count > 1, let lastActive = activeMessages.last else {
            promptQueue.removeAll { $0.id == queuedPrompt.id }
            messages.removeAll { $0.queuedPromptId == queuedPrompt.id }
            attachments = atts
            skipCompactCheck = true
            if fromComposer {
                inputText = text
                send()
            } else {
                send(overrideText: text)
            }
            return
        }

        let target = lastActive
        startCompactTask(origin: .beforeSend) { [self] in
            await compactBefore(target.id)
            guard !Task.isCancelled else { return }
            self.schedulePostCompactDrain()
        }
    }

    /// Spawn the post-compact queue drain on `currentTask` so prompts enqueued DURING a compact actually
    /// run once it finishes.
    func schedulePostCompactDrain() {
        guard !promptQueue.isEmpty else { return }
        guard !postCompactDrainPending else { return }
        postCompactDrainPending = true
        logger.info("[Compact] scheduling post-compact drain — \(self.promptQueue.count) queued prompt(s)")
        currentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.postCompactDrainPending = false }
            self.isProcessing = true
            self.beginBackgroundProcessing()
            await self.drainQueuedPrompts()
            guard !Task.isCancelled else { return }
            self.isProcessing = false
            self.endBackgroundProcessing()
        }
    }

    /// Start a compaction as the session's tracked `compactTask`.
    @discardableResult
    func startCompactTask(
        origin: CompactOrigin,
        _ body: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        let task = Task { @MainActor [weak self] in
            await body()
            guard let self, self.compactTask == nil else { return }
            self.compactOrigin = nil
        }
        compactTask = task
        compactOrigin = origin
        return task
    }

    /// Cancel the compact-before-send prompt, restoring text to input.
    func cancelCompactBeforeSend() {
        showCompactBeforeSendPrompt = false
        if pendingSendIsFromComposer {
            inputText = pendingSendText ?? ""
            attachments = pendingSendAttachments
        }
        pendingSendText = nil
        pendingSendAttachments = []
        pendingSendIsFromComposer = false
    }

    /// Number of recent user-text turns kept verbatim as inference anchors when compactAll runs.
    static let compactKeepRecentUserTurns: Int = 3

    /// Phase 2.5 self-heal: when a marker's `lastCompactedMessageId` no longer resolves in rawMessages (id
    /// orphaned by a v1→v2 sync migration or by a row delete), recompute the anchor by createdAt.
    static func anchorByCreatedAt(in rawMessages: [RawMessage], markerCreatedAt: Date, historyDbIds: Set<String>) -> RawMessage? {
        rawMessages.last { raw in
            guard raw.createdAt < markerCreatedAt else { return false }
            return historyDbIds.isEmpty || historyDbIds.contains(raw.id)
        }
    }

    /// Locate a UI message whose source-sort-order range contains the given raw message's sortOrder.
    static func uiIndexForAnchorRaw(_ anchor: RawMessage, in uiMessages: [ChatMessage]) -> Int? {
        uiMessages.firstIndex { ui in
            guard let first = ui.sourceSortOrder else { return false }
            let last = ui.lastSourceSortOrder ?? first
            return anchor.sortOrder >= first && anchor.sortOrder <= last
        }
    }

    /// Build a healed v2 marker that preserves identity (`id`, `sessionId`, `summary`, `createdAt`,
    /// `compactedCount`) but swaps `lastCompactedMessageId` to the recomputed anchor and zeroes legacy
    /// fields.
    static func rewriteMarkerForHeal(_ marker: CompactMarker, newAnchor: RawMessage, lastRaw: RawMessage?) -> CompactMarker {
        let pastEnd = (lastRaw?.sortOrder ?? 0) + 1
        return CompactMarker(
            id: marker.id,
            sessionId: marker.sessionId,
            summary: marker.summary,
            firstKeptSortOrder: pastEnd,
            compactedCount: marker.compactedCount,
            createdAt: marker.createdAt,
            uiBoundarySortOrder: pastEnd,
            boundaryMessageId: nil,
            firstKeptMessageId: nil,
            lastCompactedMessageId: newAnchor.id,
            version: 2
        )
    }

    /// Compact all active history.
    func compactAll() {
        guard !isProcessing else {
            appendSystemInfo("Cannot compact while processing.", icon: "arrow.down.right.and.arrow.up.left")
            return
        }
        let activeMessages = messages.filter {
            $0.role != .compactDivider && $0.role != .systemInfo && !$0.isCompactedHistory
        }
        guard activeMessages.count > 1 else {
            appendSystemInfo("Not enough messages to compact.", icon: "arrow.down.right.and.arrow.up.left")
            return
        }
        guard let lastActive = activeMessages.last else { return }
        startCompactTask(origin: .slashCommand) { [self] in
            await compactBefore(lastActive.id, includesBoundary: false)
        }
    }

    /// Prefixes of user-role text the app writes on its own: the persona / context reminders and a finished
    /// sub agent's callback.
    static let syntheticUserTextPrefixes = ["<system-reminder>", "<agent_callback"]

    /// Whether `msg` is something the user actually asked: a user message with a non-empty text part that
    /// is not one of the app's own notes.
    static func isRealUserText(_ msg: AgentMessage) -> Bool {
        guard msg.role == .user else { return false }
        return msg.parts.contains { part in
            guard case .text(let t) = part else { return false }
            let trimmed = t.drop { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }
            guard !trimmed.isEmpty else { return false }
            return !syntheticUserTextPrefixes.contains { trimmed.hasPrefix($0) }
        }
    }

    /// The last real user-text message at or before `endIdx`, or nil.
    static func lastRealUserTextIndex(in history: [AgentMessage], upToIncluding endIdx: Int) -> Int? {
        guard endIdx >= 0, endIdx < history.count else { return nil }
        return stride(from: endIdx, through: 0, by: -1).first { isRealUserText(history[$0]) }
    }

    /// Find the agentHistory index of the Nth-from-last user message that has visible text content (i.e. a
    /// user the user actually typed, not a tool_result-only synthetic row).
    func indexOfNthFromLastUserText(_ n: Int) -> Int? {
        indexOfNthFromLastUserText(n, upToIncluding: agentHistory.count - 1)
    }

    /// Variant that walks back from `upToIncluding` (an absolute agentHistory index) instead of the tail.
    func indexOfNthFromLastUserText(_ n: Int, upToIncluding endIdx: Int) -> Int? {
        Self.indexOfNthFromLastUserText(n, upToIncluding: endIdx, in: agentHistory)
    }

    /// The same walk on an explicit history (no view model state).
    static func indexOfNthFromLastUserText(_ n: Int, upToIncluding endIdx: Int, in agentHistory: [AgentMessage]) -> Int? {
        guard n > 0, endIdx >= 0, endIdx < agentHistory.count else { return nil }
        var seen = 0
        for i in stride(from: endIdx, through: 0, by: -1) {
            let msg = agentHistory[i]
            guard msg.role == .user else { continue }
            guard Self.isRealUserText(msg) else { continue }
            seen += 1
            if seen == n { return i }
        }
        return nil
    }

    /// Result of a bounded walk-back. `priorIdx` is the agentHistory index the caller should use as the
    /// start of preAnchor.
    struct WalkBackResult {
        let priorIdx: Int?
        let userTextTurnsFound: Int
        let messageCount: Int
        let stopReason: String
    }

    /// Walk back from `anchorIdx` toward 0, deciding only at user-message boundaries whether to include the
    /// next round.
    func walkBackUserTurnsBounded(
        anchorIdx: Int,
        maxUserTextTurns: Int,
        maxMessages: Int
    ) -> WalkBackResult {
        Self.walkBackUserTurnsBounded(in: agentHistory, anchorIdx: anchorIdx,
                                      maxUserTextTurns: maxUserTextTurns, maxMessages: maxMessages)
    }

    /// The same walk on an explicit history (no view model state).
    static func walkBackUserTurnsBounded(
        in agentHistory: [AgentMessage],
        anchorIdx: Int,
        maxUserTextTurns: Int,
        maxMessages: Int
    ) -> WalkBackResult {
        guard anchorIdx >= 0, anchorIdx < agentHistory.count else {
            return WalkBackResult(priorIdx: nil, userTextTurnsFound: 0, messageCount: 0, stopReason: "invalidAnchor")
        }
        var acceptedPriorIdx: Int? = nil
        var acceptedUserTextTurns = 0
        var acceptedMessageCount = 0

        for i in stride(from: anchorIdx, through: 0, by: -1) {
            let msg = agentHistory[i]
            guard msg.role == .user else { continue }
            let carriesToolResult = msg.parts.contains { part in
                if case .toolResult = part { return true }
                return false
            }
            if carriesToolResult { continue }
            let candidateMessageCount = anchorIdx - i + 1
            if candidateMessageCount > maxMessages {
                return WalkBackResult(
                    priorIdx: acceptedPriorIdx,
                    userTextTurnsFound: acceptedUserTextTurns,
                    messageCount: acceptedMessageCount,
                    stopReason: "messageCapWouldExceed"
                )
            }
            acceptedPriorIdx = i
            acceptedMessageCount = candidateMessageCount
            if Self.isRealUserText(msg) {
                acceptedUserTextTurns += 1
                if acceptedUserTextTurns >= maxUserTextTurns {
                    return WalkBackResult(
                        priorIdx: acceptedPriorIdx,
                        userTextTurnsFound: acceptedUserTextTurns,
                        messageCount: acceptedMessageCount,
                        stopReason: "userTextTargetMet"
                    )
                }
            }
        }
        return WalkBackResult(
            priorIdx: acceptedPriorIdx,
            userTextTurnsFound: acceptedUserTextTurns,
            messageCount: acceptedMessageCount,
            stopReason: "reachedStart"
        )
    }

    /// Wrap a compact summary in the `<context-summary>` envelope used both by the standalone
    /// `summaryAsAgentMessage` form (legacy) and by v2's inline injection into the next user message's
    /// content array.
    static func compactSummaryWrappedText(_ summary: String) -> String {
        """
        <context-summary>
        The following is a summary of the earlier conversation that was compacted to save context space.
        Treat it as background context only. The user's most recent message (below or in the next turn) takes precedence — if it changes the task, the goal, or any numbers/scope, follow the new instruction and do not resume the old plan from this summary. Do not re-run discovery (reading memory, scanning skills, re-reading files) unless the new instruction requires it.

        \(summary)
        </context-summary>
        """
    }

    /// [WP-6C] Wrap a Bot part handoff package in the `<bot-handoff>` envelope used when seeding a new
    /// main-thread part.
    static func botHandoffWrappedText(_ handoff: String) -> String {
        """
        <bot-handoff>
        The following is a handoff package from the previous part of this Bot's main thread. It contains a summary, recent messages, and pointers to earlier parts; earlier parts are saved in full and can be searched with `read_own_chat`. Treat it as background context only. The user's most recent message (below or in the next turn) takes precedence — if it changes the task, the goal, or any numbers/scope, follow the new instruction and do not resume the old plan from this handoff. Do not re-run discovery (reading memory, scanning skills, re-reading files) unless the new instruction requires it.

        \(handoff)
        </bot-handoff>
        """
    }

    /// UI counterpart to `indexOfNthFromLastUserText` - used by Phase 2.5 restore when the marker's lcmId
    /// is orphaned (DB rows the marker referenced have since been deleted / re-indexed by a sync
    /// migration).
    static func uiAnchorIndexForKeptTail(in messages: [ChatMessage], keepUserTurns n: Int) -> Int {
        guard n > 0, !messages.isEmpty else { return 0 }
        var seen = 0
        for i in stride(from: messages.count - 1, through: 0, by: -1) {
            let m = messages[i]
            guard m.role == .user, !m.content.isEmpty else { continue }
            seen += 1
            if seen == n { return i }
        }
        return 0
    }

    /// Compact all messages before the specified chat message.

    /// Revert the most recent compact for this session.
    @MainActor
    func revertCompact() async {
        guard let sessionId else { return }
        guard !isProcessing else {
            logger.info("[Compact] revert refused: session is processing")
            appendSystemInfo("Cannot revert compact while a response is in progress.", icon: "arrow.uturn.backward")
            return
        }
        guard !isCompacting else {
            logger.info("[Compact] revert refused: compaction in progress")
            appendSystemInfo("Cannot revert compact while compaction is in progress.", icon: "arrow.uturn.backward")
            return
        }
        guard let marker = cachedLatestMarker else {
            logger.info("[Compact] revert: no marker to revert")
            appendSystemInfo("Nothing to revert — no compact marker on this session.", icon: "arrow.uturn.backward")
            return
        }

        logger.info("[Compact] ━━━ REVERT ━━━ session=\(sessionId.prefix(8)) markerId=\(marker.id.prefix(8)) v=\(marker.version) lcmId=\(marker.lastCompactedMessageId?.prefix(8) ?? "nil")")

        let deleted = await ChatStore.shared.deleteCompactMarker(id: marker.id)
        guard deleted else {
            logger.error("[Compact] revert: deleteCompactMarker returned false (marker.id=\(marker.id.prefix(8)))")
            appendSystemInfo("Revert failed: marker not found in DB.", icon: "arrow.uturn.backward")
            return
        }

        let next = await ChatStore.shared.latestCompactMarker(sessionId: sessionId)
        self.cachedLatestMarker = next

        await loadSession()
        publishMeasuredContextUsage()
        logger.info("[CtxMeter] reverted marker=\(marker.id.prefix(8)) measured=\(self.measureOutboundContextTokens())")
        if let next {
            logger.info("[Compact] revert DONE: now showing previous marker id=\(next.id.prefix(8)) v=\(next.version)")
        } else {
            logger.info("[Compact] revert DONE: no remaining markers, full history active")
        }
    }

    @MainActor
    /// allowDuringProcessing: normally compaction is a user-initiated action that must not run mid-turn.
    func compactBefore(_ chatMessageId: UUID, includesBoundary: Bool = false,
                        allowDuringProcessing: Bool = false) async {
        guard allowDuringProcessing || !isProcessing else {
            logger.info("[Compact] Cannot compact while processing")
            appendSystemInfo("Cannot compact while processing.", icon: "arrow.down.right.and.arrow.up.left")
            return
        }
        guard !isCompacting else {
            logger.info("[Compact] Compaction already in progress")
            return
        }
        guard let sessionId else { return }
        Self.compactFailedEntryIds.removeAll()

        guard let boundaryIndex = messages.firstIndex(where: { $0.id == chatMessageId }) else { return }
        guard boundaryIndex > 0 else { return }
        let boundaryUIMsg = messages[boundaryIndex]

        let compactMeasuredBefore = measureOutboundContextTokens()
        logger.info("[Compact] ━━━ BEGIN compactBefore (Phase B id-first) ━━━")
        logger.info("[Compact] session=\(sessionId.prefix(8)) boundaryIndex=\(boundaryIndex) totalUIMessages=\(self.messages.count) totalHistory=\(self.agentHistory.count)")

        let toCompactUI = messages[0..<boundaryIndex].filter {
            $0.role != .compactDivider && $0.role != .systemInfo && !$0.isCompactedHistory
        }
        guard !toCompactUI.isEmpty else {
            logger.info("[Compact] No active UI messages before boundary — aborting")
            return
        }

        let allRaw = await ChatStore.shared.loadMessages(sessionId: sessionId)
        var firstKeptMessageId: String? = nil
        if let bso = boundaryUIMsg.sourceSortOrder,
           let rawMsg = allRaw.first(where: { $0.sortOrder == bso }) {
            firstKeptMessageId = rawMsg.id
        }

        if firstKeptMessageId == nil {
            if let lastMatching = agentHistory.last(where: { $0.dbMessageId != nil }) {
                firstKeptMessageId = lastMatching.dbMessageId
                logger.debug("[Compact] boundaryUIMsg.sourceSortOrder was nil (expected for in-session/in-loop boundaries) — using last agentHistory entry with dbMessageId=\(lastMatching.dbMessageId?.prefix(8) ?? "?")")
            }
        }

        let boundaryIdx: Int
        if let fkmId = firstKeptMessageId,
           let idx = agentHistory.firstIndex(where: { $0.dbMessageId == fkmId }) {
            boundaryIdx = idx
        } else if includesBoundary {
            boundaryIdx = agentHistory.count
            logger.info("[Compact] compactAll with no resolvable boundary — compacting full agentHistory (\(self.agentHistory.count) entries)")
        } else {
            logger.error("[Compact] firstKeptMessageId=\(firstKeptMessageId?.prefix(8) ?? "nil") not present in agentHistory (count=\(self.agentHistory.count))")
            appendSystemInfo("Cannot compact: boundary not in memory history.", icon: "arrow.down.right.and.arrow.up.left")
            return
        }

        let anchorIdx = boundaryIdx
        logger.info("[Compact] anchorIdx=\(anchorIdx) (caller-supplied message becomes the marker anchor; includesBoundary=\(includesBoundary) ignored in v2)")
        let endExclusive = anchorIdx + 1
        let fkmId: String = firstKeptMessageId ?? ""

        let startIdx = 0

        guard startIdx < endExclusive else {
            logger.info("[Compact] empty range — aborting (startIdx=\(startIdx) endExclusive=\(endExclusive))")
            return
        }

        logger.info("[Compact] range: startIdx=\(startIdx) endExclusive=\(endExclusive) historyCount=\(endExclusive - startIdx)")

        isCompacting = true
        let wasProcessingOnEntry = isProcessing
        isProcessing = true

        clearCompactStatusRows()

        let statusMsg = ChatMessage(role: .systemInfo, content: "Compacting conversation...")
        statusMsg.systemIcon = "arrow.down.right.and.arrow.up.left"
        statusMsg.isCompactLoading = true
        messages.append(statusMsg)

        defer {
            isCompacting = false
            if Task.isCancelled && userDidCancel {
                isProcessing = false
            } else {
                isProcessing = wasProcessingOnEntry
            }
            compactTask = nil
        }

        var effectiveStartIdx = startIdx
        if let prev = cachedLatestMarker {
            let prevAnchorOrFirstKept: String?
            let v1FallbackStartAtPrevIdx: Bool
            if prev.version >= 2, let anchor = prev.lastCompactedMessageId {
                prevAnchorOrFirstKept = anchor
                v1FallbackStartAtPrevIdx = false
            } else {
                prevAnchorOrFirstKept = prev.firstKeptMessageId ?? prev.boundaryMessageId
                v1FallbackStartAtPrevIdx = true
            }
            if let prevId = prevAnchorOrFirstKept,
               let prevIdx = agentHistory.firstIndex(where: { $0.dbMessageId == prevId }) {
                let proposedStart = v1FallbackStartAtPrevIdx ? prevIdx : (prevIdx + 1)
                if proposedStart < endExclusive {
                    effectiveStartIdx = proposedStart
                    logger.info("[Compact] prev marker found (v\(prev.version)); effectiveStartIdx=\(effectiveStartIdx) (prevAnchor/firstKept=\(prevId.prefix(8)) at idx=\(prevIdx))")
                } else {
                    logger.info("[Compact] prev marker (id=\(prevId.prefix(8))) at idx=\(prevIdx) already covers our range (proposedStart=\(proposedStart) >= endExclusive=\(endExclusive)) — aborting")
                    statusMsg.content = "Already compacted up to this point."
                    statusMsg.isCompactLoading = false
                    return
                }
            }
        }

        guard effectiveStartIdx < endExclusive else {
            logger.info("[Compact] empty effective range — aborting (effectiveStartIdx=\(effectiveStartIdx) endExclusive=\(endExclusive))")
            statusMsg.content = "Nothing to compact."
            statusMsg.isCompactLoading = false
            return
        }

        let toCompact = Array(agentHistory[effectiveStartIdx..<endExclusive])
        let historyCount = toCompact.count

        let previousSummaryText: String? = cachedLatestMarker?.summary

        let summary: String
        do {
            try Task.checkCancellation()
            let generated = try await generateCompactSummaryWithSplitting(
                messages: toCompact,
                statusMsg: statusMsg,
                previousSummary: previousSummaryText
            )
            try Task.checkCancellation()
            if activeBotId != nil,
               generated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let entries = botReplayEntries(from: toCompact, previousSummary: previousSummaryText)
                summary = (try? BotCompactionSummary.deterministicSummary(entries))
                    ?? BotCompactionSummary.excerptSummaryHeader
                logger.warning("[Compact] Bot summary came back empty — falling back to deterministicSummary (\(summary.utf8.count)B)")
            } else {
                summary = generated
            }
        } catch is CancellationError {
            logger.info("[Compact] Cancelled by user")
            statusMsg.content = "Compaction cancelled."
            statusMsg.isCompactLoading = false
            return
        } catch {
            if activeBotId != nil {
                let entries = botReplayEntries(from: toCompact, previousSummary: previousSummaryText)
                summary = (try? BotCompactionSummary.deterministicSummary(entries))
                    ?? BotCompactionSummary.excerptSummaryHeader
                logger.warning("[Compact] Bot LLM summary failed (\(error.localizedDescription)) — falling back to deterministicSummary (\(summary.utf8.count)B)")
            } else {
                let didSegment = Self.isSegmentRetryableError(error)
                logger.error("[Compact] Summary generation failed (segmented=\(didSegment)): \(error)")
                statusMsg.content = didSegment
                    ? "Compaction failed after retrying in segments: \(error.localizedDescription)"
                    : "Compaction failed: \(error.localizedDescription)"
                statusMsg.isCompactLoading = false
                return
            }
        }

        var lcmIdResolved: String? = nil
        var lcmHistoryIdx: Int? = nil
        do {
            var i = min(endExclusive, agentHistory.count) - 1
            if i != endExclusive - 1 {
                logger.warning("[Compact] agentHistory shrank during summary generation (endExclusive=\(endExclusive) → count=\(self.agentHistory.count)); clamping the marker walk-back")
            }
            while i >= 0 {
                if let id = agentHistory[i].dbMessageId,
                   allRaw.contains(where: { $0.id == id }) {
                    lcmIdResolved = id
                    lcmHistoryIdx = i
                    break
                }
                i -= 1
            }
        }
        guard let lastCompactedMessageId = lcmIdResolved else {
            logger.error("[Compact] Cannot write v2 marker: no agentHistory entry in [0..\(endExclusive)) has a persisted dbMessageId. Aborting compact.")
            statusMsg.content = "Compaction failed: could not anchor marker to a persisted message."
            statusMsg.isCompactLoading = false
            return
        }
        if lcmHistoryIdx != endExclusive - 1 {
            logger.warning("[Compact] v2 marker lcm anchor walked back from idx=\(endExclusive - 1) to idx=\(lcmHistoryIdx ?? -1) (closest persisted message). Some unsynced tail entries will fall on the active side of the divider.")
        }

        let legacyPastEndSortOrder = (allRaw.last?.sortOrder ?? 0) + 1

        let marker = CompactMarker(
            id: UUID().uuidString,
            sessionId: sessionId,
            summary: summary,
            firstKeptSortOrder: legacyPastEndSortOrder,
            compactedCount: historyCount,
            createdAt: Date(),
            uiBoundarySortOrder: legacyPastEndSortOrder,
            boundaryMessageId: nil,
            firstKeptMessageId: nil,
            lastCompactedMessageId: lastCompactedMessageId,
            version: 2
        )
        logger.info("[Compact] Persisting v2 marker: id=\(marker.id.prefix(8)) lcmId=\(lastCompactedMessageId.prefix(8)) lcmHistoryIdx=\(lcmHistoryIdx ?? -1)/agentHistory.count=\(self.agentHistory.count) historyCount=\(historyCount) includesBoundary=\(includesBoundary)")
        await ChatStore.shared.insertCompactMarker(marker)

        self.cachedLatestMarker = marker

        logger.info("[Compact] agentHistory untouched (Phase B): \(self.agentHistory.count) entries")

        messages.removeAll { $0.id == statusMsg.id }
        let dividersBefore = messages.filter { $0.role == .compactDivider }.count
        messages.removeAll { $0.role == .compactDivider }
        clearCompactStatusRows()

        let dividerInsertIdx: Int
        if let lcmRaw = allRaw.first(where: { $0.id == lastCompactedMessageId }),
           let uiIdx = messages.firstIndex(where: { $0.sourceSortOrder == lcmRaw.sortOrder }) {
            dividerInsertIdx = uiIdx + 1
        } else if let bIdx = messages.firstIndex(where: { $0.id == chatMessageId }) {
            dividerInsertIdx = bIdx + 1
        } else {
            dividerInsertIdx = messages.count
        }

        let compactedUICount = messages[0..<dividerInsertIdx].filter {
            $0.role != .systemInfo && !$0.isCompactedHistory
        }.count
        let divider = ChatMessage(role: .compactDivider, content: "\(compactedUICount) messages compacted")
        divider.compactSummary = summary
        messages.insert(divider, at: dividerInsertIdx)

        var grayedCount = 0
        for i in 0..<dividerInsertIdx {
            if messages[i].role != .compactDivider && messages[i].role != .systemInfo {
                messages[i].isCompactedHistory = true
                grayedCount += 1
            }
        }
        logger.info("[Compact] UI update: divider at index \(dividerInsertIdx), grayed \(grayedCount) messages, removed \(dividersBefore) old dividers")

        let keptUIMessages = messages.filter { !$0.isCompactedHistory && $0.role != .compactDivider && $0.role != .systemInfo }
        logger.info("[Compact] ━━━ COMPLETE ━━━")
        logger.info("[Compact] Summary: \(summary.count) chars, \(historyCount) history entries compacted")
        logger.info("[Compact] UI: \(toCompactUI.count) messages compacted (grayed), \(keptUIMessages.count) active messages kept")
        logger.info("[Compact] History (Phase B): \(self.agentHistory.count) entries total (unchanged, summary synthesized via effectiveAgentHistory)")
        logger.info("[Compact] DB: v2 marker anchorMessageId=\(lastCompactedMessageId.prefix(8)) (legacy fields nil)")

        let activeModel: LLMModel
        if let binding = ProviderConfigStore.shared.binding(for: sessionId) {
            let eid: String
            switch binding.primarySource {
            case .directEntry(let id, _): eid = id
            case .group(_, let id): eid = id
            }
            activeModel = ProviderConfigStore.shared.entry(for: eid)?.model ?? selectedModel
        } else {
            activeModel = selectedModel
        }
        offloadContextIfNeeded(model: activeModel, lastContextTokens: 0, force: true)

        announceContextUsageAfterCompaction()
        logger.info("[CtxMeter] compacted marker=\(marker.id.prefix(8)) measured \(compactMeasuredBefore)→\(self.measureOutboundContextTokens())")

        forceScrollToBottom.send()

        if !wasProcessingOnEntry {
            schedulePostCompactDrain()
        }
    }

    /// [WP-6C] Convert `AgentMessage`s (plus any prior marker summary) into `BotReplayEntry` items for
    /// `BotCompactionSummary.deterministicSummary`.
    func botReplayEntries(from messages: [AgentMessage], previousSummary: String? = nil) -> [BotReplayEntry] {
        var entries: [BotReplayEntry] = []
        if let prev = previousSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !prev.isEmpty {
            entries.append(BotReplayEntry(
                id: "prior-summary",
                role: .assistant,
                text: prev,
                priorSummary: prev
            ))
        }
        for (idx, msg) in messages.enumerated() {
            let role: BotReplayRole = msg.role == .user ? .user : .assistant
            let text = Self.extractReplayText(from: msg).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            entries.append(BotReplayEntry(
                id: msg.dbMessageId ?? "msg-\(idx)",
                role: role,
                text: text
            ))
        }
        return entries
    }

    private static func extractReplayText(from msg: AgentMessage) -> String {
        var chunks: [String] = []
        for part in msg.parts {
            switch part {
            case .text(let t):
                if !t.isEmpty { chunks.append(t) }
            case .toolUse(_, let name, _, _):
                chunks.append("[Tool \(name)]")
            case .toolResult(_, let name, let content, let isError, _, _, _, _, _):
                let preview = String(content.prefix(400))
                chunks.append("[Result\(isError ? " ERROR" : "") \(name): \(preview)]")
            case .imageData:
                chunks.append("[Image]")
            }
        }
        return chunks.joined(separator: "\n")
    }

    /// Build a text representation of messages for summarization.
    private func buildConversationTextForSummary(_ messages: [AgentMessage]) -> String {
        var lines: [String] = []
        for msg in messages {
            let role = msg.role == .user ? "User" : "Assistant"
            for part in msg.parts {
                switch part {
                case .text(let t):
                    if !t.isEmpty {
                        lines.append("[\(role)] \(t)")
                    }
                case .toolUse(_, let name, let input, _):
                    var details: [String] = []
                    if let path = input["path"] as? String ?? input["file_path"] as? String {
                        details.append(path)
                    }
                    if let cmd = input["command"] as? String {
                        details.append(cmd)
                    }
                    if let dir = input["directory"] as? String, details.isEmpty {
                        details.append(dir)
                    }
                    if let content = input["content"] as? String, details.isEmpty {
                        details.append(String(content.prefix(200)))
                    }
                    lines.append("[Tool] \(name): \(details.joined(separator: " | "))")
                case .toolResult(_, let name, let content, let isError, _, _, _, _, _):
                    let preview = String(content.prefix(500))
                    lines.append("[Result\(isError ? " ERROR" : "")] \(name): \(preview)")
                case .imageData:
                    lines.append("[\(role)] [Image attached]")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Summarize messages, automatically splitting into chunks if conversation is too large.
    private func generateCompactSummaryWithSplitting(
        messages: [AgentMessage],
        statusMsg: ChatMessage,
        previousSummary: String? = nil,
        depth: Int = 0
    ) async throws -> String {
        var conversationText = buildConversationTextForSummary(messages)

        if let prev = previousSummary {
            conversationText = "Previous context summary:\n\(prev)\n\nNew conversation to merge:\n\(conversationText)"
        }

        do {
            try Task.checkCancellation()
            return try await generateCompactSummary(conversationText: conversationText, statusMsg: statusMsg)
        } catch let error where Self.isSegmentRetryableError(error) && messages.count >= 2 && depth < 3 {
            let mid = messages.count / 2
            let firstHalf = Array(messages[..<mid])
            let secondHalf = Array(messages[mid...])

            logger.info("[Compact] Retry segments: splitting \(messages.count) messages into \(firstHalf.count) + \(secondHalf.count) (depth=\(depth)) after error: \(String(describing: error).prefix(200))")
            statusMsg.content = "Retry segments \(firstHalf.count)+\(secondHalf.count)..."

            let summary1 = try await generateCompactSummaryWithSplitting(messages: firstHalf, statusMsg: statusMsg, depth: depth + 1)
            try Task.checkCancellation()
            let summary2 = try await generateCompactSummaryWithSplitting(messages: secondHalf, statusMsg: statusMsg, depth: depth + 1)
            try Task.checkCancellation()

            return summary1 + "\n\n" + summary2
        }
    }

    /// Should a failed summary attempt be retried by splitting the input in half?
    static func isSegmentRetryableError(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        if let llm = error as? LLMError {
            switch llm {
            case .cancelled, .networkError:
                return false
            case .rateLimited, .invalidAPIKey:
                return false
            case .transientError:
                return false
            default:
                return true
            }
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            return false
        }
        return true
    }

    // MARK: - [T-ios-compact-model-fallback] Model fallback for compaction

    /// Entries whose compact call has already failed in this compaction run.
    private static var compactFailedEntryIds: Set<String> = []

    /// Candidate entries to try for a compact call, best first.
    private func compactFallbackCandidates(startingAt first: ModelEntry) -> [ModelEntry] {
        let store = ProviderConfigStore.shared
        var ordered: [ModelEntry] = [first]
        var seen: Set<String> = [first.id]

        func appendGroupMembers(_ groupId: String?) {
            guard let groupId, let group = store.group(for: groupId) else { return }
            var cursor = first.id
            for _ in 0..<max(1, group.memberEntryIds.count) {
                guard let nextId = ModelGroupRouter.nextFallback(
                    group: group, currentEntryId: cursor, store: store) else { break }
                cursor = nextId
                if seen.contains(nextId) { continue }
                guard let e = store.entry(for: nextId) else { continue }
                seen.insert(nextId)
                ordered.append(e)
            }
        }

        if let sid = sessionId, let binding = store.binding(for: sid),
           case .group(let groupId, _) = binding.primarySource {
            appendGroupMembers(groupId)
        } else {
            appendGroupMembers(store.defaultPrimaryGroupId)
        }

        let usable = ordered.filter { !Self.compactFailedEntryIds.contains($0.id) }
        return usable.isEmpty ? [first] : usable
    }

    /// Generate a compact summary, walking model candidates when one is exhausted or failing.
    private func generateCompactSummary(conversationText: String, statusMsg: ChatMessage? = nil) async throws -> String {
        guard let primary = resolveCurrentEntry() else {
            throw NSError(domain: "Compact", code: -1, userInfo: [NSLocalizedDescriptionKey: "No model available for summarization"])
        }

        let candidates = compactFallbackCandidates(startingAt: primary)
        var lastError: Error?
        for (idx, entry) in candidates.enumerated() {
            do {
                if idx > 0 {
                    logger.info("[Compact] falling back to candidate \(idx + 1)/\(candidates.count): \(entry.model.id)")
                    statusMsg?.content = "Compacting with \(entry.model.displayName)..."
                }
                let summary = try await generateCompactSummaryOnce(
                    conversationText: conversationText, entry: entry, statusMsg: statusMsg)
                if idx > 0 {
                    noteEffectiveEntry(entry.id)
                    logger.info("[Compact] fallback succeeded on \(entry.model.id) — adopted as effective entry")
                }
                return summary
            } catch let error as LLMError where error.isFallbackable || error.isServerCapacityTransient {
                Self.compactFailedEntryIds.insert(entry.id)
                lastError = error
                logger.warning("[Compact] candidate \(entry.model.id) failed (fallbackable): \(error.localizedDescription)")
                continue
            }
        }
        throw lastError ?? NSError(domain: "Compact", code: -2,
            userInfo: [NSLocalizedDescriptionKey: "All model candidates failed to summarize"])
    }

    /// One compact attempt against one specific entry.
    private func generateCompactSummaryOnce(
        conversationText: String,
        entry: ModelEntry,
        statusMsg: ChatMessage? = nil
    ) async throws -> String {
        let box = openCodeSessionBox
        let provider = try await LLMProviderFactory.makeProvider(for: entry, resolveSessionId: { box.value })
        let contextWindow = effectiveContextWindow(for: entry.model)

        let systemPrompt = """
        You are a context compaction engine. Your summary will REPLACE the original messages in the \
        conversation context window. The agent will read your summary as past context, then proceed \
        based on the user's NEXT message — your summary is background, not a standing work order. \
        Write the summary in the same language the user used in the conversation.

        MUST PRESERVE (never omit or shorten):
        - All file paths, directory names, URLs, UUIDs, and identifiers — copy verbatim
        - Commands executed and their outcomes (success/failure/output)
        - What was requested and what was done (record as past events, not as ongoing goals)
        - Key decisions made and their rationale
        - Errors encountered and how they were resolved
        - Important constraints, rules, or user preferences mentioned
        - Any tool calls and their results that affect current state

        STRUCTURE:
        1. Start with a one-line description of what the conversation was about (use past tense — \
           "User asked X, agent did Y", NOT "Goal: X").
        2. Then a concise narrative of what happened, preserving technical details.
        3. End with a "What had been done so far" section listing completed work — NOT a "todo" \
           or "pending" list. Do not invent ongoing objectives or carry-over tasks from old turns; \
           if the user wants to continue, they will say so in their next message.

        PRIORITIZE recent context over older history — recent decisions and recent file/path \
        references are most useful for continuity.

        Do NOT translate or alter code snippets, file paths, identifiers, or error messages. \
        Be concise but never lose information the agent needs.
        """

        let compactOutputReserve = 1024
        let inputEstimate = conversationText.count / 4 + 600 + 200
        let maxOutputTokens: Int
        if contextWindow > 0 {
            let available = contextWindow - inputEstimate
            guard available >= compactOutputReserve else {
                logger.error("[Compact] pre-flight: input ~\(inputEstimate) tok exceeds window \(contextWindow) (needs \(compactOutputReserve) for output) — not sending")
                throw LLMError.providerError(
                    message: "compact input too large: ~\(inputEstimate) tokens estimated against a \(contextWindow)-token window"
                )
            }
            maxOutputTokens = min(8192, available)
        } else {
            maxOutputTokens = 4096
        }

        let compactUserMessage = """
        Compact this conversation into a context summary:

        \(conversationText)

        ---
        END OF CONVERSATION TO COMPACT.

        Now generate a structured context summary following the system prompt instructions. \
        Do NOT continue the conversation above — summarize it. Write everything in past tense, \
        framed as "what was discussed / what was done", NOT as an ongoing goal or todo list.
        """

        let stream = try await provider.streamMessage(
            messages: [LLMMessage(role: .user, content: compactUserMessage)],
            systemPrompt: systemPrompt,
            maxTokens: maxOutputTokens,
            temperature: nil
        )

        let progress = CompactStreamProgress(overallLimit: 900, stallLimit: 120)

        let consumeTask = Task { @MainActor () -> String in
            var text = ""
            var didTag = false
            for try await chunk in stream {
                try Task.checkCancellation()
                await progress.touch()
                #if DEBUG
                if !didTag {
                    LastAPIRequestBody.shared.tagLatest("compact")
                    didTag = true
                }
                #endif
                switch chunk {
                case .text(let delta):
                    text += delta
                    statusMsg?.content = "Compacting conversation... (\(text.count) chars)"
                case .finished, .usage, .started:
                    break
                }
            }
            return text
        }

        let watchdog = Task {
            while true {
                try? await Task.sleep(nanoseconds: 5 * 1_000_000_000)
                if Task.isCancelled { return }
                if let breach = await progress.breach() {
                    await MainActor.run { consumeTask.cancel() }
                    await progress.recordBreach(breach)
                    return
                }
            }
        }

        let responseText: String
        do {
            responseText = try await consumeTask.value
            watchdog.cancel()
        } catch {
            watchdog.cancel()
            if let breach = await progress.breachReason() {
                logger.error("[Compact] summary stream timed out (\(breach.logLabel))")
                throw LLMError.transientError(message: breach.userMessage)
            }
            throw error
        }

        guard !responseText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NSError(domain: "Compact", code: -2, userInfo: [NSLocalizedDescriptionKey: "LLM returned empty summary"])
        }

        return responseText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Create an AgentMessage that injects a compact summary into the conversation context.
    static func summaryAsAgentMessage(_ summary: String) -> AgentMessage {
        AgentMessage(role: .user, parts: [.text(compactSummaryWrappedText(summary))])
    }
}

// MARK: - Compact stream deadlines

/// Tracks liveness of the compact summary stream so a watchdog can cut it off.
actor CompactStreamProgress {
    /// Which deadline was breached; determines what the user is told.
    enum Breach {
        case stalled(TimeInterval)
        case overall(TimeInterval)

        var logLabel: String {
            switch self {
            case .stalled(let s): return "stalled \(Int(s))s with no data"
            case .overall(let s): return "exceeded \(Int(s))s overall"
            }
        }

        /// Distinguishes the two causes: a stall is usually the connection, a wall-clock overrun usually means
        /// the input was too big to summarize in time - different next steps for the user.
        var userMessage: String {
            switch self {
            case .stalled(let s):
                return "the model stopped responding for \(Int(s))s"
            case .overall(let s):
                return "it did not finish within \(Int(s))s"
            }
        }
    }

    private let overallLimit: TimeInterval
    private let stallLimit: TimeInterval
    private let startedAt = Date()
    private var lastChunkAt = Date()
    private var recorded: Breach?

    init(overallLimit: TimeInterval, stallLimit: TimeInterval) {
        self.overallLimit = overallLimit
        self.stallLimit = stallLimit
    }

    /// Called for every chunk - resets the stall clock.
    func touch() { lastChunkAt = Date() }

    /// Non-nil once a deadline has passed.
    func breach() -> Breach? {
        let now = Date()
        let sinceChunk = now.timeIntervalSince(lastChunkAt)
        if sinceChunk >= stallLimit { return .stalled(sinceChunk) }
        let total = now.timeIntervalSince(startedAt)
        if total >= overallLimit { return .overall(total) }
        return nil
    }

    /// Remember why the consumer was cancelled, so the catch can tell a timeout apart from a user-initiated
    /// Stop (both arrive as CancellationError).
    func recordBreach(_ b: Breach) { recorded = b }
    func breachReason() -> Breach? { recorded }
}
