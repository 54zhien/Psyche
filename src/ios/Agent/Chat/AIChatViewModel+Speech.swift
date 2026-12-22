//
//  AIChatViewModel+Speech.swift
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

extension AIChatViewModel {
    /// Explicitly set the playback speed (player control speed chip).
    func setSpeechSpeed(_ s: Float) {
        VoiceOutputPreferences.speedMultiplier = s
        speechSpeed = s
        VoiceOutputPlayer.shared.setRate(s)
        syncSpeechStateToGlobal()
    }

    /// Cycle to the next speed step (1.0→1.25→1.5→2.0→1.0).
    func nextSpeechSpeed() {
        let steps = VoiceOutputPreferences.speedSteps
        let cur = VoiceOutputPreferences.speedMultiplier
        let idx = steps.firstIndex(of: cur) ?? 0
        setSpeechSpeed(steps[(idx + 1) % steps.count])
    }

    /// Pause or resume speech playback (handles both System + cloud engines).
    func toggleSpeechPause() {
        if speechPaused {
            if speechSynthesizer.isPaused { speechSynthesizer.continueSpeaking() }
            VoiceOutputPlayer.shared.resume()
            speechPaused = false
        } else {
            if speechSynthesizer.isSpeaking { speechSynthesizer.pauseSpeaking(at: .word) }
            VoiceOutputPlayer.shared.pause()
            speechPaused = true
        }
        syncSpeechStateToGlobal()
    }

    /// Read an entire assistant reply aloud FROM THE START.
    func readReplyFromStart(_ message: ChatMessage) {
        let fullText = message.blocks
            .compactMap { block -> String? in
                if case .text = block.kind { return block.content }
                return nil
            }
            .joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fullText.isEmpty else { return }

        stopSpeechForThisSession()
        VoiceOutputPlayer.shared.clearPauseForExplicitReadAloud()
        if !speakEnabled {
            speakEnabled = true
            VoiceOutputPreferences.isEnabled = true
        }
        unmuteForExplicitReadAloud()
        isReadingAloud = true
        let (sentences, _) = extractNewSentences(from: fullText, spokenOffset: 0)
        let units = sentences.isEmpty ? [fullText] : sentences
        for s in units { speakQueued(s) }
    }

    /// Lift a TEMPORARY mute because the user explicitly asked for read-aloud from a long-press menu.
    private func unmuteForExplicitReadAloud() {
        let state = VoiceOutputState.shared
        guard state.isMuted else { return }
        VoiceLog.log("[ReadAloud] explicit menu action — clearing temporary mute")
        state.isMuted = false
    }

    /// Turn read-replies off entirely, stopping playback.
    func disableSpeech(resetSpeed: Bool) {
        stopSpeech()
        speakEnabled = false
        VoiceOutputPreferences.isEnabled = false
        if resetSpeed {
            VoiceOutputPreferences.speedMultiplier = 1.0
            speechSpeed = 1.0
        }
    }

    /// Mirror an external-audio pause in the UI.
    func reflectExternalPause(_ paused: Bool) {
        guard isReadingAloud, speechPaused != paused else { return }
        speechPaused = paused
        syncSpeechStateToGlobal()
    }

    /// Push this VM's live read-aloud state up to the global VoiceOutputState so the home-screen capsule
    /// reflects it.
    func syncSpeechStateToGlobal(registerActive: Bool = false) {
        if registerActive { VoiceOutputState.shared.registerActive(self) }
        VoiceOutputState.shared.syncState(reading: isReadingAloud,
                                          paused: speechPaused,
                                          speed: speechSpeed)
    }

    /// Stop all speech and reset paused state.
    func stopSpeech() {
        speechSynthesizer.stopSpeaking(at: .immediate)
        VoiceOutputPlayer.shared.stopAll()
        speechPaused = false
        isReadingAloud = false
        AudioSessionCoordinator.shared.end(.replyTTS)
        syncSpeechStateToGlobal()
    }

