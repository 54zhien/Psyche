import SwiftUI
import UniformTypeIdentifiers

private let logger = AppLogger(category: "Backup")

/// User-facing restore flow (docs/backup-restore-design.md §8.1).
struct BackupRestoreView: View {
    /// Optional package to open immediately - set when the flow is entered by opening a `.psychebak` file
    /// from Files rather than from this screen.
    var initialPackageURL: URL?
    /// True when hosted inside `BackupAndRestoreView`, which owns the title.
    var embedded = false

    @State private var packageURL: URL?
    /// A copy the implementation own.
    @State private var localCopyURL: URL?
    @State private var manifest: BackupManifest?
    @State private var selected: Set<BackupCategory> = []
    @State private var passphrase = ""

    @State private var showPicker = false
    /// Adding / browsing a server this device has not saved yet.
    @State private var showServerPicker = false
    /// Saved server destinations, mirrored for redraw - a server added through the sheet has to appear in
    /// the destinations list without leaving here.
    @State private var remotes: [RcloneRemoteStore.Remote] = []
    /// True between picking a package and its manifest being read.
    @State private var isInspecting = false
    /// Rotating detail under "Opening backup…".
    @State private var inspectStage = ""
    /// The in-flight inspect, so Cancel can stop it.
    @State private var inspectTask: Task<Void, Never>?
    @State private var isWorking = false
    @State private var statusText = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var passphraseFocused: Bool
    @State private var errorText: String?
    @State private var report: BackupImporter.Report?
    @State private var showConfirm = false

