import SwiftUI
import UIKit
import AVFoundation
import Speech

// MARK: - VoiceInputViewModel

/// (#144/#134/#142) Why a voice utterance produced no text.
enum VoiceInputFailure: Equatable {
    /// Capture stopped with less than `minSegmentSeconds` of audio.
    case tooShort(seconds: Double)
    /// Audio was sent and the request SUCCEEDED, but the transcript was empty.
    case noSpeechRecognized
    /// Recognition result arrived while the user was hand-editing the transcript, so appending would have
    /// clobbered their edit.
    case droppedWhileEditing
    /// Microphone permission denied.
    case micPermissionDenied
    /// Mic is granted but Speech recognition is not - on-device ASR cannot run.
    case speechPermissionDenied
    /// No usable ASR provider could be constructed (missing API key / bad config).
    case noUsableProvider
    /// The provider chain ran and every candidate threw.
    case transcribeFailed(String)
    /// Starting the audio engine failed.
    case startFailed(String)

    /// User-facing, already-localized.
    var message: String {
        switch self {
        case .tooShort:
            return AppLocalized("Too short — hold on and speak a little longer",
                          comment: "Voice input: recording below the minimum length, discarded")
        case .noSpeechRecognized:
            return AppLocalized("No speech recognized — please try again",
                          comment: "Voice input: ASR succeeded but returned an empty transcript")
        case .droppedWhileEditing:
            return AppLocalized("Speech ignored while editing — finish editing first",
                          comment: "Voice input: result discarded because the user was editing the transcript")
        case .micPermissionDenied:
            return AppLocalized("Microphone access denied — enable it in Settings",
                          comment: "Voice input: microphone permission denied")
        case .speechPermissionDenied:
            return AppLocalized("Speech recognition access denied — enable it in Settings",
                          comment: "Voice input: Speech recognition permission denied")
        case .noUsableProvider:
            return AppLocalized("No usable speech-to-text model — check the voice settings",
                          comment: "Voice input: no ASR provider could be built (missing key/config)")
        case .transcribeFailed(let detail):
            return detail
        case .startFailed(let detail):
            return detail
        }
    }

    /// SF Symbol for the toast.
    var systemImage: String {
        switch self {
        case .noSpeechRecognized, .tooShort: return "waveform.slash"
        case .micPermissionDenied, .speechPermissionDenied: return "mic.slash.fill"
        case .droppedWhileEditing: return "pencil.slash"
        default: return "exclamationmark.triangle.fill"
        }
    }

    /// Stable tag for log grepping - the field diagnosis handle for #134/#142.
    var logTag: String {
        switch self {
        case .tooShort: return "tooShort"
        case .noSpeechRecognized: return "noSpeechRecognized"
        case .droppedWhileEditing: return "droppedWhileEditing"
        case .micPermissionDenied: return "micPermissionDenied"
        case .speechPermissionDenied: return "speechPermissionDenied"
        case .noUsableProvider: return "noUsableProvider"
        case .transcribeFailed: return "transcribeFailed"
        case .startFailed: return "startFailed"
        }
    }
}

/// (#144) Thrown when every ASR candidate was skipped because no provider could be constructed (missing
/// API key / bad config).
struct NoUsableASRProviderError: LocalizedError {
    var errorDescription: String? { VoiceInputFailure.noUsableProvider.message }
}

/// The user skipped an ASR attempt that had no result after `VoiceInputViewModel.asrStallThreshold`.
struct VoiceASRSkippedError: LocalizedError {
    var errorDescription: String? {
        AppLocalized("Skipped a voice model that stopped responding",
                     comment: "Voice ASR: the user skipped a model with no response")
    }
}

@MainActor
final class VoiceInputViewModel: ObservableObject {

    enum State: Equatable {
        case waiting
        case recording
        case processing
        case result
    }

    @Published var state: State = .waiting {
        didSet {
            if state != .recording {
                cancelTipCycle()
            }
            if (state == .waiting && !transcript.isEmpty) || state == .result {
                beginResultTipCycle()
            }
        }
    }
    @Published var transcript: String = ""
    @Published var waveformLevels: [Float] = Array(repeating: 0.1, count: 20)
    @Published var rippleScale: [CGFloat] = [1.0, 1.0, 1.0]
    /// Inline mode: user double-tapped the transcript to correct it by keyboard.
    @Published var isEditingTranscript = false

    /// [voice-correction §5] Transcript as it was when the user entered edit mode.
    private var editSnapshot: String = ""
    /// True when microphone permission was denied - surfaced so the UI can prompt the user to enable it in
    /// Settings instead of silently doing nothing.
    @Published var permissionDenied = false
    /// Non-nil when starting the mic engine failed.
    @Published var startError: String?
    /// Non-nil when the last transcription request failed - shown as a tip so the user sees WHY.
    @Published var transcribeError: String?

    /// One utterance whose transcription failed (error or timeout).
    struct FailedUtterance: Identifiable, Equatable {
        let id = UUID()
        let audio: Data
        let seconds: Double
        let reason: String
    }
    /// Failed utterances awaiting a Retry / Discard decision, oldest first.
    private var failedUtterances: [FailedUtterance] = [] {
        didSet { retryPrompt = failedUtterances.first }
    }
    /// The utterance the panel is currently asking about (drives the alert).
    @Published private(set) var retryPrompt: FailedUtterance?

    /// (#144) Last reason a voice utterance produced no text.
    @Published var lastFailure: VoiceInputFailure?

    /// Surface a failure: log it with a greppable tag and toast it.
    func report(_ failure: VoiceInputFailure, silent: Bool = false) {
        lastFailure = failure
        VoiceLog.log("[voice-failure] \(failure.logTag): \(failure.message)")
        guard !silent else { return }
        PsycheToast.show(failure.message, duration: 2.2, systemImage: failure.systemImage)
    }

    /// Total recording session cap (5 minutes).
    private static let maxTotalRecordingSeconds: TimeInterval = 300
    private var totalRecordingTimer: Timer?
    /// Preferred recognition language code (e.g. "zh", "en").
    @Published var language: String = VoiceLanguages.lastUsed {
        didSet {
            guard language != oldValue else { return }
            VoiceLanguages.lastUsed = language
        }
    }
    /// Recording-label phase: on recording start the implementation first show "Tap to pause" (so the pause
    /// affordance is obvious), then after a short delay switch to the steady "Listening…" label and keep it
    /// there.
    @Published var recordingTipIndex: Int = 0
    @Published var resultTipIndex: Int = 0
    private var tipCycleTimer: Timer?
    /// Monotonic token so a stale 3s delay cannot flip the label after the user stopped and restarted
    /// recording in the meantime.
    private var listeningLabelToken = 0
    /// Bumped after a send (clearAndRearm) so the inline view can collapse from expand → compact mode once
    /// the recognized text has been dispatched.
    @Published var collapseAfterSendToken = 0

