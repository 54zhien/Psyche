import Foundation
import AVFoundation
import RealTimeCutVADLibrary

// MARK: - Voice Activity Detection

// MARK: - Delegate

enum SegmentEndReason {
    case silenceDetected
    case maxLengthReached
    case manualFlush
}

protocol VoiceActivityDelegate: AnyObject {
    /// VAD detected the onset of speech.
    func voiceActivityDidStart()
    /// A speech segment ended; `audioData` is a complete 16 kHz WAV. `reason` distinguishes
    /// silence-triggered ends (mic should stop) from max-length forced flushes (mic should keep recording).
    func voiceActivityDidEnd(audioData: Data, reason: SegmentEndReason)
    /// Live PCM float during speech (optional; for waveform / preview).
    func voiceActivityDidUpdate(pcmData: Data)
    /// Capture was interrupted (call/Siri/route) and could not be auto-resumed - the detector has fully
    /// stopped; the UI should return to idle.
    func voiceActivityInterrupted()
}

extension VoiceActivityDelegate {
    func voiceActivityDidStart() {}
    func voiceActivityDidUpdate(pcmData: Data) {}
    func voiceActivityInterrupted() {}
}

// MARK: - VoiceActivityDetector

final class VoiceActivityDetector: NSObject {

    weak var delegate: VoiceActivityDelegate?

    private(set) var isRunning = false

    /// Whether audio is actually being captured right now, as opposed to `isRunning`, which stays true
    /// across an interruption so the capture can be resumed.
    var isCapturing: Bool { isRunning && audioEngine.isRunning }
    private(set) var isSpeaking = false

    private let logger = AppLogger(category: "VAD")
    /// `var`, not `let`: the engine has to be REPLACEABLE.
    private var audioEngine = AVAudioEngine()
    private let vadQueue = DispatchQueue(label: "com.psyche.app.vad", qos: .userInteractive)
    private var vad: VADWrapper?

    // MARK: - Adaptive gain (noise-aware AGC)
    /// Smoothed gain carried frame-to-frame so it does not jump on transients.
    private var smoothedGain: Float = 1.0
    /// Tracked background-noise floor (slow-moving RMS estimate).
    private var noiseFloorRMS: Float = 0.003
    /// RMS must exceed `noiseFloorRMS * gateRatio` for a frame to be considered (possible) speech and
    /// eligible for gain.
    private static let gateRatio: Float = 2.5
    /// Target RMS the AGC aims speech frames toward; gain clamped to [1, maxGain].
    private static let agcTargetRMS: Float = 0.12
    private static let maxGain: Float = 6.0

    /// Rolling capture of the raw mic samples since the current segment began, used to (a) flush the
    /// in-progress audio to recognition when the user pauses manually, and (b) auto-emit a segment once it
    /// reaches the 60s cap.
    private var captureSamples: [Float] = []
    private var captureSampleRate: Double = 48000
    private let captureLock = NSLock()
    /// Max single-segment length (seconds). 60s for System ASR (Apple's SFSpeechRecognizer limit per
    /// request).
    var maxSegmentSeconds: Double = 60

    /// Max seconds of already-heard audio back-filled into a segment when the VAD confirms speech start.
    private static let startBackfillSeconds: Double = 1.5
    /// Samples appended to `rawAudioBuffer` while not inside a speech segment since the last segment ended
    /// - the safe back-fill horizon.
    private var samplesSinceSegmentEnd: Int = 0
    /// Fallback buffer: ALL audio samples since start(), regardless of VAD state.
    private var rawAudioBuffer: [Float] = []
    private var rawAudioStartTime: TimeInterval = 0
    /// Timestamp (seconds since boot) when the current segment's speech started.
    private var segmentStartTime: TimeInterval = 0

    #if DEBUG
    /// Every sample seen between start() and stop(), with NO VAD trimming and no 5-minute rolling eviction
    /// - the un-cut reference recording you compare the ASR payloads against to judge whether the VAD's cut
    /// points are right.
    private var fullSessionSamples: [Float] = []
    /// Hard ceiling so a forgotten-open mic cannot grow this without bound.
    private static let fullSessionMaxSeconds: Double = 600
    private var fullSessionTruncated = false
    /// Identifies one start()→stop() recording.
    private(set) var currentSessionId: String?
    #endif

