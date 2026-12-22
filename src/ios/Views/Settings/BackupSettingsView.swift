import SwiftUI

private let logger = AppLogger(category: "Backup")

/// Minimal user-facing entry point for creating a backup package (docs/backup-restore-design.md §6.2
/// path 1).
struct BackupSettingsView: View {
    /// True when hosted inside `BackupAndRestoreView`, which owns the navigation title.
    var embedded = false

    @State private var selected: Set<BackupCategory> = Set(BackupCategory.backupable)
    /// The Include toggles are styled like the iCloud settings rows, and rows that look like settings are
    /// expected to SURVIVE leaving the screen.
    @AppStorage("backup.selectedCategories") private var selectedStore: String = ""
    @State private var passphrase = ""
    @State private var confirmPassphrase = ""

    /// §3.4 per-file cap, in MB.
    @AppStorage("backup.maxFileSizeMB") private var maxFileSizeMB: Int = 100

    /// Sentinel for "no cap" (§3.4's `maxFileBytes == nil`).
    static let unlimitedTag = 0

    /// Sentinel for "skip file contents entirely" - messages and metadata only.
    static let noFilesTag = -1

    /// Categories whose export puts real credentials in the package, and therefore the ones whose selection
    /// makes the unencrypted warning worth showing.
    static let credentialCarryingCategories: Set<BackupCategory> = [
        .providers, .environmentVariables, .mcpServers,
    ]

    /// Whether to encrypt.
    @AppStorage("backup.encrypt") private var encryptBackup: Bool = false

    @State private var isExporting = false
    @State private var statusText = ""
    @State private var errorText: String?
    @State private var result: BackupExporter.Summary?
    @State private var shareURL: URL?
    /// True when the local package was deleted after every destination received a verified copy - the
    /// result section changes shape.
    @State private var localCopyRemoved = false
    @State private var showShare = false
    @State private var showSaveToFiles = false

