import Foundation

private let logger = AppLogger(category: "AIChatVM")

// MARK: - Auto-Retry

extension AIChatViewModel {

    // MARK: - Auto-Retry on Network Errors

    nonisolated static let retryDelays = [3, 5, 10, 15, 30]
    func streamWithAutoRetry(
        provider initialProvider: any AgentProvider,
        messages: [AgentMessage],
        systemPrompt: String?,
        tools: [AgentToolDefinition],
        maxTokens: Int,
        chatMessage: ChatMessage?,
        delays: [Int]? = nil,
        entryId: String? = nil
    ) async throws -> AsyncThrowingStream<AgentStreamEvent, Error> {
        var lastError: Error?
        var currentProvider = initialProvider
        // [T-provider-live-check] The entry `currentProvider` was built for,
        // so each attempt can ask whether its provider instance still exists.
        var checkedEntryId = entryId
        let retryDelays = delays ?? Self.retryDelays
        for attempt in 0...retryDelays.count {
            if attempt > 0 {
                // [T-stop-queued-cancel-error] A stopped turn must not start a
                // countdown: the failure it would show is most likely the
                // Stop itself, and Stop has already reset the retry counters.
                try Task.checkCancellation()
                let delay = retryDelays[attempt - 1]
                self.autoRetryAttempt = attempt
                // Show the network error on the message during countdown
                if let lastError {
                    let desc = (lastError as? LocalizedError)?.errorDescription ?? String(describing: lastError)
                    chatMessage?.error = desc
                }
                // [T-retry-log-sheet] One row per countdown, with the real
                // ladder length (this call's `retryDelays`, not the static one).
                RetryLogStore.shared.record(RetryLogEvent(
                    kind: .autoRetry,
                    attempt: attempt, maxAttempts: retryDelays.count, delaySeconds: delay,
                    reason: lastError.map(Self.retryLogReason) ?? "",
                    model: retryLogModelLabel(entryId: resolveCurrentEntry()?.id)
                ), key: retryLogKey)
                do {
                    for remaining in stride(from: delay, through: 1, by: -1) {
                        self.autoRetryCountdown = remaining
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                        try Task.checkCancellation()
                    }
                } catch {
                    // Stopped mid-countdown. Take down what the countdown put
                    // up, or the row keeps the error and a "Retry in Ns" pill
                    // that nothing will ever advance.
                    self.autoRetryAttempt = 0
                    self.autoRetryCountdown = 0
                    chatMessage?.error = nil
                    throw error
                }
                self.autoRetryCountdown = 0
                chatMessage?.error = nil

                // Re-read current model binding — user may have switched models during countdown
                if let entry = resolveCurrentEntry() {
                    let newProvider = await makeAgentProvider(for: entry)
                    if newProvider.model.id != currentProvider.model.id {
                        logger.info("🔄 Retry: model changed during countdown \(currentProvider.model.id) → \(newProvider.model.id)")
                        currentProvider = newProvider
                        checkedEntryId = entry.id
                    }
                }
            }
            do {
                var thinkLvl = sessionId.flatMap { ProviderConfigStore.shared.inferenceConfig(for: $0)?.thinkingLevel } ?? .off
                // [T-fallback-thinking-preclamp] Clamp to the CURRENT entry's
                // effective max BEFORE building the request — the session's
                // persisted level may exceed what this (possibly re-resolved)
                // model accepts, and the protocol-extension clamp only knows
                // the catalog max, not the entry-level override.
                if let entry = resolveCurrentEntry() {
                    thinkLvl = min(thinkLvl, entry.effectiveMaxThinkingLevel)
                }
                if let hit = providerProblem(forEntryId: checkedEntryId) {
                    logger.error("🔀ROUTE auto-retry: entry=\(checkedEntryId ?? "nil") \(String(describing: hit.problem)) instance=\(hit.identity.instanceId) — not sending")
                    throw LLMError.providerError(message: ProviderAvailabilityRules.message(hit.problem, identity: hit.identity))
                }
                let stream = try await currentProvider.streamAgentMessage(
                    messages: messages,
                    systemPrompt: systemPrompt,
                    tools: tools,
                    maxTokens: maxTokens,
                    thinkingLevel: thinkLvl
                )
                if attempt > 0 {
                    RetryLogStore.shared.resolvePending(key: retryLogKey, outcome: .succeeded, kind: .autoRetry)
                }
                self.autoRetryAttempt = 0
                return stream
            } catch let error as LLMError where error.isRetryable {
                lastError = error
                continue
            } catch {
                self.autoRetryAttempt = 0
                if attempt > 0 {
                    RetryLogStore.shared.resolvePending(key: retryLogKey, outcome: .failed, kind: .autoRetry)
                }
                throw error
            }
        }
        self.autoRetryAttempt = 0
        RetryLogStore.shared.resolvePending(key: retryLogKey, outcome: .failed, kind: .autoRetry)
        throw lastError!
    }
}

