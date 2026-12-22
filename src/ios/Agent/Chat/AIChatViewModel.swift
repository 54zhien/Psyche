//
//  AIChatViewModel.swift
//  Psyche
//

import AVFoundation
import Combine
import CryptoKit
import Foundation
import ImageIO
import SQLite3
import UIKit
import os.log

private let logger = AppLogger(category: "AIChatVM")

// MARK: - View Model

@MainActor
final class AIChatViewModel: ObservableObject, SpeechControlling {

    /// Maximum characters returned in a single tool result to the model.
    static let kMaxToolResultChars = 15000

    /// Maximum number of images retained in agent history when building the context sent to the model.
    static let kImageContextKeepCount = 20

    // MARK: - Image byte budgets (T-imgsize-13b7d81c, T-image-budget-base64)

    /// Bytes `rawBytes` will occupy once base64 encoded into the request body: 4 output bytes per 3 input
    /// bytes, rounded up to the next 4-byte group (which is what padding produces).
    static func estimatedBase64Length(_ rawBytes: Int) -> Int {
        guard rawBytes > 0 else { return 0 }
        return ((rawBytes + 2) / 3) * 4
    }

    /// Inverse of `estimatedBase64Length`: the largest raw byte count that still encodes within
    /// `base64Budget`.
    static func rawBytesForBase64Budget(_ base64Budget: Int) -> Int {
        guard base64Budget > 0 else { return 0 }
        return (base64Budget / 4) * 3
    }

    /// Hard ceiling per single image after compression, measured in BASE64 bytes (see
    /// `estimatedBase64Length`).
    static let kPerImageMaxBytes = 5 * 1024 * 1024

    /// Hard ceiling across all inlined images in one user message.
    static let kMessageImageMaxBytes = 25 * 1024 * 1024

    /// Hard ceiling on cumulative inline-image bytes across the FULL request body (all messages, all tool
    /// results).
    nonisolated static let kRequestImageMaxBytes = 25 * 1024 * 1024

    /// Hard ceiling on agent loop iterations within a single user turn.
    static let maxAgentTurns = 200
    /// Max in-loop auto-compactions per single user turn.
    static let maxInLoopCompactions = 3

    /// [StreamDiag] (#181) Monotonic counter tagging each outbound streaming request so the stall
    /// watchdog's log line can be correlated with the request it belongs to.
    static var diagRequestSeq: UInt64 = 0

    /// If non-nil, this VM is in read-only mode viewing a remote device's session.
    var remoteDeviceId: String?

    /// Short unique ID for this ViewModel instance (for debugging lifecycle).
    let vmInstanceId = UUID().uuidString.prefix(6)

    /// Set to true when a `.cloudSyncDidFetchChanges` notification fires WHILE `isProcessing == true`.
    var pendingSyncReloadOnIdle = false

    // MARK: - Post-stop sync hold (T-ios-defer-icloud-sync-after-stop)

    /// While the agent loop runs (`isProcessing`), and for a grace window AFTER it stops, BOTH iCloud
    /// directions are held: no push to cloud, no pull- driven local reload.
    static let postStopSyncHoldSeconds: TimeInterval = 60
    /// Deadline of the current hold; nil when not held.
    private(set) var postStopSyncHoldUntil: Date?
    private var postStopSyncHoldTimer: Timer?

    /// True while the post-stop grace window is active.
    var isSyncHeld: Bool {
        guard let until = postStopSyncHoldUntil else { return false }
        return until > Date()
    }