    private let logger = AppLogger(category: "VoicePanel")
    private let vad = VoiceActivityDetector()
    private var inputProvider: (any VoiceInputCapable)?
    /// The resolved model entry - passed to VoiceInputRequest so the provider can detect chat-based ASR
    /// (audio+text multimodal models vs dedicated Whisper).
    private var inputResolvedModel: LLMModel?
    /// Ordered ASR fail-over candidates from the configured input group (override first, then group members
    /// per the group's routing strategy).
    private var inputCandidates: [ModelEntry] = []
    /// STICKY fail-over (mirrors VoiceOutputPlayer and the text agent loop): once a segment succeeds on a
    /// model, later segments start there - only advance when IT fails.
    private var stickyInputEntryId: String?
    /// Per-capture-session seed for the group's loadBalance rotation, re-rolled each time the panel
    /// prepares so sessions spread across group members.
    private var inputLoadBalanceSeed = 0

    // MARK: [T-voice-asr-stall-skip] Stalled-attempt skip

    /// How long one ASR attempt may run without a result before the panel offers to skip to the next voice
    /// model.
    static let asrStallThreshold: TimeInterval = 5

    /// True while ≥1 transcription attempt is past `asrStallThreshold` AND has a next model to go to.
    @Published private(set) var isASRStalled = false

    /// Set when the user skipped past the last candidate onto System ASR: later segments in this capture
    /// session go straight to System instead of queueing on the model that just hung again.
    private var systemASRPinned = false

    private lazy var asrAttempts: SkippableASRAttempts = {
        let attempts = SkippableASRAttempts(stallThreshold: Self.asrStallThreshold)
        attempts.onStallChange = { [weak self] stalled in self?.isASRStalled = stalled }
        attempts.log = { VoiceLog.log($0) }
        return attempts
    }()

    /// Auto-stop the mic after this many seconds with no detected speech, so a forgotten-open mic does not
    /// record (and drain battery) indefinitely.
    private static let idleTimeout: TimeInterval = 30
    /// Auto-stop the mic this long after the app is backgrounded.
    private static let backgroundTimeout: TimeInterval = 15
    private var idleTimer: Timer?
    private var backgroundTimer: Timer?
    private var didObserveLifecycle = false

    /// Inline mode: append each VAD segment to the running transcript instead of replacing, and notify the
    /// host so the input box can mirror the text.
    var accumulate = false
    var onTranscript: ((String) -> Void)?

    init() {
        vad.delegate = self
        observeLifecycle()
    }

    deinit {
        idleTimer?.invalidate()
        backgroundTimer?.invalidate()
        finishPollTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Idle / background auto-stop

    private func observeLifecycle() {
        guard !didObserveLifecycle else { return }
        didObserveLifecycle = true
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(appDidEnterBackground),
                       name: UIApplication.didEnterBackgroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(appWillEnterForeground),
                       name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    /// (Re)start the no-speech idle timer.
    private func resetIdleTimer() {
        idleTimer?.invalidate()
        guard vad.isRunning else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: Self.idleTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.vad.isRunning else { return }
                if self.vad.isSpeaking {
                    VoiceLog.log("idle timer fired but speech is active (t=\(String(format: "%.1f", self.vad.runningDuration))s) — rescheduling")
                    self.resetIdleTimer()
                    return
                }
                VoiceLog.log("idle \(Int(Self.idleTimeout))s with no speech — auto-stopping mic")
                self.stopListening()
            }
        }
    }

    private func cancelIdleTimer() {
        idleTimer?.invalidate(); idleTimer = nil
    }