    /// Session-scoped stop: clears only this session's units from the shared cloud TTS queue (other
    /// concurrent chats' queued speech keeps playing) and stops the System synthesizer (engine-global - it
    /// has no queue to scope).
    func stopSpeechForThisSession() {
        speechSynthesizer.stopSpeaking(at: .immediate)
        VoiceOutputPlayer.shared.stopSession(sessionId ?? "")
        speechPaused = false
        isReadingAloud = false
        if !useCloudTTS {
            AudioSessionCoordinator.shared.end(.replyTTS)
        }
        syncSpeechStateToGlobal()
    }

    /// Speak text aloud if speakEnabled is on.
    func speakText(_ rawText: String) {
        let text = VoiceTextSanitizer.sanitize(rawText)
        unmuteForExplicitReadAloud()
        if !speakEnabled { speakEnabled = true }
        guard canSpeakNow, !text.isEmpty else {
            VoiceLog.log("speakText SKIP — canSpeakNow=\(canSpeakNow) capturing=\(VoiceModePreference.shared.isCapturing) empty=\(text.isEmpty)")
            return
        }
        isReadingAloud = true
        syncSpeechStateToGlobal(registerActive: true)
        AudioSessionCoordinator.shared.begin(.replyTTS)
        if useCloudTTS {
            VoiceOutputPlayer.shared.enqueue(text, sessionId: sessionId ?? "")
            return
        }
        if BackgroundKeepAliveManager.shared.backgroundSpeakEnabled {
            BackgroundKeepAliveManager.shared.stopSilentAudio()
            speechSynthesizer.delegate = speechDelegate
        }
        if speechSynthesizer.isSpeaking {
            speechSynthesizer.stopSpeaking(at: .word)
        }
        let utterance = makeUtterance(text)
        speechSynthesizer.speak(utterance)
    }

