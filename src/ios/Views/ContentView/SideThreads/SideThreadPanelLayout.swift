//
//  SideThreadPanelLayout.swift
//  Psyche - side-thread floating panel
//
//  Full-window geometry for the floating panel and its edge capsule:
//  width = window width - 24, height = 72% of the window capped to the
//  visible area, centered in the safe area above the keyboard.
//

import SwiftUI
import UIKit

struct SideThreadPanelLayout: Equatable {
    static let horizontalInset: CGFloat = 12
    static let heightFraction: CGFloat = 0.72
    static let cornerRadius: CGFloat = 36
    static let chromeHeight: CGFloat = 52
    static let defaultPageGap: CGFloat = 12
    static let safeMargin: CGFloat = 8
    static let capsuleVisualWidth: CGFloat = 14
    static let capsuleVisualHeight: CGFloat = 60
    /// Invisible hit-area padding around the edge capsule: 44 × 88 total,
    /// with the visual pill pinned to the trailing edge.
    static let capsuleLeadingHitInset: CGFloat = 30
    static let capsuleVerticalHitInset: CGFloat = 14
    static let capsuleTrailingGap: CGFloat = 4
    static let capsuleHitWidth: CGFloat = capsuleVisualWidth + capsuleLeadingHitInset
    static let capsuleHitHeight: CGFloat = capsuleVisualHeight + capsuleVerticalHitInset * 2

    let windowSize: CGSize
    let safeTop: CGFloat
    let safeBottom: CGFloat
    let safeTrailing: CGFloat
    let panelX: CGFloat
    let panelY: CGFloat
    let panelWidth: CGFloat
    let panelHeight: CGFloat
    let pageGap: CGFloat
    let stride: CGFloat
    let hiddenOffsetX: CGFloat

    init(windowSize: CGSize, safeTop: CGFloat, safeBottom: CGFloat, safeTrailing: CGFloat, keyboardTop: CGFloat?) {
        self.windowSize = windowSize
        self.safeTop = safeTop
        self.safeBottom = safeBottom
        self.safeTrailing = safeTrailing

        let width = max(0, windowSize.width - Self.horizontalInset * 2)
        let topLimit = safeTop + Self.safeMargin
        let bottomLimit: CGFloat
        if let keyboardTop {
            bottomLimit = min(keyboardTop - Self.safeMargin, windowSize.height - safeBottom - Self.safeMargin)
        } else {
            bottomLimit = windowSize.height - safeBottom - Self.safeMargin
        }
        let available = max(0, bottomLimit - topLimit)
        let height = min(windowSize.height * Self.heightFraction, available)
        let y = topLimit + max(0, (available - height) / 2)

        self.panelWidth = width
        self.panelHeight = height
        self.panelX = (windowSize.width - width) / 2
        self.panelY = y
        self.pageGap = Self.defaultPageGap
        self.stride = width + Self.defaultPageGap
        self.hiddenOffsetX = windowSize.width + 24
    }
}

@MainActor
enum SideThreadPanelEnvironment {
    static func safeArea(window: UIWindow? = nil) -> (top: CGFloat, bottom: CGFloat, trailing: CGFloat) {
        let resolved = window ?? activeKeyWindow()
        let insets = resolved?.safeAreaInsets ?? .zero
        return (insets.top, insets.bottom, insets.right)
    }

    private static func activeKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first
    }

    static func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// AIChatView's composer is laid out edge-to-edge on compact iPhone,
    /// where its resting bottom inset can be negative (it assumes the chat
    /// canvas reaches the physical screen bottom with concentric corners).
    /// Inside the floating panel the glass card clips at its own bottom edge,
    /// so add just enough outer padding to keep the resting capsule 12 pt
    /// above the card edge. When the keyboard is raised AIChatView already
    /// uses its fixed 12 pt raised inset above the panel's keyboard clearance.
    static func composerBottomCompensation(keyboardVisible: Bool, phoneCompact: Bool) -> CGFloat {
        guard phoneCompact, !keyboardVisible else { return 0 }
        let restingBottom = PsycheComposerGeometry.outerInsets(edgeToEdge: true, raised: false).bottom
        guard restingBottom < 0 else { return 0 }
        return -restingBottom + PsycheComposerGeometry.raisedBottomSpacing
    }

    static func isPhoneCompact(horizontalSizeClass: UserInterfaceSizeClass?) -> Bool {
        UIDevice.current.userInterfaceIdiom == .phone && horizontalSizeClass != .regular
    }
}
