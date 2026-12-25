//
//  AIChatView+Send.swift
//  Psyche - chat page (AIChatView)
//
//  AIChatView, sending: whether the composer can send or enqueue, waiting for
//  voice recognition to finish before sending, and
//  performSend.
//
//  Map of the AIChatView files: AIChatView/AIChatView.swift.
//

import Combine
import SwiftUI

private let psycheLogger = AppLogger(category: "PsycheURL")

extension AIChatView {
    var canSend: Bool {
        let hasText = !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let ready = vm.isReady || vm.isProcessing
        // [T-ios-photo-pick-placeholder] Block sending while any picked photo is
        // still loading. Only count `.ready` attachments as sendable content, so
        // a composer holding ONLY failed/loading chips (and no text) can't send.
        let hasReadyAttachment = vm.attachments.contains { $0.loadState == .ready }
        return ready && !vm.hasLoadingAttachments && (hasText || hasReadyAttachment || voiceOwesText)
    }

    private var voiceOwesText: Bool {
        voiceInputActive && (voiceVM.hasUntranscribedAudio || voiceVM.isFinishingForSend)
    }

    /// [T-voice-send-lock] Send was tapped and the message is on its way, but
    /// not out yet: the mic is being stopped and recognition has to finish
    /// first. The send button shows this as busy and takes no taps - and only
    /// for this: every way the wait can end (sent, failed, timed out,
    /// cancelled, text edited, recording restarted, voice mode or the chat
    /// left) clears `isFinishingForSend` in one place, VoiceInputViewModel's
    /// `concludeFinishForSend`.
    var isWaitingToSendVoice: Bool {
        voiceInputActive && voiceVM.isFinishingForSend
    }

    /// [T-voice-send-waits-for-asr] If voice input still owes text, stop the
    /// mic, let every captured sample finish recognition, then come back
    /// through `submitAfterVoice` to send (or queue). Returns true when the
    /// send was deferred and the caller must stop.
    ///
    /// The completion captures only the action channel, never this view (see
    /// ComposerActionChannel for why that matters).
    private func deferSendUntilVoiceFinished() -> Bool {
        guard voiceInputActive,
              voiceVM.hasUntranscribedAudio || voiceVM.isFinishingForSend else { return false }
        voiceVM.finishCaptureForSend { [composerActions] ok in
            if ok { composerActions.send(.submitAfterVoice) }
        }
        return true
    }

    /// [T-voice-send-waits-for-asr] Second half of a deferred voice send. The
    /// transcript reaches `inputText` through a SwiftUI onChange, i.e. on a
    /// later render, so copy the final transcript over explicitly before
    /// deciding what to do; then send or queue exactly as the tap would have.
    ///
    /// [T-voice-send-lock] This runs once per wait (VoiceSendGate), and what it
    /// starts must not wait again: `afterVoice` skips the deferral, so a
    /// capture that would not stop, or audio that arrived in the meantime,
    /// cannot turn one tap into a second wait and a second send. Whether there
    /// is anything to send is decided by what the composer holds NOW, not by
    /// "voice still owes text" - recognition can come back empty.
    func submitAfterVoice() {
        guard voiceInputActive else {
            psycheLogger.info("[voice-send] recognition finished after voice mode was left — not sending")
            return
        }
        let transcript = voiceVM.transcript
        if !transcript.isEmpty, vm.inputText != transcript {
            vm.inputText = transcript
        }
        let hasText = !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasReadyAttachment = vm.attachments.contains { $0.loadState == .ready }
        if (vm.isReady || vm.isProcessing) && !vm.hasLoadingAttachments && (hasText || hasReadyAttachment) {
            performSend(afterVoice: true)
        } else {
            psycheLogger.info("[voice-send] nothing to send after recognition finished (text=\(hasText) attachment=\(hasReadyAttachment) ready=\(vm.isReady))")
        }
    }

    /// Whether the composer actually holds something worth moving to another
    /// session — non-blank text or at least one attachment. Gates the
    /// "Move to…" pill so it never appears over an empty composer.
    var hasMovableShareContent: Bool {
        !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !vm.attachments.isEmpty
    }


    /// `afterVoice`: the call that follows a finished voice wait (see
    /// `submitAfterVoice`) - it must not start another one.
    func performSend(afterVoice: Bool = false) {
        guard !requestFirstRunAccessIfNeeded() else { return }
        if !afterVoice, deferSendUntilVoiceFinished() { return }
        // Intercept slash commands — execute instead of sending to LLM
        if !vm.isProcessing, vm.tryExecuteInputAsSlashCommand() { return }

        // Sending consumes the draft and reveals the latest message without
        // changing keyboard focus, including when the next send is queued.
        // Stop recording and clear recognized text so it doesn't linger after send
        if speechManager.state == .recording {
            speechManager.stopRecording()
        }
        speechManager.recognizedText = ""
        lastRecognizedLength = 0
        hasInjectedShareContent = false
        // Send FIRST while inputText still holds the recognized text. Clearing the
        // voice transcript here (clearAndRearm) mirrors "" into inputText via the
        // onChange binding, so doing it before send() left send() with empty text
        // → "send() GUARD FAILED" and nothing was sent. send() consumes and clears
        // inputText itself; we re-arm voice listening only AFTER it has run.
        let outgoing = sendSource.capture(
            text: vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines),
            files: vm.attachments.filter { $0.loadState == .ready }.map(\.id)
        )
        vm.forceScrollToBottom.send()
        let lastID = vm.messages.last?.id
        vm.send()
        if vm.inputText.isEmpty { composerExpanded = false }
        // The regular and follow-up paths both append synchronously. An
        // intercepted, blocked or deferred send has no new user row.
        if let row = vm.messages.last, row.role == .user, row.id != lastID {
            outgoing?.register(messageID: row.id.uuidString)
        }
        // [inline-voice] Stay in voice mode after sending — clear the recognized
        // text and re-arm listening for the next utterance (close with ✕).
        if voiceInputActive {
            voiceVM.clearAndRearm()
        }
    }

    @discardableResult
    func requestFirstRunAccessIfNeeded() -> Bool {
        guard !isReadOnly, vm.activeBotId == BotProfile.defaultMainId,
              BotStore.shared.needsMainBotAccessChoice else { return false }
        showFirstRunAccess = true
        return true
    }
}