    /// §6.2 path 2 - mounted folders this backup is also delivered into.
    @State private var destinationIds: [UUID] = []
    /// Per-destination outcome of the last export.
    @State private var deliveryResults: [BackupDestinations.DeliveryResult] = []
    /// Set when a just-picked destination fails its writability probe.
    @State private var destinationWarning: String?
    @State private var showAddDestination = false
    @ObservedObject private var history = BackupHistory.shared
    @ObservedObject private var runController = BackupRunController.shared
    @ObservedObject private var transfer = BackupTransferStatus.shared
    /// True once this view instance has shown the current finished transfer to the user.
    @State private var didPresentFinishedTransfer = false
    /// Configured rclone remotes, mirrored for redraw.
    @State private var remotes: [RcloneRemoteStore.Remote] = []
    /// Working copy of the user's device name.
    @State private var deviceNameDraft = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        PsycheSettingsScrollPage {
            deviceNameSection
            includeSection
            encryptionSection
            destinationSection

            if !embedded {
                PsycheSettingsNovaSection(footer: "Restoring merges a backup into your existing data. Nothing is deleted.") {
                    PsycheSettingsNovaNavRow("Restore from Backup…", systemImage: nil) {
                        BackupRestoreView()
                    }
                }
            }

            actionSection
            historySection

            if let result { resultSection(result) }
        }
        .scrollDismissesKeyboard(.interactively)
        .modifier(StandaloneTitle(title: AppLocalized("Backup"),
                                 active: !embedded))
        .onAppear {
            if !didPresentFinishedTransfer {
                transfer.clearIfSettledAndSuccessful()
            }
            if !transfer.destinations.isEmpty { didPresentFinishedTransfer = true }
            loadSelectedCategories()
            destinationIds = BackupDestinations.selectedIds
            remotes = RcloneRemoteStore.remotes
            RcloneRemoteStore.syncToRclone()
        }
        .sheet(isPresented: $showAddDestination) {
            BackupDestinationPicker {
                destinationIds = BackupDestinations.selectedIds
                remotes = RcloneRemoteStore.remotes
                destinationWarning = nil
            }
        }
        .sheet(isPresented: $showShare) {
            if let shareURL {
                BackupShareSheet(url: shareURL)
            }
        }
        .sheet(isPresented: $showSaveToFiles) {
            if let shareURL {
                BackupDocumentExportPicker(url: shareURL)
            }
        }
    }

    private var includeSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheSettingsNovaSection("Include") {
                ForEach(BackupCategory.backupable, id: \.self) { category in
                    if category != BackupCategory.backupable.first { PsycheSettingsNovaDivider() }
                    Toggle(isOn: binding(for: category)) {
                        Text(displayName(category))
                    }
                    .tint(.green)
                    .settingsNovaControlRow()
                }

                if selected.contains(where: \.carriesFileTree) {
                    PsycheSettingsNovaDivider()
                    Menu {
                        Picker("Max Per-File Size", selection: $maxFileSizeMB) {
                            Text("Don't back up files").tag(BackupSettingsView.noFilesTag)
                            Text("1 MB").tag(1)
                            Text("2 MB").tag(2)
                            Text("5 MB").tag(5)
                            Text("10 MB").tag(10)
                            Text("50 MB").tag(50)
                            Text("100 MB").tag(100)
                            Text("500 MB").tag(500)
                            Text("Unlimited").tag(BackupSettingsView.unlimitedTag)
                        }
                    } label: {
                        SettingsNovaPickerLabel(title: "Max Per-File Size", value: Text(fileSizeLabel))
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                }
            }
            Group {
                if selected.contains(where: \.carriesFileTree),
                   maxFileSizeMB == Self.noFilesTag {
                    Text("Chats includes every file in each conversation, not just the messages. File contents are not being backed up — the backup lists which files existed, but restoring won't bring them back.")
                } else if selected.contains(where: \.carriesFileTree),
                          maxFileSizeMB != Self.unlimitedTag {
                    Text("Chats includes every file in each conversation, not just the messages. Files larger than \(maxFileSizeMB) MB are listed in the backup but not included.")
                } else {
                    Text("Chats includes every file in each conversation, not just the messages.")
                }
            }
            .settingsNovaFooter()
        }
    }

    private var fileSizeLabel: LocalizedStringKey {
        switch maxFileSizeMB {
        case Self.noFilesTag: "Don't back up files"
        case Self.unlimitedTag: "Unlimited"
        default: "\(maxFileSizeMB) MB"
        }
    }

    private var encryptionSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheSettingsNovaSection("Encryption") {
                Toggle("Encrypt Backup", isOn: $encryptBackup.animation(reduceMotion ? nil : .default))
                    .tint(.green)
                    .settingsNovaControlRow()
            }
            if encryptBackup {
                SecureField("Passphrase", text: $passphrase)
                    .textContentType(.newPassword)
                    .settingsNovaField("Passphrase")
                if !passphrase.isEmpty {
                    SecureField("Confirm passphrase", text: $confirmPassphrase)
                        .textContentType(.newPassword)
                        .settingsNovaField("Confirm passphrase")
                    if passphrase != confirmPassphrase {
                        Text("Passphrases don't match.")
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .settingsNovaFooter()
                    }
                }
            }
            Group {
                if encryptBackup {
                    Text("This passphrase encrypts the entire backup, including chats, files, and credentials. There is no way to recover a forgotten passphrase — the backup cannot be opened without it.")
                } else if selected.contains(where: Self.credentialCarryingCategories.contains) {
                    PsycheLabel("This backup contains your API keys, OAuth tokens and environment variable values, and it is NOT encrypted — anyone with the file can read them. Turn on encryption to protect it.",
                                icon: .warningFilled, iconSize: 13)
                        .foregroundStyle(PsycheColors.statusWarningText)
                } else {
                    Text("Without encryption the backup is not protected — anyone with the file can read its contents.")
                }
            }
            .settingsNovaFooter()
        }
    }

    private var actionSection: some View {
        PsycheSettingsNovaSection {
            backupActionRow
                .settingsNovaControlRow()

            if !isExporting {
                if !hasDestination {
                    Text("Add a storage destination to continue.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .settingsNovaControlRow()
                } else if selected.isEmpty {
                    Text("Choose at least one thing to include.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .settingsNovaControlRow()
                } else if encryptBackup && passphrase.isEmpty {
                    Text("Set a passphrase to encrypt this backup.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .settingsNovaControlRow()
                } else if encryptBackup && passphrase != confirmPassphrase {
                    Text("Confirm the passphrase to continue.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .settingsNovaControlRow()
                }
            }

            transferRows

            if let errorText {
                PsycheSettingsNovaDivider()
                Text(errorText)
                    .font(PsycheTypography.sectionHeader)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .settingsNovaControlRow()
            }
        }
    }

    private func resultSection(_ result: BackupExporter.Summary) -> some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheSettingsNovaSection("Backup Ready") {
                LabeledContent("Size", value: byteText(result.totalBytes))
                    .settingsNovaControlRow()
                if result.skippedFiles > 0 {
                    PsycheSettingsNovaDivider()
                    LabeledContent(maxFileSizeMB == Self.noFilesTag
                                   ? "Files not included"
                                   : "Excluded (too large)",
                                   value: "\(result.skippedFiles) file(s)")
                        .settingsNovaControlRow()
                }
                if shareURL != nil, deliveryResults.isEmpty {
                    PsycheSettingsNovaDivider()
                    PsycheSettingsNovaActionRow("Share…", systemImage: nil) {
                        showShare = true
                    }
                    PsycheSettingsNovaDivider()
                    PsycheSettingsNovaActionRow("Save to Files…", systemImage: nil) {
                        showSaveToFiles = true
                    }
                }

                ForEach(deliveryResults) { r in
                    PsycheSettingsNovaDivider()
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        PsycheInlineIcon(r.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(r.succeeded ? PsycheColors.statusSuccessText : PsycheColors.statusWarningText)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.folderName)
                            if let error = r.error {
                                Text(error)
                                    .font(PsycheTypography.bodySmall)
                                    .foregroundStyle(PsycheColors.textSecondary)
                            }
                        }
                    }
                    .font(PsycheTypography.sectionHeader)
                        .settingsNovaControlRow()
                }
            }
            Group {
                if localCopyRemoved {
                    Text("Delivered to all \(deliveryResults.count) destination(s) and verified. The copy on this iPhone was removed to save space.")
                } else if deliveryResults.isEmpty {
                    Text("Saved in Psyche ▸ Backups. Use Save to Files to copy it to iCloud Drive, a connected server, or another cloud provider.")
                } else {
                    let ok = deliveryResults.filter(\.succeeded).count
                    Text("Saved in Psyche ▸ Backups, and copied to \(ok) of \(deliveryResults.count) selected folder(s).")
                }
            }
            .settingsNovaFooter()
        }
    }

    // MARK: - Validation

    /// A passphrase is now unconditionally required.
    private var hasDestination: Bool {
        !remotes.isEmpty || !BackupDestinations.eligibleFolders.isEmpty
    }

    private var passphraseValid: Bool {
        guard encryptBackup else { return true }
        return !passphrase.isEmpty && passphrase == confirmPassphrase
    }

    private func binding(for category: BackupCategory) -> Binding<Bool> {
        Binding(
            get: { selected.contains(category) },
            set: { on in
                if on { selected.insert(category) } else { selected.remove(category) }
                selectedStore = selected.map(\.rawValue).sorted().joined(separator: ",")
            })
    }

    /// Restore the persisted Include selection.
    func loadSelectedCategories() {
        guard !selectedStore.isEmpty else { return }
        let stored = Set(selectedStore.split(separator: ",")
            .compactMap { BackupCategory(rawValue: String($0)) })
        if !stored.isEmpty { selected = stored }
    }

    /// Backup runs, newest first - the live one plus the past month.
    @ViewBuilder
    private var transferRows: some View {
        let _ = transfer.tick
        ForEach(transfer.destinations) { d in
            PsycheSettingsNovaDivider()
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    PsycheInlineIcon(d.error != nil ? "exclamationmark.triangle.fill" : d.finishedAt != nil ? "checkmark.circle.fill" : "arrow.up.circle")
                        .foregroundStyle(d.error != nil ? PsycheColors.statusWarningText
                                         : d.finishedAt != nil ? PsycheColors.statusSuccessText : PsycheColors.iconAccent)
                        .accessibilityHidden(true)
                    Text(d.name).font(.callout)
                    Spacer()
                    Text("\(Int(d.fraction * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(PsycheColors.textSecondary)
                }
                if d.error == nil {
                    PsycheProgressBar(progress: d.fraction)
                }
                if let error = d.error {
                    Text(error).font(PsycheTypography.bodySmall).foregroundStyle(PsycheColors.statusWarningText)
                } else {
                    Text(transferDetail(d))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            .padding(.vertical, 2)
                .settingsNovaControlRow()
        }

        if let note = transfer.cleanupNote {
            PsycheSettingsNovaDivider()
            Label {
                Text(note).font(PsycheTypography.bodySmall)
            } icon: {
                PsycheIconView(systemName: "sparkles").foregroundStyle(PsycheColors.statusSuccessText)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(PsycheColors.textSecondary)
                .settingsNovaControlRow()
        }

    }

    private func transferDetail(_ d: BackupTransferStatus.Destination) -> String {
        let sent = ByteCountFormatter.string(fromByteCount: d.bytesSent, countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: d.totalBytes, countStyle: .file)
        let elapsed = BackupTransferStatus.durationText(d.elapsed)
        if d.finishedAt != nil {
            return AppLocalized("\(total) in \(elapsed)")
        }
        let rate = BackupTransferStatus.rateText(d.bytesPerSecond)
        if let remaining = d.remaining {
            return AppLocalized("\(sent) of \(total) · \(rate) · \(elapsed) elapsed · about \(BackupTransferStatus.durationText(remaining)) left")
        }
        return AppLocalized("\(sent) of \(total) · \(elapsed) elapsed")
    }

    /// Whether this record is the interrupted run whose staging is still on disk, and so can actually be
    /// continued.
    private func isResumable(_ r: BackupHistory.Record) -> Bool {
        guard !runController.isRunning, r.status == .failed,
              !r.backupId.isEmpty,
              let marker = BackupExportJournal.interrupted(),
              marker.backupId == r.backupId
        else { return false }
        return FileManager.default.fileExists(
            atPath: BackupExportJournal.stagingRoot(backupId: marker.backupId).path)
    }

    /// Lets the user name this device, which is what the backup filename leads with and what the iCloud
    /// sync device list shows.
    @ViewBuilder
    private var backupActionRow: some View {
        if runController.isRunning {
            backupAction.buttonStyle(PsychePressableButtonStyle())
        } else {
            backupAction.buttonStyle(PsychePrimaryCapsuleButtonStyle())
        }
    }

    private var backupAction: some View {
        Button(role: runController.isRunning ? .destructive : nil) {
            if runController.isRunning {
                BackupRunController.shared.stop()
                return
            }
            let t = Task { await runExport() }
            BackupRunController.shared.started(task: t)
        } label: {
            HStack(spacing: PsycheSpacing.sm) {
                PsycheInlineIcon(runController.isRunning ? "stop.fill" : "externaldrive.badge.timemachine")
                    .accessibilityHidden(true)
                Text(runController.isRunning ? "Stop Backup" : "Start Backup")
            }
            .font(PsycheTypography.titleMedium)
            .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard - 2 * PsycheSpacing.smPlus)
            .foregroundStyle(runController.isRunning ? PsycheColors.statusErrorText : PsycheColors.interactivePrimaryLabel)
            .contentShape(Rectangle())
        }
        .disabled(!runController.isRunning && (selected.isEmpty || !passphraseValid || !hasDestination))
        .padding(.vertical, PsycheSpacing.xs)
    }

    private var deviceNameSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
            TextField(DeviceIdentity.automaticName, text: $deviceNameDraft)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .onSubmit { commitDeviceName() }
                .onChange(of: deviceNameDraft) { _ in commitDeviceName() }
                .settingsNovaField("Device Name")
            Text("Used to identify this device in backup filenames and in the iCloud sync device list. Leave empty to use “\(DeviceIdentity.automaticName)”.")
                .settingsNovaFooter()
        }
        .onAppear { deviceNameDraft = DeviceIdentity.customName ?? "" }
    }

    /// Persists the draft.
    private func commitDeviceName() {
        DeviceIdentity.customName = deviceNameDraft
    }

    @ViewBuilder
    private var historySection: some View {
        if !history.records.isEmpty {
            PsycheSettingsNovaSection("Backup History", footer: "Records from the past month. Older ones are removed automatically.") {
                ForEach(history.records) { record in
                    if record.id != history.records.first?.id { PsycheSettingsNovaDivider() }
                    HStack(spacing: 0) {
                        NavigationLink {
                            BackupHistoryDetailView(record: record)
                        } label: {
                            BackupHistoryRow(record: record)
                                .settingsNovaControlRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
                        }
                        .buttonStyle(PsychePressableButtonStyle())
                        SettingsNovaRowMenu(title: "Backup history actions") {
                            Button(role: .destructive) {
                                BackupHistory.shared.remove(record.id)
                            } label: {
                                PsycheLabel("Remove", icon: .trash)
                            }
                            if isResumable(record) {
                                Button {
                                    let task = Task { await runExport(resuming: true) }
                                    BackupRunController.shared.started(task: task)
                                } label: {
                                    PsycheLabel("Resume", icon: .playCircle)
                                }
                            }
                        }
                        .padding(.trailing, PsycheSpacing.sm)
                    }
                }
            }
        }
    }

    private var destinationSection: some View {
        let eligible = BackupDestinations.eligibleFolders
        return PsycheSettingsNovaSection(
            "Backup Destinations",
            footer: eligible.isEmpty
                ? "Add a folder to also copy each backup there — including a server connected in the Files app (SMB, WebDAV) or a cloud provider."
                : "Each new backup is also copied to the selected folders — including servers connected in the Files app (SMB, WebDAV) and cloud providers. A folder that is offline is reported and skipped; the local copy is always kept."
        ) {
            ForEach(remotes) { remote in
                remoteDestinationRow(remote)
                PsycheSettingsNovaDivider()
            }
            ForEach(eligible) { folder in
                folderDestinationRow(folder)
                PsycheSettingsNovaDivider()
            }
            if eligible.isEmpty && remotes.isEmpty {
                Text("No destinations yet — add one to back up.")
                    .foregroundStyle(PsycheColors.textSecondary)
                    .settingsNovaControlRow()
                PsycheSettingsNovaDivider()
            }
            PsycheSettingsNovaActionRow("Add Backup Destination…", systemImage: nil) {
                showAddDestination = true
            }
            if let destinationWarning {
                PsycheSettingsNovaDivider()
                Text(destinationWarning)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.statusWarningText)
                    .settingsNovaControlRow()
            }
        }
    }

    private func remoteDestinationRow(_ remote: RcloneRemoteStore.Remote) -> some View {
        destinationRow(
            remote.name,
            subtitle: "\(remote.backend.uppercased()) · /\(remote.path)",
            enabled: Binding(
                get: { remote.enabled },
                set: { on in
                    RcloneRemoteStore.setEnabled(remote.name, on)
                    remotes = RcloneRemoteStore.remotes
                }
            ),
            remove: {
                RcloneRemoteStore.remove(name: remote.name)
                remotes = RcloneRemoteStore.remotes
            }
        ) {
            BackupDestinationDetailView(target: .remote(remote)) {
                remotes = RcloneRemoteStore.remotes
            }
        }
    }

    private func folderDestinationRow(_ folder: MountedFolderEntry) -> some View {
        destinationRow(
            folder.name,
            subtitle: folder.sourceDisplayName,
            enabled: destinationBinding(for: folder),
            remove: {
                BackupDestinations.forget(folder.id)
                destinationIds = BackupDestinations.selectedIds
            }
        ) {
            BackupDestinationDetailView(target: .folder(folder)) {
                destinationIds = BackupDestinations.selectedIds
            }
        }
    }

    private func destinationRow<Destination: View>(
        _ name: String,
        subtitle: String,
        enabled: Binding<Bool>,
        remove: @escaping () -> Void,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        HStack(spacing: PsycheSpacing.xs) {
            PsycheSettingsNovaNavRow("\(name)", subtitle: "\(subtitle)", systemImage: nil, destination: destination)
            Toggle(name, isOn: enabled)
                .tint(.green)
                .labelsHidden()
                .accessibilityLabel(Text(name))
                .fixedSize()
            SettingsNovaRowMenu(title: "Actions for \(name)") {
                Button(role: .destructive, action: remove) {
                    PsycheLabel("Remove", icon: .trash)
                }
            }
        }
        .padding(.trailing, PsycheSpacing.sm)
    }

    private func destinationBinding(for folder: MountedFolderEntry) -> Binding<Bool> {
        Binding(
            get: { destinationIds.contains(folder.id) },
            set: { on in
                destinationWarning = nil
                if on {
                    if let root = MountedFoldersManager.shared.resolvedURL(for: folder.id) {
                        if !MountedFoldersManager.probeWritable(at: root) {
                            destinationWarning = String(
                                format: AppLocalized("“%@” isn't writable right now. It may need to be reconnected in the Files app."),
                                folder.name)
                            return
                        }
                    } else {
                        destinationWarning = String(
                            format: AppLocalized("“%@” isn't available right now. Open it once in the Files app, then try again."),
                            folder.name)
                        return
                    }
                }
                BackupDestinations.toggle(folder.id, on: on)
                destinationIds = BackupDestinations.selectedIds
            })
    }

    // MARK: - Export

    /// Parameter resuming: continue the interrupted run instead of starting a new one.
    private func runExport(resuming: Bool = false) async {
        isExporting = true
        errorText = nil
        result = nil
        shareURL = nil
        deliveryResults = []
        localCopyRemoved = false
        defer { isExporting = false }

        let options = BackupExporter.Options(
            categories: selected,
            maxFileBytes: maxFileSizeMB == Self.unlimitedTag ? nil
                : maxFileSizeMB == Self.noFilesTag ? 0
                : Int64(maxFileSizeMB) * 1024 * 1024,
            includeCredentials: true,
            passphrase: encryptBackup && !passphrase.isEmpty ? passphrase : nil,
            allowResume: resuming)

        let runId = BackupHistory.shared.begin(
            backupId: "", categories: selected.map(\.rawValue).sorted(),
            encrypted: encryptBackup)
        BackupRunController.shared.attach(recordId: runId)
        let token = BackupRunController.shared.currentToken
        defer { BackupRunController.shared.finished(token: token) }

        do {
            let summary = try await BackupBackgroundAssertion.run("BackupExport") {
                try await BackupExporter().export(options: options) { id in
                    Task { @MainActor in
                        BackupHistory.shared.setBackupId(runId, id)
                    }
                } progressDetailed: { text, transient in
                    Task { @MainActor in
                        statusText = text
                        BackupRunController.shared.update(status: text)
                        BackupHistory.shared.log(runId, text, isTransient: transient)
                    }
                }
            }
            let stable = try BackupDelivery.moveToVisibleStorage(summary.packageURL)
            result = summary
            shareURL = stable

            if !BackupDestinations.selectedIds.isEmpty
                || !RcloneRemoteStore.enabledRemotes.isEmpty {
                statusText = AppLocalized("Copying to destinations…")
                let packageBytes = (try? FileManager.default.attributesOfItem(
                    atPath: stable.path)[.size] as? Int64) ?? summary.totalBytes
                let names = BackupDestinations.selectedFolders.map(\.name)
                    + RcloneRemoteStore.enabledRemotes.map(\.name)
                BackupTransferStatus.shared.logSink = { text, transient in
                    Task { @MainActor in
                        BackupHistory.shared.log(runId, text, isTransient: transient)
                    }
                }
                BackupHistory.shared.log(runId, String(
                    localized: "Sending \(ByteCountFormatter.string(fromByteCount: packageBytes, countStyle: .file)) to \(names.count) destination(s)…"))
                BackupTransferStatus.shared.begin(names: names, totalBytes: packageBytes)
                didPresentFinishedTransfer = true
                deliveryResults = await BackupDestinations.deliver(
                    packageURL: stable, backupId: summary.backupId)
                BackupTransferStatus.shared.end()
            }

            if !deliveryResults.isEmpty, deliveryResults.allSatisfy(\.succeeded) {
                let freed = (try? FileManager.default.attributesOfItem(
                    atPath: stable.path)[.size] as? Int64) ?? 0
                try? FileManager.default.removeItem(at: stable)
                shareURL = nil
                localCopyRemoved = true
                logger.info("[Backup] local copy removed after all destinations verified")
                BackupTransferStatus.shared.noteCleanup(String(
                    localized: "Local copy removed — \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)) freed on this iPhone"))
            } else if !deliveryResults.isEmpty {
                BackupTransferStatus.shared.noteCleanup(String(
                    localized: "Local copy kept — not every destination was verified"))
            }
            BackupTransferStatus.shared.logSink = nil

            BackupHistory.shared.finish(
                runId,
                totalBytes: summary.totalBytes,
                skippedFiles: summary.skippedFiles,
                packageName: stable.lastPathComponent,
                destinations: deliveryResults.map {
                    .init(name: $0.folderName, succeeded: $0.succeeded, detail: $0.error,
                          kind: $0.kind, path: $0.remotePath)
                },
                skippedEntries: summary.skippedPaths.map { item in
                    let parts = item.path.split(separator: "/")
                    let sid = parts.count > 1 && parts[0] == "chats"
                        ? String(parts[1]) : nil
                    return .init(path: item.path, size: item.size,
                                 sessionTitle: sid.flatMap { summary.sessionTitles[$0] })
                })

            statusText = ""
            logger.info("[Backup] user export complete bytes=\(summary.totalBytes) delivered=\(deliveryResults.filter(\.succeeded).count)/\(deliveryResults.count)")
        } catch is CancellationError {
            errorText = nil
            BackupHistory.shared.fail(runId, message: AppLocalized("Stopped — the next backup picks up from here."))
            logger.info("[Backup] user export stopped by user")
        } catch {
            errorText = error.localizedDescription
            BackupHistory.shared.fail(runId, message: error.localizedDescription)
            logger.error("[Backup] user export failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Display

    private func displayName(_ c: BackupCategory) -> String {
        switch c {
        case .chats: return AppLocalized("Chats")
        case .sharedFiles: return AppLocalized("Shared Files")
        case .skills: return AppLocalized("Skills")
        case .memory: return AppLocalized("Memory & Soul")
        case .bots: return AppLocalized("Bots")
        case .providers: return AppLocalized("Providers")
        case .mcpServers: return AppLocalized("MCP Servers")
        case .voiceCorrections: return AppLocalized("Voice Corrections")
        case .environmentVariables: return AppLocalized("Environment Variables")
        }
    }

    private func byteText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
