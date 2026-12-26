//
//  BackupRestoreServerViews.swift
//  PsycheApp (split from BackupRestoreView.swift)
//

import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Restore from an rclone server

/// Pick a backup package straight off a server destination (SMB / WebDAV /
/// SFTP / S3 / FTP via rclone).
///
/// This is the read side of server delivery, and its main audience is a NEW
/// device: the packages live on a NAS, and until now the only way to reach
/// them from here was the Files app — which on a fresh device has no server
/// connected either. So the sheet both lists saved servers AND offers adding
/// one, mirroring the backup-destination picker.
struct ServerRestorePickerSheet: View {
    /// Called with a LOCAL temporary copy of the chosen package.
    var onPicked: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var remotes: [RcloneRemoteStore.Remote] = []
    @State private var showAddServer = false

    var body: some View {
        NavigationStack {
            PsycheSettingsScrollPage {
                if !remotes.isEmpty {
                    PsycheSettingsNovaSection("Servers") {
                        ForEach(remotes) { r in
                            if r.id != remotes.first?.id {
                                PsycheSettingsNovaDivider()
                            }
                            NavigationLink {
                                ServerPackageListView(remote: r, onPicked: onPicked)
                                    .psycheSettingsScope()
                            } label: {
                                HStack(spacing: PsycheSpacing.md) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: r.name)
                                            .font(PsycheTypography.bodyLarge)
                                            .foregroundStyle(PsycheColors.textPrimary)
                                        Text(verbatim: "\(r.backend.uppercased()) · /\(r.path)")
                                            .font(PsycheTypography.bodySmall)
                                            .foregroundStyle(PsycheColors.textSecondary)
                                    }
                                    Spacer(minLength: PsycheSpacing.sm)
                                    SettingsNovaDisclosure()
                                }
                                .settingsNovaControlRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
                            }
                            .buttonStyle(PsychePressableButtonStyle())
                        }
                    }
                }

                PsycheSettingsNovaSection(footer: "Add the server your backups were saved to. Servers added here are also available as backup destinations.") {
                    PsycheSettingsNovaActionRow("Add Server…", systemImage: nil) {
                        showAddServer = true
                    }
                }
            }
            .navigationTitle("Restore from Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .sheet(isPresented: $showAddServer) {
                // [T-connect-and-save] Restore source: no folder step. The
                // stored path only seeds the browser the user is about to open
                // anyway, so connecting successfully is the whole job.
                RcloneAddServerView(
                    onAdded: { remotes = RcloneRemoteStore.remotes },
                    picksFolder: false)
            }
            .onAppear { remotes = RcloneRemoteStore.remotes }
        }
    }
}

/// [T-restore-download-cancel] Shared cancel flag for an in-flight download.
///
/// A class so the `isCancelled` closure and the Cancel button refer to the
/// SAME storage — see the note on `cancelFlag`. `ObservableObject` so the
/// button can disable itself once tapped; the lock is because the value is
/// written on the main actor and read from the transfer's polling thread.
final class CancelFlag: ObservableObject {
    private let lock = NSLock()
    private var _v = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _v }
        set {
            lock.lock(); _v = newValue; lock.unlock()
            Task { @MainActor in self.objectWillChange.send() }
        }
    }
}

/// Browse ONE directory of a server, a level at a time, and pick a
/// `.psychebak` to restore from.
///
/// [T-restore-browse-tree] This used to list every package under the
/// destination's configured folder in one shot. That is an expensive listing
/// on a large or deep share, and it could only ever reach packages inside that
/// one folder. Now it opens at the remote's root and the user walks down —
/// one cheap `operations/list` per tap — so a package anywhere on the server
/// is reachable and no directory is scanned unless it is opened.
struct ServerPackageListView: View {
    @Environment(\.isPsycheSettings) private var isSettings
    let remote: RcloneRemoteStore.Remote
    var onPicked: (URL) -> Void
    @ScaledMetric(relativeTo: .title2) private var fileIconSize: CGFloat = PsycheIconMetrics.file
    /// Directory being listed, relative to the remote root. Empty is the root.
    ///
    /// [T-restore-browse-inplace] @State, not a parameter: opening a folder
    /// used to PUSH another copy of this view, which stacked a navigation
    /// entry per level and made "back" mean "up one folder" only by accident —
    /// leaving the screen then took as many taps as the user had descended.
    /// Browsing now happens in place, with an explicit Up control and the path
    /// on screen, so Back always means "leave the browser".
    @State private var path = ""

