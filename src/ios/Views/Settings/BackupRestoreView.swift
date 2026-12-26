import SwiftUI
import UniformTypeIdentifiers

private let logger = AppLogger(category: "Backup")

/// User-facing restore flow (docs/backup-restore-design.md §8.1).
///
/// Follows the documented order exactly: pick a package → read its manifest and
/// show a summary → choose categories → passphrase if encrypted → confirm →
/// import → report.
///
/// Only **Merge** is offered. Replace / Skip-existing are stage 5, and shipping
/// a mode picker with one option would imply choices that don't exist. What the
/// mode does is stated in the UI rather than left for the user to infer — the
/// task flagged the risk that "restore" reads as "overwrite", and Merge is the
/// opposite: nothing local is deleted, and a newer local copy wins.
struct BackupRestoreView: View {
    /// Optional package to open immediately — set when the flow is entered by
    /// opening a `.psychebak` file from Files rather than from this screen.
    var initialPackageURL: URL?
    /// True when hosted inside `BackupAndRestoreView`, which owns the title.
    var embedded = false

    @State private var packageURL: URL?
    /// A copy we own. A URL from the document picker is security-scoped and
    /// only valid inside a start/stopAccessing pair, so the file is copied into
    /// tmp/ once and everything afterwards reads from that copy.
    @State private var localCopyURL: URL?
    @State private var manifest: BackupManifest?
    @State private var selected: Set<BackupCategory> = []
    @State private var passphrase = ""

