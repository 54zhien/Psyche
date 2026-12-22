//
//  ChatAccessibilityAnnouncer.swift
//  Psyche
//

import SwiftUI
import UIKit

/// Why an agent turn ended.
enum ChatTurnOutcome {
    case finished
    case stopped
    case failed
}

enum ChatAccessibilityAnnouncer {

    /// Speak the outcome of a finished agent turn, if VoiceOver is listening.
    @MainActor
    static func announceTurnEnded(_ outcome: ChatTurnOutcome) {
        guard UIAccessibility.isVoiceOverRunning else { return }

        let message: String
        switch outcome {
        case .finished:
            message = AppLocalized("Reply complete",
                             comment: "VoiceOver announcement when the assistant finishes replying")
        case .stopped:
            message = AppLocalized("Generation stopped",
                             comment: "VoiceOver announcement when the user stops generation")
        case .failed:
            message = AppLocalized("Reply failed",
                             comment: "VoiceOver announcement when the assistant reply ends in an error")
        }

        UIAccessibility.post(notification: .announcement, argument: message)
    }
}

// MARK: - View modifier

private struct ChatTurnAnnouncementModifier: ViewModifier {
    /// The value being watched - the view model's `isProcessing`.
    let isProcessing: Bool
    /// Evaluated only at the moment a turn ends, to classify the outcome.
    let outcomeAtEnd: () -> ChatTurnOutcome

    func body(content: Content) -> some View {
        content.onChange(of: isProcessing) { processing in
            guard !processing else { return }
            ChatAccessibilityAnnouncer.announceTurnEnded(outcomeAtEnd())
        }
    }
}

extension View {
    /// Announce to VoiceOver when an agent turn ends.
    func announceChatTurnEnd(
        isProcessing: Bool,
        outcomeAtEnd: @escaping () -> ChatTurnOutcome
    ) -> some View {
        modifier(ChatTurnAnnouncementModifier(isProcessing: isProcessing,
                                              outcomeAtEnd: outcomeAtEnd))
    }
}
