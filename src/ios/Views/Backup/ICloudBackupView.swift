#if DEBUG
import SwiftUI

struct ICloudBackupView: View {
    @StateObject private var manager = ICloudBackupManager.shared
    @State private var showError: String?
    @State private var showRestoreConfirm: ICloudBackupManager.BackupEntry?

    var body: some View {
        List {
            // MARK: - Status & Backup Actions
            Section {
                if !manager.isICloudAvailable {
                    HStack(spacing: PsycheSpacing.md) {
                        PsycheSettingsIconBadge(systemImage: "exclamationmark.icloud", tint: .red)
                        Text("iCloud is not available")
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.textPrimary)
                        Spacer()
                        PsycheStatusPill("Unavailable", tone: .error)
                    }
                    .settingsNovaListCardRow()
                } else {
                    HStack(spacing: PsycheSpacing.md) {
                        PsycheSettingsIconBadge(systemImage: "checkmark.icloud.fill", tint: .green)
                        Text("iCloud connected")
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.textPrimary)
                        Spacer()
                        PsycheStatusPill("Connected", tone: .success, dotColor: PsycheColors.connectionReady)
                    }
                    .settingsNovaListCardRow()
                }
            }
            .listSectionSeparator(.hidden)

            if manager.isICloudAvailable {
                Section {
                    ForEach(ICloudBackupManager.BackupCategory.allCases) { category in
                        Button {
                            performBackup(category: category)
                        } label: {
                            HStack(spacing: PsycheSpacing.md) {
                                PsycheSettingsIconBadge(
                                    systemImage: category.systemImage,
                                    tint: categoryTint(for: category)
                                )
                                VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                                    Text(category.displayName)
                                        .font(PsycheTypography.bodyLarge)
                                        .foregroundStyle(PsycheColors.textPrimary)
                                    Text(category.description)
                                        .font(PsycheTypography.bodySmall)
                                        .foregroundStyle(PsycheColors.textSecondary)
                                }
                                Spacer()
                                if manager.isBackingUp {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                            .padding(.vertical, PsycheSpacing.xxs)
                        }
                        .buttonStyle(PsychePressableButtonStyle())
                        .disabled(manager.isBackingUp || manager.isRestoring)
                        .settingsNovaListCardRow()
                    }

                    if manager.isBackingUp {
                        progressRow
                            .settingsNovaListCardRow()
                    }
                } header: {
                    Text("Backup")
                        .settingsSectionHeading()
                }
                .listSectionSeparator(.hidden)
            }

            if manager.isRestoring {
                Section {
                    progressRow
                        .settingsNovaListCardRow()
                } header: {
                    Text("Restoring")
                        .settingsSectionHeading()
                }
                .listSectionSeparator(.hidden)
            }

            // MARK: - Available Backups
            let grouped = Dictionary(grouping: manager.availableBackups, by: \.deviceName)
            let sortedDevices = grouped.keys.sorted()

            ForEach(sortedDevices, id: \.self) { device in
                Section {
                    ForEach(grouped[device] ?? []) { entry in
                        backupRow(entry)
                            .settingsNovaListCardRow()
                    }
                } header: {
                    Text(device)
                        .settingsSectionHeading()
                }
                .listSectionSeparator(.hidden)
            }

            if manager.availableBackups.isEmpty && manager.isICloudAvailable {
                Section {
                    Text("No backups found")
                        .font(PsycheTypography.bodyMedium)
                        .settingsSectionFooter()
                }
                .listSectionSeparator(.hidden)
            }

            Section {
                // empty section for footer
            } footer: {
                Text("Backups are stored in iCloud Drive and sync across your devices. Restoring will replace your current local data.")
                    .settingsSectionFooter()
            }
            .listSectionSeparator(.hidden)
        }
        .psycheSettingsFlatListCanvas()
        .navigationTitle("iCloud Backup")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await manager.listBackups()
        }
        .refreshable {
            await manager.listBackups()
        }
        .alert("Restore Backup", isPresented: .init(
            get: { showRestoreConfirm != nil },
            set: { if !$0 { showRestoreConfirm = nil } }
        )) {
            Button("Cancel", role: .cancel) { showRestoreConfirm = nil }
            Button("Restore", role: .destructive) {
                if let entry = showRestoreConfirm {
                    performRestore(entry: entry)
                }
            }
        } message: {
            if let entry = showRestoreConfirm {
                Text("This will replace your current \(entry.category.displayName.lowercased()) data with the backup from \(entry.date.formatted(date: .abbreviated, time: .shortened)). This cannot be undone.")
            }
        }
        .alert("Error", isPresented: .init(
            get: { showError != nil },
            set: { if !$0 { showError = nil } }
        )) {
            Button("OK") { showError = nil }
        } message: {
            if let error = showError {
                Text(error)
            }
        }
    }

    // MARK: - Progress & Category Visuals

    private var progressRow: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            HStack {
                Text(manager.statusMessage)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                Spacer()
                Text(manager.progress, format: .percent.precision(.fractionLength(0)))
                    .font(PsycheTypography.labelMedium)
                    .monospacedDigit()
                    .foregroundStyle(PsycheColors.textSecondary)
            }
            PsycheProgressBar(progress: manager.progress)
        }
        .padding(.vertical, PsycheSpacing.xs)
    }

    private func categoryTint(for category: ICloudBackupManager.BackupCategory) -> PsycheCategoryTint {
        switch category {
        case .sessions: return .blue
        case .skillsAndMemories: return .purple
        case .full: return .orange
        }
    }

    // MARK: - Backup Row

    private func backupRow(_ entry: ICloudBackupManager.BackupEntry) -> some View {
        HStack(spacing: PsycheSpacing.md) {
            PsycheSettingsIconBadge(
                systemImage: entry.category.systemImage,
                tint: categoryTint(for: entry.category)
            )

            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(entry.category.displayName)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                HStack(spacing: PsycheSpacing.sm) {
                    Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                    Text("·")
                    Text(entry.fileSize.formattedFileSize)
                        .monospacedDigit()
                }
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
            }
        }
        .padding(.vertical, PsycheSpacing.xxs)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                deleteBackup(entry)
            } label: {
                PsycheLabel("Delete", icon: .trash)
            }
        }
        .swipeActions(edge: .leading) {
            Button {
                showRestoreConfirm = entry
            } label: {
                PsycheLabel("Restore", icon: .restore)
            }
            .tint(PsycheColors.textAccent)
        }
        .contextMenu {
            Button {
                showRestoreConfirm = entry
            } label: {
                PsycheLabel("Restore", icon: .restore)
            }
            .disabled(manager.isRestoring || manager.isBackingUp)

            Button(role: .destructive) {
                deleteBackup(entry)
            } label: {
                PsycheLabel("Delete", icon: .trash)
            }
        }
    }

    // MARK: - Actions

    private func performBackup(category: ICloudBackupManager.BackupCategory) {
        Task {
            do {
                try await manager.backup(category: category)
            } catch {
                showError = error.localizedDescription
            }
        }
    }

    private func performRestore(entry: ICloudBackupManager.BackupEntry) {
        Task {
            do {
                try await manager.restore(from: entry)
            } catch {
                showError = error.localizedDescription
            }
        }
    }

    private func deleteBackup(_ entry: ICloudBackupManager.BackupEntry) {
        do {
            try manager.deleteBackup(entry)
        } catch {
            showError = error.localizedDescription
        }
    }
}
#endif