    /// Enter the post-stop hold for the PULL side only, and release the push immediately.
    @MainActor
    private func beginPostStopSyncHold() {
        let until = Date().addingTimeInterval(Self.postStopSyncHoldSeconds)
        postStopSyncHoldUntil = until
        postStopSyncHoldTimer?.invalidate()
        postStopSyncHoldTimer = Timer.scheduledTimer(withTimeInterval: Self.postStopSyncHoldSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.releasePostStopSyncHold(reason: "timer-60s") }
        }
        let owner = String(vmInstanceId)
        Task {
            await ChatStore.shared.endSyncSendDeferral(owner: owner)
            await ChatStore.shared.flushPendingSyncDirty()
        }
        logger.info("[SyncHold] BEGIN pull-hold until \(until) (\(Int(Self.postStopSyncHoldSeconds))s), push released now sid=\(self.sessionId?.prefix(8) ?? "nil")")
    }

    /// Release the hold early/at-deadline and run one catch-up sync: resume SyncCore, flush deferred dirty
    /// (push), and replay any pending reload (pull).
    @MainActor
    func releasePostStopSyncHold(reason: String) {
        guard postStopSyncHoldUntil != nil else { return }
        postStopSyncHoldUntil = nil
        postStopSyncHoldTimer?.invalidate()
        postStopSyncHoldTimer = nil
        let owner = String(vmInstanceId)
        let othersActive = SessionActivityTracker.shared.activeSessions.contains { $0 != self.sessionId }
        logger.info("[SyncHold] RELEASE reason=\(reason) sid=\(self.sessionId?.prefix(8) ?? "nil") othersActive=\(othersActive) — \(othersActive ? "deferring catch-up to the running session" : "resuming sync + catch-up")")
        _ = othersActive
        Task { await ChatStore.shared.endSyncSendDeferral(owner: owner) }
        if pendingSyncReloadOnIdle, !isProcessing, sessionId != nil {
            pendingSyncReloadOnIdle = false
            Task { @MainActor in await self.reloadMessagesFromDB(reason: "syncHoldReleased(\(reason))") }
        }
    }

    /// Cancellable for tracking `isProcessing` → `SessionActivityTracker`.
    private var activityTrackingCancellable: AnyCancellable?
    private var captureSuppressCancellable: AnyCancellable?
    private var mediaPreemptCancellable: AnyCancellable?
    private var voiceStateCancellable: AnyCancellable?
    /// Observer for font-size changes to invalidate cached attributed strings.
    private var fontChangeObserver: Any?
    /// Observer for iCloud sync changes to reload messages.
    private var syncChangeObserver: Any?
    /// Observer for group binding changes to update in-memory context limit.
    private var backgroundSyncHoldObserver: Any?
    /// Observer firing on foreground return; stamps still-running browser tool blocks that have spanned a
    /// background period and exceeded the long-run threshold so the chat capsule can hint at the likely
    /// background slowdown.
    private var bgHintForegroundObserver: Any?
    private var snapshotForegroundObserver: Any?
    private var detachedLoopEndObserver: Any?
    /// Observes `.sessionModelBindingChanged` so a mid-conversation model switch tears down work aimed at
    /// the model being switched away from.
    private var modelBindingChangeObserver: Any?
    /// [WP-4] Observes `.botsDidChange` so a live Bot profile edit refreshes `activeBotProfile` and
    /// re-registers the session's filesystem binding.
    private var botsChangeObserver: Any?
    /// Set when the user picks a different model while a HEALTHY turn is in flight.
    var pendingModelSwitch = false
    /// Timestamp of the most recent background-entry, used to detect that a long-running browser task
    /// actually spanned a background period.
    var bgHintBackgroundEntryDate: Date?
    /// A browser tool running longer than this when the app returns to the foreground (after having been
    /// backgrounded) gets the suspension hint.
    static let bgHintBrowserThreshold: TimeInterval = 5 * 60

    init() {
        logger.info("🔄SESSION [vm=\(self.vmInstanceId)] init — new AIChatViewModel created")

        fontChangeObserver = NotificationCenter.default.addObserver(
            forName: .fontSettingsMessageBaseChanged, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.invalidateAttributedStringCaches() }
        }

        backgroundSyncHoldObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.bgHintBackgroundEntryDate = Date()
            Task { @MainActor in self.releasePostStopSyncHold(reason: "background") }
        }

        bgHintForegroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.markLongBackgroundBrowserTasks() }
        }

        snapshotForegroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                let sid = self.sessionId
                let gatePassed = (sid != nil && Self.activeSessionId == sid)
                let needsFlag = self.needsSnapshotReloadOnResume
                logger.info("[BlocksLost] didBecomeActive gate sid=\(sid?.prefix(8) ?? "nil") vm=\(self.vmInstanceId) activeSessionId=\(Self.activeSessionId?.prefix(8) ?? "nil") gatePassed=\(gatePassed) needsFlag=\(needsFlag)")
                guard needsFlag else { return }
                guard gatePassed else {
                    return
                }
                self.needsSnapshotReloadOnResume = false
                let totalBlocks = self.messages.reduce(0) { $0 + $1.blocks.count }
                let lastBlocks = self.messages.last?.blocks.count ?? 0
                logger.info("[BlocksLost] REPLAY retrySnapshot — app became active. sid=\(sid?.prefix(8) ?? "nil") totalBlocks=\(totalBlocks) lastMsgBlocks=\(lastBlocks) msgCount=\(self.messages.count)")
                self.retrySnapshotReloadSignal.send()
            }
        }

        detachedLoopEndObserver = NotificationCenter.default.addObserver(
            forName: .sessionAgentLoopDidEnd, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self, let sid = self.sessionId else { return }
            guard let notifSid = notification.object as? String, notifSid == sid else { return }
            guard Self.activeSessionId == sid else { return }
            guard !self.isProcessing else { return }
            logger.info("[BlocksLost] DETACHED reload — agent loop ended on another VM, reloading. sid=\(sid.prefix(8)) vm=\(self.vmInstanceId)")
            Task { @MainActor in
                await self.reloadMessagesFromDB(reason: "detachedVMLoopEnd")
            }
        }

        modelBindingChangeObserver = NotificationCenter.default.addObserver(
            forName: .sessionModelBindingChanged, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self, let sid = self.sessionId else { return }
            guard let notifSid = notification.userInfo?["sessionId"] as? String,
                  notifSid == sid else { return }
            Task { @MainActor in
                self.cancelWorkBoundToPreviousModel(reason: "user switched model")
            }
        }

        botsChangeObserver = NotificationCenter.default.addObserver(
            forName: .botsDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                guard let botId = self.activeBotId else { return }
                let previousProfile = self.activeBotProfile
                let refreshedProfile = BotStore.shared.bot(id: botId)
                self.activeBotProfile = refreshedProfile
                if previousProfile != refreshedProfile {
                    BotApprovalCenter.shared.cancelPending(botId: botId, reason: "bot profile changed")
                }
                if let sid = self.fsSessionId, let bot = self.activeBotProfile {
                    PsycheFsRouter.shared.registerBotBinding(
                        sessionId: sid,
                        botId: bot.id,
                        isPrivate: bot.isPrivate
                    )
                }
            }
        }

        syncChangeObserver = NotificationCenter.default.addObserver(
            forName: .cloudSyncDidFetchChanges, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, let sid = self.sessionId else { return }
            if Self.activeSessionId != sid { return }
            if self.isProcessing {
                self.pendingSyncReloadOnIdle = true
                logger.info("[ReloadTrace] DEFER reason=cloudSyncDidFetchChanges sid=\(sid.prefix(8)) isProcessing=true — will reload on idle")
                return
            }
            ChatScrollActivity.runWhenStill("chat.syncReload.\(sid)") { [weak self] in
                guard let self, self.sessionId == sid, Self.activeSessionId == sid else { return }
                if self.isProcessing {
                    self.pendingSyncReloadOnIdle = true
                    return
                }
                Task { @MainActor in
                    await self.reloadMessagesFromDB(reason: "cloudSyncDidFetchChanges")
                }
            }
        }

        activityTrackingCancellable = $isProcessing
            .removeDuplicates()
            .sink { [weak self] processing in
                guard let self else { return }
                let activeKey: String
                if let sid = self.sessionId {
                    activeKey = sid
                } else if let did = self.draftId {
                    activeKey = did
                } else {
                    return
                }
                let src = "vm=\(self.vmInstanceId) isProcessing=\(processing)"
                logger.info("🔄SESSION [vm=\(self.vmInstanceId)] isProcessing=\(processing) key=\(activeKey) draftId=\(self.draftId ?? "nil") sessionId=\(self.sessionId ?? "nil")")
                if processing {
                    SessionActivityTracker.shared.setActive(activeKey, source: src)
                    if let sid = self.sessionId {
                        Task {
                            if let session = await ChatStore.shared.getSession(sid),
                               let title = session.title, !title.isEmpty {
                                await MainActor.run {
                                    SessionActivityTracker.shared.updateSessionTitle(sid, title: title)
                                }
                            }
                        }
                    }
                    if let sid = self.sessionId {
                        SessionBadgeStore.shared.remove(.paused, for: sid)
                    }
                    if let did = self.draftId, did != activeKey, self.sessionId != nil {
                        SessionActivityTracker.shared.setDraftAlias(draft: did, real: activeKey)
                    }
                } else {
                    SessionActivityTracker.shared.setInactive(activeKey, source: src)
                    if !self.canResume, let sid = self.sessionId {
                        SessionBadgeStore.shared.remove(.paused, for: sid)
                    }
                    if let did = self.draftId, did != activeKey {
                        SessionActivityTracker.shared.setInactive(did, source: src + " (stray draftId)")
                    }
                    self.browserTabPool.releaseAllTabs()
                    if self.pendingSyncReloadOnIdle, let sid = self.sessionId {
                        if self.isSyncHeld {
                            logger.info("[ReloadTrace] HOLD reason=isProcessing→false sid=\(sid.prefix(8)) — deferred reload kept until post-stop hold releases")
                        } else {
                            self.pendingSyncReloadOnIdle = false
                            logger.info("[ReloadTrace] DRAIN reason=isProcessing→false sid=\(sid.prefix(8)) — replaying deferred sync reload")
                            Task { @MainActor in
                                await self.reloadMessagesFromDB(reason: "deferredSyncReloadOnIdle")
                            }
                        }
                    }
                }
            }

        captureSuppressCancellable = VoiceModePreference.shared.$isCapturing
            .removeDuplicates()
            .sink { [weak self] capturing in
                if capturing { self?.stopSpeech() }
            }

        mediaPreemptCancellable = NotificationCenter.default
            .publisher(for: AudioSessionCoordinator.replyTTSPreemptedNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                if self.speechSynthesizer.isSpeaking {
                    self.speechSynthesizer.stopSpeaking(at: .immediate)
                }
                self.isReadingAloud = false
                self.speechPaused = false
            }

        voiceStateCancellable = VoiceOutputState.shared.$isEnabled
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self else { return }
                self.objectWillChange.send()
                if !enabled { self.stopSpeech() }
            }
    }

    deinit {
        let vmId = vmInstanceId
        logger.info("🔄SESSION [vm=\(vmId)] deinit lastKnown: \(self._deinitSnapshot)")
        let owner = String(vmId)
        Task { await ChatStore.shared.endSyncSendDeferral(owner: owner) }
        if let observer = fontChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = syncChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = backgroundSyncHoldObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = bgHintForegroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = snapshotForegroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = detachedLoopEndObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = modelBindingChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = botsChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Published State

    @Published var messages: [ChatMessage] = []
    /// "Search in Chat" for this conversation.
    lazy var chatSearch: ChatSearchController = {
        let search = ChatSearchController()
        search.viewModel = self
        return search
    }()
    /// True when a voice session contributed to the CURRENT composition (set on recording start by any
    /// path: mic tap, quick action, preference auto-entry).
    var voiceUsedInComposition = false
    @Published var inputText = "" {
        didSet {
            if inputText.isEmpty && !oldValue.isEmpty {
                voiceUsedInComposition = false
                #if DEBUG
                logger.info("🔑DRAFT [vm=\(self.vmInstanceId)] inputText CLEARED (was '\(String(oldValue.prefix(30)))') sessionId=\(self.sessionId ?? "nil") draftId=\(self.draftId ?? "nil") isProcessing=\(self.isProcessing)")
                #else
                logger.info("🔑DRAFT [vm=\(self.vmInstanceId)] inputText CLEARED (was \(oldValue.count)ch) sessionId=\(self.sessionId ?? "nil") draftId=\(self.draftId ?? "nil") isProcessing=\(self.isProcessing)")
                #endif
            }
            updateSlashMenuState()
            updateMentionMenuState()
        }
    }
    /// Caret position (character offset) published by the input text view.
    @Published var inputCaret: Int = 0 {
        didSet {
            updateMentionMenuState()
            if let p = pendingCaret, p == inputCaret {
                pendingCaret = nil
            }
        }
    }
    /// One-shot request to move the caret to a specific offset.
    @Published var pendingCaret: Int?
    /// Plain string capture of the vm state for diagnostic logging from deinit (which is nonisolated and
    /// cannot touch @Published MainActor properties).
    nonisolated(unsafe) var _deinitSnapshot: String = "isProcessing=false session=nil draft=nil"

    @Published var contextUsage: ContextUsage?
    /// One request per finished user-visible turn; the composer's Coordinator acts on each generation
    /// exactly once (debounced there).
    @Published var contextUsageHint: ContextUsageHint?
    var contextUsageHintGeneration = 0
    /// The message whose stamped usage was taken BEFORE the latest compaction in this session.
    var usageReportSupersededByCompaction: UUID?
    /// Shared by the mid-loop crossing path and the loop-end path so the two never announce the same tier
    /// twice within seconds.
    var contextTierTracker = ContextTierCrossingTracker()

    /// Calibration state for `ContextSizeMeter`.
    var contextCalibrationRatios: [String: Double] = [:]
    var lastLearnedCalibration: Double? = nil
    /// The session the in-memory ratios were learned for (see seedContextCalibration).
    var calibrationSessionId: String? = nil
    /// Per compaction marker: how many leading warm-up messages were dropped to fit.
    var warmUpDropByMarker: [String: Int] = [:]
    var contextFixedTokens = 0
    /// Whether the provider serving this session sends past `reasoningContent` back
    /// (AgentProvider.echoesReasoningContent).
    var contextEchoesReasoning = false
    /// The live provider's default output cap, for the output reserve of the watermarks.
    var contextProviderMaxOutput = 16_384
    /// The frozen trim plan: cut-off keys re-applied to every measurement and request until the next
    /// re-plan, so the request prefix (and the provider's prompt cache) stays stable.
    var trimState: ContextTrimPlanner.State?
    var trimStateSessionId: String?
    var trimStateMarkerId: String?
    /// The window the plan was sized for.
    var trimStateWindow: Int?
    /// Set when the next check must re-plan even below the trigger (after a compaction, or when the frozen
    /// plan stopped matching the history).
    var trimReplanPending = false
    /// Set once a re-plan was allowed to collapse; later re-plans for the same session and marker keep
    /// allowing it (see ContextTrimPlanner.CollapseUnlock).
    var trimCollapseUnlock: ContextTrimPlanner.CollapseUnlock?
    /// True when the re-plan just made could not collapse and recovered too little
    /// (ContextTrimPlanner.shouldEscalate).
    var lastTrimPlanEscalates = false
    /// Disk paths of what the ladder already offloaded, so re-applying a plan writes nothing.
    var trimOffloadPaths: [String: String] = [:]
    var lastDispatchEstimate = 0
    /// Model id and window of the request in flight, so a rejection is attributed to the model that
    /// received it.
    var lastDispatchModelId: String?
    var lastDispatchWindow = 0
    /// The ratio and calibrated size used for the request in flight, so its response can be scored against
    /// the prediction ([CtxMeter] actual).
    var lastDispatchRatio: Double = 1.0
    var lastDispatchPredicted = 0
    /// Whether an uncalibrated send past an extrapolated "over the window" verdict has already been spent
    /// (see the in-loop guard).
    var sentPastExtrapolatedLimitThisLoop = false

    @Published var isProcessing = false {
        didSet {
            _deinitSnapshot = "isProcessing=\(isProcessing) session=\(sessionId ?? "nil") draft=\(draftId ?? "nil")"
            if isProcessing && !oldValue {
                let owner = String(vmInstanceId)
                Task { await ChatStore.shared.beginSyncSendDeferral(owner: owner) }
                if postStopSyncHoldUntil != nil {
                    postStopSyncHoldUntil = nil
                    postStopSyncHoldTimer?.invalidate()
                    postStopSyncHoldTimer = nil
                    logger.info("[SyncHold] CLEAR — new turn started, superseding post-stop hold")
                }
                StreamingHangLogger.shared.acquire(reason: "isProcessing=true session=\(sessionId ?? "nil")")
            } else if !isProcessing && oldValue {
                beginPostStopSyncHold()
                StreamingHangLogger.shared.release(reason: "isProcessing=false session=\(sessionId ?? "nil")")
                turnWasSilentProgrammatic = programmaticSilentTurn
                programmaticSilentTurn = false
                programmaticTurnOrigin = nil  // [T-user-ask]
                publishContextUsage()
                let loopEndNow = Date()
                if let tier = contextUsage?.tier { _ = contextTierTracker.observe(tier, now: loopEndNow) }
                if !userDidCancel, !turnWasSilentProgrammatic, inputText.isEmpty,
                   let usage = contextUsage {
                    if contextTierTracker.recentlyFired(for: usage.tier, now: loopEndNow) {
                        logger.info("[ContextUsageHint] loop-end → dedup: mid-loop crossing hint for \(usage.tier) fired <\(Int(ContextTierCrossingTracker.minInterval))s ago (\(usage.usedTokens)/\(usage.windowTokens))")
                    } else {
                        contextUsageHintGeneration += 1
                        contextUsageHint = ContextUsageHint.make(usage: usage, generation: contextUsageHintGeneration,
                                                              quota: composerQuotaPart())
                        contextTierTracker.markFired(usage.tier, now: loopEndNow)
                        logger.info("[ContextUsageHint] loop-end → hint gen\(contextUsageHintGeneration) '\(contextUsageHint?.text ?? "")' (\(usage.usedTokens)/\(usage.windowTokens))")
                    }
                } else {
                    logger.info("[ContextUsageHint] loop-end → NO hint: cancel=\(userDidCancel) silent=\(turnWasSilentProgrammatic) inputEmpty=\(inputText.isEmpty) usage=\(contextUsage.map { "\($0.usedTokens)/\($0.windowTokens)" } ?? "nil")")
                }
                if !promptQueue.isEmpty && !userDidCancel {
                    startDrainIfIdle(reason: "loop-ended-with-queued-prompts")
                }
                let inTransitionWindow = transitionSuspended
                if !inTransitionWindow,
                   !streamingUIUpdatesSuspended,
                   UIApplication.shared.applicationState == .active,
                   let sid = sessionId, Self.activeSessionId == sid {
                    retrySnapshotReloadSignal.send()
                } else {
                    needsSnapshotReloadOnResume = true
                    let totalBlocks = messages.reduce(0) { $0 + $1.blocks.count }
                    let lastBlocks = messages.last?.blocks.count ?? 0
                    let reason: String
                    if streamingUIUpdatesSuspended {
                        reason = "suspended"
                    } else if UIApplication.shared.applicationState != .active {
                        reason = "backgrounded"
                    } else if let sid = sessionId, Self.activeSessionId != sid {
                        reason = "no subscriber (active=\(Self.activeSessionId?.prefix(8) ?? "nil"))"
                    } else {
                        reason = "transition window"
                    }
                    logger.info("[BlocksLost] DEFERRED retrySnapshot — \(reason) at loop end. sid=\(sessionId?.prefix(8) ?? "nil") vm=\(vmInstanceId) transitionWindow=\(inTransitionWindow) totalBlocks=\(totalBlocks) lastMsgBlocks=\(lastBlocks) msgCount=\(messages.count)")
                }
                if let sid = sessionId, Self.activeSessionId != sid {
                    logger.info("[BlocksLost] DETACHED loop end — posting reload for sid=\(sid.prefix(8)) (active=\(Self.activeSessionId?.prefix(8) ?? "nil"))")
                    NotificationCenter.default.post(name: .sessionAgentLoopDidEnd, object: sid)
                }
                if #available(iOS 17.0, *) {
                    SkillFilesystemNotifier.shared.drainIfDirty(reason: "agent turn finished")
                }
            }
        }
    }
    /// Set only while a load / pre-warm is flipping `canResume` because the persisted tail still looks
    /// interrupted - i.e.
    var isRedetectingInterruptedTail = false

    @Published var canResume = false {
        didSet {
            if oldValue != canResume, let sid = sessionId {
                if canResume {
                    SessionBadgeStore.shared.pushFront(
                        .paused, for: sid,
                        restamp: !isRedetectingInterruptedTail,
                        source: isRedetectingInterruptedTail ? .redetect : .push)
                } else {
                    SessionBadgeStore.shared.remove(.paused, for: sid)
                }
            }
            if oldValue && !canResume && pendingSyncReloadOnIdle, let sid = sessionId {
                if isTruncatingForRetry {
                    logger.info("[ReloadTrace] SKIP reason=canResume→false sid=\(sid.prefix(8)) — retry truncation in progress; deferred reload stays armed")
                } else {
                    pendingSyncReloadOnIdle = false
                    logger.info("[ReloadTrace] DRAIN reason=canResume→false sid=\(sid.prefix(8)) — replaying deferred sync reload after interrupted state cleared")
                    Task { @MainActor [weak self] in
                        await self?.reloadMessagesFromDB(reason: "deferredAfterResumeCleared")
                    }
                }
            }
        }
    }
    @Published var isSuspended = false
    /// LEGACY FALLBACK DEFAULT - never written anywhere; permanently holds `.claudeHaiku45`.
    @Published var selectedModel: LLMModel = .claudeHaiku45
    @Published var isLoadingSession = false
    /// False until the FIRST loadSession() for this vm completes.
    var hasCompletedInitialLoad = false
    @Published var errorMessage: String?

    /// Marks the in-flight turn as one the user started by tapping Retry / Resume on an EXISTING failed
    /// message, rather than by sending something new.
    var turnStartedByRetry = false

    /// Context size at which the long-context persona reminder was last appended to `agentHistory`, or nil
    /// when this session has not been reminded yet.
    var lastPersonaReminderContextTokens: Int?

    /// True when the turn that just ended was started programmatically and silently - a sub agent's
    /// progress report or completion callback arriving via `submitProgrammaticPrompt(silent:)`.
    var turnWasSilentProgrammatic = false
    /// Transient banner for one-off notices the user should see (e.g. a resumed sub agent whose definition
    /// is gone, HelperRunner).
    @Published var transientNotice: String?

    @Published var autoRetryAttempt: Int = 0
    @Published var autoRetryCountdown: Int = 0
    /// Guards the one-shot `<system-reminder>` retry when the server returns an empty response right after
    /// a tool result.
    var didInjectEmptyToolReminderThisRun = false
    /// Incremented when a model fallback occurs so the UI can animate the model name change.
    @Published var fallbackTrigger: Int = 0
    /// Signal to trigger scroll-to-bottom in views (not @Published to avoid full view diff).
    let scrollToBottomSignal = PassthroughSubject<Void, Never>()
    /// Fired when the view model wants the composer to grab keyboard focus (e.g. after a `/skill` tap fills
    /// the input - the user expects to immediately type their question without an extra tap on the field).
    let requestComposerFocusSignal = PassthroughSubject<Void, Never>()
    /// Force scroll-to-bottom AND re-enable auto-scroll.
    let forceScrollToBottom = PassthroughSubject<Void, Never>()
    /// Force scroll-to-top (first message).
    let forceScrollToTop = PassthroughSubject<Void, Never>()
    /// Signal sent when a text block transitions from empty to non-empty content.
    let blockContentFilledSignal = PassthroughSubject<(messageId: UUID, blockId: UUID), Never>()
    /// The assistant message the running agent loop is writing into; nil between loops.
    var toolFoldRunningMessageId: UUID?
    /// For the running message: the last block of every request (one LLM call) whose reply was long enough
    /// to fold the tool runs before it (`ToolFoldPlanner.isFoldSeparator`).
    var toolFoldSeparators: [UUID: Set<UUID>] = [:]
    /// Fires with the message id after a request added to `toolFoldSeparators`.
    let toolFoldSeparatorSignal = PassthroughSubject<UUID, Never>()
    /// Content offset Y published on each scroll event (for debug jitter monitoring).
    let contentOffsetYSignal = PassthroughSubject<CGFloat, Never>()
    /// Content size height delta signal (for debug jitter monitoring).
    let contentSizeDeltaSignal = PassthroughSubject<CGFloat, Never>()
    /// Fired after a retry truncation to force the message list to re-apply its diffable snapshot.
    let retrySnapshotReloadSignal = PassthroughSubject<Void, Never>()
    /// Whether the message list is scrolled near the bottom.
    @Published var isNearBottom: Bool = true

    /// Whether the viewport is already at the very first user turn's top - i.e. the up-button ("scroll to
    /// previous turn") has nowhere further up to go.
    @Published var isAtFirstTurn: Bool = false

    /// [ScrollDiag] View-layer record of a scroll-jump button's actual SwiftUI mount/unmount, so a ring
    /// dump (debug.scrollMetrics) can be diffed against the VM-side buttonsVisible.
    func recordScrollButtonRender(up: Bool, visible: Bool) {
        #if DEBUG
        ScrollMetricsRecorder.shared.record(
            kind: "btnRender",
            a: visible ? 1 : 0,
            pos: "\(up ? "up" : "down")-\(visible ? "appear" : "disappear") vmNearBottom=\(isNearBottom)")
        #endif
    }

    @Published var kernelStatus: KernelStatus = .notBooted
    /// When enabled, agent responses and tool descriptions are spoken aloud.
    var speakEnabled: Bool {
        get { VoiceOutputState.shared.isEnabled }
        set { VoiceOutputState.shared.isEnabled = newValue }
    }
    /// When enabled, uses 1-hour cache TTL instead of 5-minute for Anthropic requests.
    @Published var enhancedCacheEnabled = false

    /// Whether the Enhanced Cache toggle should be visible.
    var showEnhancedCacheToggle: Bool {
        guard let entry = resolveCurrentEntry(),
              let inst = ProviderConfigStore.shared.instance(for: entry.providerInstanceId)
        else { return false }
        guard inst.providerType == .anthropic else { return false }
        if let url = inst.customBaseURL, !url.isEmpty { return false }
        return true
    }

    // MARK: - Compact State
    /// Whether the slash command menu should be shown.
    @Published var showSlashMenu = false
    /// Filter text after "/" in the input.
    @Published var slashFilter = ""
    /// Currently highlighted index in the slash menu (-1 = none selected).
    @Published var slashMenuSelectedIndex = -1
    /// Whether a compaction is in progress.
    @Published var isCompacting = false {
        didSet {
            guard oldValue, !isCompacting, userDidCancel, !isLoadingSession,
                  !promptQueue.isEmpty else { return }
            logger.info("📨[DRAIN] compaction cancelled by Stop — \(self.promptQueue.count) queued prompt(s) remain, resuming drain")
            resumeQueueAfterCancel()
        }
    }
    /// When true, shows a prompt asking user to compact before sending.
    @Published var showCompactBeforeSendPrompt = false
    /// Global (cross-session) opt-in: when the context-capacity threshold fires, compact automatically
    /// instead of prompting - the same no-UI path shortcut sessions already use.
    @Published var autoCompactEnabled: Bool = UserDefaults.standard.bool(forKey: "autoCompactOnThreshold") {
        didSet {
            guard autoCompactEnabled != oldValue else { return }
            UserDefaults.standard.set(autoCompactEnabled, forKey: "autoCompactOnThreshold")
        }
    }
    /// When true, shows a prompt telling user to start a new session or clear chat.
    @Published var showContextExhaustedPrompt = false
    /// Message text held back while the compact-before-send prompt is shown.
    var pendingSendText: String?
    /// Attachments held back while the compact-before-send prompt is shown.
    var pendingSendAttachments: [InputAttachment] = []
    /// True when `pendingSendText` came from the composer, i.e. the user typed it.
    var pendingSendIsFromComposer = false
    /// When true, skip the needsCompactBeforeSend check (used after compactAndSend to avoid loop).
    var skipCompactCheck = false
    /// [WP-6C] True while a Bot main-thread rollover is creating the next part and seeding its handoff.
    var isRollingOverBotPart = false
    /// Sends held while `isRollingOverBotPart` is true; each is delivered to the new part in order once its
    /// handoff is seeded.
    var deferredRolloverSends: [(text: String, attachments: [InputAttachment], fromComposer: Bool)] = []
    /// When false, memory_write tool calls are skipped (returns "Memory disabled") in this session.
    @Published var memoryEnabled = true

    // MARK: - Session Stats
    /// Accumulated streaming duration (seconds) for output token speed calculation.
    var sessionStreamDuration: TimeInterval = 0
    /// Total output tokens produced during streaming (for speed calculation).
    var sessionStreamOutputTokens: Int = 0
    /// Cumulative cache read tokens across all API calls in this session.
    var sessionCacheReadTokens: Int = 0
    /// Cumulative cache write (creation) tokens across all API calls in this session.
    var sessionCacheWriteTokens: Int = 0
    /// Cumulative input tokens (excl. cache) across all API calls in this session.
    var sessionInputTokens: Int = 0
    /// Cumulative output tokens across all API calls in this session.
    var sessionOutputTokens: Int = 0

    @Published var toolSnapshots: [ToolSnapshotItem] = []

    // Attachments
    @Published var attachments: [InputAttachment] = []
    /// [Psyche#433] The composer holds something worth keeping when the user leaves: non-blank text (which
    /// also covers `[Pasted#N]` placeholders, whose buffer lives on this VM) or an attachment.
    var hasUnsentDraft: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
    }
    /// Number of videos currently being imported from the photo picker.
    @Published var loadingVideoCount = 0

    @Published var pastedTexts: [PastedText] = []
    var nextPasteId = 1

    /// Old iOS releases visibly jitter when the actively streaming markdown block re-self-sizes during user
    /// scroll/deceleration.
    struct DeferredStreamingTextUpdate {
        let messageId: UUID
        let blockId: UUID
        let text: String
        let parsedMarkdown: MarkdownContent?
        let cacheAttributedString: Bool
    }
    var deferredStreamingTextUpdates: [DeferredStreamingTextUpdate] = []
    var streamingUIUpdatesSuspended = false

    /// Set when `isProcessing` transitions to false but `retrySnapshotReloadSignal` cannot fire because
    /// `streamingUIUpdatesSuspended` is true.
    var needsSnapshotReloadOnResume = false

    /// Fired on the main thread whenever `streamingUIUpdatesSuspended` transitions from true → false, from
    /// any path (scroll-settle resume, transition resume, explicit clear).
    var onStreamingUIUpdatesResumed: (() -> Void)?

    /// Installed by the message-list Coordinator: the rows around what the user is looking at, for voice
    /// correction's on-screen context.
    var captureViewportSnapshot: (() -> ViewportSnapshot?)?

    /// True while this vm is the OUTGOING side of a session-switch transition.
    var transitionSuspended = false

    /// True for the synchronous window of `retryFromMessage` / `retryFromToolBlock`: from the moment the
    /// implementation start clearing `canResume` / truncating `messages` until the DB truncation
    /// (`deleteMessagesAfter`) has completed.
    var isTruncatingForRetry = false

    // MARK: - Browser
    /// `var`, not `let`: a helper (child) vm adopts its PARENT's pool so both agents browse in one tab set
    /// (T-p2-shared-workspace).
    var browserTabPool = BrowserTabPool()
    /// When true, the agent loop pauses at the next checkpoint to let the user operate the browser.
    @Published var browserTakeoverActive = false

    // MARK: - Prompt Queue
    /// Prompts queued by the user while the agent loop is running.
    @Published var promptQueue: [QueuedPrompt] = []

    // MARK: - Speech

    let speechSynthesizer = AVSpeechSynthesizer()
    lazy var speechDelegate = SpeechFinishedDelegate()
    /// True when speech is paused (not stopped).
    @Published var speechPaused = false

    /// Accumulates reasons for provider fallbacks within a single attempt, consumed by runAgentLoop to
    /// insert info blocks.
    var fallbackReasons: [(model: String, instance: String, reason: String)] = []

    /// Model and provider each agent provider object of this conversation was built for, by entry id.
    var providerIdentities: [String: ProviderAvailabilityRules.Identity] = [:]

    /// True when the synthesizer is actively speaking or has queued utterances.
    var isSpeaking: Bool {
        speechSynthesizer.isSpeaking
    }

    /// Current read-replies speed multiplier, mirrored for the player control.
    @Published var speechSpeed: Float = VoiceOutputPreferences.speedMultiplier

    /// True once the first reply utterance has been handed to a TTS engine - used by the player control to
    /// collapse from expanded to compact on first speak.
    @Published var isReadingAloud = false

    /// Whether the floating speech player control is expanded (vs compact).
    @Published var speechPlayerExpanded = false

    /// Per-reply snapshot of the TTS engine choice; cleared at each reply start.
    var replyUsesCloudTTS: Bool?

    /// True once this turn (one user send, spanning ALL agent-loop iterations) has cleared the previous
    /// turn's TTS leftovers.
    var hasClearedTTSForCurrentTurn = false

    // MARK: - Private

    /// Approximate current time string, rounded to the hour for cache stability.
    var _cachedTimeString: String = ""
    var _cachedTimeDate: Date = .distantPast

    /// Session ID for persistence integration.
    var sessionId: String? {
        didSet {
            if helperConfig == nil { browserTabPool.sessionId = sessionId }
            openCodeSessionBox.value = sessionId
        }
    }

    /// Off-MainActor mirror of `sessionId`, read by the OpenCode channel's per-request header hook.
    let openCodeSessionBox = OpenCodeSessionBox()

    /// The draft ID assigned by the parent view (e.g. "__new__<UUID>").
    var draftId: String?

    /// Source tag written to the session record on creation (e.g. "shortcut").
    var sessionSource: String?

    /// Suppresses the *generic* background-completion notification for this run, because a Shortcuts intent
    /// already posts its own via `ShortcutNotification`.
    var suppressGeneralCompletionNotification: Bool = false

    /// Model group to bind when creating a new session (from long-press FAB).
    var initialGroupId: String?

    /// Currently active session ID - accessible from anywhere for psyche:// URL resolution.
    nonisolated(unsafe) static var activeSessionId: String?
    /// REPRO-DIAG(2026-05-16): global round counter - each runAgentLoop invocation bumps this.
    nonisolated(unsafe) private static var diagRoundCounter: Int = 0
    nonisolated static func bumpDiagRound() -> Int {
        diagRoundCounter &+= 1
        return diagRoundCounter
    }
    nonisolated static func currentDiagRound() -> Int { diagRoundCounter }
    /// Timestamp when onAppear fires - used to measure end-to-end load latency.
    nonisolated(unsafe) static var onAppearTimestamp: CFAbsoluteTime = 0

    /// Number of title generation attempts for this session (max 3).
    var titleGenAttempts = 0
    /// Whether a title generation request is currently in-flight.
    var isTitleGenerating = false

    /// Generation token for the detached title-generation Task.
    var titleGenEpoch: UInt = 0

    /// Unified conversation history used by both Anthropic and Gemini agent loops.
    var agentHistory: [AgentMessage] = []

    #if DEBUG
    /// High-water mark of how many agentHistory entries the Debug `📋 agentHistory[i]` dump has already
    /// printed.
    var lastDumpedAgentHistoryCount: Int = 0
    #endif

    /// Detects tool-call loops (repeated unknown tools, no-progress polling, runaway retries) and either
    /// injects warnings or short-circuits execution.
    let toolLoopDetector = ToolLoopDetector()

    // MARK: - Cache Keep-Alive State
    /// Snapshot of agent loop state for cache keep-alive warmup requests.
    var keepAliveHistory: [AgentMessage] = []
    var keepAliveSystemPrompt: String?
    var keepAliveTools: [AgentToolDefinition] = []

    // MARK: - Compact Marker (Phase B)
    /// Cached latest compact marker for this session.
    var cachedLatestMarker: CompactMarker?
    /// Per-part verdicts of the context-offload scanner, so a re-trigger does not re-judge and re-tokenize
    /// the whole history.
    let offloadScanCache = OffloadScanCache()
    /// The session's persisted model id (from ChatStore.getSession).
    var cachedSessionModelId: String = ""
    /// The ModelEntry used in the current/last agent loop, for rebuilding the provider.
    var keepAliveEntry: ModelEntry?
    /// Pending thought signatures loaded from persisted session, keyed by tool call ID.
    var pendingThoughtSignatures: [String: ToolCallMetadata] = [:]
    var currentTask: Task<Void, Never>?
    var compactTask: Task<Void, Never>?

    /// Which entry point started the compaction `compactTask` is currently holding.
    enum CompactOrigin {
        /// `/compact` slash command, or the toolbar item.
        case slashCommand
        /// Long-press a message → "Compact Above".
        case longPress
        /// User sent a message that needed compaction first; prompts are queued.
        case beforeSend
        /// Debug JSON-RPC (DEBUG builds only).
        case debugRPC
    }
    var compactOrigin: CompactOrigin?
    var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    /// Process-wide count of LIVE `beginBackgroundTask` grants, so crash diagnostics can report whether a
    /// real `UIBackgroundTaskIdentifier` was held.
    @MainActor
    private(set) static var liveBackgroundTaskCount = 0

    @MainActor
    static func noteBackgroundTaskBegan() { liveBackgroundTaskCount += 1 }

    @MainActor
    static func noteBackgroundTaskEnded() {
        liveBackgroundTaskCount = max(0, liveBackgroundTaskCount - 1)
    }
    /// Tracks how many blocks on the current assistant message have been fully committed to agentHistory.
    var committedBlockCount: Int = 0
    /// The committedBlockCount before the current/last iteration started.
    var prevCommittedBlockCount: Int = 0
    /// Set by cancel() so the task's error handler knows this was a user stop.
    var userDidCancel = false
    /// Whether a turn's error epilogue is looking at the end of a Stop rather than a real failure.
    var turnWasStopped: Bool { userDidCancel || Task.isCancelled }
    /// Set when the user stops a sub agent from its card rather than stopping this conversation outright.
    var delegationResultsMuted = false
    /// True while the current turn was started by `submitProgrammaticPrompt(silent: true)`; suppresses the
    /// send and completion haptics for that turn only.
    var programmaticSilentTurn = false
    /// Origin of a programmatic prompt that STARTED the current run (Shortcut / CLI / job) - such a run has
    /// no one to ask, so user_ask is not exposed.
    var programmaticTurnOrigin: ProgrammaticPromptOrigin?
    /// Whether this run exposes user_ask, decided with the tool list so the system prompt's fragment agrees
    /// with it for the whole run.
    var userAskExposedThisRun: Bool?
    /// This run exposes user_ask in deferred mode (no one can answer while it runs): the call returns
    /// `deferred` at once.
    var userAskDeferredThisRun: Bool?
    /// user_ask was called in this run (any outcome), so a question in the final text is not a missed ask.
    var userAskAskedThisRun = false
    /// The assistant row (tool_use included) of the tool batch now executing, and its tool ids - the loop
    /// writes that row only after the batch, so user_ask keeps a copy for recovery after a kill.
    var currentBatchAssistantRaw: RawMessage?
    var currentBatchToolUseIds: [String] = []
    /// Non-nil on a helper (child) vm.
    var helperConfig: HelperConfig?
    /// What the latest served turn of this vm's loop actually ran on (entry after fallback + the
    /// API-reported model).
    @Published var lastEffectiveModel: EffectiveModelRecord?
    /// Set by the parent's budget watcher when a helper's wall-clock budget runs out: the loop then gives
    /// the child ONE more turn without tools to write its deliverable (see runAgentLoop).
    var helperWrapUpRequested = false
    /// Set by HelperRunner right before it cancels this helper because the budget AND the wrap-up grace ran
    /// out.
    var helperStoppedForTimeout = false
    /// The loop sent this helper its one-shot closing request after a turn that ended with no text.
    var helperClosingAttempted = false
    /// Course corrections the parent queued for a running sub agent, delivered at the top of its next loop
    /// turn.
    var pendingSteerMessages: [String] = []
    /// Ids of queued prompts that arrived through `submitProgrammaticPrompt(silent: true)`.
    var silentQueuedPromptIds = Set<UUID>()
    /// Preset first steps of scheduled fires handed to this session, keyed by job id, waiting for the
    /// request that answers the fire's envelope (see `takePresetToolStream`).
    var pendingPresetToolCalls: [String: ScheduledPresetToolCallRequest] = [:]
    /// Reentrancy guard for `drainQueuedPrompts()`.
    var isDrainingQueue = false
    /// A drain was requested while another task held `isDrainingQueue`; the holder re-offers it when it
    /// releases the guard.
    var drainRequestedWhileBusy = false
    /// True while a post-compact queue drain has been scheduled (task created) but not finished.
    var postCompactDrainPending = false
    /// When non-nil, the next send() acts as an edit: truncates conversation from this message index and
    /// re-sends.
    @Published var editingMessageIndex: Int?
    /// The edited bubble's id and its pre-edit text, captured by editMessage() and cleared with
    /// editingMessageIndex.
    var editingMessageId: UUID?
    var editingOriginalText: String?
    /// Bubbles an edit / delete-from-here removed while their send() had not yet appended the history entry
    /// (`awaitingHistoryEntry`).
    var abandonedPendingSendIds: Set<UUID> = []
    /// Set when the background task expires mid-agent-loop; cleared on resume.
    var backgroundSuspended = false
    /// Continuation used to pause the agent loop while suspended in background.
    var foregroundContinuation: CheckedContinuation<Void, Never>?
    /// Continuation used to pause the agent loop during browser takeover (between turns).
    var takeoverContinuation: CheckedContinuation<Void, Never>?
    /// Continuation used to pause mid-action when the user takes over during a browser action.
    var midActionTakeoverContinuation: CheckedContinuation<Void, Never>?
    /// Timeout task for mid-action takeover (5 minutes).
    var takeoverTimeoutTask: Task<Void, Never>?
    var foregroundObserver: NSObjectProtocol?
    /// Timer that logs tool execution status while the app is backgrounded.
    var backgroundStatusTimer: Timer?
    let defaultCommandTimeout: TimeInterval = 900 // 15 minutes
    /// PID of the currently running shell command (0 = none).
    @Published var runningCommandPid: Int32 = 0
    /// Start time of the currently running command (nil = no command running).
    @Published var commandStartTime: Date?
    /// Set to `true` when the user explicitly stops a running command via the stop button.
    var commandCancelledByUser = false

    /// Number of shell_execute tools currently in their pre-execution `delay` countdown.
    var toolDelayWaitCount = 0

    /// True while at least one shell_execute tool is in its pre-execution `delay` countdown.
    var toolDelayWaitActive: Bool { toolDelayWaitCount > 0 }

    /// Whether at least one enabled provider instance exists (has selectable models).
    var isReady: Bool {
        ProviderConfigStore.shared.instances.contains { $0.isEnabled }
    }

    // MARK: - Session Persistence

    /// Load an existing session's messages from the database and rebuild UI + agent history.
    var lastKnownDbSortOrder: Int = 0
    /// Tracks the DB message count so the implementation can detect remote deletions (retry propagation).
    var lastKnownDbCount: Int = 0
    /// Hash of the (id, sort_order) pairs from the last DB load.
    var lastKnownDbOrderHash: Int = 0
    /// Number of assistant turns in `agentHistory` at the moment the implementation LAST marked this
    /// session unread.
    var lastBadgedAssistantTurnCount: Int = -1

    // MARK: - Slash Commands (stored state)

    /// Set by the slash-command handler to ask the view to show the "Clear Chat?".
    @Published var clearChatConfirmRequested = false

    /// Text saved before showing slash menu over existing input.
    var savedInputBeforeSlash: String?
    /// Caret offset saved alongside `savedInputBeforeSlash`.
    var savedCaretBeforeSlash: Int?

    // MARK: - File Mention (`@`) Menu

    /// Whether the `@`-file menu is visible.
    @Published var showMentionMenu = false
    /// Currently highlighted row index (-1 = none).
    @Published var mentionSelectedIndex: Int = -1
    /// Live filter extracted from the active `@<token>` in the input.
    @Published var mentionFilter: String = ""
    /// The `@` character's UTF-16 offset in `inputText` for the currently active trigger.
    var mentionAnchor: Int = -1

    // MARK: - Bot Binding (WP-4)

    /// Non-nil when this session belongs to a first-class Bot.
    @Published var activeBotId: String? = nil
    /// Live snapshot of the owning Bot profile, kept current via `.botsDidChange`.
    @Published var activeBotProfile: BotProfile? = nil
    /// 1-based continuous segment index for the owning Bot (Part 1, Part 2, …).
    @Published var activeBotSegmentIndex: Int? = nil
    /// Fires when `/new-part` creates the Bot's next segment so the host view can navigate to it.
    let botSegmentSwitchedSignal = PassthroughSubject<ChatSession, Never>()

    /// Effective tool gates: the global Tools switches AND the owning Bot's policy, read by the system
    /// prompt, tool schema and prompt fragments so all three always agree.
    var effectiveShellToolEnabled: Bool {
        policyBotProfile?.toolPolicy.shellEnabled ?? true
    }
    var effectiveBrowserToolEnabled: Bool {
        Self.toolEnabled(.browser) && (policyBotProfile?.toolPolicy.browserEnabled ?? true)
    }
    var effectiveSubAgentsToolEnabled: Bool {
        Self.toolEnabled(.agents) && (policyBotProfile?.toolPolicy.subAgentsEnabled ?? true)
    }
    var effectiveMemoryEnabled: Bool {
        memoryEnabled && (policyBotProfile?.toolPolicy.memoryEnabled ?? true)
    }

    /// The Bot whose tool policy governs this VM.
    var policyBotProfile: BotProfile? {
        if let own = activeBotProfile { return own }
        guard let parentSid = helperConfig?.parentSessionId,
              let parent = ViewModelCache.shared.get(for: parentSid),
              parent !== self else { return nil }
        return parent.activeBotProfile
    }

    /// Execution-time counterpart of the schema gates above, for the owning Bot's policy only (legacy
    /// sessions and the global Tools switches keep their existing behaviour).
    func botPolicyDenial(forTool toolName: String, args: [String: Any] = [:]) -> String? {
        if let profile = policyBotProfile {
            if BotPausePolicy.isPaused(profile) {
                return BotPausePolicy.pausedMessage
            }
            if profile.toolsOff.contains(toolName) {
                return "\"\(toolName)\" is turned off for this Bot"
            }
        }
        guard let policy = policyBotProfile?.toolPolicy else { return nil }
        switch toolName {
        case "shell_execute" where !policy.shellEnabled:
            return "shell access is disabled for this Bot"
        case "shell_execute":
            if let command = args["command"] as? String,
               let server = BotMCPCommandGuard.firstDisallowedServer(
                   inShellCommand: command, allowed: policy.allowedMCPServerIds.map { Set($0) }) {
                return "MCP server '\(server)' is not enabled for this Bot"
            }
            return nil
        case "browser_use" where !policy.browserEnabled:
            return "the browser is disabled for this Bot"
        case "memory_write" where !policy.memoryEnabled,
             "memory_get" where !policy.memoryEnabled:
            return "memory is disabled for this Bot"
        case SubAgentDefinition.toolName where !policy.subAgentsEnabled:
            return "sub-agents are disabled for this Bot"
        default:
            return nil
        }
    }

    /// In-memory thinking level for sessions not yet persisted (no sessionId yet). nil = user hasn't
    /// explicitly set one; fall back to the default group's level.
    var pendingThinkingLevel: ThinkingLevel?

    /// Append an ephemeral system info message (not sent to LLM).
    func appendSystemInfo(_ text: String, icon: String) {
        let msg = ChatMessage(role: .systemInfo, content: text)
        msg.systemIcon = icon
        messages.append(msg)
    }

}