    /// [T-restore-destinations-first] This view is now pushed from the restore
    /// screen's destination list as well as from inside the server sheet, so
    /// it pops itself after handing the package over. Leaving the user on a
    /// finished list would hide the summary their tap just produced.
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [RcloneTransfer.RemoteEntry] = []
    @State private var loading = true
    @State private var downloadingKey: String?
    @State private var progressText = ""
    @State private var errorText: String?
    /// Name of the package being fetched, for the modal's title.
    @State private var downloadingName = ""
    /// Fraction complete, for the determinate bar.
    @State private var downloadFraction: Double = 0
    /// Current transfer rate, formatted for display, and the time left.
    @State private var speedText = ""
    /// What a confirmation alert is waiting on: downloading a package or
    /// deleting it. Holds the package itself rather than a Bool so the alert
    /// can state its size, and so a list reload cannot retarget it.
    ///
    /// [T-restore-download-alert-shadowed] ONE alert for both. Each used to
    /// have its own legacy `.alert(item:)`, chained on the same view, and
    /// SwiftUI presents only the outer one of two such modifiers: once the
    /// delete alert landed (10ca796fc) tapping a package set the download
    /// state but no alert ever appeared, so no backup on a server could be
    /// restored. A single alert driven by an enum cannot shadow itself.
    private enum PendingConfirm: Identifiable {
        /// [T-restore-download-confirm]
        case download(RcloneTransfer.RemotePackage)
        /// [T-restore-list-swipe-delete]
        case delete(RcloneTransfer.RemotePackage)

        var id: String {
            switch self {
            case .download(let pkg): return "download:" + pkg.id
            case .delete(let pkg): return "delete:" + pkg.id
            }
        }
    }
    @State private var pendingConfirm: PendingConfirm?
    /// [T-restore-download-pop-after-sheet] A finished download waiting for
    /// the progress sheet to finish closing before it is handed on.
    @State private var downloadedURL: URL?
    /// Set by Cancel; the transfer's poll loop reads it from a background
    /// thread.
    ///
    /// [T-restore-download-cancel] A REFERENCE box, not a plain `@State` Bool.
    /// The `isCancelled` closure handed to `RcloneTransfer.download` captures
    /// the view, and a SwiftUI view is a struct that is REPLACED on every
    /// state change — so a closure created before Cancel was tapped kept
    /// reading the old struct's copy, which stays false forever. Cancel
    /// therefore did nothing no matter how the flag was read. A class instance
    /// is captured by reference, so both sides see the same value.
    @StateObject private var cancelFlag = CancelFlag()