    @State private var showPicker = false
    /// Adding / browsing a server this device has not saved yet.
    @State private var showServerPicker = false
    /// Saved server destinations, mirrored for redraw — a server added through
    /// the sheet has to appear in the destinations list without leaving here.
    @State private var remotes: [RcloneRemoteStore.Remote] = []
    /// True between picking a package and its manifest being read. Drives the
    /// "Opening backup…" row; without it a slow share looks like a dead tap.
    @State private var isInspecting = false
    /// [T-restore-inspect-cancel] Rotating detail under "Opening backup…".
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
                // Chosen package FIRST. Everything below is about finding one;
                // once found, what it is and the button that acts on it are
                // what the user came for, and burying them under the pickers
                // meant scrolling past the whole browse UI to reach Restore.
                if let manifest {
                    selectedPackageSection(manifest)
                    categorySection(manifest)
                    if manifest.encryption != nil { passphraseSection }
                    actionSection
                    // [T-restore-hide-pickers] Nothing else. Once a package is
                    // chosen the screen is about THAT package, and leaving the
                    // destination list and "Other Sources" below it invited a
                    // second pick that would silently replace the first — and
                    // pushed Start Restore up into the middle of the screen
                    // with browse UI underneath. The way back is the card's own
                    // "Choose a Different Backup", which is where someone who
                    // has changed their mind will look.
                } else if isInspecting {
                    // Also alone: an open in progress owns the screen, and its
                    // Cancel is the way out.
                    inspectingSection
                } else {
                    destinationsSection
                    otherSourcesSection
                }
            } else if let report {
                reportSection(report)
            }

            if let errorText {
                Text(errorText)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .settingsNovaFooter()
            }
        }
        .scrollDismissesKeyboard(.immediately)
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
            .psycheSettingsScope()
            // A server added inside the sheet becomes a destination; pick it
            // up on dismiss so it appears in the list above straight away
            // rather than only after leaving and re-entering the screen.
            .onDisappear { remotes = RcloneRemoteStore.remotes }
        }
        // [T-restore-confirm-alert] An alert, not a confirmationDialog. On
        // iOS 26 a confirmation dialog presents as a POPOVER anchored to its
        // source view, which here is the whole restore screen, so the question
        // floated as a speech bubble over the middle of the category list,
        // pointing at an unrelated row. A centred alert is the right shape for
        // a single yes/no about the whole operation.
        .alert("Restore this backup?", isPresented: $showConfirm) {
            Button("Restore") { Task { await runImport() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Items from the backup are merged into your existing data. Nothing is deleted. If a file already exists at the same path, the local file is kept.")
        }
        .onAppear {
            remotes = RcloneRemoteStore.remotes
            if let initialPackageURL, packageURL == nil { load(initialPackageURL) }
        }
    }

    // MARK: - Sections

    /// The destinations this device already backs up to, listed directly.
    ///
    /// [T-restore-destinations-first] This screen used to open on nothing but
    /// two "Choose…" buttons: the destinations the user had already configured
    /// on the Backup tab were reachable only by opening a picker that then
    /// listed them. But those destinations ARE the answer in the common case —
    /// the backup being restored is almost always one this device (or its
    /// predecessor) wrote to a folder or server the user set up. So they are
    /// shown up front, one row each, and tapping one browses its packages.
    ///
    /// Folders and servers are deliberately in ONE list rather than split by
    /// mechanism. To the user they are both "the place my backups go"; which
    /// of them happens to be a Files bookmark and which an rclone remote is an
    /// implementation detail, and grouping by it would make the screen read as
    /// two half-empty lists.
    @ViewBuilder
    private var destinationsSection: some View {
        let folders = BackupDestinations.selectedFolders
        if !folders.isEmpty || !remotes.isEmpty {
            PsycheSettingsNovaSection("Backup Destinations") {
                ForEach(folders) { folder in
                    if folder.id != folders.first?.id { PsycheSettingsNovaDivider() }
                    NavigationLink {
                        FolderPackageListView(folder: folder, onPicked: load)
                            .psycheSettingsScope()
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
                            .psycheSettingsScope()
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

    /// Everywhere else a package might be, including destinations this device
    /// has never seen.
    ///
    /// Separate from the list above because the two answer different
    /// questions: that one is "which of my places", this one is "somewhere
    /// else". The audience here is a NEW device — nothing configured, backups
    /// sitting on a NAS it has never connected to — so "Browse Other
    /// Servers…" leads to a sheet that can add one, and anything added there
    /// becomes a destination and moves up into the list above.
    private var otherSourcesSection: some View {
        PsycheSettingsNovaSection("Other Sources") {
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
    ///
    /// Without it, tapping a package on a slow share left the screen looking
    /// unchanged for several seconds — the summary simply had not appeared
    /// yet — which reads as a tap that did nothing.
    /// Shown while the picked package is being opened and its manifest read.
    ///
    /// [T-restore-inspect-cancel] Opening a multi-GB package means unzipping
    /// it, which can run for a long time with nothing to show — a single
    /// static "Opening backup…" reads as a hung screen. Two additions:
    ///
    ///  - a rotating detail line, in a smaller face beneath the title, naming
    ///    the stage the open is actually at;
    ///  - a Cancel, because until now the only way out of a slow open was to
    ///    kill the app, and doing that leaves the scratch copy behind.
    private var inspectingSection: some View {
        PsycheSettingsNovaSection {
            HStack(spacing: 12) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Opening backup…")
                        .foregroundStyle(.secondary)
                    // Deliberately smaller and dimmer than the title: it is
                    // reassurance that work is happening, not information the
                    // user has to read.
                    Text(inspectStage)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        // The stage text changes underneath a fixed layout, so
                        // the row must not resize as the wording changes.
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: inspectStage)
                }
                Spacer(minLength: 8)
                Button {
                    cancelInspect()
                } label: {
                    Text("Cancel")
                }
                .buttonStyle(PsycheSecondaryActionStyle())
                .controlSize(.small)
                .layoutPriority(1)
            }
            .settingsNovaControlRow()
        }
    }

    /// [T-restore-destinations-first] The chosen package, at the very top:
    /// what it is, how big, and how much is in it.
    ///
    /// The per-category breakdown below this is the detail; this is the
    /// answer to "is this the right file?", which is the question a user has
    /// immediately after picking one — especially when several packages in a
    /// folder differ only by date.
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
            // The data cut-off, when the package records one. Distinct from
            // "Created": anything changed after this instant is deliberately
            // not in the package, and the user should see that before
            // deciding this is the backup they want.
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
                // The package was made with file contents switched off, so it
                // can restore conversations but none of their attachments.
                // Saying "size limit" here would be misleading — nothing was
                // too big, the user chose to leave files out.
                PsycheSettingsNovaDivider()
                LabeledContent("File contents",
                               value: "Not included (\(m.limits.skippedFiles) file(s) listed)")
                    .settingsNovaControlRow()
            } else if let limits = m.limits.maxFileBytes, limits > 0 {
                // §3.4 — the package is known-incomplete, and the user should
                // learn that here rather than after restoring.
                PsycheSettingsNovaDivider()
                LabeledContent("Excluded (size limit)",
                               value: "\(m.limits.skippedFiles) file(s)")
                    .settingsNovaControlRow()
            }

            // Escape hatch, kept with the thing it replaces rather than in the
            // pickers below: having chosen the wrong package, "choose another"
            // is the next action, and it should be where the user is looking.
            PsycheSettingsNovaDivider()
            PsycheSettingsNovaActionRow("Choose a Different Backup", systemImage: nil) {
                clearSelection()
            }
            .disabled(isWorking)
        }
    }

    /// One line of totals for the package: size, then what is in it.
    ///
    /// Summed from the manifest's per-category stats rather than measured off
    /// the file, so it describes the CONTENT (what would be restored) and not
    /// the archive's compressed size on disk — the number the user is trying
    /// to sanity-check is "does this look like my data".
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

    /// [T-restore-inspect-cancel] Stage wording for the open. Not measured
    /// progress — `inspect` unzips in one synchronous call and reports nothing
    /// — so these describe what it is doing rather than how far along it is,
    /// and the last one is held once reached instead of looping back to the
    /// start, which would suggest the work had restarted.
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

    /// [T-restore-reset-state] The ONE place selection state is torn down, so
    /// Cancel and "Choose a Different Backup" cannot clear different subsets
    /// and leave the screen wedged.
    ///
    /// Every field set while a package is selected is cleared here, including
    /// `isInspecting` and `report`: leaving `isInspecting` true would keep the
    /// spinner row on screen with no task behind it, and a stale `report`
    /// would hide the pickers entirely — both states the user cannot get out
    /// of without leaving the screen.
    private func resetSelection() {
        // Cancel first: a running open would otherwise finish and write its
        // manifest into the state we are about to clear, re-selecting a
        // package the user just dismissed.
        inspectTask?.cancel()
        inspectTask = nil

        // The local copy is ours and can be gigabytes; leaving it in tmp/ for
        // iOS to purge "eventually" is how the sweeper's whole class of bug
        // starts. BackupExportJournal.sweep() would catch it on next launch,
        // but there is no reason to wait.
        if let localCopyURL { try? FileManager.default.removeItem(at: localCopyURL) }
        // Remove the enclosing scratch directory too when the copy came from a
        // server download, for the same reason as `discardScratch`.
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
        PsycheSettingsNovaSection("Restore", footer: "Existing files at the same path are kept on this device. Nothing is deleted.") {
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
                .settingsSwitchTint()
                .settingsNovaControlRow()
            }
        }
    }

    private var passphraseSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
            // [T-restore-lock-passphrase] A focused field raised the keyboard
            // over the progress line while the passphrase was in use.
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
                // [T-restore-lock-passphrase] Put the keyboard away before the
                // confirmation, so it is not left up for the whole restore.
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

    /// [T-restore-result-severity] The "warning, not failure" row style.
    ///
    /// The ⚠️ is an `Image`, deliberately NOT a character inside the string:
    /// each of these lines is a localized key with 17-18 translations, and
    /// prefixing the key would orphan every one of them and drop all locales
    /// back to English. Taking a `Text` (not a `String`) keeps the call site's
    /// literal a `LocalizedStringKey`.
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
                // "Skipped" is the expected outcome for anything already present,
                // so it is labelled as such rather than looking like a failure.
                PsycheSettingsNovaDivider()
                LabeledContent("Already up to date", value: "\(r.totalSkipped)")
                    .settingsNovaControlRow()
                if r.totalUnreadable > 0 {
                    PsycheSettingsNovaDivider()
                    LabeledContent("Unreadable", value: "\(r.totalUnreadable)")
                        .settingsNovaControlRow()
                }
                let unavailable = r.categories.reduce(0) { $0 + $1.unavailableModels }
                if unavailable > 0 {
                    PsycheSettingsNovaDivider()
                    LabeledContent("Unavailable model selections", value: "\(unavailable)")
                        .settingsNovaControlRow()
                    restoreNotice(Text("Model selections were kept. Configure the original provider or choose another model in the Bot or chat settings."))
                }
                let credsRestored = r.categories.reduce(0) { $0 + $1.credentialsRestored }
                if credsRestored > 0 {
                    PsycheSettingsNovaDivider()
                    LabeledContent("API keys restored", value: "\(credsRestored)")
                        .settingsNovaControlRow()
                }
                // [T-restore-result-severity] Two tiers, told apart by colour AND
                // icon so the difference survives for colour-blind users:
                //   • red, no icon  — the category's restore actually FAILED;
                //   • orange + ⚠️   — the restore succeeded, but some files were
                //     not in the package to begin with.
                // Every "not in the package" line used to be red or grey, and red
                // read as a crash or corruption to users whose restore had in fact
                // gone fine.
                ForEach(r.categories, id: \.category) { c in
                    if let failed = c.failed {
                        PsycheSettingsNovaDivider()
                        Text("\(displayNameRaw(c.category)): \(failed)")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .settingsNovaControlRow()
                    } else {
                        // Was `.secondary`, which made a real gap look like fine print.
                        if c.sizeSkippedInPackage > 0 {
                            restoreNotice(Text("\(displayNameRaw(c.category)): \(c.sizeSkippedInPackage) file(s) weren't in the backup (size limit)"))
                        }
                        // [review S9] Different remedy from the size cap, so it gets
                        // its own line rather than being folded into "skipped":
                        // these files exist, they just weren't on the device that
                        // made the backup.
                        if c.notDownloadedInPackage > 0 {
                            restoreNotice(Text("\(displayNameRaw(c.category)): \(c.notDownloadedInPackage) file(s) weren't in the backup (not downloaded from iCloud on the source device)"))
                        }
                        // [review S7] The package's own index referenced content it
                        // did not contain (the export is not a snapshot, so a file
                        // written between the index pass and the blob copy can be
                        // listed but not stored). Still always surfaced — that is
                        // what S7 fixed, since it used to be swallowed as a clean
                        // success — but as a warning, not a failure, per product
                        // decision: the restore itself worked, and the old
                        // "— the backup is incomplete" wording in red read as
                        // corruption. Note this is a genuine gap in THAT backup,
                        // not a policy skip: tombstones (size cap, not downloaded,
                        // unreadable) are filtered out before this is counted.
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
                        // Credentials now always travel with Providers, so this is
                        // the normal outcome rather than a bonus.
                        Text("API keys were restored for \(prov.credentialsRestored) provider(s) along with their settings. Existing keys on this device were kept. OAuth logins may still need to be renewed if their tokens have expired.")
                    } else if prov.credentialsKept > 0 {
                        // [T-backup-credentials-message-inverted] Nothing was
                        // WRITTEN, but only because every key in the package is
                        // already on this device — `credentialsRestored` counts
                        // keys actually written (BackupSecretsImporter increments
                        // it only `if wrote`), while an existing key increments
                        // `providersSkippedExisting` instead.
                        //
                        // This is the normal outcome when restoring onto the device
                        // that made the backup, and it used to fall into the branch
                        // below — telling the user "this backup was created without
                        // API keys… enter each API key again" on a fully
                        // credentialed device, which is exactly backwards.
                        // `credentialsKept` was already being computed for this and
                        // simply never read by any view.
                        Text("Your existing API keys were kept — the backup's keys matched credentials already on this device, so nothing needed to be overwritten.")
                    } else {
                        // Reachable for OLDER packages: exports used to offer a
                        // credential-free "share copy", and those must keep
                        // restoring. Says why nothing arrived instead of implying
                        // the restore misbehaved.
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

        // Copy out of the security scope before doing anything else: the
        // picker's URL is only usable inside start/stopAccessing, and the
        // import runs async on another actor well after that window.
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("restore-\(UUID().uuidString).\(BackupFormat.fileExtension)")
        do {
            try? FileManager.default.removeItem(at: dest)
            // A package sitting in a mounted folder needs the coordinated read
            // path, not a bare copyItem: on a NAS or a cloud provider the file
            // may still be a placeholder, and MountedFolderCoordinator.copy
            // both materialises it (ensureDownloaded) and coordinates with the
            // owning FileProvider. A plain copy would either fail or produce a
            // truncated package — the second being far worse, since it would
            // surface later as a corrupt archive.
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

        // [T-restore-download-scratch-leak] A package downloaded from a server
        // was already written into our own tmp scratch, so the copy above just
        // made a SECOND full-size copy and left the first sitting there —
        // briefly needing twice the free space for a package that can be
        // several GB. The scratch directory is ours and the copy now supersedes
        // it, so drop it.
        if url.path.hasPrefix(FileManager.default.temporaryDirectory.path),
           url.deletingLastPathComponent().lastPathComponent.hasPrefix("server-restore-") {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }

        // [T-restore-inspect-cancel] Rotate the detail line while the open
        // runs. `inspect` unzips the whole package in one synchronous call and
        // reports nothing along the way, so these are the stages it genuinely
        // moves through rather than measured progress — worded as such
        // ("Reading…", "Expanding…") instead of implying a percentage.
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
                // The work is not interruptible mid-unzip, so a cancel that
                // lands while it runs is honoured HERE — the result is thrown
                // away rather than replacing a screen the user has left.
                if Task.isCancelled { return }
                await MainActor.run {
                    manifest = m
                    isInspecting = false
                    inspectStage = ""
                    // Default to everything the package actually contains.
                    selected = Set(m.categories.keys.compactMap(BackupCategory.init(rawValue:)))
                }
            } catch {
                if Task.isCancelled { return }
                await MainActor.run {
                    errorText = error.localizedDescription
                    // [T-restore-download-scratch-leak] DELETE it, don't just
                    // forget it. Nilling the state alone stranded the copy —
                    // which for a package that failed to open is still a
                    // full-size file — until iOS got round to purging tmp/.
                    try? FileManager.default.removeItem(at: dest)
                    localCopyURL = nil
                    // Also clear packageURL: leaving it set would show the
                    // summary's filename for a package that failed to open,
                    // and leave "Choose a Different Backup" as the only route
                    // back from a state with no manifest behind it.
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
            // [review I5] Same protection for restore — being suspended
            // part-way through writing user data is the worse of the two.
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

    /// Singular/plural for a counted noun. Kept explicit rather than using a
    /// String Catalog plural rule because these keys are added by
    /// `scripts/add_localization.py`, which writes simple key/value entries —
    /// a `.stringsdict`-style variation would have to be hand-edited into the
    /// catalog and would not survive the next scripted addition.
    private func countLabel(_ n: Int, one: @autoclosure () -> String,
                            many: @autoclosure () -> String) -> String {
        n == 1 ? one() : String(format: many(), n)
    }

    /// [T-backup-category-counts] Say what the number actually counts. Every
    /// branch below falls back to the generic "items" line when the package
    /// predates the field it needs, so an old backup still renders sensibly.
    private func detailText(_ c: BackupCategory, _ stat: BackupManifest.CategoryStat) -> String {
        let size = ByteCountFormatter.string(fromByteCount: stat.bytes, countStyle: .file)
        switch c {
        case .chats:
            // [T-restore-progress-localized] Counted through countLabel like
            // every other category; this line was a bare English literal.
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
///
/// [T-restore-destinations-first] The counterpart of `ServerPackageListView`
/// for folder destinations, so both kinds of destination behave the same way:
/// tap the destination, see its backups, tap one to select it. Previously
/// folders had no per-destination view at all — one sheet listed the packages
/// from EVERY selected folder together, with the folder name relegated to a
/// subtitle, which is the wrong shape once destinations are the top-level
/// thing the user picks from.
struct FolderPackageListView: View {
    let folder: MountedFolderEntry
    var onPicked: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var packages: [BackupDestinations.FoundPackage] = []
    @State private var loading = true
    /// [T-restore-list-swipe-delete] Package awaiting delete confirmation —
    /// the item itself, so the alert names it and a reload cannot retarget it.
    @State private var pendingDelete: BackupDestinations.FoundPackage?
    @State private var errorText: String?

    var body: some View {
        List {
            // [T-restore-breadcrumb] No breadcrumb here, unlike the server
            // browser: a folder destination is a single bookmarked directory
            // with no descent, so there is no path to walk and nothing for an
            // Up control to do. The filter is stated in the footer instead of
            // a header Section, which gave chrome the same inset-card shape as
            // the content.
            Section {
                if loading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Looking for backups…").foregroundStyle(.secondary)
                    }
                    .settingsNovaListCardRow()
                } else if packages.isEmpty {
                    // Distinguishes "nothing there" from "couldn't reach it" — an
                    // offline share contributes no rows, and the user needs to
                    // know that is a connectivity problem, not an empty NAS.
                    // Hand-rolled rather than ContentUnavailableView: the
                    // deployment target is iOS 16 and that is iOS 17+.
                    VStack(spacing: 10) {
                        PsycheIconView(systemName: "externaldrive.badge.questionmark", size: PsycheIconMetrics.emptyState)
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
                        // Pop back to the restore screen: the summary it is about
                        // to show is up there, and leaving the user on a list they
                        // have finished with would hide the result of their tap.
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
                    // [T-restore-list-swipe-delete] Same gesture and safeguards as
                    // the destination detail screen: reveal, then a named
                    // confirmation; no full swipe, since the file is really gone.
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
                        .foregroundStyle(PsycheColors.statusErrorText)
                        .settingsSectionFooter()
                }
            } footer: {
                if !packages.isEmpty {
                    Text("Showing .psychebak files in this folder.")
                        .settingsSectionFooter()
                }
            }
            .listSectionSeparator(.hidden)
        }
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

    /// Through `MountedFolderCoordinator.remove`, like the destination detail
    /// screen: the file may sit under a FileProvider mount where an
    /// uncoordinated delete fails or races, and `remove` enforces the mount's
    /// writability. Re-lists afterwards so the rows reflect the folder.
    private func delete(_ pkg: BackupDestinations.FoundPackage) async {
        errorText = nil
        do {
            let url = pkg.url
            try await Task.detached(priority: .utility) {
                try MountedFolderCoordinator.remove(at: url)
            }.value
        } catch {
            // Surfaced, not swallowed: dropping the row on a failed delete
            // would claim the file is gone while it is still there.
            errorText = error.localizedDescription
        }
        await reload()
    }

    private func reload() async {
        loading = true
        // Enumerating a mounted share can block on I/O (it may be a NAS that
        // has to be woken), so it is kept off the main actor — the same reason
        // the server list detaches its rclone calls.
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
