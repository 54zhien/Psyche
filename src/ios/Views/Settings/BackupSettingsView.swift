import SwiftUI

private let logger = AppLogger(category: "Backup")

/// Minimal user-facing entry point for creating a backup package
/// (docs/backup-restore-design.md §6.2 path 1).
///
/// Pick categories, optionally set a passphrase, export, then hand the package
/// to the share sheet / "Save to Files". Restore lives in `BackupRestoreView`,
/// linked from here.
struct BackupSettingsView: View {
    /// True when hosted inside `BackupAndRestoreView`, which owns the
    /// navigation title. Without this the child would overwrite the
    /// container's "Backup & Restore" with its own "Backup".
    var embedded = false

    @State private var selected: Set<BackupCategory> = Set(BackupCategory.backupable)
    /// The Include toggles are styled like the iCloud settings rows, and rows
    /// that look like settings are expected to SURVIVE leaving the screen —
    /// a fresh launch used to silently reset a trimmed selection back to
    /// everything, so the next backup was much bigger than the user chose.
    /// Stored as raw values joined by comma; unknown values from a future
    /// build are dropped on load.
    @AppStorage("backup.selectedCategories") private var selectedStore: String = ""
    @State private var passphrase = ""
    @State private var confirmPassphrase = ""

    /// §3.4 per-file cap, in MB. Persisted so the choice survives leaving the
    /// screen — it is a preference, not a per-run decision.
    ///
    /// Default 100 MB rather than §3.4's "unlimited": an unlimited backup of a
    /// chat history with large attachments can run to many GB, which is slow to
    /// produce and awkward to move around. A file over the cap is NOT silently
    /// dropped — it leaves a tombstone the restore surfaces — so the trade-off
    /// is visible rather than lossy-and-quiet.
    @AppStorage("backup.maxFileSizeMB") private var maxFileSizeMB: Int = 100

    /// Sentinel for "no cap" (§3.4's `maxFileBytes == nil`).
    static let unlimitedTag = 0

    /// Sentinel for "skip file contents entirely" — messages and metadata only.
    ///
    /// Negative rather than 0 because 0 already means unlimited, and the stored
    /// value is a plain MB Int in AppStorage that predates this option.
    ///
    /// Maps to `maxFileBytes = 0`, so it rides the EXISTING cap logic rather
    /// than adding a second way to skip a file: every file is over the cap, so
    /// each one is counted and gets a §3.4 tombstone. That matters — the
    /// package still records which files existed, so a restore reports them as
    /// deliberately excluded instead of silently missing.
    static let noFilesTag = -1

    /// [T-backup-credentials-without-encryption] Categories whose export puts
    /// real credentials in the package, and therefore the ones whose selection
    /// makes the unencrypted warning worth showing.
    ///
    /// `.mcpServers` belongs here for a reason that is easy to miss:
    /// `mcp_servers.json` is copied verbatim, so any custom header the user
    /// authored — an `Authorization: Bearer …` among them — travels in the
    /// clear whether or not `.providers` was selected.
    static let credentialCarryingCategories: Set<BackupCategory> = [
        .providers, .environmentVariables, .mcpServers,
    ]

    /// Whether to encrypt. Defaults OFF, so the common case — back up, keep the
    /// file — takes no passphrase and nothing to forget.
    ///
    /// The trade-off is stated rather than hidden: with encryption off the
    /// package carries no credentials (secrets.json is base64, an encoding, not
    /// protection), and the footer says so whenever Providers is selected. A
    /// user who wants their API keys to travel turns this on.
    @AppStorage("backup.encrypt") private var encryptBackup: Bool = false

    @State private var isExporting = false
    @State private var statusText = ""
    @State private var errorText: String?
    @State private var result: BackupExporter.Summary?
    @State private var shareURL: URL?
    /// True when the local package was deleted after every destination
    /// received a verified copy — the result section changes shape.
    @State private var localCopyRemoved = false
    @State private var showShare = false
    @State private var showSaveToFiles = false