    @objc private func appDidEnterBackground() {
        guard vad.isRunning else { return }
        backgroundTimer?.invalidate()
        backgroundTimer = Timer.scheduledTimer(withTimeInterval: Self.backgroundTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.vad.isRunning else { return }
                VoiceLog.log("backgrounded \(Int(Self.backgroundTimeout))s — auto-stopping mic")
                self.stopListening()
            }
        }
    }

    @objc private func appWillEnterForeground() {
        backgroundTimer?.invalidate(); backgroundTimer = nil
        guard vad.isRunning, !vad.isCapturing else { return }
        VoiceLog.log("foreground: capture died while backgrounded (interrupted) — resetting to idle")
        stopListening()
        startError = AppLocalized("Recording was interrupted — tap the mic to resume",
                                  comment: "Voice capture interrupted")
    }

    // MARK: - Control

    /// Re-resolve the ASR provider (e.g. after the user switches engine).
    func refreshInputProvider() {
        resolveInputCandidates(reseed: false)
    }

    /// Resolve the fail-over candidate chain and point `inputProvider` / `inputResolvedModel` at the ACTIVE
    /// candidate (sticky first).
    private func resolveInputCandidates(reseed: Bool) {
        if reseed { inputLoadBalanceSeed = Int.random(in: 0..<Int.max) }
        if systemASRPinned {
            VoiceLog.log("ASR: candidates re-resolved — leaving the System ASR fallback")
            systemASRPinned = false
        }
        inputCandidates = VoiceProviderResolver.resolvedInputCandidates(loadBalanceSeed: inputLoadBalanceSeed)
        if let sticky = stickyInputEntryId, !inputCandidates.contains(where: { $0.id == sticky }) {
            stickyInputEntryId = nil
        }
        let active = activeInputEntry()
        inputProvider = active.flatMap { VoiceProviderResolver.inputProvider(for: $0) }
            ?? SystemVoiceProvider.shared
        inputResolvedModel = active?.model
        VoiceLog.log("ASR candidates: [\(inputCandidates.map { $0.model.displayName }.joined(separator: ", "))] active=\(active?.model.displayName ?? "System") sticky=\(stickyInputEntryId ?? "none")")
    }

    /// The candidate the next segment will try FIRST (sticky, else chain head).
    private func activeInputEntry() -> ModelEntry? {
        if let sticky = stickyInputEntryId,
           let e = inputCandidates.first(where: { $0.id == sticky }) { return e }
        return inputCandidates.first
    }

    /// Candidates in try-order for one transcription: the sticky model first, then the rest of the chain
    /// wrapped around (one full round per segment).
    private func orderedInputCandidates() -> [ModelEntry] {
        guard let sticky = stickyInputEntryId,
              let i = inputCandidates.firstIndex(where: { $0.id == sticky }), i > 0 else {
            return inputCandidates
        }
        return Array(inputCandidates[i...] + inputCandidates[..<i])
    }

    /// Called when the inline voice view appears.
    func prepare() {
        ProviderConfigStore.shared.ensureDefaultVoiceInputGroup()
        ProviderConfigStore.shared.ensureDefaultVoiceOutputGroup()
        resolveInputCandidates(reseed: true)
        permissionDenied = (VoiceActivityDetector.microphonePermission == .denied)
        state = .waiting
        prewarmIfSystem()
    }

    /// Pre-warm the on-device recognizer when the active ASR is the System provider (no-op for cloud
    /// providers).
    private func prewarmIfSystem() {
        if let sys = inputProvider as? SystemVoiceProvider {
            sys.prewarm(language: language)
        }
    }

    /// True when the resolved ASR is Apple's on-device recognizer - the only case where Speech permission
    /// matters.
    private var willUseSystemASR: Bool {
        inputProvider == nil || inputProvider is SystemVoiceProvider
    }

    func stopListening() {
        vad.stop()
        state = .waiting
        listeningLabelToken &+= 1
        cancelTipCycle()
        recordingTipIndex = 0
        cancelIdleTimer()
        backgroundTimer?.invalidate(); backgroundTimer = nil
        VoiceModePreference.shared.isCapturing = false
    }

    /// Mic button: start listening on the first tap (requesting permission if needed), then toggle
    /// pause/resume.
    func handleMainButtonTap() {
        abandonFinishForSend(.recordingRestarted)
        VoiceLog.log("[VoiceInputDebug] handleMainButtonTap called, state=\(state), vad.isRunning=\(vad.isRunning), isSpeaking=\(vad.isSpeaking), runningDuration=\(String(format: "%.1f", vad.runningDuration))s, ttsPlaying=\(VoiceOutputPlayer.shared.isPlaying), micPerm=\(VoiceActivityDetector.microphonePermission)")
        if vad.isCapturing {
            pauseCapture()
            return
        }
        let mic = VoiceActivityDetector.microphonePermission
        VoiceLog.log("mic permission: \(mic), speech permission: \(SystemVoiceProvider.speechAuthStatus)")
        switch mic {
        case .granted:
            Task {
                await self.ensureSpeechAuthReportingDenial()
                self.prewarmIfSystem()
                self.startVAD()
            }
        case .undetermined:
            Task { await requestPermissionAndStart() }
        case .denied:
            permissionDenied = true
            report(.micPermissionDenied)
        }
    }

    /// Pause capture, handing everything captured so far to recognition.
    private func pauseCapture(rawFallback: Bool = true) {
        let wasSpeaking = vad.isSpeaking
        let duration = vad.runningDuration
        vad.flush()
        if rawFallback && !wasSpeaking && duration > 1.0 {
            VoiceLog.log("VAD fallback: isSpeaking was false but mic ran \(String(format: "%.1f", duration))s — flushing raw buffer")
            vad.flushRawFallback()
        }
        DispatchQueue.main.async { [weak self] in self?.flushPendingSegments() }
        vad.stop()
        state = .waiting
        listeningLabelToken &+= 1
        cancelTipCycle()
        recordingTipIndex = 0
        VoiceModePreference.shared.isCapturing = false
        cancelTotalRecordingTimer()
    }

    // MARK: - Finish before send [T-voice-send-waits-for-asr]

    /// True while a send is waiting for capture to stop and ASR to finish.
    @Published private(set) var isFinishingForSend = false
    /// The one pending wait, by attempt number.
    private var sendGate = VoiceSendGate()
    private var finishCompletion: (@MainActor (Bool) -> Void)?
    private var finishPollTimer: Timer?

    /// Anything captured that has not become transcript text yet: the mic is still capturing, audio is held
    /// below the segment threshold, or a transcription is in flight.
    var hasUntranscribedAudio: Bool {
        (vad.isCapturing && speechAwaitingSegment) || !pendingSegments.isEmpty || pendingTranscriptions > 0
    }

    /// Speech was detected and has not been handed over as a segment yet. `state == .recording` cannot
    /// answer this: it is set the moment the mic starts.
    private var speechAwaitingSegment = false

    /// Longest a send waits for recognition before giving up.
    static let finishForSendTimeout: TimeInterval = 60

    /// Called when the user taps Send while voice input still owes text.
    func finishCaptureForSend(completion: @escaping @MainActor (Bool) -> Void) {
        guard !sendGate.isWaiting else {
            VoiceLog.log("[voice-send] finish already pending — ignoring repeated send")
            return
        }
        guard hasUntranscribedAudio else { completion(true); return }
        guard let attempt = sendGate.begin() else { return }
        isFinishingForSend = true
        finishCompletion = completion
        let failuresBefore = failedUtterances.count
        let started = Date()
        VoiceLog.log("[voice-send] #\(attempt) send while capturing=\(vad.isCapturing) pendingSegments=\(pendingSegments.count) inFlight=\(pendingTranscriptions) — finishing first")
        if vad.isCapturing {
            pauseCapture(rawFallback: false)
        } else {
            flushPendingSegments()
        }
        var idleTicks = 0
        finishPollTimer?.invalidate()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self, self.sendGate.isCurrent(attempt) else { timer.invalidate(); return }
                if !self.pendingSegments.isEmpty && !self.vad.isCapturing {
                    self.flushPendingSegments()
                }
                let verdict = VoiceSendGate.verdict(
                    queuedSegments: self.pendingSegments.count,
                    inFlight: self.pendingTranscriptions,
                    failedSinceStart: self.failedUtterances.count > failuresBefore,
                    elapsed: Date().timeIntervalSince(started),
                    timeout: Self.finishForSendTimeout,
                    idleTicks: &idleTicks)
                if case .end(let end) = verdict {
                    self.concludeFinishForSend(attempt: attempt, end)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        finishPollTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.finishForSendTimeout + 2) { [weak self] in
            self?.concludeFinishForSend(attempt: attempt, .timedOut)
        }
    }

    /// The only place a pending wait ends.
    private func concludeFinishForSend(attempt: Int, _ end: VoiceSendGate.End) {
        guard sendGate.conclude(attempt) else { return }
        finishPollTimer?.invalidate()
        finishPollTimer = nil
        isFinishingForSend = false
        let completion = finishCompletion
        finishCompletion = nil
        VoiceLog.log("[voice-send] #\(attempt) ended: \(end.rawValue)\(end == .send ? " — sending" : " — not sent, send button released")")
        if end == .timedOut {
            PsycheToast.show(AppLocalized("Still transcribing. Tap Send again when the text appears."),
                            duration: 3, systemImage: "hourglass")
        }
        completion?(end == .send)
    }

    /// Take a pending send back and release the send button: the user cancelled the transcription, changed
    /// the text, started recording again, or left voice mode or the chat.
    func abandonFinishForSend(_ end: VoiceSendGate.End) {
        guard let attempt = sendGate.pending else { return }
        concludeFinishForSend(attempt: attempt, end)
    }

    /// Stop capture and return the panel to idle.
    func reset(clearTranscript: Bool = true) {
        abandonFinishForSend(.voiceDismissed)
        vad.stop()
        if clearTranscript { transcript = "" }
        if isEditingTranscript { VoiceLog.log("[voice-edit-site] reset(clearTranscript:\(clearTranscript)) true→false") }
        isEditingTranscript = false
        state = .waiting
        cancelIdleTimer()
        cancelTotalRecordingTimer()
        backgroundTimer?.invalidate(); backgroundTimer = nil
        VoiceModePreference.shared.isCapturing = false
    }

    // MARK: - Private

    private func startVAD() {
        let ttsWasPlaying = VoiceOutputPlayer.shared.isPlaying
        VoiceLog.log("[VoiceInputDebug] startVAD enter ttsPlaying=\(ttsWasPlaying) vad.isRunning=\(vad.isRunning)")
        VoiceOutputPlayer.shared.stopAll()
        VoiceLog.log("[VoiceInputDebug] TTS stopAll() returned (synchronous); session release is async")
        VoiceModePreference.shared.isCapturing = true
        do {
            let isSystemASR = inputProvider is SystemVoiceProvider
            vad.maxSegmentSeconds = isSystemASR ? 59 : Self.maxTotalRecordingSeconds
            try vad.start()
            state = .recording
            startError = nil
            transcribeError = nil
            lastFailure = nil
            beginRecordingLabelCycle()
            startRippleAnimation()
            resetIdleTimer()
            startTotalRecordingTimer()
            VoiceLog.log("[VoiceInputDebug] startVAD OK — state=.recording")
        } catch {
            VoiceModePreference.shared.isCapturing = false
            logger.error("Failed to start VAD: \(error.localizedDescription)")
            VoiceLog.log("[VoiceInputDebug] startVAD FAILED — recording NOT started, ttsWasPlaying=\(ttsWasPlaying), error=\(error.localizedDescription)")
            startError = error.localizedDescription
            state = .waiting
            report(.startFailed(error.localizedDescription))
        }
    }

    private func requestPermissionAndStart() async {
        let granted = await VoiceActivityDetector.requestMicrophonePermission()
        VoiceLog.log("mic permission request result: granted=\(granted)")
        guard granted else {
            permissionDenied = true
            report(.micPermissionDenied)
            return
        }
        await ensureSpeechAuthReportingDenial()
        prewarmIfSystem()
        startVAD()
    }

    /// (#144) Request Speech authorization and SAY SO when it is refused.
    private func ensureSpeechAuthReportingDenial() async {
        let ok = await SystemVoiceProvider.ensureSpeechAuthorization()
        guard !ok, willUseSystemASR else { return }
        report(.speechPermissionDenied)
    }

    private func beginRecordingLabelCycle() {
        recordingTipIndex = 0
        listeningLabelToken &+= 1
        let token = listeningLabelToken
        tipCycleTimer?.invalidate()
        tipCycleTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            guard let self, self.listeningLabelToken == token, self.state == .recording else {
                self?.tipCycleTimer?.invalidate()
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) {
                self.recordingTipIndex += 1
            }
        }
    }

    func beginResultTipCycle() {
        resultTipIndex = 0
        tipCycleTimer?.invalidate()
        tipCycleTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            guard let self, self.state == .result || (!self.transcript.isEmpty && self.state == .waiting) else {
                self?.tipCycleTimer?.invalidate()
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) {
                self.resultTipIndex += 1
            }
        }
    }

    private func cancelTipCycle() {
        tipCycleTimer?.invalidate()
        tipCycleTimer = nil
    }

    private func startRippleAnimation() {
        for i in 0..<3 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.3) { [weak self] in
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) {
                    self?.rippleScale[i] = 1.4
                }
            }
        }
    }

    /// Count of in-flight transcription tasks.
    private var pendingTranscriptions = 0 {
        didSet { isTranscribing = pendingTranscriptions > 0 }
    }
    /// True while ≥1 transcription is running - overlays a spinner on the mic.
    @Published var isTranscribing = false
    private var pendingTranscriptionTasks: [Task<Void, Never>] = []

    /// Minimum ACCUMULATED speech before a (2.5s-silence-closed) segment is sent to recognition.
    private static let minSegmentSeconds: Double = 2.0
    /// If pending (sub-5s) audio is held this long with no new speech, force it through recognition anyway
    /// (ignoring the 5s minimum) so it is not stuck.
    private static let pendingForceFlushSeconds: TimeInterval = 5.0
    /// Sub-threshold (very short) WAV segments held to merge with the next.
    private var pendingSegments: [Data] = []
    /// Fires `pendingForceFlushSeconds` after the last held segment to force it.
    private var pendingFlushTimer: Timer?
    /// Bumped on send/clear; in-flight transcriptions tagged with an older value discard their result so
    /// they cannot repopulate the emptied composer.
    private var transcriptGeneration = 0

    #if DEBUG
    /// VAD context for the debug voice-input capture (`debug.voiceInputs`), stashed at each merge site
    /// because `pendingSegments` is cleared before `transcribeAudio` runs.
    private var lastMergeSegmentCount = 0
    private var lastMergeEndReason: String?
    #endif

    /// A VAD segment arrived (5 s silence closed it).
    private func handleSegment(_ audioData: Data, reason: SegmentEndReason) {
        speechAwaitingSegment = false
        guard !audioData.isEmpty else { return }
        if isEditingTranscript { return }

        pendingSegments.append(audioData)
        let totalSeconds = pendingSegments.reduce(0.0) { $0 + Self.wavDurationSeconds($1) }
        VoiceLog.log("segment received reason=\(reason); pending speech=\(String(format: "%.1f", totalSeconds))s (need \(Int(Self.minSegmentSeconds))s)")

        cancelPendingForceFlush()

        switch reason {
        case .silenceDetected:
            vad.stop()
            state = .waiting
            listeningLabelToken &+= 1
            cancelTipCycle()
        recordingTipIndex = 0
            VoiceModePreference.shared.isCapturing = false
            cancelTotalRecordingTimer()

            guard totalSeconds >= Self.minSegmentSeconds else {
                VoiceLog.log("silence auto-stop: below min threshold, discarding \(String(format: "%.1f", totalSeconds))s")
                pendingSegments.removeAll(keepingCapacity: true)
                if totalSeconds > 0.3 { report(.tooShort(seconds: totalSeconds)) }
                return
            }
            #if DEBUG
            noteMergeContext(count: pendingSegments.count, reason: reason)
            #endif
            let merged = Self.mergeWavSegments(pendingSegments)
            pendingSegments.removeAll(keepingCapacity: true)
            transcribeMerged(merged)

        case .maxLengthReached:
            #if DEBUG
            noteMergeContext(count: pendingSegments.count, reason: reason)
            #endif
            let merged = Self.mergeWavSegments(pendingSegments)
            pendingSegments.removeAll(keepingCapacity: true)
            transcribeMerged(merged)

        case .manualFlush:
            guard totalSeconds >= Self.minSegmentSeconds else {
                schedulePendingForceFlush()
                return
            }
            #if DEBUG
            noteMergeContext(count: pendingSegments.count, reason: reason)
            #endif
            let merged = Self.mergeWavSegments(pendingSegments)
            pendingSegments.removeAll(keepingCapacity: true)
            transcribeMerged(merged)
        }
    }

    #if DEBUG
    /// Stash the VAD merge context for the debug capture, read back inside `transcribeAudio`.
    private func noteMergeContext(count: Int, reason: SegmentEndReason?) {
        lastMergeSegmentCount = count
        lastMergeEndReason = reason.map { "\($0)" }
    }
    #endif

    // MARK: - Total Recording Cap

    private func startTotalRecordingTimer() {
        totalRecordingTimer?.invalidate()
        totalRecordingTimer = Timer.scheduledTimer(withTimeInterval: Self.maxTotalRecordingSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.vad.isRunning else { return }
                VoiceLog.log("total recording cap (\(Int(Self.maxTotalRecordingSeconds))s) reached — full auto-stop")
                self.vad.flush()
                DispatchQueue.main.async { [weak self] in self?.flushPendingSegments() }
                self.vad.stop()
                self.state = .waiting
                self.listeningLabelToken &+= 1
                self.cancelTipCycle()
                self.recordingTipIndex = 0
                VoiceModePreference.shared.isCapturing = false
                self.totalRecordingTimer = nil
            }
        }
    }

    private func cancelTotalRecordingTimer() {
        totalRecordingTimer?.invalidate()
        totalRecordingTimer = nil
    }

    // MARK: - Network Error Retry

    private static func isTransientNetworkError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        switch nsError.code {
        case NSURLErrorNetworkConnectionLost, NSURLErrorNotConnectedToInternet,
             NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
             NSURLErrorDNSLookupFailed:
            return true
        default:
            return false
        }
    }

    /// User chose Retry on the prompt: transcribe the kept audio again.
    func retryFailedUtterance() {
        guard let first = failedUtterances.first else { return }
        guard !isEditingTranscript else {
            report(.droppedWhileEditing)
            return
        }
        failedUtterances.removeFirst()
        transcribeError = nil
        VoiceLog.log("[voice-failure] retry requested (\(String(format: "%.1f", first.seconds))s)")
        transcribeAudio(first.audio)
    }

    /// User chose Discard: drop that audio.
    func discardFailedUtterance() {
        guard let first = failedUtterances.first else { return }
        failedUtterances.removeFirst()
        VoiceLog.log("[voice-failure] discarded by user (\(String(format: "%.1f", first.seconds))s)")
    }

    private func schedulePendingForceFlush() {
        cancelPendingForceFlush()
        pendingFlushTimer = Timer.scheduledTimer(withTimeInterval: Self.pendingForceFlushSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.pendingSegments.isEmpty else { return }
                VoiceLog.log("pending held \(Int(Self.pendingForceFlushSeconds))s with no new speech — force-flushing")
                self.flushPendingSegments()
            }
        }
    }

    private func cancelPendingForceFlush() {
        pendingFlushTimer?.invalidate()
        pendingFlushTimer = nil
    }

    /// Flush whatever sub-threshold audio is pending now (e.g. on pause / send), regardless of the 5 s
    /// minimum, so trailing speech is not lost.
    private func flushPendingSegments() {
        VoiceLog.log("flushPendingSegments: \(pendingSegments.count) pending, total bytes=\(pendingSegments.reduce(0) { $0 + $1.count })")
        cancelPendingForceFlush()
        guard !pendingSegments.isEmpty else { return }
        #if DEBUG
        noteMergeContext(count: pendingSegments.count, reason: nil)
        #endif
        let merged = Self.mergeWavSegments(pendingSegments)
        pendingSegments.removeAll(keepingCapacity: true)
        transcribeMerged(merged)
    }

    /// (#144) Send a merged utterance, or say so when the merge produced nothing.
    private func transcribeMerged(_ merged: Data?) {
        guard let merged else {
            report(.noSpeechRecognized)
            return
        }
        transcribeAudio(merged)
    }

    /// Transcribe ONE (possibly merged) utterance.
    private func transcribeAudio(_ audioData: Data) {
        guard !audioData.isEmpty else { return }
        if isEditingTranscript { return }

        let feedTs = ProcessInfo.processInfo.systemUptime
        let feedDur = VoiceInputViewModel.wavDurationSeconds(audioData)
        VoiceLog.log(String(format: "feed inference | ts=%.3f dur=%.3fs bytes=%d", feedTs, feedDur, audioData.count))
        pendingTranscriptions += 1
        let onDevice: Bool?
        switch VoiceProviderResolver.resolvedSystemInputMode() {
        case .offline: onDevice = true
        case .online:  onDevice = false
        case .auto:    onDevice = nil
        }

        #if DEBUG
        VoiceInputCapture.shared.record(
            audioData: audioData,
            model: inputResolvedModel?.id,
            language: language,
            onDeviceRecognition: onDevice,
            vadSegmentCount: lastMergeSegmentCount,
            vadEndReason: lastMergeEndReason,
            vadRunningDuration: vad.runningDuration
        )
        #endif

        let generation = transcriptGeneration
        let candidates = systemASRPinned ? [] : orderedInputCandidates()
        let requestLanguage = language
        let task = Task { [weak self] in
            guard let self else { return }
            var text = ""
            var attemptFailed = false
            do {
                try Task.checkCancellation()
                text = try await self.transcribeWithFailover(audioData: audioData,
                                                             candidates: candidates,
                                                             language: requestLanguage,
                                                             onDevice: onDevice)
                VoiceLog.log("transcript: \"\(text)\"")
                self.transcribeError = nil
            } catch is CancellationError {
                VoiceLog.log("transcription task cancelled")
                return
            } catch {
                if Task.isCancelled {
                    VoiceLog.log("transcription task cancelled (post-error)")
                    return
                }
                VoiceLog.log("ERROR transcription failed: \(error.localizedDescription)")
                self.logger.error("Transcription failed: \(error.localizedDescription)")
                self.transcribeError = error.localizedDescription
                attemptFailed = true
                let failure: VoiceInputFailure = error is NoUsableASRProviderError
                    ? .noUsableProvider
                    : .transcribeFailed(error.localizedDescription)
                self.report(failure, silent: true)
                if generation == self.transcriptGeneration {
                    self.failedUtterances.append(FailedUtterance(
                        audio: audioData,
                        seconds: VoiceInputViewModel.wavDurationSeconds(audioData),
                        reason: error.localizedDescription))
                } else {
                    VoiceLog.log("[voice-failure] failure after the composition was sent/cleared — not prompting")
                }
            }
            if generation == self.transcriptGeneration,
               !text.isEmpty, !self.isEditingTranscript {
                self.transcript = self.transcript.isEmpty ? text : self.transcript + " " + text
                VoiceLog.log("UI update: text=\"\(self.transcript)\"")
                self.onTranscript?(self.transcript)
            } else if generation != self.transcriptGeneration {
                VoiceLog.log("[voice-failure] staleGeneration: result dropped (gen \(generation) != \(self.transcriptGeneration))")
            } else if self.isEditingTranscript {
                self.report(.droppedWhileEditing)
            } else if !attemptFailed {
                self.report(.noSpeechRecognized)
            }
            if self.pendingTranscriptions > 0 {
                self.pendingTranscriptions -= 1
            }
        }
        pendingTranscriptionTasks.removeAll { $0.isCancelled }
        pendingTranscriptionTasks.append(task)
    }

    /// Transcribe one utterance with SEAMLESS fail-over across the candidate chain (mirrors
    /// VoiceOutputPlayer's synth fail-over and the text agent loop's nextFallback).
    private func transcribeWithFailover(audioData: Data,
                                        candidates: [ModelEntry],
                                        language: String,
                                        onDevice: Bool?) async throws -> String {
        guard !candidates.isEmpty else {
            let request = VoiceInputRequest(audioData: audioData,
                                            model: nil,
                                            language: language,
                                            resolvedModel: nil,
                                            onDeviceRecognition: onDevice)
            return try await SystemVoiceProvider.shared.transcribe(request).text
        }
        var lastError: Error?
        var skippedCandidates = 0
        let chainHasSystem = candidates.contains {
            VoiceProviderResolver.isSystemEntry($0.id) || VoiceProviderResolver.isSystemEntry($0.providerInstanceId)
        }
        var userSkipped = false
        for (i, entry) in candidates.enumerated() {
            try Task.checkCancellation()
            guard let provider = VoiceProviderResolver.inputProvider(for: entry) else {
                skippedCandidates += 1
                VoiceLog.log("ASR fail-over: \(entry.model.displayName) skipped — provider unavailable (missing key/config)")
                continue
            }
            let request = VoiceInputRequest(audioData: audioData,
                                            model: entry.model.id,
                                            language: language,
                                            resolvedModel: entry.model,
                                            onDeviceRecognition: onDevice)
            let nextEntryId: String? = i + 1 < candidates.count
                ? candidates[i + 1].id
                : (chainHasSystem ? nil : VoiceProviderResolver.systemEntryId)
            do {
                let text = try await asrAttempts.run(label: entry.model.displayName,
                                                     nextEntryId: nextEntryId,
                                                     canSkip: nextEntryId != nil) {
                    try await provider.transcribe(request).text
                }
                if stickyInputEntryId != entry.id {
                    stickyInputEntryId = entry.id
                    inputProvider = provider
                    inputResolvedModel = entry.model
                    if i > 0 {
                        VoiceLog.log("ASR fail-over: switched to \(entry.model.displayName) (sticky)")
                    }
                }
                return text
            } catch is CancellationError {
                throw CancellationError()
            } catch is SkippableASRAttempts.Skipped {
                userSkipped = true
                lastError = VoiceASRSkippedError()
                VoiceLog.log("ASR fail-over: \(entry.model.displayName) skipped by the user after \(Int(Self.asrStallThreshold))s without a result" +
                             (i + 1 < candidates.count ? " — trying next candidate" : " — falling back to System"))
            } catch {
                lastError = error
                VoiceLog.log("ASR fail-over: \(entry.model.displayName) failed (\(error.localizedDescription))" +
                             (i + 1 < candidates.count ? " — trying next candidate" : " — chain exhausted"))
            }
        }
        if userSkipped, !chainHasSystem {
            try Task.checkCancellation()
            systemASRPinned = true
            VoiceLog.log("ASR fail-over: chain exhausted after a user skip — using System ASR for this capture session")
            let request = VoiceInputRequest(audioData: audioData,
                                            model: nil,
                                            language: language,
                                            resolvedModel: nil,
                                            onDeviceRecognition: onDevice)
            return try await SystemVoiceProvider.shared.transcribe(request).text
        }
        if let lastError { throw lastError }
        VoiceLog.log("[voice-failure] noUsableProvider: all \(skippedCandidates) candidate(s) unavailable")
        throw NoUsableASRProviderError()
    }

    /// The user tapped the skip button: abandon every attempt that has been waiting past
    /// `asrStallThreshold`.
    func skipStalledTranscription() {
        let nexts = asrAttempts.skipStalled()
        guard !nexts.isEmpty else { return }
        let targets = nexts.compactMap { $0 }
        let nextName: String
        if let next = targets.first(where: { !VoiceProviderResolver.isSystemEntry($0) }),
           let entry = inputCandidates.first(where: { $0.id == next }) {
            if let provider = VoiceProviderResolver.inputProvider(for: entry) {
                stickyInputEntryId = entry.id
                inputProvider = provider
                inputResolvedModel = entry.model
            }
            nextName = entry.model.displayName
        } else if targets.contains(where: { VoiceProviderResolver.isSystemEntry($0) }) {
            systemASRPinned = true
            nextName = AppLocalized("System speech recognition",
                                    comment: "Voice ASR: name of the built-in iOS recognizer, used as fallback")
        } else {
            nextName = AppLocalized("the next voice model",
                                    comment: "Voice ASR: generic fallback target name in the retry toast")
        }
        VoiceLog.log("ASR stall: skip → next segments start on \(nextName)")
        PsycheToast.show(AppLocalized("Retrying with \(nextName)",
                                     comment: "Voice ASR: toast after skipping a stalled model; %@ is the next model"),
                        duration: 1.8, systemImage: "forward.end.fill")
    }

    func cancelTranscription() {
        abandonFinishForSend(.cancelled)
        for task in pendingTranscriptionTasks { task.cancel() }
        pendingTranscriptionTasks.removeAll()
        transcriptGeneration &+= 1
        pendingTranscriptions = 0
        VoiceLog.log("transcription cancelled by user tap")
    }

    /// After a send: clear the accumulated transcript and STOP capturing.
    func clearAndRearm() {
        abandonFinishForSend(.cancelled)
        transcriptGeneration &+= 1
        transcript = ""
        if isEditingTranscript { VoiceLog.log("[voice-edit-site] clearAndRearm(send) true→false") }
        isEditingTranscript = false
        cancelPendingForceFlush()
        pendingSegments.removeAll(keepingCapacity: true)
        if vad.isRunning { stopListening() }
        speechAwaitingSegment = false
        state = .waiting
        collapseAfterSendToken &+= 1
    }

    // MARK: - Inline editing

    /// Enter keyboard-edit mode: pause VAD so manual edits aren't overwritten.
    func beginEditing() {
        guard !isEditingTranscript else {
            VoiceLog.log("[voice-edit-site] beginEditing() ignored — already editing")
            return
        }
        abandonFinishForSend(.textEdited)
        VoiceLog.log("[voice-edit-site] beginEditing(double-tap) false→true state=\(state)")
        isEditingTranscript = true
        editSnapshot = transcript
        vad.stop()
        state = .result
        VoiceModePreference.shared.isCapturing = false
    }

    /// Leave keyboard-edit mode and resume listening.
    func endEditing(resume: Bool) {
        if isEditingTranscript { VoiceLog.log("[voice-edit-site] endEditing(resume:\(resume)) true→false") }
        isEditingTranscript = false
        let before = editSnapshot
        let after = transcript
        editSnapshot = ""

        if resume {
            state = .waiting
            startVAD()
        }

        if before != after, !before.isEmpty, !after.isEmpty {
            let locale = PhoneticNormalizerRegistry.normalizedLocaleKey(language)
            Task.detached(priority: .utility) {
                await VoiceCorrectionRecorder.shared.recordEdit(before: before, after: after, locale: locale)
            }
        }
    }

    /// Sync external (input-box) edits back into the transcript.
    func setTranscript(_ text: String) {
        if text != transcript { abandonFinishForSend(.textEdited) }
        transcript = text
    }

    /// Delete the last character of the transcript (backspace).
    func deleteLastCharacter() {
        abandonFinishForSend(.textEdited)
        guard !transcript.isEmpty else { return }
        transcript.removeLast()
    }

    /// Clear the whole transcript (the "clear all" affordance).
    func clearTranscript() {
        abandonFinishForSend(.textEdited)
        guard !transcript.isEmpty else { return }
        transcript = ""
    }
}

