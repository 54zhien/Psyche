import SwiftUI

struct OffloadPermissionSettingsView: View {
    @ObservedObject private var manager = OffloadPermissionManager.shared
    @ObservedObject private var configGate = PsycheConfigPermissionStore.shared
    @ObservedObject private var correctionConsent = VoiceCorrectionCollectionConsent.shared
    @State private var showClearCorrectionConfirm = false
    @State private var correctionDataCleared = false

    var body: some View {
        PsycheSettingsScrollPage {
            PsycheSettingsNovaSection(
                "Configuration Tool",
                footer: "Lets the assistant read and change app settings."
            ) {
                Toggle("Allow psyche-config", isOn: $configGate.enabled)
                    .settingsSwitchTint()
                    .settingsNovaControlRow()
            }

            PsycheSettingsNovaSection("Privacy") {
                let commands = OffloadPermissionManager.allCommands.filter(\.showInSettings)
                ForEach(commands, id: \.name) { cmd in
                    if cmd.name != commands.first?.name {
                        PsycheSettingsNovaDivider()
                    }
                    CommandPermissionRow(command: cmd)
                        .settingsNovaControlRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
                }
            }

            PsycheSettingsNovaSection(
                "Voice Correction Learning",
                footer: "Saves your corrections on this device to improve voice input."
            ) {
                Toggle(AppLocalized("Collect voice correction data",
                              comment: "Permissions: toggle for voice-correction learning data collection"),
                       isOn: $correctionConsent.isEnabled)
                    .settingsSwitchTint()
                    .settingsNovaControlRow()
                PsycheSettingsNovaDivider()
                PsycheSettingsNovaActionRow("Clear Collected Data", systemImage: nil, isDestructive: true) {
                    showClearCorrectionConfirm = true
                }
            }
            .confirmationDialog(
                AppLocalized("Clear all collected voice correction data?",
                       comment: "Permissions: confirm wipe of correction learning data"),
                isPresented: $showClearCorrectionConfirm,
                titleVisibility: .visible
            ) {
                Button(AppLocalized("Clear All", comment: "Confirm clearing correction data"),
                       role: .destructive) {
                    Task {
                        if let db = VoiceCorrectionDB.shared {
                            await db.clearTable("confusion_dictionary")
                            await db.clearTable("typed_vocabulary")
                            await db.clearTable("correction_events")
                        }
                        correctionDataCleared = true
                    }
                }
                Button(AppLocalized("Cancel", comment: "Cancel"), role: .cancel) {}
            }
            .alert(AppLocalized("Voice correction data cleared",
                          comment: "Permissions: wipe done confirmation"),
                   isPresented: $correctionDataCleared) {
                Button("OK") {}
            }
        }
        .navigationTitle("Permissions")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Set All Bypass") {
                    manager.setAllBypass()
                    // The psyche-config master switch is a separate
                    // store from OffloadPermissionManager (different
                    // subsystem) so its own setAllBypass doesn't touch
                    // it. Flip it on here so "Set All Bypass" really
                    // does enable everything the user can see on this
                    // screen.
                    configGate.enabled = true
                }
            }
        }
    }
}

private struct CommandPermissionRow: View {
    let command: OffloadCommandInfo
    @ObservedObject private var manager = OffloadPermissionManager.shared

    var body: some View {
        let selection = Binding<OffloadPermissionLevel>(
            get: { manager.permissionLevel(for: command.name) },
            set: { manager.setPermissionLevel($0, for: command.name) }
        )
        SettingsMenuPicker(
            LocalizedStringKey(command.displayLabel),
            subtitle: LocalizedStringKey(command.description),
            value: Text(LocalizedStringKey(selection.wrappedValue.displayName)),
            selection: selection
        ) {
            ForEach(OffloadPermissionLevel.allCases, id: \.self) { level in
                Text(LocalizedStringKey(level.displayName)).tag(level)
            }
        }
    }
}
