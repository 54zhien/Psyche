//
//  NavBarModifiers.swift
//  Psyche
//

import AVFoundation
import AVKit
import Combine
import GameController
import PhotosUI
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WebKit

// MARK: - Nav Bar Modifiers

struct NavTitleFrameModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .frame(height: 44, alignment: .center)
                .offset(y: 2)
        } else {
            content
        }
    }
}

struct NavBarStyleModifier: ViewModifier {
    @Binding var topSafeAreaInset: CGFloat

    /// When false, the iOS 16-18 branch skips the safe-area measuring overlay entirely.
    var measuresSafeArea: Bool = true

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .ignoresSafeArea(.container, edges: .top)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .modifier(MacOS27OpaqueNavigationBar(background: ChatColors.background))
        } else {
            content
                .toolbarBackground(ChatColors.background, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .overlay(alignment: .top) {
                    if measuresSafeArea {
                        Color.clear
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.safeAreaInsets.top
                            } action: { topSafeAreaInset = $0 }
                            .ignoresSafeArea()
                            .frame(height: 0)
                    }
                }
        }
    }
}
