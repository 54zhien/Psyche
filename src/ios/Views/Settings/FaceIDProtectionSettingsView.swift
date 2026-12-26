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
    @State private var sessionAuthInFlight = false

    var body: some View {
        PsycheSettingsScrollPage {
            // MARK: - App Lock
            PsycheSettingsNovaSection("App Lock") {
                // [T-applock-toggle-intent] The user's tap is the only caller of
                // `set`; programmatic writes to `appLockEnabled` (@AppStorage) or
                // `store.appLockEnabled` never route through here. Nothing is
                // persisted until biometrics succeed, so a cancelled prompt
                // leaves the stored value — and the switch — unchanged.
                Toggle(isOn: Binding(
                    get: { appLockEnabled },
                    set: { handleAppLockToggle($0) }
                )) {
                    Text("Lock App")
                }
                .settingsSwitchTint()
                .settingsNovaControlRow()

                if appLockEnabled {
                    PsycheSettingsNovaDivider()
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
            PsycheSettingsNovaSection("Session Lock", footer: "Long-press a session to lock it.") {
                Toggle("Lock Sessions", isOn: Binding(get: { enabled }, set: { desired in
                    guard !sessionAuthInFlight, desired != enabled else { return }
                    sessionAuthInFlight = true
                    Task { @MainActor in
                        defer { sessionAuthInFlight = false }
                        let reason = desired
                            ? AppLocalized("Enable \(BiometricAuth.biometryDisplayName) protection for chat sessions")
                            : AppLocalized("Unlock this chat session")
                        guard await BiometricAuth.authenticate(reason: reason) else { return }
                        store.clearAllUnlocks()
                        enabled = desired
                        AgentLiveActivityManager.shared.privacySettingChanged()
                    }
                }))
                    .settingsSwitchTint()
                    .disabled(sessionAuthInFlight)
                    .settingsNovaControlRow()

                if enabled {
                    PsycheSettingsNovaDivider()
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

                    PsycheSettingsNovaDivider()
                    HStack {
                        Text("Locked sessions")
                        Spacer()
                        Text("\(store.lockedSessionIds.count)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    .settingsNovaControlRow()
                    if !store.lockedSessionIds.isEmpty {
                        PsycheSettingsNovaDivider()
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
