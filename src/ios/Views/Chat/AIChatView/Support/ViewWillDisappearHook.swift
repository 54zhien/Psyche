//
//  ViewWillDisappearHook.swift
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

/// Runs `action` once the page is really leaving, timed like iMessage: SwiftUI's `onDisappear` only
/// fires after the transition has finished, which is too late (the keyboard's dismissal then plays over
/// the next screen).
struct ViewWillDisappearHook: UIViewControllerRepresentable {
    let action: () -> Void
    var onWillAppear: () -> Void = {}

    func makeUIViewController(context: Context) -> Controller {
        let c = Controller()
        c.action = action
        c.onWillAppear = onWillAppear
        return c
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.action = action
        controller.onWillAppear = onWillAppear
    }

    final class Controller: UIViewController {
        var action: () -> Void = {}
        var onWillAppear: () -> Void = {}

        override func loadView() {
            let v = UIView()
            v.isUserInteractionEnabled = false
            v.backgroundColor = .clear
            view = v
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            onWillAppear()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            guard let coordinator = transitionCoordinator, coordinator.isInteractive else {
                action()
                return
            }
            coordinator.notifyWhenInteractionChanges { [weak self] context in
                guard !context.isCancelled else { return }
                self?.action()
            }
        }
    }
}

// BEGIN PageLeaveLatch
/// Remembers that the chat page has COMMITTED to leaving (set from ViewWillDisappearHook's action),
/// until it is shown again (cleared from viewWillAppear / onAppear).
final class PageLeaveLatch {
    private(set) var isLeaving = false

    func markLeaving() { isLeaving = true }
    func markAppeared() { isLeaving = false }

    /// Whether a delayed (timer-driven) composer focus may still run.
    func allowsDelayedFocus(isVisible: Bool) -> Bool {
        isVisible && !isLeaving
    }
}
// END PageLeaveLatch
