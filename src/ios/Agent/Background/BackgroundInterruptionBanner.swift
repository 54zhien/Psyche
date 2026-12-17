import ActivityKit
import AVFoundation
import BackgroundTasks
import Combine
import CoreLocation
import Foundation
import SwiftUI
import UserNotifications
import os.log

// MARK: - Background Interruption Banner

struct BackgroundInterruptionBanner: View {
    @ObservedObject private var tracker = BackgroundInterruptionTracker.shared
    @State private var dragOffset: CGFloat = 0
    @State private var showSettings = false

    private let dismissThreshold: CGFloat = 40

    var body: some View {
        if tracker.showBanner {
            bannerContent
                .transition(.move(edge: .top).combined(with: .opacity))
                .offset(y: min(dragOffset, 0))
                .gesture(swipeToDismiss)
                .animation(.spring(response: 0.35), value: tracker.showBanner)
                .sheet(isPresented: $showSettings) {
                    NavigationStack { EnhancedBackgroundSettingsView() }
                }
                // [T-ios-scene-create-watchdog-corelocation] Subscribe only once
                // the banner is actually on screen — the subscription exists to
                // auto-dismiss a VISIBLE banner, so there is nothing to observe
                // before that. This keeps BackgroundKeepAliveManager.shared off
                // the scene-create path (it is otherwise forced by setup(), well
                // after the scene exists).
                .onAppear { tracker.startObservingIfNeeded() }
        }
    }

    private var bannerContent: some View {
        HStack(spacing: 12) {
            PsycheIconView(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.white)
                .font(.title3)

            VStack(alignment: .leading, spacing: 2) {
                Text(tracker.reason == .ranSlowly
                     ? AppLocalized("Background Task Ran Slowly")
                     : AppLocalized("Background Task Interrupted"))
                    .font(.subheadline.bold())
                    .foregroundColor(.white)
                Text(tracker.reason == .ranSlowly
                     // Says what to turn on, not how it works: App Review
                     // reads user-facing text about background keep-alive.
                     ? AppLocalized("Turn on Enhanced Background for better background performance")
                     : AppLocalized("Enable enhanced background to keep tasks running"))
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.85))
            }

            Spacer()

            VStack(spacing: 6) {
                Button {
                    DeepLinkCoordinator.shared.setFocus(
                        rawQueryValue: BackgroundInterruptionTracker.enableFocusQuery)
                    showSettings = true
                    withAnimation { tracker.dismiss() }
                } label: {
                    Text("Enable")
                        .font(.caption.bold())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Color.white)
                        .foregroundColor(.orange)
                        .cornerRadius(14)
                }

                Button {
                    withAnimation { tracker.remindLaterAndDismiss() }
                } label: {
                    Text("Remind me later")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.8))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .padding(.top, 4)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.orange.gradient)
                .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
        )
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private var swipeToDismiss: some Gesture {
        DragGesture()
            .onChanged { value in
                dragOffset = value.translation.height
            }
            .onEnded { value in
                if value.translation.height < -dismissThreshold {
                    withAnimation { tracker.dismiss() }
                }
                dragOffset = 0
            }
    }
}
