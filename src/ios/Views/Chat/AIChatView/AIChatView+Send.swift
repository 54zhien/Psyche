//
//  AIChatView+Send.swift
//  Psyche
//

import AVFoundation
import AVKit
import Combine
import GameController
import PhotosUI
import QuickLook
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

private let psycheLogger = AppLogger(category: "PsycheURL")

extension AIChatView {
    var canSend: Bool {
        let hasText = !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let ready = vm.isReady
        let hasReadyAttachment = vm.attachments.contains { $0.loadState == .ready }
        return ready && !vm.hasLoadingAttachments && (hasText || hasReadyAttachment || voiceOwesText)
    }

    var canEnqueue: Bool {
        vm.isProcessing && (!vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || voiceOwesText)
    }

    /// Voice mode has captured speech that is not text yet.
    private var voiceOwesText: Bool {
        voiceInputActive && (voiceVM.hasUntranscribedAudio || voiceVM.isFinishingForSend)
    }

    /// Send was tapped and the message is on its way, but not out yet: the mic is being stopped and
    /// recognition has to finish first.
    var isWaitingToSendVoice: Bool {
        voiceInputActive && voiceVM.isFinishingForSend
    }

    /// If voice input still owes text, stop the mic, let every captured sample finish recognition, then
    /// come back through `submitAfterVoice` to send (or queue).
    private func deferSendUntilVoiceFinished() -> Bool {
        guard voiceInputActive,
              voiceVM.hasUntranscribedAudio || voiceVM.isFinishingForSend else { return false }
        voiceVM.finishCaptureForSend { [composerActions] ok in
            if ok { composerActions.send(.submitAfterVoice) }
        }
        return true
    }

    /// Second half of a deferred voice send.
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
        if vm.isProcessing && hasText {
            performEnqueue(afterVoice: true)
        } else if vm.isReady && !vm.hasLoadingAttachments && (hasText || hasReadyAttachment) {
            performSend(afterVoice: true)
        } else {
            psycheLogger.info("[voice-send] nothing to send after recognition finished (text=\(hasText) attachment=\(hasReadyAttachment) ready=\(vm.isReady))")
        }
    }

    /// Whether the composer actually holds something worth moving to another session - non-blank text or at
    /// least one attachment.
    var hasMovableShareContent: Bool {
        !vm.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !vm.attachments.isEmpty
    }


    /// `afterVoice`: the call that follows a finished voice wait (see `submitAfterVoice`) - it must not
    /// start another one.
    func performEnqueue(afterVoice: Bool = false) {
        if !afterVoice, deferSendUntilVoiceFinished() { return }
        if GCKeyboard.coalesced == nil {
            inputFocused = false
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        vm.forceScrollToBottom.send()
        if speechManager.state == .recording {
            speechManager.stopRecording()
        }
        speechManager.recognizedText = ""
        lastRecognizedLength = 0
        vm.enqueuePrompt()
        if voiceInputActive {
            voiceVM.clearAndRearm()
        }
    }

    /// Dismiss keyboard (commit dictation/marked text) before sending.
    func performSend(afterVoice: Bool = false) {
        if !afterVoice, deferSendUntilVoiceFinished() { return }
        if vm.tryExecuteInputAsSlashCommand() { return }

        psycheLogger.info("🔑DRAFT performSend vm=\(vm.vmInstanceId) vm.sessionId=\(vm.sessionId ?? "nil") draftId=\(draftId ?? "nil") inputText='\(String(vm.inputText.prefix(50)))' isProcessing=\(vm.isProcessing)")
        let hasHardwareKeyboard = GCKeyboard.coalesced != nil
        if !hasHardwareKeyboard {
            inputFocused = false
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        vm.forceScrollToBottom.send()
        if speechManager.state == .recording {
            speechManager.stopRecording()
        }
        speechManager.recognizedText = ""
        lastRecognizedLength = 0
        hasInjectedShareContent = false
        vm.send()
        if voiceInputActive {
            voiceVM.clearAndRearm()
        }
    }
}