    struct Configuration {
        /// Frames to confirm speech start (default 10 ≈ 0.32 s).
        var voiceStartFrameCount: Int32 = 10
        /// Frames to confirm speech end (~32 ms/frame). 156 ≈ 5 s of trailing silence: the VAD closes a segment
        /// after a ~5 s pause.
        var voiceEndFrameCount: Int32 = 156
        var startProbability: Float = 0.5
        var endProbability: Float = 0.5
        var voiceStartTrueRatio: Float = 0.5
        var voiceEndFalseRatio: Float = 0.95
        init() {}
    }

    private let configuration: Configuration

    /// Whether an AVAudioSession interruption (call/Siri/other app) stopped us and the implementation
    /// should auto-resume when it ends.
    private var interruptedWhileRunning = false
    private var observersRegistered = false

    init(configuration: Configuration = Configuration()) {
        self.configuration = configuration
        super.init()
    }

    deinit { unregisterSessionObservers() }

    // MARK: - Control

    /// Begin listening.
    func start() throws {
        if isRunning {
            guard !audioEngine.isRunning else { return }
            VoiceLog.log("start(): stale isRunning with a stopped engine (missed interruption end?) — reclaiming")
            logger.warning("start() found stale running state — tearing down before restart")
            tearDown()
        }
        try configureSession()

        var startedCleanly = false
        defer {
            if !startedCleanly {
                VoiceLog.log("start() failed — rolling back session state")
                tearDown()
            }
        }

        try setupEngineAndVAD()
        var engineError: Error?
        let started = noff_try_objc {
            do { try self.audioEngine.start() } catch { engineError = error }
        }
        if let engineError {
            VoiceLog.log("audioEngine start failed: \(engineError.localizedDescription)")
            throw engineError
        }
        guard started else {
            VoiceLog.log("audioEngine start threw ObjC exception")
            throw VoiceProviderError.parseError("Audio engine failed to start")
        }
        VoiceLog.log("audioEngine started OK; isRunning=true")
        rawAudioBuffer.removeAll(keepingCapacity: true)
        samplesSinceSegmentEnd = 0
        rawAudioStartTime = ProcessInfo.processInfo.systemUptime
        #if DEBUG
        captureLock.lock()
        fullSessionSamples.removeAll(keepingCapacity: true)
        fullSessionTruncated = false
        captureLock.unlock()
        let sessionId = UUID().uuidString
        currentSessionId = sessionId
        VoiceInputCapture.shared.beginSession(id: sessionId)
        #endif
        isRunning = true
        startedCleanly = true
        interruptedWhileRunning = false
        registerSessionObservers()
        logger.info("VAD started")
    }

    // MARK: - Interruption / route-change recovery (C2)

