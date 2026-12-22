//
//  MacOS27GlassWorkaround.swift
//  Psyche
//

import SwiftUI

/// Two regressions in the iOS 26-style navigation bar on macOS 27 (iOS app on Mac).
enum MacOS27GlassWorkaround {
    /// Scope: running on a Mac, on system 27.
    static let isActive: Bool = {
        guard #available(iOS 27.0, *) else { return false }
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return ProcessInfo.processInfo.isiOSAppOnMac
        #endif
    }()
}

/// See MacOS27GlassWorkaround.
struct MacOS27OpaqueNavigationBar<S: ShapeStyle>: ViewModifier {
    let background: S

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), MacOS27GlassWorkaround.isActive {
            content
                .scrollEdgeEffectHidden(true, for: .top)
                .toolbarBackground(background, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        } else {
            content
        }
    }
}