// MARK: - VoiceActivityDelegate

extension VoiceInputViewModel: @preconcurrency VoiceActivityDelegate {
    func voiceActivityDidStart() {
        VoiceLog.log("delegate voiceActivityDidStart (state=\(state), editing=\(isEditingTranscript))")
        guard !isEditingTranscript else { return }
        state = .recording
        speechAwaitingSegment = true
        resetIdleTimer()
    }

    func voiceActivityDidEnd(audioData: Data, reason: SegmentEndReason) {
        handleSegment(audioData, reason: reason)
    }

    func voiceActivityDidUpdate(pcmData: Data) {
        waveformLevels = Self.computeWaveformLevels(from: pcmData)
    }

    /// Capture was interrupted (call/Siri/route) and couldn't auto-resume - reset to idle so the mic button
    /// reflects "stopped" instead of a frozen waveform.
    func voiceActivityInterrupted() {
        flushPendingSegments()
        state = .waiting
        listeningLabelToken &+= 1
        cancelTipCycle()
        recordingTipIndex = 0
        cancelIdleTimer()
        backgroundTimer?.invalidate(); backgroundTimer = nil
        VoiceModePreference.shared.isCapturing = false
        startError = AppLocalized("Recording was interrupted — tap the mic to resume", comment: "Voice capture interrupted")
    }