    /// §6.2 path 2 — mounted folders this backup is also delivered into.
    /// Mirrored into @State so toggling redraws; the source of truth stays in
    /// `BackupDestinations` (UserDefaults).
    @State private var destinationIds: [UUID] = []
    /// Per-destination outcome of the last export.
    @State private var deliveryResults: [BackupDestinations.DeliveryResult] = []
    /// Set when a just-picked destination fails its writability probe.
    @State private var destinationWarning: String?
    @State private var showAddDestination = false
    @ObservedObject private var history = BackupHistory.shared
    @ObservedObject private var runController = BackupRunController.shared
    @ObservedObject private var transfer = BackupTransferStatus.shared
    /// [T-ios-backup-transient-success] True once this view instance has shown
    /// the current finished transfer to the user.
    ///
    /// `onAppear` also fires when returning from a pushed detail (history
    /// record, destination), and clearing the card then would delete it mid-
    /// visit — the user taps a row, comes back, and the result they were
    /// reading is gone. Set when the rows are first displayed here, so the
    /// clear on a LATER visit (fresh view instance, flag back to false) still
    /// happens while a same-visit return is left alone.
    @State private var didPresentFinishedTransfer = false
    /// Configured rclone remotes, mirrored for redraw.
    @State private var remotes: [RcloneRemoteStore.Remote] = []
    /// [T-backup-device-name-setting] Working copy of the user's device name.
    ///
    /// Held in @State and committed on change rather than bound straight to
    /// `DeviceIdentity.customName`: the field must be able to be empty WHILE
    /// being edited (the user clears it to retype), and writing an empty
    /// string through immediately would clear the override and make the
    /// placeholder jump to the automatic name mid-keystroke.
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
            // [T-ios-backup-transient-success] Clear a previous run's finished
            // transfer rows on the way IN, not on the way out.
            //
            // `BackupTransferStatus` is a process-wide singleton and nothing
            // ever called `reset()`, so a successful run's 100% / size /
            // duration card stayed on screen for the life of the app — every
            // later visit to Backup opened onto a stale result. Clearing here
            // means the card is fully visible for as long as the user is
            // watching the backup finish (this view does not re-appear while
            // they sit on it), and simply is not there next time they come
            // back. The same facts remain in Backup History.
            //
            // Why not `onDisappear`: this screen is inside a
            // UIKit-backed NavigationView, so pushing a history record or a
            // destination detail fires `onDisappear` on it too — clearing
            // there would yank the card out from under a user who just tapped
            // into the run they were reading about, and it would be gone when
            // they came back. `onAppear` fires in that return case as well,
            // but by then the visit that produced the result has ended, which
            // is exactly when the card has stopped being useful.
            //
            // Guarded so this only ever drops a SETTLED, SUCCESSFUL transfer:
            // a run in flight, and any run with a failed destination, are left
            // untouched (see clearIfSettledAndSuccessful).
            //
            // `didPresentFinishedTransfer` keeps a same-visit return from a
            // pushed detail from counting as "next time" — see its declaration.
            if !didPresentFinishedTransfer {
                transfer.clearIfSettledAndSuccessful()
            }
            // Any rows still standing after the clear above belong to THIS
            // visit from here on: either a live run, or a finished one that
            // was deliberately kept (a failure). Marking them presented is
            // what makes a return from a pushed detail leave them alone.
            if !transfer.destinations.isEmpty { didPresentFinishedTransfer = true }
            loadSelectedCategories()
            destinationIds = BackupDestinations.selectedIds
            remotes = RcloneRemoteStore.remotes
            // rclone's config is in-memory only, so it must be rebuilt each
            // time this screen appears (and after a relaunch).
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
        // [review S14] The `pendingPackage` sheet used to live here. It is now
        // mounted at the WindowGroup root (PsycheApp.swift) so opening a
        // .psychebak from Files works from ANY screen — this view is the one
        // place the user is least likely to already be standing when they
        // migrate to a new device.
    }

    private var includeSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheSettingsNovaSection("Include") {
                ForEach(BackupCategory.backupable, id: \.self) { category in
                    if category != BackupCategory.backupable.first { PsycheSettingsNovaDivider(leadingInset: 18) }
                    Toggle(isOn: binding(for: category)) {
                        Text(displayName(category))
                    }
                    .tint(PsycheColors.toggleOn)
                    .settingsNovaControlRow()
                }

                // §3.4's cap, surfaced. Only meaningful when a category that
                // actually carries files is selected — with only DB-backed
                // categories on, nothing would ever hit it.
                if selected.contains(where: \.carriesFileTree) {
                    PsycheSettingsNovaDivider(leadingInset: 18)
                    // Ordered smallest to largest, with "no files at all" at
                    // the top as the extreme of the same axis.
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
            // The cap's consequence is stated, because §3.4's whole point is
            // that a skipped file leaves a tombstone rather than silently
            // vanishing — the user should know that before it happens, not
            // discover it at restore time.
            Group {
                if selected.contains(where: \.carriesFileTree),
                   maxFileSizeMB == Self.noFilesTag {
                    // Worth stating plainly: this is the one setting that makes
                    // the backup unable to restore a conversation's files at
                    // all, so it should not read like just another size.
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
        // Encryption is a CHOICE; the passphrase only appears once it's on.
        //
        // The constraint that actually exists is narrower than "always
        // encrypt": credentials must never ship in the clear, because
        // secrets.json is base64 — an encoding, not protection. So
        // encryption is optional, and turning it OFF drops credentials from
        // the package rather than exposing them. The exporter enforces the
        // same rule independently (it refuses credentials without a
        // passphrase), so this is the UI expressing a real invariant, not
        // inventing one.
        VStack(alignment: .leading, spacing: PsycheSpacing.sm) {
            PsycheSettingsNovaSection("Encryption") {
                Toggle("Encrypt Backup", isOn: $encryptBackup.animation(reduceMotion ? nil : .default))
                    .tint(PsycheColors.toggleOn)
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
                    // Both halves are load-bearing: what the passphrase covers,
                    // and that losing it is final. A user who doesn't
                    // understand the second can lose everything.
                    Text("This passphrase encrypts the entire backup, including chats, files, and credentials. There is no way to recover a forgotten passphrase — the backup cannot be opened without it.")
                } else if selected.contains(where: Self.credentialCarryingCategories.contains) {
                    // [T-backup-credentials-without-encryption] This used to
                    // read "API keys are left out", which was the old
                    // behaviour. Now they are IN, so the footer has to say the
                    // opposite — and say it as a warning, because the risk has
                    // moved from "my backup is useless" to "my keys are
                    // readable by anyone holding this file".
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

            // A disabled button with no explanation is a dead end — say
            // which requirement is unmet rather than leaving the user to
            // guess why nothing happens when they tap.
            if !isExporting {
                if !hasDestination {
                    // First, because it is the requirement a new user is
                    // most likely to be missing — the categories arrive
                    // already selected.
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
                PsycheSettingsNovaDivider(leadingInset: 18)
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
                    PsycheSettingsNovaDivider(leadingInset: 18)
                    // §3.4: a size-capped export has gaps, and the user is
                    // told here rather than discovering it at restore time.
                    // "too large" would be wrong when files were left out
                    // on purpose — nothing exceeded anything.
                    LabeledContent(maxFileSizeMB == Self.noFilesTag
                                   ? "Files not included"
                                   : "Excluded (too large)",
                                   value: "\(result.skippedFiles) file(s)")
                        .settingsNovaControlRow()
                }
                // [T-backup-share-when-undelivered] Offer Share / Save only
                // when the user still has to move the package themselves.
                //
                // Two conditions, and both matter:
                //
                //  * `shareURL != nil` — the local file must still exist.
                //    It is deleted once every destination reports a
                //    VERIFIED copy, and a button that opens a share sheet
                //    on a missing file is worse than no button.
                //
                //  * `deliveryResults.isEmpty` — nothing carried it away.
                //    This is the half that was missing. A run WITH
                //    destinations that partially failed keeps its local
                //    copy, so the old `shareURL != nil` test showed both
                //    buttons — exactly the "已经选了备份位置，这两个按钮
                //    不该出现" the report describes. Reading the results
                //    rather than `hasDestination` is deliberate: what
                //    matters is whether THIS run had somewhere to go, not
                //    whether a destination happens to be configured now.
                //
                // A failed delivery is not left without an exit: the
                // per-destination rows below name what went wrong, and the
                // footer states the local copy was kept, so the package is
                // still reachable from Files (Psyche ▸ Backups).
                if shareURL != nil, deliveryResults.isEmpty {
                    PsycheSettingsNovaDivider(leadingInset: 18)
                    PsycheSettingsNovaActionRow("Share…", systemImage: nil) {
                        showShare = true
                    }
                    PsycheSettingsNovaDivider(leadingInset: 18)
                    PsycheSettingsNovaActionRow("Save to Files…", systemImage: nil) {
                        showSaveToFiles = true
                    }
                }

                // Per-destination outcome. Reported individually rather
                // than as one combined status: "2 of 3 saved" is only
                // actionable if the user can see WHICH one failed.
                ForEach(deliveryResults) { r in
                    PsycheSettingsNovaDivider(leadingInset: 18)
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
                    // The local copy is stated explicitly so a user whose
                    // NAS was offline can see the backup still exists.
                    Text("Saved in Psyche ▸ Backups, and copied to \(ok) of \(deliveryResults.count) selected folder(s).")
                }
            }
            .settingsNovaFooter()
        }
    }

    // MARK: - Validation

    /// A passphrase is now unconditionally required.
    ///
    /// §3.3 made it conditional on credentials being included; credentials are
    /// no longer optional, so the condition collapsed. The exporter enforces
    /// this too — this only stops the user reaching a button that would fail.
    /// Whether anywhere outside this app's sandbox has been configured to
    /// receive the backup.
    ///
    /// Deliberately "configured", not "enabled": a user who toggles their only
    /// destination off for one run is making a temporary choice about that
    /// run, and disabling the whole screen underneath them would be a
    /// surprise. Having none at all is the state that makes a backup
    /// pointless, and that is what this gates.
    private var hasDestination: Bool {
        !remotes.isEmpty || !BackupDestinations.eligibleFolders.isEmpty
    }

    private var passphraseValid: Bool {
        // A passphrase is required ONLY when encryption is on. With it off the
        // package simply ships without credentials, which is a legitimate
        // choice — blocking it made "Start Backup" permanently un-tappable for
        // anyone who left encryption off (the default).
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

    /// Restore the persisted Include selection. An empty store means the user
    /// never changed anything — keep the all-on default.
    func loadSelectedCategories() {
        guard !selectedStore.isEmpty else { return }
        let stored = Set(selectedStore.split(separator: ",")
            .compactMap { BackupCategory(rawValue: String($0)) })
        // Categories that exist on this build but aren't in the stored string
        // stay OFF only if the user turned them off; a brand-new category
        // (added in an upgrade) defaults ON by not being representable in the
        // old string — but we can't tell those apart, so prefer the user's
        // explicit selection as saved.
        if !stored.isEmpty { selected = stored }
    }

    /// Backup runs, newest first — the live one plus the past month.
    ///
    /// Sits under the button because that is where the user's attention already
    /// is after tapping it. Before this, a finished run's per-destination
    /// results lived in view state and vanished on dismissal, so "did last
    /// night's backup reach the NAS?" had no answer.
    /// Per-destination upload progress, and the cleanup outcome afterwards.
    ///
    /// Sending the package is usually the longest part of a backup and used to
    /// report nothing at all — the screen said "Copying to destinations…" for
    /// the whole transfer, so a slow link and a stalled one looked identical.
    @ViewBuilder
    private var transferRows: some View {
        // Reading `tick` here is what subscribes this section to the
        // once-a-second redraw; the clock-derived figures below would
        // otherwise only move when the byte counter did.
        let _ = transfer.tick
        ForEach(transfer.destinations) { d in
            PsycheSettingsNovaDivider(leadingInset: 18)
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
                // Bytes / rate / elapsed / remaining — the four numbers that
                // together answer "is this working, and how long more?".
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
            PsycheSettingsNovaDivider(leadingInset: 18)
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

    /// Whether this record is the interrupted run whose staging is still on
    /// disk, and so can actually be continued.
    ///
    /// There is at most one such run — the journal keeps a single marker — so
    /// this matches on `backupId` rather than offering Resume on every failed
    /// record. A run that failed for any other reason has nothing to resume,
    /// and a Resume that quietly started a fresh backup would be a lie.
    ///
    /// Not shown while a backup is running: starting a second one is refused,
    /// and offering the action anyway invites a tap that does nothing.
    private func isResumable(_ r: BackupHistory.Record) -> Bool {
        guard !runController.isRunning, r.status == .failed,
              !r.backupId.isEmpty,
              let marker = BackupExportJournal.interrupted(),
              marker.backupId == r.backupId
        else { return false }
        return FileManager.default.fileExists(
            atPath: BackupExportJournal.stagingRoot(backupId: marker.backupId).path)
    }

    /// [T-backup-device-name-setting] Lets the user name this device, which is
    /// what the backup filename leads with and what the iCloud sync device
    /// list shows.
    ///
    /// This is not cosmetic. Since iOS 16 `UIDevice.current.name` returns the
    /// MODEL ("iPhone") unless the app holds the user-assigned-device-name
    /// entitlement, so two iPhones backing up to one shared folder produce the
    /// same device token and remain indistinguishable — exactly the problem
    /// putting the device in the filename was meant to solve. Typing a name
    /// solves it without an entitlement.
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
            BackupActionButtonLabel(isRunning: runController.isRunning)
        }
        // Stop stays available even when a requirement for starting is no longer met.
        .disabled(!runController.isRunning && (selected.isEmpty || !passphraseValid || !hasDestination))
        .padding(.vertical, PsycheSpacing.xs)
    }

    private struct BackupActionButtonLabel: View {
        let isRunning: Bool

        @Environment(\.psycheThemePressed) private var isPressed

        init(isRunning: Bool) {
            self.isRunning = isRunning
        }

        var body: some View {
            HStack(spacing: PsycheSpacing.sm) {
                PsycheInlineIcon(isRunning ? "stop.fill" : "externaldrive.badge.timemachine")
                    .accessibilityHidden(true)
                Text(isRunning ? "Stop Backup" : "Start Backup")
            }
            .font(PsycheTypography.titleMedium)
            .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard - 2 * PsycheSpacing.smPlus)
            .foregroundStyle(
                isRunning
                    ? PsycheColors.statusErrorText
                    : (isPressed ? PsycheColors.interactiveSelectedLabel : PsycheColors.interactivePrimaryLabel)
            )
            .contentShape(Rectangle())
        }
    }

    private var deviceNameSection: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
            // A placeholder shows the automatic name while the override is empty.
            TextField(DeviceIdentity.automaticName, text: $deviceNameDraft)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .onSubmit { commitDeviceName() }
                // Persist edits even when the user leaves without submitting.
                .onChange(of: deviceNameDraft) { _ in commitDeviceName() }
                .settingsNovaField("Device Name")
            Text("Used to identify this device in backup filenames and in the iCloud sync device list. Leave empty to use “\(DeviceIdentity.automaticName)”.")
                .settingsNovaFooter()
        }
        .onAppear { deviceNameDraft = DeviceIdentity.customName ?? "" }
    }

    /// Persists the draft. Empty (or whitespace) clears the override and falls
    /// back to the automatic name — `DeviceIdentity.customName` trims and
    /// length-caps, so nothing unusable is stored.
    private func commitDeviceName() {
        DeviceIdentity.customName = deviceNameDraft
    }

    @ViewBuilder
    private var historySection: some View {
        if !history.records.isEmpty {
            PsycheSettingsNovaSection("Backup History", footer: "Records from the past month. Older ones are removed automatically.") {
                ForEach(history.records) { record in
                    if record.id != history.records.first?.id { PsycheSettingsNovaDivider(leadingInset: 18) }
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
                PsycheSettingsNovaDivider(leadingInset: 18)
            }
            ForEach(eligible) { folder in
                folderDestinationRow(folder)
                PsycheSettingsNovaDivider(leadingInset: 18)
            }
            if eligible.isEmpty && remotes.isEmpty {
                Text("No destinations yet — add one to back up.")
                    .foregroundStyle(PsycheColors.textSecondary)
                    .settingsNovaControlRow()
                PsycheSettingsNovaDivider(leadingInset: 18)
            }
            PsycheSettingsNovaActionRow("Add Backup Destination…", systemImage: nil) {
                showAddDestination = true
            }
            if let destinationWarning {
                PsycheSettingsNovaDivider(leadingInset: 18)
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
                .tint(PsycheColors.toggleOn)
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
                    // Probe before accepting the choice. A mount can be listed
                    // and authorised but still unwritable right now — the share
                    // is offline, or the provider dropped the scope. Finding
                    // that out here beats finding out at the end of a
                    // multi-hundred-MB export.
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

    /// - Parameter resuming: continue the interrupted run instead of starting a
    ///   new one. Only ever true from the Resume action on that run's history
    ///   row — Start Backup always means "back up the data as it is now".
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
            // nil = no cap; 0 = every file is over the cap, i.e. contents are
            // skipped and only tombstones are recorded.
            maxFileBytes: maxFileSizeMB == Self.unlimitedTag ? nil
                : maxFileSizeMB == Self.noFilesTag ? 0
                : Int64(maxFileSizeMB) * 1024 * 1024,
            // [T-backup-credentials-without-encryption] Credentials always
            // ship. They used to be tied to `encryptBackup`, so the default
            // (encryption off) produced a backup that restored providers with
            // no keys and environment variables with no values — the one thing
            // a backup exists to carry. secrets.json is still base64, i.e. an
            // encoding and not protection, so the cost of this is disclosed in
            // the encryption footer below rather than enforced by dropping the
            // user's data.
            includeCredentials: true,
            passphrase: encryptBackup && !passphrase.isEmpty ? passphrase : nil,
            allowResume: resuming)

        // Opened BEFORE the work starts, so a run that crashes mid-flight still
        // leaves a record — that is exactly the case a user needs to see.
        let runId = BackupHistory.shared.begin(
            backupId: "", categories: selected.map(\.rawValue).sorted(),
            encrypted: encryptBackup)
        // Attach the real record id to the task the caller already registered,
        // and make sure the running state clears on EVERY exit path —
        // including cancellation.
        BackupRunController.shared.attach(recordId: runId)
        // Token-guarded: a start that was REFUSED (because another backup is
        // already running) still reaches this defer, and an unguarded call
        // would tear down the state — and the keep-alive audio session — of the
        // run that is legitimately in flight.
        let token = BackupRunController.shared.currentToken
        defer { BackupRunController.shared.finished(token: token) }

        do {
            // [review I5] Hold a background assertion so switching apps
            // mid-export doesn't get the process suspended ~30s later.
            let summary = try await BackupBackgroundAssertion.run("BackupExport") {
                try await BackupExporter().export(options: options) { id in
                    // Ties this record to its staging tree, so an interrupted
                    // run can be identified and offered for Resume.
                    Task { @MainActor in
                        BackupHistory.shared.setBackupId(runId, id)
                    }
                } progressDetailed: { text, transient in
                    // `transient` is a live counter line ("120/400 · about 40s
                    // left"); the history log replaces the previous one instead
                    // of stacking a new row every second.
                    Task { @MainActor in
                        statusText = text
                        BackupRunController.shared.update(status: text)
                        BackupHistory.shared.log(runId, text, isTransient: transient)
                    }
                }
            }
            // Out of tmp/ before anything else: iOS can purge that directory,
            // and the share sheet may be dismissed and re-opened later.
            let stable = try BackupDelivery.moveToVisibleStorage(summary.packageURL)
            result = summary
            shareURL = stable

            // §6.2 path 2. Runs AFTER the local copy is safely in place, so a
            // dead network share can never cost the user the backup itself.
            // Guard covers BOTH kinds of destination — checking only the
            // folder selection silently skipped delivery for a user whose
            // sole destination was a server.
            if !BackupDestinations.selectedIds.isEmpty
                || !RcloneRemoteStore.enabledRemotes.isEmpty {
                statusText = AppLocalized("Copying to destinations…")
                let packageBytes = (try? FileManager.default.attributesOfItem(
                    atPath: stable.path)[.size] as? Int64) ?? summary.totalBytes
                let names = BackupDestinations.selectedFolders.map(\.name)
                    + RcloneRemoteStore.enabledRemotes.map(\.name)
                // Mirror transfer events into this run's record. The live rows
                // disappear when the run ends, so without this the log jumped
                // from "Export complete" straight to a finished backup with no
                // trace of the upload — which is where most of the time goes.
                BackupTransferStatus.shared.logSink = { text, transient in
                    Task { @MainActor in
                        BackupHistory.shared.log(runId, text, isTransient: transient)
                    }
                }
                BackupHistory.shared.log(runId, String(
                    localized: "Sending \(ByteCountFormatter.string(fromByteCount: packageBytes, countStyle: .file)) to \(names.count) destination(s)…"))
                BackupTransferStatus.shared.begin(names: names, totalBytes: packageBytes)
                // [T-ios-backup-transient-success] This run's result belongs to
                // the visit the user is in right now. Marking it presented here
                // means opening a history record mid-run and coming back does
                // NOT count as the "next visit" that clears the finished rows;
                // only actually leaving and returning does.
                didPresentFinishedTransfer = true
                deliveryResults = await BackupDestinations.deliver(
                    packageURL: stable, backupId: summary.backupId)
                BackupTransferStatus.shared.end()
                // The sink stays connected past this point on purpose: the
                // local-copy cleanup note below is emitted after delivery and
                // belongs in the record too.
            }

            // The local package is a fallback, not an archive. Once every
            // enabled destination has a VERIFIED copy, keeping a third one on
            // the phone just spends the user's storage — 236 MB per run adds
            // up fast. Any failure (or having no destinations at all) keeps
            // it, so the backup always exists somewhere.
            if !deliveryResults.isEmpty, deliveryResults.allSatisfy(\.succeeded) {
                let freed = (try? FileManager.default.attributesOfItem(
                    atPath: stable.path)[.size] as? Int64) ?? 0
                try? FileManager.default.removeItem(at: stable)
                shareURL = nil
                localCopyRemoved = true
                logger.info("[Backup] local copy removed after all destinations verified")
                // Say so in the UI as well. Deleting the local package is the
                // right call once every destination has a verified copy, but
                // silently is the wrong way to do it: the user has no way to
                // tell "cleaned up" from "the backup is gone".
                BackupTransferStatus.shared.noteCleanup(String(
                    localized: "Local copy removed — \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)) freed on this iPhone"))
            } else if !deliveryResults.isEmpty {
                BackupTransferStatus.shared.noteCleanup(String(
                    localized: "Local copy kept — not every destination was verified"))
            }
            // Detached only now that the cleanup note has been recorded.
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
                // Turn each skipped path into something recognisable. Paths are
                // `chats/<sessionId>/…`, and the title map was captured during
                // the export so a conversation deleted later still resolves.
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
            // The user pressed Stop. That is an ACTION they took, not a failure
            // that happened to them — reporting it in red as an error (with
            // Foundation's generic "operation couldn't be completed" text) says
            // something went wrong when nothing did. The record notes it was
            // stopped and that the next run resumes.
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
