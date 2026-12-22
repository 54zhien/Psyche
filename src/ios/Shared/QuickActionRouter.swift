//
//  QuickActionRouter.swift
//  Psyche
//

import Foundation
import UIKit

private let logger = AppLogger(category: "QuickAction")

/// One-shot action consumed by `AIChatView` when a new chat opens from a Home Screen shortcut.
enum ChatLaunchAction: Equatable {
    case startVoice
    case openCamera
}

@MainActor
final class QuickActionRouter: ObservableObject {
    static let shared = QuickActionRouter()

    /// Monotonically incremented whenever a shortcut requests a new chat.
    @Published private(set) var newChatTrigger: Int = 0

    private init() {}

    // MARK: - Shortcut item types (also referenced from AppDelegate)

    enum ShortcutType {
        static let newChat = "me.wsen.psyche.newChat"
        static let voiceChat = "me.wsen.psyche.voiceChat"
        static let cameraChat = "me.wsen.psyche.cameraChat"
    }

    /// Install the dynamic shortcut items on the running app.
    static func registerShortcutItems() {
        let items: [UIApplicationShortcutItem] = [
            UIApplicationShortcutItem(
                type: ShortcutType.newChat,
                localizedTitle: AppLocalized("shortcut.newChat.title"),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "bubble.left.and.bubble.right"),
                userInfo: nil
            ),
            UIApplicationShortcutItem(
                type: ShortcutType.voiceChat,
                localizedTitle: AppLocalized("shortcut.voiceChat.title"),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "mic.fill"),
                userInfo: nil
            ),
            UIApplicationShortcutItem(
                type: ShortcutType.cameraChat,
                localizedTitle: AppLocalized("shortcut.cameraChat.title"),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "camera.fill"),
                userInfo: nil
            ),
        ]
        UIApplication.shared.shortcutItems = items
        logger.info("registerShortcutItems installed=\(items.count)")
    }

    /// Entry point called by `AppDelegate` for both cold-launch shortcut items (via launchOptions) and warm
    /// taps.
    @discardableResult
    func handle(_ shortcutItem: UIApplicationShortcutItem) -> Bool {
        logger.info("handle shortcut type=\(shortcutItem.type)")
        switch shortcutItem.type {
        case ShortcutType.newChat:
            QuickActionWorkflow.shared.reset(reason: "newChat shortcut — no follow-up action")
            postNewChat()
            return true
        case ShortcutType.voiceChat:
            QuickActionWorkflow.shared.start(.startVoice)
            postNewChat()
            return true
        case ShortcutType.cameraChat:
            QuickActionWorkflow.shared.start(.openCamera)
            postNewChat()
            return true
        default:
            logger.warning("unknown shortcut type: \(shortcutItem.type)")
            return false
        }
    }

    private func postNewChat() {
        newChatTrigger &+= 1
        logger.info("postNewChat trigger=\(newChatTrigger)")
    }
}
