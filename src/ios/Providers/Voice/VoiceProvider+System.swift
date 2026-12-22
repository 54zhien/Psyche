import Foundation
import Speech
import AVFoundation

// MARK: - Built-in system voice provider

final class SystemVoiceProvider: NSObject, VoiceInputCapable, VoiceOutputCapable {

    static let builtinProviderId = "__builtin_system_speech__"
    static let shared = SystemVoiceProvider()

    /// Synthetic, LOCAL-only ProviderInstance for the built-in System engine (Phase B of the
    /// System-Provider unification).
    static let providerInstance = ProviderInstance(
        id: builtinProviderId,
        label: AppLocalized("System", comment: "Built-in Apple speech engine provider name"),
        providerType: .openAI,
        credentialType: .apiKey,
        isEnabled: true,
        createdAt: Date(timeIntervalSince1970: 0)
    )

    private let logger = AppLogger(category: "SystemVoice")
    private let synthesizer = AVSpeechSynthesizer()
    private let locale: Locale

    /// Cache of SFSpeechRecognizer by locale identifier.
    private var recognizerCache: [String: SFSpeechRecognizer] = [:]
    private let cacheLock = NSLock()

    init(locale: Locale = Locale(identifier: "zh-CN")) {
        self.locale = locale
        super.init()
    }

    var supportsVoiceInput: Bool  { SFSpeechRecognizer.authorizationStatus() == .authorized }
    var supportsVoiceOutput: Bool { true }

    // MARK: - Speech recognition authorization

