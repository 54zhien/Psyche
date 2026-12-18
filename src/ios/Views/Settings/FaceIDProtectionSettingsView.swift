//
//  FaceIDProtectionSettingsView.swift
//  PsycheApp
//
//  Settings entry for per-session biometric protection. Surfaces the
//  master toggle, an idle-timeout picker, and (when relevant) a count of
//  currently-locked sessions with a "clear all" affordance.
//
//  Hidden in the parent settings list when the device lacks biometric
//  capability — see `BiometricAuth.isAvailable`.
//

import SwiftUI

struct FaceIDProtectionSettingsView: View {
    @ObservedObject private var store = SessionLockStore.shared
    @AppStorage(SessionLockDefaultsKey.enabled) private var enabled: Bool = false
    @AppStorage(SessionLockDefaultsKey.idleSeconds) private var idleSeconds: Int = 300
    @AppStorage(SessionLockDefaultsKey.appLockEnabled) private var appLockEnabled: Bool = false
    @AppStorage(SessionLockDefaultsKey.appLockIdleSeconds) private var appLockIdleSeconds: Int = -1
    /// [T-applock-toggle-intent] Guards against a second prompt while one is
    /// already on screen; the binding's `get` keeps the switch on its stored
    /// value until authentication succeeds.
    @State private var appLockAuthInFlight = false

    var body: some View {
        PsycheSettingsScrollPage {
            // MARK: - App Lock
            PsycheSettingsNovaSection(footer: "When enabled, \(BiometricAuth.biometryDisplayName) (or device passcode) is required every time you open the app.") {
                // [T-applock-toggle-intent] The user's tap is the only caller of
                // `set`; programmatic writes to `appLockEnabled` (@AppStorage) or
                // `store.appLockEnabled` never route through here. Nothing is
                // persisted until biometrics succeed, so a cancelled prompt
                // leaves the stored value — and the switch — unchanged.
                Toggle(isOn: Binding(
                    get: { appLockEnabled },
                    set: { handleAppLockToggle($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Lock App")
                        Text("Require \(BiometricAuth.biometryDisplayName) to psyche.")
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                }
                .tint(PsycheColors.toggleOn)
                .settingsNovaControlRow()
            }

            if appLockEnabled {
                PsycheSettingsNovaSection("App Lock Timeout", footer: "How long after leaving the app before the lock re-engages.") {
                    HStack {
                        Text(AppLocalized("Require unlock"))
                            .foregroundStyle(PsycheColors.textPrimary)
                        Spacer(minLength: PsycheSpacing.sm)
                        Picker(AppLocalized("Require unlock"), selection: $appLockIdleSeconds) {
                            ForEach(SessionLockIdleOption.allOptions) { opt in
                                Text(opt.labelKey).tag(opt.seconds)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .tint(PsycheColors.textSecondary)
                        .onChange(of: appLockIdleSeconds) { newValue in
                            store.appLockIdleSeconds = newValue
                        }
                    }
                    .settingsNovaControlRow()
                }
            }

            // MARK: - Per-Session Lock
            PsycheSettingsNovaSection(footer: "When enabled, locked sessions require \(BiometricAuth.biometryDisplayName) (or device passcode) before their contents are revealed.") {
                Toggle(isOn: $enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Lock Sessions")
                        Text("Long-press a session in the list to lock it.")
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                }
                .tint(PsycheColors.toggleOn)
                .onChange(of: enabled) { newValue in
                    guard newValue else { return }
                    Task { @MainActor in
                        let reason = AppLocalized("Enable \(BiometricAuth.biometryDisplayName) protection for chat sessions")
                        let ok = await BiometricAuth.authenticate(reason: reason)
                        if !ok {
                            enabled = false
                        }
                    }
                }
                .settingsNovaControlRow()
            }

            if enabled {
                PsycheSettingsNovaSection("Session Lock Timeout", footer: "After leaving an unlocked session, the lock re-engages once the idle window elapses.") {
                    HStack {
                        Text(AppLocalized("Re-lock after idle"))
                            .foregroundStyle(PsycheColors.textPrimary)
                        Spacer(minLength: PsycheSpacing.sm)
                        Picker(AppLocalized("Re-lock after idle"), selection: $idleSeconds) {
                            ForEach(SessionLockIdleOption.allOptions) { opt in
                                Text(opt.labelKey).tag(opt.seconds)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .tint(PsycheColors.textSecondary)
                    }
                    .settingsNovaControlRow()
                }

                PsycheSettingsNovaSection {
                    HStack {
                        Text("Locked sessions")
                        Spacer()
                        Text("\(store.lockedSessionIds.count)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .settingsNovaControlRow()
                    if !store.lockedSessionIds.isEmpty {
                        PsycheSettingsNovaDivider(leadingInset: 18)
                        PsycheSettingsNovaActionRow("Remove All Locks", systemImage: nil, isDestructive: true) {
                            Task { @MainActor in
                                let reason = AppLocalized("Remove all session locks")
                                let ok = await BiometricAuth.authenticate(reason: reason)
                                if ok {
                                    for sid in store.lockedSessionIds {
                                        store.unlockPermanently(sid)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("\(BiometricAuth.biometryDisplayName) Protection")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// [T-applock-toggle-intent] Apply a user tap on the "Lock App" switch.
    /// The decision (prompt or not, write or not) is the pure
    /// `AppLockPolicy.appLockValueAfterAuthentication`; this only runs it.
    private func handleAppLockToggle(_ desired: Bool) {
        let current = appLockEnabled
        guard AppLockPolicy.appLockToggleRequiresAuthentication(desired: desired, current: current),
              !appLockAuthInFlight else { return }
        appLockAuthInFlight = true
        Task { @MainActor in
            defer { appLockAuthInFlight = false }
            let reason = desired
                ? AppLocalized("Enable \(BiometricAuth.biometryDisplayName) app lock")
                : AppLocalized("Turn off \(BiometricAuth.biometryDisplayName) app lock")
            let ok = await BiometricAuth.authenticate(reason: reason)
            // Cancelled/failed → nil → nothing is written; the switch stays on
            // its stored value.
            guard let value = AppLockPolicy.appLockValueAfterAuthentication(
                desired: desired, current: current, authenticated: ok
            ) else { return }
            store.appLockEnabled = value
            if appLockEnabled != value { appLockEnabled = value }
            if value {
                store.noteAppUnlock()
            } else {
                store.clearAppUnlock()
            }
        }
    }
}
