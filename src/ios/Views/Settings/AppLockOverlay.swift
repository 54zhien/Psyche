import SwiftUI

struct AppLockOverlay: View {
    @ObservedObject private var store = SessionLockStore.shared
    @State private var isAuthenticating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title2) private var iconSize = PsycheSpacing.s48

    var body: some View {
        if store.appIsLocked {
            ZStack {
                PsycheColors.bgCanvas
                    .ignoresSafeArea()

                GeometryReader { geometry in
                    ScrollView {
                        PsycheSettingsNovaSection {
                            VStack(spacing: PsycheSpacing.xxl) {
                                PsycheIconView(systemName: BiometricAuth.biometryIconName, size: iconSize)
                                    .foregroundStyle(PsycheColors.iconPrimary)
                                    .accessibilityHidden(true)

                                Text("Psyche is Locked")
                                    .font(PsycheTypography.headlineSmall)
                                    .foregroundStyle(PsycheColors.textPrimary)
                                    .accessibilityAddTraits(.isHeader)

                                Text("Tap to unlock with \(BiometricAuth.biometryDisplayName)")
                                    .font(PsycheTypography.bodyMedium)
                                    .foregroundStyle(PsycheColors.textSecondary)

                                Button {
                                    authenticate()
                                } label: {
                                    Text("Unlock")
                                        .font(PsycheTypography.titleMedium)
                                        .padding(.horizontal, PsycheSpacing.lg)
                                }
                                .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                                .disabled(isAuthenticating)
                            }
                            .padding(PsycheSpacing.xxl)
                            .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: 420)
                        .padding(.horizontal, PsycheSpacing.lg)
                        .padding(.vertical, PsycheSpacing.xxl)
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                    }
                }
            }
            .transition(reduceMotion ? .identity : .opacity)
            .onAppear {
                authenticate()
            }
        } else if store.showPrivacyScreen {
            PsycheColors.bgCanvas
                .ignoresSafeArea()
        }
    }

    private func authenticate() {
        guard !isAuthenticating else { return }
        isAuthenticating = true
        Task { @MainActor in
            let reason = AppLocalized("Unlock Psyche")
            let ok = await BiometricAuth.authenticate(reason: reason)
            // [T-applock-cover-bypass] Cancelling or failing the system sheet
            // must leave `appIsLocked` true. `completeAppUnlockAttempt` is the
            // single place that enforces that — the failure path deliberately
            // does nothing at all.
            if ok {
                withAnimation(PsycheMotion.resolved(PsycheMotion.house, reduceMotion: reduceMotion)) {
                    store.completeAppUnlockAttempt(success: true)
                }
            }
            isAuthenticating = false
        }
    }
}
