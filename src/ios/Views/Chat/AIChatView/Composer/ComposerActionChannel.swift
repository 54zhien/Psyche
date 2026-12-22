//
//  ComposerActionChannel.swift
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

/// Mutable holder for the send Menu's tap action; see `ChatSendButton.primaryActionBox`.
@MainActor
final class SendPrimaryActionBox {
    var action: () -> Void = {}
}

/// Action relay for the composer's key callbacks, the same pattern as ContentView's FABActionChannel.
@MainActor
final class ComposerActionChannel {
    enum Action { case returnKey, arrowUp, arrowDown, tab, caret(Int), submitAfterVoice, releaseFocus }
    var handler: ((Action) -> Bool)?
    /// Returns the handler's "consumed" answer (false when not wired yet, so an early arrow/tab key keeps
    /// its default text-view behaviour).
    @discardableResult
    func send(_ action: Action) -> Bool { handler?(action) ?? false }
}