    private static func computeWaveformLevels(from pcmData: Data) -> [Float] {
        let count = 20
        let samples = pcmData.withUnsafeBytes { ptr -> [Float] in
            guard let base = ptr.baseAddress?.assumingMemoryBound(to: Float.self) else { return [] }
            return Array(UnsafeBufferPointer(start: base, count: pcmData.count / 4))
        }
        guard !samples.isEmpty else { return Array(repeating: 0.1, count: count) }

        let chunkSize = max(1, samples.count / count)
        return (0..<count).map { i in
            let start = i * chunkSize
            let end = min(start + chunkSize, samples.count)
            guard start < end else { return 0.05 }
            let chunk = samples[start..<end]
            let rms = sqrt(chunk.map { $0 * $0 }.reduce(0, +) / Float(chunk.count))
            let level = sqrt(min(1.0, rms * 14)) * 0.95
            return min(1.0, max(0.04, level))
        }
    }

    // MARK: - WAV helpers (duration / merge for the 5 s speech gate)

    /// Standard 44-byte PCM WAV header size used by both the VAD library output and our own flush encoder.
    private static let wavHeaderSize = 44

    /// Approximate duration (seconds) of a 16-bit-PCM WAV by reading its header.
    static func wavDurationSeconds(_ wav: Data) -> Double {
        guard wav.count > wavHeaderSize else { return 0 }
        let byteRate = wav.withUnsafeBytes { ptr -> UInt32 in
            ptr.loadUnaligned(fromByteOffset: 28, as: UInt32.self)
        }
        guard byteRate > 0 else { return 0 }
        let dataBytes = Double(wav.count - wavHeaderSize)
        return dataBytes / Double(UInt32(littleEndian: byteRate))
    }