    /// Dynamic TTS window: decide how much of the accumulated `buffer` to send to cloud TTS now, returning
    /// the LEFTOVER text the caller should keep buffering.
    func feedDynamicTTS(_ buffer: String, force: Bool) -> String {
        let trimmed = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard canSpeakNow else {
            VoiceLog.log("feedDynamicTTS DROP — read-replies off (speakEnabled=\(speakEnabled) capturing=\(VoiceModePreference.shared.isCapturing))")
            return ""
        }

        guard useCloudTTS else {
            speakQueued(trimmed)
            return ""
        }

        let player = VoiceOutputPlayer.shared
        let minChars = player.recommendedMinChars
        let maxChars = VoiceOutputPlayer.maxBatchChars
        let idle = !player.hasPendingAudio
        let len = trimmed.count

        if force {
            VoiceLog.log("dyn-window FLUSH(force) len=\(len)")
            speakQueued(trimmed)
            return ""
        }

        guard idle || len >= minChars else {
            VoiceLog.log("dyn-window HOLD len=\(len) < minChars=\(minChars)")
            return trimmed
        }

        let cut = Self.coherentCutIndex(in: trimmed, minChars: idle ? 1 : minChars, maxChars: maxChars)
        let head = String(trimmed[trimmed.startIndex..<cut]).trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = String(trimmed[cut...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if head.isEmpty {
            VoiceLog.log("dyn-window HOLD(no-boundary) len=\(len)")
            return trimmed
        }
        VoiceLog.log("dyn-window FLUSH len=\(head.count) (of \(len)) minChars=\(minChars) idle=\(idle) leftover=\(tail.count)")
        speakQueued(head)
        return tail
    }

    /// Find the index to cut `text` at: the LAST paragraph boundary (newline) at or before `maxChars` and
    /// at/after `minChars`.
    nonisolated private static func coherentCutIndex(in text: String, minChars: Int, maxChars: Int) -> String.Index {
        let chars = Array(text)
        let n = chars.count
        if n <= maxChars {
            return text.endIndex
        }
        let lo = max(1, min(minChars, maxChars))
        var paragraphCut = -1, sentenceCut = -1
        let enders = AIChatViewModel.speechEndersForCut
        var i = lo - 1
        while i < min(maxChars, n) {
            let c = chars[i]
            if c == "\n" { paragraphCut = i + 1 }
            else if enders.contains(c) { sentenceCut = i + 1 }
            i += 1
        }
        let idx = paragraphCut > 0 ? paragraphCut : (sentenceCut > 0 ? sentenceCut : maxChars)
        return text.index(text.startIndex, offsetBy: idx)
    }

    /// Sentence-ender set used by the coherent-cut fallback (mirrors the SSE segmenter's tier-1 enders).
    nonisolated static let speechEndersForCut: Set<Character> = ["。", "！", "？", ".", "!", "?", "；", ";"]

    /// Enqueue text for speech without interrupting current utterance.
    func speakQueued(_ rawText: String) {
        let text = VoiceTextSanitizer.sanitize(rawText)
        guard canSpeakNow, !text.isEmpty else {
            VoiceLog.log("speakQueued SKIP — speakEnabled=\(speakEnabled) isCapturing=\(AudioSessionCoordinator.shared.isCapturing) empty=\(text.isEmpty)")
            return
        }
        isReadingAloud = true
        syncSpeechStateToGlobal(registerActive: true)
        AudioSessionCoordinator.shared.begin(.replyTTS)
        if useCloudTTS {
            VoiceOutputPlayer.shared.enqueue(text, sessionId: sessionId ?? "")
            return
        }
        if BackgroundKeepAliveManager.shared.backgroundSpeakEnabled {
            BackgroundKeepAliveManager.shared.stopSilentAudio()
            speechSynthesizer.delegate = speechDelegate
        }
        let utterance = makeUtterance(text)
        speechSynthesizer.speak(utterance)
    }

    /// Declare the reply-TTS audio intent before System TTS speaks.
    @MainActor
    static func ensureSpeechPlaybackSession() {
        AudioSessionCoordinator.shared.begin(.replyTTS)
    }

    /// Whether reply TTS may speak right now: enabled AND the mic is not capturing (capture and playback
    /// are mutually exclusive - no echo / session fight).
    private var canSpeakNow: Bool {
        VoiceOutputState.shared.canPlay && !VoiceModePreference.shared.isCapturing
    }

    /// True when a configured cloud TTS model is selected (not the offline System provider).
    private var useCloudTTS: Bool {
        if let snap = replyUsesCloudTTS { return snap }
        let v = !(VoiceProviderResolver.outputProvider() is SystemVoiceProvider)
        replyUsesCloudTTS = v
        return v
    }

    /// Reset the per-reply TTS engine snapshot (call at the start of each reply).
    func resetReplyTTSEngine() { replyUsesCloudTTS = nil }

    /// Create an AVSpeechUtterance with the user's speech settings applied.
    private func makeUtterance(_ text: String) -> AVSpeechUtterance {
        let mgr = BackgroundKeepAliveManager.shared
        let utterance = AVSpeechUtterance(string: text)
        let lang = text.range(of: "\\p{Han}", options: .regularExpression) != nil ? "zh-CN" : "en-US"
        if let vid = VoiceProviderResolver.resolvedSystemOutputVoiceId(),
           let picked = AVSpeechSynthesisVoice(identifier: vid) {
            utterance.voice = picked
        } else {
            utterance.voice = mgr.voiceForLanguage(lang)
        }
        let mult = VoiceOutputPreferences.speedMultiplier
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate,
                             max(AVSpeechUtteranceMinimumSpeechRate, mgr.speechRate * mult))
        utterance.pitchMultiplier = SystemVoicePreferences.pitch
        utterance.volume = SystemVoicePreferences.volume
        VoiceLog.log(String(format: "TTS system utterance volume=%.2f chars=%d", utterance.volume, text.count))
        return utterance
    }
}