// MARK: - Provider still usable? [T-provider-live-check]

// BEGIN ProviderAvailabilityRules
/// Whether the provider instance behind a model entry can still be used, and
/// what a request about to be sent should do when it cannot. Pure: no store,
/// no view model - the callers pass in what they looked up.
enum ProviderAvailabilityRules {
    /// Who a provider object was built for, remembered when it is built.
    /// Removing a provider also removes its model entries, so by the time the
    /// check fails the store can no longer say which model or provider it was.
    struct Identity: Equatable {
        let entryId: String
        let modelName: String
        let instanceId: String
        let instanceLabel: String
    }

    enum Problem: Equatable {
        /// The provider instance is no longer in the config.
        case removed
        /// The provider instance is switched off in Settings.
        case disabled
    }

    /// Only these two make a provider unusable here. A hidden model entry is
    /// a list-display choice and does not; neither does a missing model entry
    /// on a provider that is still present and enabled.
    static func problem(instanceExists: Bool, instanceEnabled: Bool) -> Problem? {
        if !instanceExists { return .removed }
        if !instanceEnabled { return .disabled }
        return nil
    }

    /// The whole error, when there is nothing to fall back to.
    static func message(_ problem: Problem, identity: Identity) -> String {
        switch problem {
        case .removed:
            return AppLocalized("The provider \(identity.instanceLabel) was removed, so \(identity.modelName) can no longer be used. Choose another model to continue.")
        case .disabled:
            return AppLocalized("The provider \(identity.instanceLabel) is disabled, so \(identity.modelName) cannot be used. Enable it in Settings or choose another model to continue.")
        }
    }
}
// END ProviderAvailabilityRules

extension AIChatViewModel {
    /// Remember who a provider object is being built for (see `Identity`).
    func noteProviderIdentity(for entry: ModelEntry) {
        let label = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider
        providerIdentities[entry.id] = ProviderAvailabilityRules.Identity(
            entryId: entry.id, modelName: entry.model.displayName,
            instanceId: entry.providerInstanceId, instanceLabel: label)
    }

    /// The reason the provider behind `entryId` can no longer be used, or nil
    /// when it can - or when nothing is known about it, which never blocks.
    ///
    /// Cost per request: one dictionary read, and `instance(for:)`, a scan of
    /// the provider instances (tens at most). No I/O; all on the main actor
    /// the caller is already on.
    func providerProblem(forEntryId entryId: String?) -> (problem: ProviderAvailabilityRules.Problem, identity: ProviderAvailabilityRules.Identity)? {
        guard let entryId else { return nil }
        let store = ProviderConfigStore.shared
        let known = providerIdentities[entryId] ?? store.entry(for: entryId).map { entry in
            ProviderAvailabilityRules.Identity(
                entryId: entry.id, modelName: entry.model.displayName,
                instanceId: entry.providerInstanceId,
                instanceLabel: store.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider)
        }
        guard let known else { return nil }
        let instance = store.instance(for: known.instanceId)
        guard let problem = ProviderAvailabilityRules.problem(
            instanceExists: instance != nil, instanceEnabled: instance?.isEnabled ?? false) else { return nil }
        return (problem, known)
    }
}

// MARK: - Retry log (one run) [T-retry-log-sheet]