    /// Merge several 16-bit-PCM WAVs (assumed same format) into one by keeping the first header,
    /// concatenating PCM bodies, and fixing the size fields.
    static func mergeWavSegments(_ segments: [Data]) -> Data? {
        let valid = segments.filter { $0.count > wavHeaderSize }
        guard let first = valid.first else { return nil }
        if valid.count == 1 { return first }

        var out = first.prefix(wavHeaderSize) + first.suffix(from: wavHeaderSize)
        for seg in valid.dropFirst() {
            out.append(seg.suffix(from: wavHeaderSize))
        }
        let dataSize = UInt32(out.count - wavHeaderSize)
        let riffSize = UInt32(out.count - 8)
        func patch(_ value: UInt32, at offset: Int) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { src in
                for i in 0..<4 { out[offset + i] = src[i] }
            }
        }
        patch(riffSize, at: 4)
        patch(dataSize, at: 40)
        return out
    }
}

// MARK: - Recognition languages

enum VoiceLanguages {
    struct Option: Identifiable, Hashable {
        let code: String
        let label: String
        let shortLabel: String
        var id: String { code }
    }

    /// Persisted last-picked language (full locale id).
    private static let lastUsedKey = "voice.recognition.lastLanguage"
    static var lastUsed: String {
        get {
            let saved = UserDefaults.standard.string(forKey: lastUsedKey) ?? ""
            if !saved.isEmpty, supportedIds.contains(saved) { return saved }
            return systemDefault
        }
        set { UserDefaults.standard.set(newValue, forKey: lastUsedKey) }
    }