    var body: some View {
        PsycheSettingsScrollPage {
            if report == nil {
                if let manifest {
                    selectedPackageSection(manifest)
                    categorySection(manifest)
                    if manifest.encryption != nil { passphraseSection }
                    actionSection
                } else if isInspecting {
                    inspectingSection
                } else {
                    destinationsSection
                    otherSourcesSection
                }
            } else if let report {
                reportSection(report)
            }

            if let errorText {
                PsycheSettingsNovaSection {
                    Text(errorText)
                        .font(PsycheTypography.sectionHeader)
                        .foregroundStyle(PsycheColors.statusErrorText)
                        .settingsNovaControlRow()
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .modifier(StandaloneTitle(title: AppLocalized("Restore"),
                                 active: !embedded))
        .fileImporter(isPresented: $showPicker,
                      allowedContentTypes: [BackupDelivery.contentType, .data],
                      allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { load(url) }
            case .failure(let error):
                errorText = error.localizedDescription
            }
        }
        .sheet(isPresented: $showServerPicker) {
            ServerRestorePickerSheet { url in
                showServerPicker = false
                load(url)
            }
            .onDisappear { remotes = RcloneRemoteStore.remotes }
        }
        .alert("Restore this backup?", isPresented: $showConfirm) {
            Button("Restore") { Task { await runImport() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Items from the backup are merged into your existing data. Nothing is deleted, and anything you've changed more recently is kept.")
        }
        .onAppear {
            remotes = RcloneRemoteStore.remotes
            if let initialPackageURL, packageURL == nil { load(initialPackageURL) }
        }
    }

    // MARK: - Sections

    /// The destinations this device already backs up to, listed directly.
    @ViewBuilder
    private var destinationsSection: some View {
        let folders = BackupDestinations.selectedFolders
        if !folders.isEmpty || !remotes.isEmpty {
            PsycheSettingsNovaSection("Backup Destinations", footer: "Tap a destination to browse its folders and pick a backup.") {
                ForEach(folders) { folder in
                    if folder.id != folders.first?.id { PsycheSettingsNovaDivider() }
                    NavigationLink {
                        FolderPackageListView(folder: folder, onPicked: load)
                    } label: {
                        destinationRow(
                            name: folder.name,
                            subtitle: AppLocalized("Shared Folder")
                        )
                            .settingsNovaControlRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .disabled(isWorking)
                }
                ForEach(remotes) { r in
                    if !folders.isEmpty || r.id != remotes.first?.id { PsycheSettingsNovaDivider() }
                    NavigationLink {
                        ServerPackageListView(remote: r, onPicked: load)
                    } label: {
                        destinationRow(
                            name: r.name,
                            subtitle: "\(r.backend.uppercased()) · /\(r.path)"
                        )
                            .settingsNovaControlRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .disabled(isWorking)
                }
            }
        }
    }

    private func destinationRow(name: String, subtitle: String) -> some View {
        HStack(spacing: PsycheSpacing.md) {
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                Text(verbatim: name)
                    .foregroundStyle(PsycheColors.textPrimary)
                Text(verbatim: subtitle)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: PsycheSpacing.sm)
            SettingsNovaDisclosure()
        }
    }

    /// Everywhere else a package might be, including destinations this device has never seen.
    private var otherSourcesSection: some View {
        PsycheSettingsNovaSection("Other Sources", footer: "Pick a .psychebak file from Files, iCloud Drive, or any connected storage — or add a server your backups were saved to.") {
            PsycheSettingsNovaActionRow("Choose from Files…", systemImage: nil) {
                showPicker = true
            }
            .disabled(isWorking)

            PsycheSettingsNovaDivider()
            PsycheSettingsNovaActionRow("Browse Other Servers…", systemImage: nil) {
                showServerPicker = true
            }
            .disabled(isWorking)
        }
    }

    /// Shown while the picked package is being opened and its manifest read.
    private var inspectingSection: some View {
        PsycheSettingsNovaSection {
            HStack(spacing: 12) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Opening backup…")
                        .foregroundStyle(.secondary)
                    Text(inspectStage)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: inspectStage)
                }
                Spacer(minLength: 8)
                Button {
                    cancelInspect()
                } label: {
                    Text("Cancel")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .layoutPriority(1)
            }
            .settingsNovaControlRow()
        }
    }

    /// The chosen package, at the very top: what it is, how big, and how much is in it.
    private func selectedPackageSection(_ m: BackupManifest) -> some View {
        PsycheSettingsNovaSection("Selected Backup") {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(packageURL?.lastPathComponent ?? AppLocalized("Backup"))
                            .font(.callout.weight(.medium))
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(packageHeadline(m))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .settingsNovaControlRow()

            PsycheSettingsNovaDivider()
            LabeledContent("Created",
                           value: m.createdAt.formatted(date: .abbreviated, time: .shortened))
                .settingsNovaControlRow()
            if let snapshotAt = m.snapshotAt, snapshotAt != m.createdAt {
                PsycheSettingsNovaDivider()
                LabeledContent("Data as of",
                               value: snapshotAt.formatted(date: .abbreviated, time: .shortened))
                    .settingsNovaControlRow()
            }
            PsycheSettingsNovaDivider()
            LabeledContent("From", value: "\(m.deviceName) · \(m.app.platform) \(m.app.version)")
                .settingsNovaControlRow()
            if m.encryption != nil {
                PsycheSettingsNovaDivider()
                LabeledContent("Encrypted", value: AppLocalized("Yes"))
                    .settingsNovaControlRow()
            }
            if let limits = m.limits.maxFileBytes, limits == 0 {
                PsycheSettingsNovaDivider()
                LabeledContent("File contents",
                               value: "Not included (\(m.limits.skippedFiles) file(s) listed)")
                    .settingsNovaControlRow()
            } else if let limits = m.limits.maxFileBytes, limits > 0 {
                PsycheSettingsNovaDivider()
                LabeledContent("Excluded (size limit)",
                               value: "\(m.limits.skippedFiles) file(s)")
                    .settingsNovaControlRow()
            }

            PsycheSettingsNovaDivider()
            PsycheSettingsNovaActionRow("Choose a Different Backup", systemImage: nil) {
                clearSelection()
            }
            .disabled(isWorking)
        }
    }

    /// One line of totals for the package: size, then what is in it.
    private func packageHeadline(_ m: BackupManifest) -> String {
        let bytes = m.categories.values.reduce(Int64(0)) { $0 + $1.bytes }
        var bits = [ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)]
        bits.append(countLabel(m.categories.count,
                               one: AppLocalized("1 category"),
                               many: AppLocalized("%d categories")))
        let items = m.categories.values.reduce(0) { $0 + $1.entries }
        if items > 0 {
            bits.append(countLabel(items,
                                   one: AppLocalized("1 item"),
                                   many: AppLocalized("%d items")))
        }
        return bits.joined(separator: " · ")
    }

    /// Stage wording for the open.
    static let inspectStages: [String] = [
        AppLocalized("Reading the package…"),
        AppLocalized("Expanding files…"),
        AppLocalized("Checking contents…"),
        AppLocalized("Almost there…"),
    ]

    /// Abandon an open that is taking too long, and leave nothing behind.
    private func cancelInspect() {
        inspectTask?.cancel()
        inspectTask = nil
        resetSelection()
    }

    /// Drop the chosen package and go back to the pickers.
    private func clearSelection() { resetSelection() }

    /// The ONE place selection state is torn down, so Cancel and "Choose a Different Backup" cannot clear
    /// different subsets and leave the screen wedged.
    private func resetSelection() {
        inspectTask?.cancel()
        inspectTask = nil

        if let localCopyURL { try? FileManager.default.removeItem(at: localCopyURL) }
        if let packageURL,
           packageURL.path.hasPrefix(FileManager.default.temporaryDirectory.path),
           packageURL.deletingLastPathComponent().lastPathComponent.hasPrefix("server-restore-") {
            try? FileManager.default.removeItem(at: packageURL.deletingLastPathComponent())
        }

        packageURL = nil
        localCopyURL = nil
        manifest = nil
        selected = []
        passphrase = ""
        errorText = nil
        isInspecting = false
        inspectStage = ""
        report = nil
        statusText = ""
    }

    private func categorySection(_ m: BackupManifest) -> some View {
        PsycheSettingsNovaSection("Restore", footer: "Merge: items are matched by id. Existing items are only replaced when the backup's copy is newer. Nothing is deleted.") {
            let categories = availableCategories(m)
            ForEach(categories, id: \.self) { category in
                if category != categories.first { PsycheSettingsNovaDivider() }
                Toggle(isOn: binding(for: category)) {
                    VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                        Text(displayName(category))
                        if let stat = m.categories[category.rawValue] {
                            Text(detailText(category, stat))
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                    }
                }
                .tint(.green)
                .settingsNovaControlRow()
            }
        }
    }

    private var passphraseSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
            SecureField("Passphrase", text: $passphrase)
                .textContentType(.password)
                .focused($passphraseFocused)
                .disabled(isWorking)
                .settingsNovaField("Passphrase")
            Text("This backup is encrypted. Without its passphrase it cannot be opened.")
                .settingsNovaFooter()
        }
    }