    var body: some View {
        // [T-restore-breadcrumb] Breadcrumb OUTSIDE the List, pinned above it.
        //
        // The path and Up control used to be a `Section`, which gave chrome
        // the same inset-card shape as the content and read as a strange first
        // row. Worse, it scrolled: on a directory with many entries the way
        // back up was off screen exactly when the user had scrolled down
        // looking for something and wanted to leave.
        //
        // A VStack with the bar above the List keeps it fixed while only the
        // rows scroll — the standard iOS shape for a browser's location bar.
        VStack(spacing: 0) {
            breadcrumbBar
            List {
                Section {
                    if loading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Contacting server…").foregroundStyle(.secondary)
                        }
                            .settingsNovaListCardRow()
                    } else if entries.isEmpty, errorText == nil {
                        Text("Nothing here.").foregroundStyle(.secondary)
                            .settingsSectionFooter()
                    }

                    entryRows
                } footer: {
                    Text("Open folders to browse. Only .psychebak files are shown.")
                        .settingsSectionFooter()
                }
                .listSectionSeparator(.hidden)
            }
            .settingsGroupedCanvas()
            .refreshable { await reload() }
        }
        .navigationTitle(remote.name)
        .navigationBarTitleDisplayMode(.inline)
        // A modal, not an inline spinner. Downloading a backup can run for
        // minutes on a large package, and an inline row left the list live —
        // a second tap started a CONCURRENT download of another package, with
        // both writing progress into the same state. The sheet makes the
        // operation exclusive by construction and gives the one control that
        // was missing: a way out.
        .sheet(isPresented: Binding(
            get: { downloadingKey != nil },
            set: { if !$0 { downloadingKey = nil } }),
            onDismiss: handOffDownload) {
            downloadSheet
        }
        // [T-restore-download-confirm] Says how big the download is before it
        // starts. Leads with the size because that is the decision — the name
        // is already on the row the user just tapped.
        .alert(item: $pendingConfirm) { confirm in
            switch confirm {
            case .download(let pkg):
                return downloadAlert(pkg)
            case .delete(let pkg):
                return deleteAlert(pkg)
            }
        }
        .task { await reload() }
    }

    private func downloadAlert(_ pkg: RcloneTransfer.RemotePackage) -> Alert {
        Alert(
            title: Text(AppLocalized("Download this backup?")),
            message: Text(String(
                format: AppLocalized("“%1$@” is %2$@. It will be downloaded to this iPhone before restoring."),
                pkg.displayName,
                ByteCountFormatter.string(fromByteCount: pkg.size, countStyle: .file))),
            primaryButton: .default(Text(AppLocalized("Download"))) {
                download(pkg)
            },
            secondaryButton: .cancel(Text(AppLocalized("Cancel")))
        )
    }

    private func deleteAlert(_ pkg: RcloneTransfer.RemotePackage) -> Alert {
        Alert(
            title: Text(AppLocalized("Delete this backup file?")),
            message: Text(String(
                format: AppLocalized("“%1$@” (%2$@) will be permanently deleted from this server. There is no trash to recover it from, and any data only in this backup will be lost. This cannot be undone."),
                pkg.displayName,
                ByteCountFormatter.string(fromByteCount: pkg.size, countStyle: .file))),
            primaryButton: .destructive(Text(AppLocalized("Delete Backup"))) {
                Task { await delete(pkg) }
            },
            secondaryButton: .cancel(Text(AppLocalized("Cancel")))
        )
    }

    /// [T-restore-list-swipe-delete] Delete by the entry's full path (its
    /// key), so a package in a subfolder is addressed correctly, then re-list
    /// the same folder so the rows reflect the server.
    private func delete(_ pkg: RcloneTransfer.RemotePackage) async {
        let r = remote
        // [T-restore-list-sync-race] Awaited, as in reload() below.
        await RcloneRemoteStore.syncToRcloneAndWait()
        do {
            try await Task.detached(priority: .utility) {
                try RcloneTransfer.deletePackage(pkg, from: r)
            }.value
        } catch {
            // Surfaced, not swallowed. reload() clears errorText, so it is
            // set again after the re-list below.
            await reload()
            errorText = error.localizedDescription
            return
        }
        await reload()
    }

    /// [T-restore-breadcrumb] The location bar: a back chevron, then the path
    /// as tappable crumbs.
    ///
    /// Crumbs rather than a static string, because in a browser with no
    /// navigation stack the path is the only way to get anywhere but one level
    /// up — tapping "backups" from `/backups/a/b` should go there directly
    /// instead of pressing Up twice. The row scrolls horizontally and is
    /// pinned to the trailing edge, so a deep path shows its DEEPEST crumbs
    /// (where the user is) while the earlier ones remain reachable by
    /// scrolling — the reason this replaced the wrapping label, which grew the
    /// bar to three lines.
    private var breadcrumbBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    goUp()
                } label: {
                    PsycheIconView(systemName: "chevron.backward")
                        .font(.body.weight(.semibold))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PsychePressableButtonStyle())
                .disabled(path.isEmpty || loading)
                .foregroundStyle(path.isEmpty || loading ? AnyShapeStyle(.tertiary)
                                                         : AnyShapeStyle(.tint))
                .accessibilityLabel(AppLocalized("Up One Level"))

                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 2) {
                            crumb(title: remote.name, target: "", isLast: path.isEmpty)
                            ForEach(Array(crumbs.enumerated()), id: \.offset) { i, c in
                                PsycheIconView(systemName: "chevron.compact.right", size: PsycheIconMetrics.badge)
                                    .foregroundStyle(.tertiary)
                                crumb(title: c.name, target: c.path,
                                      isLast: i == crumbs.count - 1)
                            }
                        }
                        .padding(.vertical, 2)
                        .id("crumbs")
                    }
                    // Keep the current folder visible as the user descends;
                    // otherwise a deep path scrolls its tail out of sight.
                    .onChange(of: path) { _ in
                        withAnimation { proxy.scrollTo("crumbs", anchor: .trailing) }
                    }
                    // ...and on first appearance too. Without this a view
                    // restored at a deep path opens anchored to the LEADING
                    // edge, showing the topmost crumbs while the folder the
                    // user is actually in sits off the right-hand side.
                    .onAppear { proxy.scrollTo("crumbs", anchor: .trailing) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PsycheColors.bgCanvas)

            Rectangle()
                .fill(isSettings ? PsycheSettingsPalette.separator : PsycheSettingsHairline.dividerColor)
                .frame(height: 0.5)
        }
    }

    /// One crumb. The last is the current folder and is not a link.
    @ViewBuilder
    private func crumb(title: String, target: String, isLast: Bool) -> some View {
        if isLast {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
        } else {
            Button {
                jump(to: target)
            } label: {
                Text(title)
                    .font(.subheadline)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
            }
            .buttonStyle(PsychePressableButtonStyle())
            .foregroundStyle(.tint)
            .disabled(loading)
        }
    }

    /// The path split into cumulative crumbs: `a/b/c` → a, a/b, a/b/c.
    private var crumbs: [(name: String, path: String)] {
        guard !path.isEmpty else { return [] }
        var acc: [(String, String)] = []
        var running = ""
        for part in path.split(separator: "/") {
            running = running.isEmpty ? String(part) : running + "/" + part
            acc.append((String(part), running))
        }
        return acc
    }

    /// Jump straight to an ancestor.
    private func jump(to target: String) {
        guard target != path else { return }
        entries = []
        errorText = nil
        path = target
        Task { await reload() }
    }

    /// Directories push a child browser; packages download and hand off.
    @ViewBuilder
    private var entryRows: some View {
        Group {
            ForEach(entries) { e in
                if e.isDirectory {
                    Button {
                        descend(into: e)
                    } label: {
                        HStack(spacing: 14) {
                            PsycheFileTypeIconView(.folder, scaledSize: fileIconSize)
                                .accessibilityHidden(true)
                            Text(verbatim: e.name)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(PsycheColors.textPrimary)
                            Spacer(minLength: 8)
                            SettingsNovaDisclosure()
                        }
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .disabled(downloadingKey != nil || loading)
                        .settingsNovaListCardRow()
                } else {
                    Button {
                        // [T-restore-download-confirm] Confirm before pulling
                        // the file. A backup can be several GB, and the tap
                        // that starts it looks exactly like the tap that opens
                        // a folder — on cellular or a metered connection that
                        // is an expensive thing to trigger by accident.
                        pendingConfirm = .download(e.asPackage)
                    } label: {
                        HStack(spacing: 14) {
                            PsycheFileTypeIconView(.forFileName(e.name), scaledSize: fileIconSize)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(e.name)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .foregroundStyle(PsycheColors.textPrimary)
                                Text(subtitle(e.asPackage))
                                    .font(PsycheTypography.bodySmall)
                                    .foregroundStyle(PsycheColors.textSecondary)
                            }
                        }
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .disabled(downloadingKey != nil)
                    // [T-restore-list-swipe-delete] Swipe to delete the file
                    // on the server, as in the destination detail screen:
                    // confirmed by name, no full swipe — SMB / WebDAV / SFTP
                    // have no trash to undo it from.
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            pendingConfirm = .delete(e.asPackage)
                        } label: {
                            PsycheLabel(AppLocalized("Delete"), icon: .trash)
                        }
                        .disabled(downloadingKey != nil || loading)
                    }
                        .settingsNovaListCardRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
                }
            }

            if let errorText {
                Text(errorText)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .settingsSectionFooter()
            }
        }
    }

    private var downloadSheet: some View {
        VStack(spacing: 20) {
            Text("Downloading Backup")
                .font(.headline)
            Text(downloadingName)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)

            // Determinate where possible: the package size is known up front,
            // so a bar beats a spinner at answering "how much longer".
            PsycheProgressBar(progress: downloadFraction)
            Text(progressText)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            // [T-restore-download-speed] Rate and time left, on their own
            // line so the byte counts above stay easy to read. Empty until
            // there is a rate to show rather than displaying a placeholder
            // zero, which would read as a stalled transfer.
            if !speedText.isEmpty {
                Text(speedText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Button(role: .cancel) {
                // Takes effect at the next poll tick rather than instantly;
                // the partial file is removed by the transfer layer.
                cancelFlag.value = true
                progressText = AppLocalized("Cancelling…")
                speedText = ""
            } label: {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .buttonStyle(PsycheSecondaryActionStyle())
            .disabled(cancelFlag.value)
        }
        .padding(24)
        .presentationDetents([.height(240)])
        // No swipe-to-dismiss: leaving the sheet would hide a transfer that is
        // still running, which is how the concurrency problem started.
        .interactiveDismissDisabled(true)
    }

    /// [T-restore-browse-inplace] Open a subdirectory in place.
    private func descend(into entry: RcloneTransfer.RemoteEntry) {
        // Clear the rows before the listing starts. Without this the previous
        // directory's contents stay on screen under the new path for as long
        // as the server takes to answer, which reads as the wrong folder
        // having been opened.
        entries = []
        errorText = nil
        path = entry.path
        Task { await reload() }
    }

    /// Go up one level, or nowhere if already at the root.
    private func goUp() {
        guard !path.isEmpty else { return }
        entries = []
        errorText = nil
        let parent = (path as NSString).deletingLastPathComponent
        path = parent == "/" ? "" : parent
        Task { await reload() }
    }

    /// [T-restore-download-speed] "12.4 MB/s · about 3 min left".
    ///
    /// Static so it can be unit-checked without a view. Returns "" when there
    /// is no rate yet — the caller hides the line entirely rather than showing
    /// a zero, which would read as a stalled transfer.
    static func speedLine(bytesPerSecond: Double?, secondsRemaining: Double?) -> String {
        guard let rate = bytesPerSecond, rate > 0 else { return "" }
        var bits = [ByteCountFormatter.string(fromByteCount: Int64(rate),
                                              countStyle: .file) + "/s"]
        if let left = secondsRemaining, left.isFinite, left >= 0 {
            bits.append(remainingText(left))
        }
        return bits.joined(separator: " · ")
    }

    /// Coarse, honest time-left wording.
    ///
    /// Rounded rather than exact: the rate this is derived from is a moving
    /// average, so "about 3 min" is as precise as the estimate really is and
    /// a ticking "2:47" would imply accuracy the number does not have.
    static func remainingText(_ seconds: Double) -> String {
        if seconds < 10 { return AppLocalized("almost done") }
        if seconds < 60 {
            return String(format: AppLocalized("about %d sec left"),
                          Int((seconds / 5).rounded()) * 5)
        }
        if seconds < 3600 {
            return String(format: AppLocalized("about %d min left"),
                          max(1, Int((seconds / 60).rounded())))
        }
        return String(format: AppLocalized("about %d hr left"),
                      max(1, Int((seconds / 3600).rounded())))
    }

    private func subtitle(_ pkg: RcloneTransfer.RemotePackage) -> String {
        var bits = [ByteCountFormatter.string(fromByteCount: pkg.size, countStyle: .file)]
        if let m = pkg.modified {
            bits.append(m.formatted(date: .abbreviated, time: .shortened))
        }
        return bits.joined(separator: " · ")
    }

    private func reload() async {
        loading = true
        errorText = nil
        let r = remote
        let p = path
        // [T-restore-browse-destination-dir] Push the saved remotes into
        // rclone's config before listing. `BackupDestinationDetailView` does
        // this and this screen did not, so a remote that had been edited (or
        // added in this launch) could be listed against stale config — an
        // empty list or an auth error on a server that is perfectly fine.
        //
        // [T-restore-list-sync-race] AWAITED. The fire-and-forget
        // syncToRclone() only starts the write on a detached task, so the
        // listing below raced it — and the write is not atomic per remote:
        // rclone's config/create first DELETES the section, then sets type,
        // user and pass one key at a time (fs/config/config.go CreateRemote).
        // A listing that landed in that window read a HomeLab section with no
        // password, and SMB answered "The attempted logon is invalid" for
        // credentials that were correct; Up and back in again worked because
        // the write had finished by then. Every folder change re-syncs, so
        // this was hit while browsing, not just on first open.
        await RcloneRemoteStore.syncToRcloneAndWait()
        do {
            // rclone RPCs are blocking — keep them off the main actor.
            let found = try await Task.detached(priority: .userInitiated) {
                try RcloneTransfer.listDirectory(remote: r, path: p)
            }.value
            entries = found
        } catch {
            errorText = error.localizedDescription
        }
        loading = false
    }

    private func download(_ pkg: RcloneTransfer.RemotePackage) {
        downloadingKey = pkg.key
        downloadingName = pkg.displayName
        downloadFraction = 0
        speedText = ""
        cancelFlag.value = false
        errorText = nil
        progressText = AppLocalized("Starting…")
        let r = remote
        // A chunked package's display name is its backupId; give the local
        // copy the package extension either way so the restore flow (and the
        // user, if they find it) can tell what it is.
        let name = pkg.displayName.hasSuffix("." + BackupFormat.fileExtension)
            ? pkg.displayName
            : pkg.displayName + "." + BackupFormat.fileExtension
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("server-restore-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent(name)
        Task {
            do {
                try FileManager.default.createDirectory(
                    at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                // Read straight off the shared box. The old version hopped to
                // the main queue to read a captured `@State` copy, which both
                // cost a synchronous hop per poll AND read a struct that was
                // never the one Cancel wrote to.
                let flag = cancelFlag
                let cancelled: @Sendable () -> Bool = { flag.value }
                try await Task.detached(priority: .userInitiated) {
                    try RcloneTransfer.download(pkg, from: r, to: dest,
                                                isCancelled: cancelled) { p in
                        let done = ByteCountFormatter.string(fromByteCount: p.bytesSent, countStyle: .file)
                        let total = ByteCountFormatter.string(fromByteCount: p.totalBytes, countStyle: .file)
                        let rate = p.bytesPerSecond
                        let remaining = p.secondsRemaining
                        Task { @MainActor in
                            progressText = "\(done) / \(total)"
                            downloadFraction = p.fraction
                            speedText = Self.speedLine(bytesPerSecond: rate,
                                                       secondsRemaining: remaining)
                        }
                    }
                }.value
                // [T-restore-download-pop-after-sheet] Close the sheet only;
                // handOffDownload() pops and hands the file on once it is gone.
                downloadedURL = dest
                downloadingKey = nil
            } catch is RcloneTransfer.TransferError where cancelFlag.value {
                // User's own action — dismiss quietly rather than showing red.
                downloadingKey = nil
                Self.discardScratch(dest)
            } catch {
                downloadingKey = nil
                errorText = cancelFlag.value ? nil : error.localizedDescription
                Self.discardScratch(dest)
            }
        }
    }

    /// [T-restore-download-pop-after-sheet] Leave the browser and pass the
    /// downloaded package to the restore screen, AFTER the progress sheet has
    /// closed.
    ///
    /// This used to run in the same turn as the sheet's dismissal
    /// (`downloadingKey = nil; dismiss(); onPicked(dest)`). The sheet belongs
    /// to this view, so the pop was requested while its dismiss transition was
    /// running, and UIKit drops a navigation pop issued during a presentation
    /// transition: the download finished, the restore screen underneath began
    /// reading the package, and the user was left on the folder listing with
    /// no sign anything had happened. `onDismiss` runs after the sheet is gone.
    ///
    /// Cancel and failure also close the sheet but leave `downloadedURL` nil,
    /// so they stay on the list as before.
    private func handOffDownload() {
        guard let url = downloadedURL else { return }
        downloadedURL = nil
        dismiss()
        onPicked(url)
    }

    /// [T-restore-download-scratch-leak] Remove the whole per-download scratch
    /// directory when a transfer does not hand its file onward.
    ///
    /// Each attempt gets its own `server-restore-<uuid>/` under tmp/, so the
    /// DIRECTORY has to go, not just the file inside it. Cancelling deleted
    /// the partial file (the transfer layer does that) but left the directory;
    /// a failure — a dropped connection, a size mismatch — left BOTH, and a
    /// partial download of a multi-GB package is exactly the kind of file that
    /// matters. Every retry stranded another one.
    ///
    /// iOS purges tmp/ eventually, but "eventually" is not good enough when a
    /// single leftover can be gigabytes on a phone the user is trying to
    /// restore onto. Only called on the paths that do NOT call `onPicked`: a
    /// successful download hands the URL to the restore flow, which owns it
    /// from then on.
    private static func discardScratch(_ fileURL: URL) {
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
    }
}

// Keep the restore result's header separate from the status rows.
