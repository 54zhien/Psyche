//
//  SessionLockGateOverlay.swift
//  Psyche
//

import SwiftUI

// MARK: - Face ID Session Lock Overlay
struct SessionLockGateOverlay: View {
    let sessionId: String?

    @ObservedObject private var store = SessionLockStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title2) private var iconSize = PsycheSpacing.s48
    /// True while an LAContext prompt is in flight - suppresses repeated auto-prompts when the system
    /// overlay itself transiently resigns the chat view.
    @State private var promptInFlight = false
    /// Set after a failed / cancelled prompt so the overlay renders a tap-to-retry affordance instead of
    /// immediately re-prompting.
    @State private var attemptFailed = false

    var body: some View {
        Group {
            if shouldShow {
                gateView
            }
        }
        .onAppear { evaluate(reason: "onAppear") }
        .onDisappear {
            if let sid = sessionId, store.isLocked(sid), store.idleTimeoutSeconds < 0 {
                store.clearUnlock(sid)
                attemptFailed = false
            }
        }
        .onChange(of: scenePhase) { newPhase in
            handleScene(newPhase)
        }
        .onChange(of: sessionId) { _ in
            attemptFailed = false
            promptInFlight = false
            evaluate(reason: "sessionIdChanged")
        }
    }

    private var shouldShow: Bool {
        guard let sid = sessionId, !sid.isEmpty else { return false }
        return store.isVisuallyLocked(sid)
    }

    private var gateView: some View {
        ZStack {
            PsycheColors.bgCanvas
                .ignoresSafeArea()

            VStack(spacing: PsycheSpacing.xxl) {
                PsycheIconView(systemName: "lock.fill")
                    .font(.system(size: iconSize, weight: .regular))
                    .foregroundStyle(PsycheColors.iconPrimary)
                    .accessibilityHidden(true)

                VStack(spacing: PsycheSpacing.sm) {
                    Text("This session is locked")
                        .font(PsycheTypography.headlineSmall)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .accessibilityAddTraits(.isHeader)

                    Text(attemptFailed
                         ? "Authentication failed. Tap to try again."
                         : "Tap to unlock with \(BiometricAuth.biometryDisplayName)")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .multilineTextAlignment(.center)
                }

                Button {
                    promptForBiometricUnlock()
                } label: {
                    PsycheLabel(attemptFailed
                          ? AppLocalized("Try again")
                          : AppLocalized("Unlock"),
                          systemName: BiometricAuth.biometryIconName,
                          iconSize: 18)
                        .font(PsycheTypography.titleMedium)
                        .padding(.horizontal, PsycheSpacing.lg)
                }
                .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                .disabled(promptInFlight)
            }
            .padding(PsycheSpacing.xxxl)
            .multilineTextAlignment(.center)
        }
        .contentShape(Rectangle())
        .onTapGesture { promptForBiometricUnlock() }
        .transition(reduceMotion ? .identity : .opacity)
    }

    private func evaluate(reason: String) {
        guard let sid = sessionId, !sid.isEmpty else { return }
        guard store.globalEnabled, BiometricAuth.isAvailable else { return }
        guard store.isLocked(sid) else { return }
        store.relockIfIdleExpired(sid)
        guard !store.isCurrentlyUnlocked(sid) else { return }
        guard !promptInFlight, !attemptFailed else { return }
        promptForBiometricUnlock()
    }

    private func promptForBiometricUnlock() {
        guard let sid = sessionId, !sid.isEmpty else { return }
        guard !promptInFlight else { return }
        promptInFlight = true
        Task { @MainActor in
            let reason = AppLocalized("Unlock this chat session")
            let ok = await BiometricAuth.authenticate(reason: reason)
            promptInFlight = false
            if ok {
                store.noteUnlock(sid)
                attemptFailed = false
            } else {
                attemptFailed = true
            }
        }
    }

    private func handleScene(_ phase: ScenePhase) {
        switch phase {
        case .background, .inactive:
            if let sid = sessionId, store.isLocked(sid) {
                if store.idleTimeoutSeconds < 0 {
                    store.clearUnlock(sid)
                }
                attemptFailed = false
            }
        case .active:
            store.evictIdleExpired()
            evaluate(reason: "scenePhase.active")
        @unknown default:
            break
        }
    }
}
