import SwiftUI

struct OffloadPermissionSettingsView: View {
    @ObservedObject private var manager = OffloadPermissionManager.shared
    @ObservedObject private var configGate = PsycheConfigPermissionStore.shared
    @ObservedObject private var correctionConsent = VoiceCorrectionCollectionConsent.shared
    @State private var showClearCorrectionConfirm = false
    @State private var correctionDataCleared = false

    var body: some View {
        PsycheSettingsScrollPage {
            PsycheSettingsNovaSection("App & Sessions") {
                PsycheSettingsNovaNavRow("Background", systemImage: nil) {
                    EnhancedBackgroundSettingsView()
                }
                if BiometricAuth.isAvailable {
                    PsycheSettingsNovaDivider(leadingInset: 18)
                    PsycheSettingsNovaNavRow(
                        "\(BiometricAuth.biometryDisplayName) Protection",
                        systemImage: nil
                    ) {
                        FaceIDProtectionSettingsView()
                    }
                }
            }

            PsycheSettingsNovaSection(
                "Configuration Tool",
                footer: "When disabled, the agent cannot read or modify any settings via psyche-config. The change history at Logs → Config Changes remains accessible. The agent will receive a permission_denied error and can guide you via deep links instead."
            ) {
                Toggle("Allow psyche-config", isOn: $configGate.enabled)
                    .tint(PsycheColors.toggleOn)
                    .settingsNovaControlRow()
            }

            PsycheSettingsNovaSection("Privacy") {
                ForEach(settingsCommands, id: \.name) { cmd in
                    if cmd.name != settingsCommands.first?.name {
                        PsycheSettingsNovaDivider(leadingInset: 18)
                    }
                    CommandPermissionRow(command: cmd)
                        .settingsNovaControlRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
                }
            }

            PsycheSettingsNovaSection(
                "Voice Correction Learning",
                footer: "When enabled, your manual fixes to voice transcripts (original → corrected pairs), accepted/rejected AI corrections, and frequently typed terms are stored in a local on-device database to make future voice corrections smarter. Nothing is uploaded. Default is off; existing data stays until you clear it."
            ) {
                Toggle(AppLocalized("Collect voice correction data",
                              comment: "Permissions: toggle for voice-correction learning data collection"),
                       isOn: $correctionConsent.isEnabled)
                    .tint(PsycheColors.toggleOn)
                    .settingsNovaControlRow()
                PsycheSettingsNovaDivider(leadingInset: 18)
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

    private var settingsCommands: [OffloadCommandInfo] {
        OffloadPermissionManager.allCommands.filter { $0.showInSettings }
    }
}

private struct CommandPermissionRow: View {
    let command: OffloadCommandInfo
    @ObservedObject private var manager = OffloadPermissionManager.shared

    @State private var level: OffloadPermissionLevel

    init(command: OffloadCommandInfo) {
        self.command = command
        _level = State(initialValue: OffloadPermissionManager.shared.permissionLevel(for: command.name))
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(command.displayLabel)
                Text(command.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: $level) {
                ForEach(OffloadPermissionLevel.allCases, id: \.self) { lvl in
                    Text(lvl.displayName).tag(lvl)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .tint(PsycheColors.textSecondary)
            .accessibilityLabel(Text(command.displayLabel))
            .onChange(of: level) { newValue in
                manager.setPermissionLevel(newValue, for: command.name)
            }
        }
    }
}