    private func registerSessionObservers() {
        guard !observersRegistered else { return }
        observersRegistered = true
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(handleInterruption(_:)),
                       name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleRouteChange(_:)),
                       name: AVAudioSession.routeChangeNotification, object: nil)
    }

    private func unregisterSessionObservers() {
        guard observersRegistered else { return }
        observersRegistered = false
        let nc = NotificationCenter.default
        nc.removeObserver(self, name: AVAudioSession.interruptionNotification, object: nil)
        nc.removeObserver(self, name: AVAudioSession.routeChangeNotification, object: nil)
    }

    @objc private func handleInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            if isRunning {
                interruptedWhileRunning = true
                if audioEngine.isRunning {
                    VoiceLog.log("audio interruption BEGAN — engine still running; armed resume and keeping capture for now")
                    return
                }
                VoiceLog.log("audio interruption BEGAN — engine stopped, pausing capture")
                tearDownEngineOnly()
            }
        case .ended:
            let opts = (info[AVAudioSessionInterruptionOptionKey] as? UInt).map {
                AVAudioSession.InterruptionOptions(rawValue: $0)
            } ?? []
            let shouldResume = opts.contains(.shouldResume)
            VoiceLog.log("audio interruption ENDED (shouldResume=\(shouldResume), wasRunning=\(interruptedWhileRunning))")
            if interruptedWhileRunning {
                interruptedWhileRunning = false
                if isRunning, audioEngine.isRunning {
                    VoiceLog.log("audio interruption ENDED — engine never stopped, nothing to rebuild")
                } else {
                    attemptResume()
                }
            }
        @unknown default:
            break
        }
    }

    @objc private func handleRouteChange(_ note: Notification) {
        guard isRunning, !audioEngine.isRunning else { return }
        VoiceLog.log("route change while running but engine stopped — resuming")
        attemptResume()
    }

    /// Rebuild the engine/tap/VAD after an interruption, preserving isRunning.
    private func attemptResume() {
        tearDownEngineOnly()
        do {
            releaseSessionClaims()
            try configureSession()
            try setupEngineAndVAD()
            var engineError: Error?
            let started = noff_try_objc {
                do { try self.audioEngine.start() } catch { engineError = error }
            }
            if engineError != nil || !started {
                VoiceLog.log("resume failed to restart engine")
                fullStopFromInterruption()
                return
            }
            isRunning = true
            VoiceLog.log("capture resumed after interruption")
        } catch {
            VoiceLog.log("resume error: \(error.localizedDescription)")
            fullStopFromInterruption()
        }
    }

    /// Tear down only the engine/tap/VAD (keeps observers + isRunning semantics for resume).
    private func tearDownEngineOnly() {
        audioEngine.stop()
        _ = noff_try_objc { self.audioEngine.inputNode.removeTap(onBus: 0) }
        vad?.delegate = nil
        vad = nil
    }

    /// Could not recover - fully stop and notify the delegate so the UI can reflect that capture ended
    /// (button returns to idle instead of a frozen "Listening").
    private func fullStopFromInterruption() {
        tearDown()
        #if DEBUG
        publishFullSessionRecording()
        #endif
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.voiceActivityInterrupted()
        }
    }

    func stop() {
        guard isRunning else { return }
        tearDown()
        #if DEBUG
        publishFullSessionRecording()
        #endif
        logger.info("VAD stopped")
    }

    #if DEBUG
    /// Encode the whole start()→stop() recording and hand it to `VoiceInputCapture`, which back-fills it
    /// onto every ASR payload captured under this session id.
    private func publishFullSessionRecording() {
        guard let sessionId = currentSessionId else { return }
        currentSessionId = nil
        captureLock.lock()
        let samples = fullSessionSamples
        let rate = captureSampleRate
        let truncated = fullSessionTruncated
        fullSessionSamples.removeAll(keepingCapacity: false)
        captureLock.unlock()
        guard !samples.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let wav = Self.wavData(fromFloatSamples: samples, sampleRate: rate) else { return }
            let seconds = Double(samples.count) / rate
            VoiceLog.log(String(format: "full-session capture: %.2fs (%d samples) → %d bytes WAV truncated=%@",
                                seconds, samples.count, wav.count, truncated ? "yes" : "no"))
            VoiceInputCapture.shared.attachFullSessionAudio(sessionId: sessionId,
                                                           audioData: wav,
                                                           durationSeconds: seconds,
                                                           truncated: truncated)
        }
    }
    #endif

    /// Flush any in-progress speech to recognition now (e.g. the user tapped pause).
    func flush() {
        flushCapturedSegment(reason: .manualFlush)
    }

    /// Fallback flush: use the raw audio buffer when VAD never detected speech.
    @discardableResult
    func flushRawFallback() -> Bool {
        captureLock.lock()
        let samples = rawAudioBuffer
        let rate = captureSampleRate
        rawAudioBuffer.removeAll(keepingCapacity: true)
        captureLock.unlock()
        let duration = Double(samples.count) / rate
        guard samples.count > Int(rate * 0.5) else {
            VoiceLog.log("flushRawFallback: too short (\(String(format: "%.2f", duration))s < 0.5s), skipping")
            return false
        }
        guard let wav = Self.wavData(fromFloatSamples: samples, sampleRate: rate) else {
            VoiceLog.log("flushRawFallback: WAV encoding failed")
            return false
        }
        VoiceLog.log("flushRawFallback: VAD missed speech — delivering \(samples.count) samples (\(String(format: "%.1f", duration))s) → \(wav.count) bytes WAV")
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.voiceActivityDidEnd(audioData: wav, reason: .manualFlush)
        }
        return true
    }

    /// How long the mic has been running since start().
    var runningDuration: TimeInterval {
        guard isRunning else { return 0 }
        return ProcessInfo.processInfo.systemUptime - rawAudioStartTime
    }

    /// Whether the raw fallback buffer has meaningful audio (> 0.5s).
    var hasRawFallbackAudio: Bool {
        captureLock.lock()
        let count = rawAudioBuffer.count
        let rate = captureSampleRate
        captureLock.unlock()
        return Double(count) / rate > 0.5
    }

    private func flushCapturedSegment(reason: SegmentEndReason) {
        if reason == .manualFlush { isSpeaking = false }
        captureLock.lock()
        let samples = captureSamples
        let rate = captureSampleRate
        captureSamples.removeAll(keepingCapacity: true)
        samplesSinceSegmentEnd = 0
        captureLock.unlock()
        guard samples.count > Int(rate * 0.2) else { return }
        guard let wav = Self.wavData(fromFloatSamples: samples, sampleRate: rate) else { return }
        VoiceLog.log("flush segment (\(reason)): \(samples.count) samples → \(wav.count) bytes WAV")
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.voiceActivityDidEnd(audioData: wav, reason: reason)
        }
    }

    /// Encode mono Float32 samples to a 16-bit PCM WAV at the given sample rate.
    private static func wavData(fromFloatSamples samples: [Float], sampleRate: Double) -> Data? {
        guard !samples.isEmpty else { return nil }
        var pcm16 = [Int16](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let clamped = max(-1.0, min(1.0, samples[i]))
            pcm16[i] = Int16(clamped * 32767)
        }
        let pcmData = pcm16.withUnsafeBytes { Data($0) }
        let dataSize = UInt32(pcmData.count)
        let sr = UInt32(sampleRate)
        let byteRate = UInt32(sampleRate) * 2
        let blockAlign: UInt16 = 2

        var wav = Data()
        func appendLE32(_ v: UInt32) { var x = v.littleEndian; wav.append(Data(bytes: &x, count: 4)) }
        func appendLE16(_ v: UInt16) { var x = v.littleEndian; wav.append(Data(bytes: &x, count: 2)) }
        wav.append("RIFF".data(using: .ascii)!)
        appendLE32(36 + dataSize)
        wav.append("WAVE".data(using: .ascii)!)
        wav.append("fmt ".data(using: .ascii)!)
        appendLE32(16)
        appendLE16(1)
        appendLE16(1)
        appendLE32(sr)
        appendLE32(byteRate)
        appendLE16(blockAlign)
        appendLE16(16)
        wav.append("data".data(using: .ascii)!)
        appendLE32(dataSize)
        wav.append(pcmData)
        return wav
    }

    /// Tear the engine/tap/VAD down.
    private func tearDown() {
        unregisterSessionObservers()
        interruptedWhileRunning = false
        audioEngine.stop()
        _ = noff_try_objc { self.audioEngine.inputNode.removeTap(onBus: 0) }
        vad?.delegate = nil
        vad = nil
        isRunning = false
        isSpeaking = false
        captureLock.lock()
        captureSamples.removeAll(keepingCapacity: true)
        samplesSinceSegmentEnd = 0
        captureLock.unlock()
        releaseSessionClaims()
    }

    /// Drop the audio-session claims `configureSession()` took: the coordinator drops `.capture` and either
    /// re-applies a lower-priority intent's profile.
    private func releaseSessionClaims() {
        MainActor.assumeIsolated {
            AudioSessionCoordinator.shared.end(.capture)
            BackgroundKeepAliveManager.shared.resumeSilentAudioForMedia(caller: "VAD.capture")
        }
        VoiceLog.log("AVAudioSession: end(.capture)")
    }

    // MARK: - Setup

    private func configureSession() throws {
        let t0 = CFAbsoluteTimeGetCurrent()
        var applied = false
        MainActor.assumeIsolated {
            BackgroundKeepAliveManager.shared.suspendSilentAudioForMedia(caller: "VAD.capture")
            applied = AudioSessionCoordinator.shared.beginAndWait(.capture)
        }
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
        VoiceLog.log("[VoiceInputDebug] AVAudioSession: begin(.capture) applied=\(applied) waited=\(String(format: "%.0f", ms))ms")
    }

    private func setupEngineAndVAD() throws {
        smoothedGain = 1.0
        noiseFloorRMS = 0.003
        var inputNode = audioEngine.inputNode
        var inputFormat = inputNode.inputFormat(forBus: 0)
        VoiceLog.log("installTap: format=\(inputFormat.channelCount)ch \(Int(inputFormat.sampleRate))Hz")

        if inputFormat.channelCount == 0 || inputFormat.sampleRate == 0 {
            VoiceLog.log("[VoiceInputDebug] input format invalid — rebuilding AVAudioEngine and retrying")
            audioEngine.stop()
            _ = noff_try_objc { self.audioEngine.inputNode.removeTap(onBus: 0) }
            audioEngine = AVAudioEngine()
            inputNode = audioEngine.inputNode
            inputFormat = inputNode.inputFormat(forBus: 0)
            VoiceLog.log("[VoiceInputDebug] after engine rebuild: format=\(inputFormat.channelCount)ch \(Int(inputFormat.sampleRate))Hz")
        }

        let sampleRate = inputFormat.sampleRate
        captureSampleRate = sampleRate
        guard inputFormat.channelCount > 0, sampleRate > 0 else {
            if let applyError = AudioSessionCoordinator.lastApplyError {
                VoiceLog.log("ERROR: microphone unavailable — audio session activation failed: \(applyError.localizedDescription)")
                throw VoiceProviderError.audioSessionPreempted
            }
            VoiceLog.log("ERROR: microphone input unavailable (0 channels / 0 Hz), session activated OK")
            throw VoiceProviderError.parseError("Microphone input unavailable")
        }

        guard let wrapper = VADWrapper() else {
            throw VoiceProviderError.parseError("Failed to initialize VAD")
        }
        wrapper.setSileroModel(.v5)
        wrapper.setSamplerate(Self.sampleRateEnum(for: sampleRate))
        wrapper.setThresholdWithVadStartDetectionProbability(
            configuration.startProbability,
            vadEndDetectionProbability: configuration.endProbability,
            voiceStartVadTrueRatio: configuration.voiceStartTrueRatio,
            voiceEndVadFalseRatio: configuration.voiceEndFalseRatio,
            voiceStartFrameCount: Int32(configuration.voiceStartFrameCount),
            voiceEndFrameCount: Int32(configuration.voiceEndFrameCount)
        )
        wrapper.delegate = self
        self.vad = wrapper

        let installed = noff_try_objc {
            inputNode.installTap(onBus: 0, bufferSize: 512, format: inputFormat) { [weak self] buffer, _ in
                self?.processAudioBuffer(buffer)
            }
        }
        if !installed {
            VoiceLog.log("installTap explicit format failed; retrying with nil (native) format")
            let retried = noff_try_objc {
                inputNode.installTap(onBus: 0, bufferSize: 512, format: nil) { [weak self] buffer, _ in
                    self?.processAudioBuffer(buffer)
                }
            }
            guard retried else {
                self.vad = nil
                throw VoiceProviderError.parseError("Failed to attach microphone tap")
            }
        }
        audioEngine.prepare()
    }

    private static func sampleRateEnum(for sampleRate: Double) -> SL {
        switch Int(sampleRate) {
        case 48000: return .SAMPLERATE_48
        case 24000: return .SAMPLERATE_24
        case 16000: return .SAMPLERATE_16
        case 8000:  return .SAMPLERATE_8
        default:    return .SAMPLERATE_48
        }
    }

    private var tapFrameCounter = 0

    private func processAudioBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let channelData = buffer.floatChannelData else { return }
        let frameCount = UInt(buffer.frameLength)
        tapFrameCounter += 1
        if tapFrameCounter % 50 == 0 {
            let elapsed = ProcessInfo.processInfo.systemUptime - rawAudioStartTime
            VoiceLog.log("VAD frame \(tapFrameCounter) t=\(String(format: "%.1f", elapsed))s speechDetected=\(isSpeaking) rawBuf=\(rawAudioBuffer.count)")
        }
        let mono = channelData[0]
        let raw = UnsafeBufferPointer(start: mono, count: Int(frameCount))

        var sumSq: Float = 0
        for s in raw { sumSq += s * s }
        let rms = (raw.count > 0) ? sqrt(sumSq / Float(raw.count)) : 0

        let gateThreshold = noiseFloorRMS * Self.gateRatio
        let targetGain: Float
        if rms < gateThreshold {
            targetGain = 1.0
            if !isSpeaking {
                let rate: Float = rms < noiseFloorRMS ? 0.05 : 0.005
                noiseFloorRMS += (rms - noiseFloorRMS) * rate
                noiseFloorRMS = max(0.0005, min(0.02, noiseFloorRMS))
            }
        } else {
            targetGain = min(Self.maxGain, max(1.0, Self.agcTargetRMS / max(rms, 0.0001)))
        }
        smoothedGain += (targetGain - smoothedGain) * 0.3

        var samples = [Float](repeating: 0, count: raw.count)
        if smoothedGain > 1.01 {
            for i in 0..<raw.count {
                samples[i] = tanhf(raw[i] * smoothedGain)
            }
        } else {
            for i in 0..<raw.count { samples[i] = raw[i] }
        }

        let waveformData = samples.withUnsafeBytes { Data($0) }
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.voiceActivityDidUpdate(pcmData: waveformData)
        }

        captureLock.lock()
        #if DEBUG
        if !fullSessionTruncated {
            if Double(fullSessionSamples.count) / captureSampleRate >= Self.fullSessionMaxSeconds {
                fullSessionTruncated = true
            } else {
                fullSessionSamples.append(contentsOf: samples)
            }
        }
        #endif
        rawAudioBuffer.append(contentsOf: samples)
        if !isSpeaking {
            samplesSinceSegmentEnd += samples.count
        }
        let rawCap = Int(captureSampleRate * 300)
        if rawAudioBuffer.count > rawCap {
            rawAudioBuffer.removeFirst(rawAudioBuffer.count - rawCap)
        }
        var total = 0
        if isSpeaking {
            captureSamples.append(contentsOf: samples)
            total = captureSamples.count
        }
        captureLock.unlock()
        if isSpeaking, Double(total) / captureSampleRate >= maxSegmentSeconds {
            VoiceLog.log("segment hit \(Int(maxSegmentSeconds))s cap — auto-flushing")
            flushCapturedSegment(reason: .maxLengthReached)
        }

        vadQueue.async { [weak self] in
            samples.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                self?.vad?.processAudioData(withBuffer: base, count: UInt(samples.count))
            }
        }
    }
}