// BEGIN RetryLogTypes
/// One retry-related event of an agent run, for the yellow retry marker in
/// front of "<name> is thinking…" and the details sheet it opens.
///
/// In memory only, for the current generation: the marker shows only WHILE a
/// retry is under way (an event is still pending) and the log is dropped
/// when the run ends - nothing is persisted on the message, and nothing is
/// left in the bubble afterwards. The existing persisted
/// `ChatMessage.streamInterruptCount` keeps being counted and synced as
/// before; only its "↻ N" badge is gone.
struct RetryLogEvent: Identifiable, Equatable {
    enum Kind: Equatable {
        /// A countdown before re-sending a request that failed to open.
        case autoRetry
        /// The stream broke off mid-reply; the turn is re-requested.
        case streamInterrupted
        /// An empty reply after a tool result; re-asked once with a reminder.
        case emptyResponse
    }
    enum Outcome: Equatable {
        case pending, succeeded, failed
        /// The run ended (stopped, or failed elsewhere) before this resolved.
        case unfinished
    }

    let id = UUID()
    let time = Date()
    let kind: Kind
    var attempt: Int? = nil
    var maxAttempts: Int? = nil
    var delaySeconds: Int? = nil
    var reason: String
    var model: String
    var outcome: Outcome = .pending
}

/// The retry events of each conversation's current run, keyed by
/// `AIChatViewModel.retryLogKey`. A run clears its key when it starts and
/// drops it when it ends (a one-line summary goes to the log).
@MainActor
final class RetryLogStore: ObservableObject {
    static let shared = RetryLogStore()
    @Published private(set) var events: [String: [RetryLogEvent]] = [:]

    func events(for key: String) -> [RetryLogEvent] { events[key] ?? [] }

    /// A retry is under way: started, and not yet recovered, failed for good
    /// or stopped. Drives the marker's visibility.
    func isRetrying(key: String) -> Bool {
        events[key]?.contains { $0.outcome == .pending } ?? false
    }

    func beginRun(key: String) {
        if events[key] != nil { events[key] = nil }
    }

    func record(_ event: RetryLogEvent, key: String) {
        events[key, default: []].append(event)
        logger.info("[RetryLog] key=\(key.prefix(8)) +\(String(describing: event.kind)) attempt=\(event.attempt.map(String.init) ?? "-")/\(event.maxAttempts.map(String.init) ?? "-") model=\(event.model) total=\(self.events[key]?.count ?? 0)")
    }

    /// Settle the run's still-pending events - all of them, or only `kind`.
    /// The auto-retry ladder settles just its own rows: a stream interruption
    /// before it may still recover through a model switch afterwards.
    func resolvePending(key: String, outcome: RetryLogEvent.Outcome, kind: RetryLogEvent.Kind? = nil) {
        func matches(_ e: RetryLogEvent) -> Bool { e.outcome == .pending && (kind == nil || e.kind == kind) }
        guard var list = events[key], list.contains(where: matches) else { return }
        for i in list.indices where matches(list[i]) { list[i].outcome = outcome }
        events[key] = list
    }

    /// The run is over (finished, failed, or stopped): settle and drop its log.
    func endRun(key: String) {
        guard let list = events[key] else { return }
        let pending = list.filter { $0.outcome == .pending }.count
        let summary = list.map { "\($0.kind)/\($0.outcome == .pending ? "unfinished" : String(describing: $0.outcome))" }
            .joined(separator: ",")
        logger.info("[RetryLog] key=\(key.prefix(8)) run ended: \(list.count) event(s), \(pending) unfinished [\(summary)]")
        events[key] = nil
    }
}
// END RetryLogTypes

extension AIChatViewModel {
    /// Which conversation a retry event belongs to; also handed to the footer
    /// that draws the marker. A draft with no session yet keys by this VM.
    var retryLogKey: String { sessionId ?? "vm-\(vmInstanceId)" }

    /// "Model (Instance)", the same shape as the fallback trail lines.
    func retryLogModelLabel(entryId: String?) -> String {
        guard let eid = entryId, let entry = ProviderConfigStore.shared.entry(for: eid) else {
            return AppLocalized("Unknown model")
        }
        let inst = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)?.label ?? entry.model.provider
        return "\(entry.model.displayName) (\(inst))"
    }

    nonisolated static func retryLogReason(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