    static var speechAuthStatus: SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    /// Request Speech Recognition permission (no-op once decided).
    @discardableResult
    static func ensureSpeechAuthorization() async -> Bool {
        if speechAuthStatus == .authorized { return true }
        return await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                VoiceLog.log("speech authorization result: \(status.rawValue)")
                cont.resume(returning: status == .authorized)
            }
        }
    }

    /// Resolve the best locale for a language code (e.g. "zh" → zh-CN), or the provider's default locale
    /// when no supported locale matches.
    private func resolveLocale(forLanguage code: String?) -> Locale {
        guard let code, !code.isEmpty else { return locale }
        let exact = Locale(identifier: code)
        if SFSpeechRecognizer.supportedLocales().contains(where: { $0.identifier.caseInsensitiveCompare(code) == .orderedSame }) {
            return exact
        }
        let lower = code.lowercased()
        if let match = SFSpeechRecognizer.supportedLocales().first(where: { $0.identifier.lowercased().hasPrefix(lower) }) {
            return match
        }
        return locale
    }

    /// Cached recognizer for a locale (created once, reused warm).
    private func cachedRecognizer(for loc: Locale) -> SFSpeechRecognizer? {
        cacheLock.lock(); defer { cacheLock.unlock() }
        if let r = recognizerCache[loc.identifier] { return r }
        guard let r = SFSpeechRecognizer(locale: loc) else { return nil }
        recognizerCache[loc.identifier] = r
        return r
    }

    /// Warm up the recognizer for `language` ahead of the first request so the on-device model is ready and
    /// the first utterance is not silently dropped.
    func prewarm(language: String?) {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return }
        let loc = resolveLocale(forLanguage: language)
        _ = cachedRecognizer(for: loc)
        VoiceLog.log("prewarm recognizer for \(loc.identifier)")
    }

    // MARK: - Audio validation

    /// Smallest buffer that could plausibly hold decodable audio.
    private static let minimumDecodableAudioBytes = 44

    /// Throw unless the file at `url` really contains a usable audio track.
    private func validateHasAudioTrack(at url: URL) async throws {
        let asset = AVURLAsset(url: url)
        do {
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard !tracks.isEmpty else {
                VoiceLog.log("system ASR rejected: no audio track in \(url.lastPathComponent)")
                throw VoiceProviderError.noAudioData
            }
            let duration = try await asset.load(.duration)
            let seconds = CMTimeGetSeconds(duration)
            guard seconds.isFinite, seconds > 0 else {
                VoiceLog.log("system ASR rejected: non-positive duration (\(seconds)s) in \(url.lastPathComponent)")
                throw VoiceProviderError.noAudioData
            }
        } catch let error as VoiceProviderError {
            throw error
        } catch {
            VoiceLog.log("system ASR rejected: asset load failed for \(url.lastPathComponent): \(error.localizedDescription)")
            throw VoiceProviderError.noAudioData
        }
    }

    // MARK: - Voice input (offline SFSpeechRecognizer)

    func transcribe(_ request: VoiceInputRequest) async throws -> VoiceInputResponse {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw VoiceProviderError.unsupported("Speech recognition permission not granted")
        }
        let loc = resolveLocale(forLanguage: request.language)
        guard let recognizer = cachedRecognizer(for: loc), recognizer.isAvailable else {
            throw VoiceProviderError.unsupported("System speech recognizer unavailable for this language")
        }

        let wantOnDevice = request.onDeviceRecognition ?? recognizer.supportsOnDeviceRecognition
        let useOnDevice = wantOnDevice && recognizer.supportsOnDeviceRecognition

        guard request.audioData.count > Self.minimumDecodableAudioBytes else {
            VoiceLog.log("system ASR rejected: audioData \(request.audioData.count) bytes is too small to contain audio")
            throw VoiceProviderError.noAudioData
        }

        let tmpURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice_input_\(UUID().uuidString).wav")
        do {
            try request.audioData.write(to: tmpURL)
        } catch {
            throw VoiceProviderError.parseError("Failed to write temp audio file")
        }
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        try await validateHasAudioTrack(at: tmpURL)

        let recognitionRequest = SFSpeechURLRecognitionRequest(url: tmpURL)
        recognitionRequest.shouldReportPartialResults = true
        recognitionRequest.requiresOnDeviceRecognition = useOnDevice
        recognitionRequest.addsPunctuation = true
        recognitionRequest.taskHint = .dictation
        VoiceLog.log("system ASR loc=\(loc.identifier) onDevice=\(useOnDevice) (wanted=\(request.onDeviceRecognition.map(String.init(describing:)) ?? "auto"), supports=\(recognizer.supportsOnDeviceRecognition))")
        if let prompt = request.prompt {
            recognitionRequest.contextualStrings = [prompt]
        }

        return try await withCheckedThrowingContinuation { continuation in
            let lock = NSLock()
            var didResume = false
            var latestText = ""
            var task: SFSpeechRecognitionTask?

            func finish(_ result: Result<String, Error>) {
                lock.lock()
                if didResume { lock.unlock(); return }
                didResume = true
                lock.unlock()
                task?.cancel()
                switch result {
                case .success(let text):
                    continuation.resume(returning: VoiceInputResponse(text: text, language: nil, duration: nil))
                case .failure(let err):
                    continuation.resume(throwing: err)
                }
            }

            task = recognizer.recognitionTask(with: recognitionRequest) { result, error in
                if let result {
                    let text = result.bestTranscription.formattedString
                    lock.lock(); if !text.isEmpty { latestText = text }; lock.unlock()
                    if result.isFinal { finish(.success(text)); return }
                }
                if let error {
                    lock.lock(); let salvage = latestText; lock.unlock()
                    if !salvage.isEmpty { finish(.success(salvage)) }
                    else { finish(.failure(VoiceProviderError.parseError(error.localizedDescription))) }
                }
            }

            let watchdog = Self.recognitionWatchdogSeconds(forWAV: request.audioData)
            DispatchQueue.global().asyncAfter(deadline: .now() + watchdog) {
                lock.lock(); let salvage = latestText; lock.unlock()
                if salvage.isEmpty {
                    VoiceLog.log("system ASR watchdog fired after \(Int(watchdog))s with no text — reporting timeout")
                    finish(.failure(VoiceProviderError.timedOut))
                } else {
                    finish(.success(salvage))
                }
            }
        }
    }

    /// Watchdog for one file recognition: at least 8 s (the old flat value), plus the audio's own duration,
    /// capped at 2 minutes.
    static func recognitionWatchdogSeconds(forWAV data: Data) -> TimeInterval {
        guard data.count > 44 else { return 8 }
        let byteRate = data.subdata(in: 28..<32).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let rate = UInt32(littleEndian: byteRate)
        guard rate > 0 else { return 8 }
        let seconds = Double(data.count - 44) / Double(rate)
        return min(max(8, seconds + 8), 120)
    }

    // MARK: - Voice output (AVSpeechSynthesizer)

    /// Render the utterance to WAV Data via the iOS 13+ write API.
    func synthesize(_ request: VoiceOutputRequest) async throws -> Data {
        let utterance = AVSpeechUtterance(string: request.input)
        utterance.rate  = mapSpeed(request.speed ?? 1.0)
        utterance.voice = Self.resolveVoice(request: request, fallbackLocale: locale)
        utterance.pitchMultiplier = SystemVoicePreferences.pitch
        utterance.volume = 1.0

        let writer = AVSpeechSynthesizer()
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            let lock = NSLock()
            var buffers: [AVAudioPCMBuffer] = []
            var didResume = false
            writer.write(utterance) { buffer in
                lock.lock()
                if didResume { lock.unlock(); return }
                guard let pcmBuffer = buffer as? AVAudioPCMBuffer else { lock.unlock(); return }
                if pcmBuffer.frameLength == 0 {
                    didResume = true
                    let collected = buffers
                    lock.unlock()
                    _ = writer
                    do {
                        continuation.resume(returning: try Self.encodeWAV(from: collected))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                    return
                }
                buffers.append(pcmBuffer)
                lock.unlock()
            }
        }
    }

    /// Serialize synthesizer PCM buffers into ONE canonical 16-bit PCM WAV.
    private static func encodeWAV(from buffers: [AVAudioPCMBuffer]) throws -> Data {
        guard let first = buffers.first else {
            throw VoiceProviderError.parseError("System TTS produced no audio")
        }
        let srcFormat = first.format
        let sampleRate = srcFormat.sampleRate > 0 ? Int(srcFormat.sampleRate) : 22050
        let channels = srcFormat.channelCount > 0 ? Int(srcFormat.channelCount) : 1
        guard let dstFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: Double(sampleRate),
            channels: AVAudioChannelCount(channels), interleaved: true) else {
            throw VoiceProviderError.parseError("System TTS: bad audio format")
        }

        var pcm = Data()
        func appendInt16(_ buf: AVAudioPCMBuffer) {
            guard let ch = buf.int16ChannelData, buf.frameLength > 0 else { return }
            pcm.append(UnsafeBufferPointer(start: ch[0], count: Int(buf.frameLength) * channels))
        }

        if srcFormat == dstFormat {
            for buf in buffers { appendInt16(buf) }
        } else if let converter = AVAudioConverter(from: srcFormat, to: dstFormat) {
            var idx = 0
            let inputBlock: AVAudioConverterInputBlock = { _, status in
                if idx < buffers.count {
                    let b = buffers[idx]; idx += 1
                    status.pointee = .haveData
                    return b
                }
                status.pointee = .endOfStream
                return nil
            }
            let ratio = dstFormat.sampleRate / srcFormat.sampleRate
            let totalIn = buffers.reduce(0) { $0 + Int($1.frameLength) }
            let cap = AVAudioFrameCount(Double(max(totalIn, 1)) * ratio) + 4096
            while true {
                guard let outBuf = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: cap) else { break }
                var convError: NSError?
                let statusOut = converter.convert(to: outBuf, error: &convError, withInputFrom: inputBlock)
                if let convError { throw convError }
                if outBuf.frameLength > 0 { appendInt16(outBuf) }
                if statusOut == .endOfStream || statusOut == .error { break }
                if outBuf.frameLength == 0 { break }
            }
        }

        let dataSize = UInt32(pcm.count)
        var wav = Data()
        wav.append(contentsOf: Array("RIFF".utf8))
        wav.appendUInt32LE(36 + dataSize)
        wav.append(contentsOf: Array("WAVE".utf8))
        wav.append(contentsOf: Array("fmt ".utf8))
        wav.appendUInt32LE(16)
        wav.appendUInt16LE(1)
        wav.appendUInt16LE(UInt16(channels))
        wav.appendUInt32LE(UInt32(sampleRate))
        wav.appendUInt32LE(UInt32(sampleRate * channels * 2))
        wav.appendUInt16LE(UInt16(channels * 2))
        wav.appendUInt16LE(16)
        wav.append(contentsOf: Array("data".utf8))
        wav.appendUInt32LE(dataSize)
        wav.append(pcm)
        return wav
    }

    /// Speak directly without producing Data (lowest-latency playback path).
    func speak(_ text: String, speed: Float = 1.0) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate  = mapSpeed(speed)
        utterance.voice = AVSpeechSynthesisVoice(language: locale.identifier)
            ?? AVSpeechSynthesisVoice(language: "zh-CN")
        synthesizer.speak(utterance)
    }

    /// A short sample phrase matching a voice's language, for Quick Test speech output - so a
    /// Chinese/Japanese/Korean voice speaks native text instead of an English string.
    static func sampleText(forLanguage langCode: String?) -> String {
        let lc = (langCode ?? "en").lowercased()
        if lc.hasPrefix("zh") { return "你好，这是 Psyche 的语音测试。" }
        if lc.hasPrefix("ja") { return "こんにちは、これは Psyche の音声テストです。" }
        if lc.hasPrefix("ko") { return "안녕하세요, Psyche 음성 테스트입니다." }
        return "Hi! This is Psyche testing this voice."
    }

    func stopSpeaking() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    /// Resolve the AVSpeechSynthesisVoice for a request.
    static func resolveVoice(request: VoiceOutputRequest, fallbackLocale: Locale) -> AVSpeechSynthesisVoice? {
        let candidate = request.model ?? request.voice
        if let id = candidate, id.contains("."),
           let voice = AVSpeechSynthesisVoice(identifier: id) {
            return voice
        }
        return AVSpeechSynthesisVoice(language: fallbackLocale.identifier)
            ?? AVSpeechSynthesisVoice(language: "zh-CN")
    }

    /// AVSpeechUtterance rate is 0.0...1.0; map from OpenAI-style speed 0.25...4.0.
    private func mapSpeed(_ speed: Float) -> Float {
        let normalized = max(0.0625, min(1.0, speed / 4.0))
        return normalized * AVSpeechUtteranceMaximumSpeechRate
    }
}

// MARK: - Little-endian WAV header helpers

private extension Data {
    mutating func appendUInt32LE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
    mutating func appendUInt16LE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}