// MARK: - VADDelegate

extension VoiceActivityDetector: VADDelegate {
    func voiceStarted() {
        let now = ProcessInfo.processInfo.systemUptime
        captureLock.lock()
        let alreadyHasSamples = !captureSamples.isEmpty
        if alreadyHasSamples {
            let existingCount = captureSamples.count
            captureLock.unlock()
            let existingSec = Double(existingCount) / captureSampleRate
            VoiceLog.log(String(format: "VAD speech start (resume) | ts=%.3f | preserving %.3fs (%d samples)", now, existingSec, existingCount))
        } else {
            segmentStartTime = now
            let cap = Int(captureSampleRate * Self.startBackfillSeconds)
            let backfill = min(min(cap, samplesSinceSegmentEnd), rawAudioBuffer.count)
            captureSamples = backfill > 0 ? Array(rawAudioBuffer.suffix(backfill)) : []
            captureLock.unlock()
            let backfillSec = Double(backfill) / captureSampleRate
            VoiceLog.log(String(format: "VAD speech start | ts=%.3f | backfill=%.3fs", now, backfillSec))
        }
        isSpeaking = true
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.voiceActivityDidStart()
        }
    }

    func voiceEnded(withWavData wavData: Data!) {
        isSpeaking = false
        let endTime = ProcessInfo.processInfo.systemUptime
        captureLock.lock()
        let samples = captureSamples
        let rate = captureSampleRate
        captureSamples.removeAll(keepingCapacity: true)
        samplesSinceSegmentEnd = 0
        captureLock.unlock()

        let collectedSec = Double(samples.count) / rate
        let wav = Self.wavData(fromFloatSamples: samples, sampleRate: rate) ?? (wavData ?? Data())
        VoiceLog.log(String(format:
            "VAD speech end | collected: ts=%.3f dur=%.3fs (%d samples @ %.0fHz) → feeding recognizer: ts=%.3f wavBytes=%d wavDur=%.3fs",
            segmentStartTime, collectedSec, samples.count, rate,
            endTime, wav.count, collectedSec))
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.voiceActivityDidEnd(audioData: wav, reason: .silenceDetected)
        }
    }

    func voiceDidContinue(withPCMFloat pcmFloatData: Data!) {
        let data = pcmFloatData ?? Data()
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.voiceActivityDidUpdate(pcmData: data)
        }
    }
}

// MARK: - Microphone permission

extension VoiceActivityDetector {
    enum MicrophonePermission { case granted, denied, undetermined }

    static var microphonePermission: MicrophonePermission {
        let raw: AVAudioSession.RecordPermission
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:      return .granted
            case .denied:       return .denied
            case .undetermined: return .undetermined
            @unknown default:   return .undetermined
            }
        } else {
            raw = AVAudioSession.sharedInstance().recordPermission
        }
        switch raw {
        case .granted:      return .granted
        case .denied:       return .denied
        case .undetermined: return .undetermined
        @unknown default:   return .undetermined
        }
    }

    static func requestMicrophonePermission() async -> Bool {
        if #available(iOS 17.0, *) {
            return await AVAudioApplication.requestRecordPermission()
        }
        return await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}
