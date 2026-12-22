//
//  AIChatView+QuickActions.swift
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
    // MARK: - Home Screen Quick Actions

    /// Stable id this view represents in the navigation stack.
    private var quickActionMatchId: String? { sessionId ?? draftId }

    var quickActionObserver: QuickActionObserverModifier {
        QuickActionObserverModifier(
            sessionId: quickActionMatchId,
            isVisible: isChatViewVisible,
            onWaitingMatch: { tryMarkWorkflowChatReady(reason: "modifier-waiting") },
            onChatReady: { action in applyQuickAction(action) }
        )
    }

    /// Tell the workflow this view is alive + showing the right session, so it can promote
    /// `waitingForChatMount → chatReady`.
    func tryMarkWorkflowChatReady(reason: String) {
        guard let sid = quickActionMatchId, isChatViewVisible else { return }
        if case .waitingForChatMount(_, let target) = QuickActionWorkflow.shared.state, target == sid {
            psycheLogger.info("[QuickAction] tryMarkWorkflowChatReady reason=\(reason) sid=\(sid)")
            QuickActionWorkflow.shared.markChatReady(sessionId: sid)
        }
    }

    /// Apply a one-shot launch action delivered by the workflow's `chatReady` state.
    private func applyQuickAction(_ action: ChatLaunchAction) {
        psycheLogger.info("[QuickAction] applyQuickAction action=\(String(describing: action)) showCamera=\(showCamera) hasOverlay=\(hasOverlayPresented) chatVisible=\(isChatViewVisible)")
        guard isChatViewVisible else {
            psycheLogger.info("[QuickAction] applyQuickAction skipped — view not visible")
            return
        }
        switch action {
        case .startVoice:
            Task { @MainActor in
                guard speechManager.state == .idle else { return }
                let granted = await speechManager.requestPermissions()
                guard granted else { return }
                inputFocused = false
                lastRecognizedLength = 0
                try? speechManager.startRecording()
                vm.voiceUsedInComposition = true
            }
            QuickActionWorkflow.shared.markCoverPresented()
        case .openCamera:
            inputFocused = false
            showCamera = true
            psycheLogger.info("[QuickAction] openCamera — showCamera=true")
        }
    }
}