    /// All locale identifiers the on-device recognizer supports.
    private static var supportedIds: Set<String> {
        Set(SFSpeechRecognizer.supportedLocales().map(\.identifier))
    }

    /// Candidate languages, ordered: the user's SYSTEM-PREFERRED languages first (each mapped to the
    /// closest supported recognizer locale), then every other supported recognizer locale.
    static var options: [Option] {
        let supported = SFSpeechRecognizer.supportedLocales()
            .map(\.identifier)
            .sorted()
        var seen = Set<String>()
        var out: [Option] = []

        for pref in Locale.preferredLanguages {
            guard let id = bestSupportedMatch(for: pref, in: supported),
                  !seen.contains(id) else { continue }
            seen.insert(id)
            out.append(option(for: id))
        }

        for id in supported where !seen.contains(id) {
            seen.insert(id)
            out.append(option(for: id))
        }

        if out.isEmpty { out = [option(for: "en-US")] }
        return out
    }

    /// First system-preferred language that maps to a supported recognizer locale.
    static var systemDefault: String {
        let supported = SFSpeechRecognizer.supportedLocales().map(\.identifier)
        for pref in Locale.preferredLanguages {
            if let id = bestSupportedMatch(for: pref, in: supported) { return id }
        }
        return supported.contains("en-US") ? "en-US" : (supported.sorted().first ?? "en-US")
    }