    private var actionSection: some View {
        PsycheSettingsNovaSection {
            Button {
                passphraseFocused = false
                showConfirm = true
            } label: {
                HStack(spacing: PsycheSpacing.sm) {
                    if isWorking {
                        ProgressView()
                            .tint(PsycheColors.interactivePrimaryLabel)
                            .accessibilityHidden(true)
                        Text(statusText.isEmpty ? AppLocalized("Working…") : statusText)
                    } else {
                        PsycheIconView(systemName: "arrow.down.doc.fill")
                            .accessibilityHidden(true)
                        Text("Start Restore")
                    }
                }
                .font(PsycheTypography.titleMedium)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(PsychePrimaryCapsuleButtonStyle())
            .disabled(isWorking || selected.isEmpty || !passphraseReady)
            .padding(.vertical, PsycheSpacing.xs)
            .settingsNovaControlRow()
        }
    }

    /// The "warning, not failure" row style.
    private func restoreNotice(_ text: Text) -> some View {
        VStack(spacing: 0) {
            PsycheSettingsNovaDivider()
            Label {
                text
            } icon: {
                PsycheIconView(systemName: "exclamationmark.triangle.fill")
                    .accessibilityHidden(true)
            }
            .font(PsycheTypography.bodySmall)
            .foregroundStyle(.orange)
            .settingsNovaControlRow()
        }
    }

    private func reportSection(_ r: BackupImporter.Report) -> some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheSettingsNovaSection {
                LabeledContent("Restored", value: "\(r.totalImported)")
                    .settingsNovaControlRow()
                if r.totalUpdated > 0 {
                    PsycheSettingsNovaDivider()
                    LabeledContent("Updated", value: "\(r.totalUpdated)")
                        .settingsNovaControlRow()
                }
                PsycheSettingsNovaDivider()
                LabeledContent("Already up to date", value: "\(r.totalSkipped)")
                    .settingsNovaControlRow()
                if r.totalUnreadable > 0 {
                    PsycheSettingsNovaDivider()
                    LabeledContent("Unreadable", value: "\(r.totalUnreadable)")
                        .settingsNovaControlRow()
                }
                let credsRestored = r.categories.reduce(0) { $0 + $1.credentialsRestored }
                if credsRestored > 0 {
                    PsycheSettingsNovaDivider()
                    LabeledContent("API keys restored", value: "\(credsRestored)")
                        .settingsNovaControlRow()
                }
                ForEach(r.categories, id: \.category) { c in
                    if let failed = c.failed {
                        PsycheSettingsNovaDivider()
                        Text("\(displayNameRaw(c.category)): \(failed)")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .settingsNovaControlRow()
                    } else {
                        if c.sizeSkippedInPackage > 0 {
                            restoreNotice(Text("\(displayNameRaw(c.category)): \(c.sizeSkippedInPackage) file(s) weren't in the backup (size limit)"))
                        }
                        if c.notDownloadedInPackage > 0 {
                            restoreNotice(Text("\(displayNameRaw(c.category)): \(c.notDownloadedInPackage) file(s) weren't in the backup (not downloaded from iCloud on the source device)"))
                        }
                        if c.missingBlobs > 0 {
                            restoreNotice(Text("\(displayNameRaw(c.category)): \(c.missingBlobs) file(s) were listed in the backup but missing from it"))
                        }
                    }
                }
                if !r.rolledBack.isEmpty {
                    restoreNotice(Text("Rolled back: \(r.rolledBack.joined(separator: ", "))"))
                }
            } header: {
                "Restore Complete"
            }
            if let prov = r.categories.first(where: { $0.category == BackupCategory.providers.rawValue }) {
                Group {
                    if prov.credentialsRestored > 0 {
                        Text("API keys were restored for \(prov.credentialsRestored) provider(s) along with their settings. Existing keys on this device were kept. OAuth logins may still need to be renewed if their tokens have expired.")
                    } else if prov.credentialsKept > 0 {
                        Text("Your existing API keys were kept — the backup's keys matched credentials already on this device, so nothing needed to be overwritten.")
                    } else {
                        Text("This backup was created without API keys, so restored providers have no credentials — enter each API key or sign in again before use.")
                    }
                }
                .settingsNovaFooter()
            }
        }
    }

    // MARK: - Actions

    private func load(_ url: URL) {
        errorText = nil
        report = nil
        manifest = nil
        selected = []

        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("restore-\(UUID().uuidString).\(BackupFormat.fileExtension)")
        do {
            try? FileManager.default.removeItem(at: dest)
            if MountedFolderCoordinator.isUnderMount(url) {
                try MountedFolderCoordinator.copy(from: url, to: dest)
            } else {
                try FileManager.default.copyItem(at: url, to: dest)
            }
        } catch {
            errorText = "Couldn't read that file: \(error.localizedDescription)"
            return
        }

        packageURL = url
        localCopyURL = dest
        isInspecting = true
        inspectStage = Self.inspectStages.first ?? ""

        if url.path.hasPrefix(FileManager.default.temporaryDirectory.path),
           url.deletingLastPathComponent().lastPathComponent.hasPrefix("server-restore-") {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }

        let ticker = Task { @MainActor in
            var i = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                guard !Task.isCancelled else { break }
                i += 1
                inspectStage = Self.inspectStages[min(i, Self.inspectStages.count - 1)]
            }
        }

        inspectTask = Task {
            defer { ticker.cancel() }
            do {
                let m = try await BackupImporter().inspect(packageURL: dest)
                if Task.isCancelled { return }
                await MainActor.run {
                    manifest = m
                    isInspecting = false
                    inspectStage = ""
                    selected = Set(m.categories.keys.compactMap(BackupCategory.init(rawValue:)))
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    errorText = error.localizedDescription
                    try? FileManager.default.removeItem(at: dest)
                    localCopyURL = nil
                    packageURL = nil
                    isInspecting = false
                    inspectStage = ""
                }
            }
        }
    }

    private func runImport() async {
        guard let localCopyURL else { return }
        isWorking = true
        errorText = nil
        defer { isWorking = false }

        var options = BackupImporter.Options()
        options.categories = selected
        options.passphrase = passphrase.isEmpty ? nil : passphrase

        do {
            let r = try await BackupBackgroundAssertion.run("BackupRestore") {
                try await BackupImporter().import(from: localCopyURL, options: options) { text in
                    Task { @MainActor in statusText = text }
                }
            }
            report = r
            statusText = ""
            logger.info("[Restore] user restore complete imported=\(r.totalImported) skipped=\(r.totalSkipped)")
        } catch {
            errorText = error.localizedDescription
            logger.error("[Restore] user restore failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Helpers

    private var passphraseReady: Bool {
        manifest?.encryption == nil || !passphrase.isEmpty
    }

    private func availableCategories(_ m: BackupManifest) -> [BackupCategory] {
        BackupCategory.allCases.filter { m.categories[$0.rawValue] != nil }
    }

    private func binding(for category: BackupCategory) -> Binding<Bool> {
        Binding(
            get: { selected.contains(category) },
            set: { on in
                if on { selected.insert(category) } else { selected.remove(category) }
            })
    }

    /// Singular/plural for a counted noun.
    private func countLabel(_ n: Int, one: @autoclosure () -> String,
                            many: @autoclosure () -> String) -> String {
        n == 1 ? one() : String(format: many(), n)
    }

    /// Say what the number actually counts.
    private func detailText(_ c: BackupCategory, _ stat: BackupManifest.CategoryStat) -> String {
        let size = ByteCountFormatter.string(fromByteCount: stat.bytes, countStyle: .file)
        switch c {
        case .chats:
            if let messages = stat.messages, let files = stat.files {
                let m = countLabel(messages,
                                   one: AppLocalized("1 message"),
                                   many: AppLocalized("%d messages"))
                let f = countLabel(files,
                                   one: AppLocalized("1 file"),
                                   many: AppLocalized("%d files"))
                return "\(m) · \(f) · \(size)"
            }
        case .skills:
            let skills = countLabel(stat.entries,
                                    one: AppLocalized("1 skill"),
                                    many: AppLocalized("%d skills"))
            if let files = stat.files {
                let f = countLabel(files,
                                   one: AppLocalized("1 file"),
                                   many: AppLocalized("%d files"))
                return "\(skills) · \(f) · \(size)"
            }
            return "\(skills) · \(size)"
        case .bots:
            let bots = countLabel(stat.entries,
                                  one: AppLocalized("1 bot"),
                                  many: AppLocalized("%d bots"))
            if let files = stat.files {
                let f = countLabel(files,
                                   one: AppLocalized("1 file"),
                                   many: AppLocalized("%d files"))
                return "\(bots) · \(f) · \(size)"
            }
            return "\(bots) · \(size)"
        case .mcpServers:
            let servers = countLabel(stat.entries,
                                     one: AppLocalized("1 server"),
                                     many: AppLocalized("%d servers"))
            return "\(servers) · \(size)"
        case .providers:
            let providers = countLabel(stat.entries,
                                       one: AppLocalized("1 provider"),
                                       many: AppLocalized("%d providers"))
            if let rules = stat.thinkingRules, rules > 0 {
                let r = countLabel(rules,
                                   one: AppLocalized("1 thinking rule"),
                                   many: AppLocalized("%d thinking rules"))
                return "\(providers) · \(r) · \(size)"
            }
            return "\(providers) · \(size)"
        default:
            break
        }
        let items = countLabel(stat.entries,
                               one: AppLocalized("1 item"),
                               many: AppLocalized("%d items"))
        return "\(items) · \(size)"
    }

    private func displayName(_ c: BackupCategory) -> String {
        c.localizedName
    }

    private func displayNameRaw(_ raw: String) -> String {
        BackupCategory(rawValue: raw).map(displayName) ?? raw
    }
}

// MARK: - Browse one shared folder

/// The `.psychebak` packages inside a single mounted destination folder.
struct FolderPackageListView: View {
    let folder: MountedFolderEntry
    var onPicked: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var packages: [BackupDestinations.FoundPackage] = []
    @State private var loading = true
    /// Package awaiting delete confirmation - the item itself, so the alert names it and a reload cannot
    /// retarget it.
    @State private var pendingDelete: BackupDestinations.FoundPackage?
    @State private var errorText: String?

    var body: some View {
        List {
            Section {
            if loading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Looking for backups…").foregroundStyle(.secondary)
                }
                    .settingsNovaListCardRow()
            } else if packages.isEmpty {
                VStack(spacing: 10) {
                    PsycheIconView(systemName: "externaldrive.badge.questionmark")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("No .psychebak files in this folder.")
                        .font(.headline)
                    Text("If it's on a server, open it once in the Files app to reconnect, then pull down to refresh.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }

            ForEach(packages) { pkg in
                Button {
                    dismiss()
                    onPicked(pkg.url)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(pkg.url.lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.primary)
                        Text("\(ByteCountFormatter.string(fromByteCount: pkg.size, countStyle: .file)) · \(pkg.modified.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        pendingDelete = pkg
                    } label: {
                        PsycheLabel(AppLocalized("Delete"), icon: .trash)
                    }
                }
                    .settingsNovaListCardRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
            }

            if let errorText {
                Text(errorText)
                    .font(PsycheTypography.sectionHeader)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .settingsNovaListCardRow()
            }
            } footer: {
                if !packages.isEmpty {
                    Text("Showing .psychebak files in this folder.")
                        .settingsSectionFooter()
                }
            }
        }
        .listStyle(.plain)
        .settingsGroupedCanvas()
        .refreshable { await reload() }
        .navigationTitle(folder.name)
        .navigationBarTitleDisplayMode(.inline)
        .alert(item: $pendingDelete) { pkg in
            Alert(
                title: Text(AppLocalized("Delete this backup file?")),
                message: Text(String(
                    format: AppLocalized("“%1$@” (%2$@) will be permanently deleted from this folder. There is no trash to recover it from, and any data only in this backup will be lost. This cannot be undone."),
                    pkg.url.lastPathComponent,
                    ByteCountFormatter.string(fromByteCount: pkg.size, countStyle: .file))),
                primaryButton: .destructive(Text(AppLocalized("Delete Backup"))) {
                    Task { await delete(pkg) }
                },
                secondaryButton: .cancel(Text(AppLocalized("Cancel")))
            )
        }
        .task { await reload() }
    }

    /// Through `MountedFolderCoordinator.remove`, like the destination detail screen: the file may sit
    /// under a FileProvider mount where an uncoordinated delete fails or races, and `remove` enforces the
    /// mount's writability.
    private func delete(_ pkg: BackupDestinations.FoundPackage) async {
        errorText = nil
        do {
            let url = pkg.url
            try await Task.detached(priority: .utility) {
                try MountedFolderCoordinator.remove(at: url)
            }.value
        } catch {
            errorText = error.localizedDescription
        }
        await reload()
    }

    private func reload() async {
        loading = true
        let id = folder.id
        let found = await Task.detached(priority: .userInitiated) {
            BackupDestinations.listPackages(folderId: id)
        }.value
        packages = found
        loading = false
    }
}

private extension PsycheSettingsNovaSection {
    init(@ViewBuilder content: @escaping () -> Content, header: () -> LocalizedStringKey) {
        self.init(header(), content: content)
    }
}