    /// Map a preferred-language id (e.g. "zh-Hans-CN", "en") to the best matching supported recognizer
    /// locale id (exact > region-agnostic > script-agnostic).
    private static func bestSupportedMatch(for preferred: String, in supported: [String]) -> String? {
        let loc = Locale(identifier: preferred)
        if supported.contains(where: { $0.caseInsensitiveCompare(preferred) == .orderedSame }) {
            return supported.first { $0.caseInsensitiveCompare(preferred) == .orderedSame }
        }
        if let lang = loc.language.languageCode?.identifier {
            if let region = loc.region?.identifier {
                let target = "\(lang)-\(region)"
                if let hit = supported.first(where: { $0.caseInsensitiveCompare(target) == .orderedSame }) {
                    return hit
                }
            }
            if let hit = supported.first(where: { $0.lowercased().hasPrefix(lang.lowercased() + "-") || $0.caseInsensitiveCompare(lang) == .orderedSame }) {
                return hit
            }
        }
        return nil
    }

    static func option(for code: String) -> Option {
        let loc = Locale(identifier: code)
        let current = Locale.current
        let name = current.localizedString(forIdentifier: code)
            ?? loc.language.languageCode.map { current.localizedString(forLanguageCode: $0.identifier) ?? $0.identifier }
            ?? code
        let primary = loc.language.languageCode?.identifier ?? String(code.prefix(2))
        let short = primary == "zh" ? "中"
            : primary == "ja" ? "日"
            : primary == "ko" ? "한"
            : String(primary.prefix(2)).uppercased()
        return Option(code: code, label: name, shortLabel: short)
    }
}

// MARK: - [T-voice-asr-stall-skip] User-skippable ASR attempts

// [T-voice-asr-stall-skip] BEGIN skippable-asr-attempts
/// Runs single ASR attempts so the user can abandon one that hangs.
@MainActor
final class SkippableASRAttempts {
    /// Thrown into the waiting caller when the user skips a stalled attempt.
    struct Skipped: Error {}

    private final class Attempt {
        let label: String
        /// Where a skip should send the NEXT segments (nil = no preference).
        let nextEntryId: String?
        let canSkip: Bool
        var continuation: CheckedContinuation<String, Error>?
        var work: Task<Void, Never>?
        var stallTimer: Task<Void, Never>?
        init(label: String, nextEntryId: String?, canSkip: Bool) {
            self.label = label
            self.nextEntryId = nextEntryId
            self.canSkip = canSkip
        }
        /// Resume the waiting caller exactly once, whichever side gets here first.
        func finish(_ result: Result<String, Error>) {
            guard let c = continuation else { return }
            continuation = nil
            stallTimer?.cancel()
            c.resume(with: result)
        }
    }

    let stallThreshold: TimeInterval
    /// Called with the new value whenever "any attempt is stalled" flips.
    var onStallChange: ((Bool) -> Void)?
    var log: ((String) -> Void)?

    private var live: [UUID: Attempt] = [:]
    private var stalled: Set<UUID> = [] {
        didSet {
            let now = !stalled.isEmpty
            if now != !oldValue.isEmpty { onStallChange?(now) }
        }
    }

    var hasStalled: Bool { !stalled.isEmpty }

    init(stallThreshold: TimeInterval) {
        self.stallThreshold = stallThreshold
    }

    /// Run one attempt.
    func run(label: String,
             nextEntryId: String?,
             canSkip: Bool,
             _ operation: @escaping () async throws -> String) async throws -> String {
        let id = UUID()
        let attempt = Attempt(label: label, nextEntryId: nextEntryId, canSkip: canSkip)
        live[id] = attempt
        defer {
            live[id] = nil
            stalled.remove(id)
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
                attempt.continuation = cont
                attempt.work = Task { @MainActor in
                    do {
                        let text = try await operation()
                        attempt.finish(.success(text))
                    } catch {
                        attempt.finish(.failure(error))
                    }
                }
                guard canSkip else { return }
                let threshold = stallThreshold
                attempt.stallTimer = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(threshold * 1_000_000_000))
                    guard !Task.isCancelled, let self, attempt.continuation != nil,
                          self.live[id] != nil else { return }
                    self.log?("ASR stall: \(attempt.label) has no result after \(Int(threshold))s — offering skip")
                    self.stalled.insert(id)
                }
            }
        } onCancel: {
            Task { @MainActor in
                attempt.work?.cancel()
                attempt.finish(.failure(CancellationError()))
            }
        }
    }

    /// Abandon every stalled attempt.
    @discardableResult
    func skipStalled() -> [String?] {
        var nexts: [String?] = []
        for id in stalled {
            guard let attempt = live[id] else { continue }
            log?("ASR stall: user skipped \(attempt.label)")
            nexts.append(attempt.nextEntryId)
            attempt.work?.cancel()
            attempt.finish(.failure(Skipped()))
        }
        stalled.removeAll()
        return nexts
    }
}
// [T-voice-asr-stall-skip] END skippable-asr-attempts
