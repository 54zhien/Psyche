//
//  BackupRestoreServerViews.swift
//  Psyche
//

import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Restore from an rclone server

/// Pick a backup package straight off a server destination (SMB / WebDAV / SFTP / S3 / FTP via rclone).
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
                RcloneAddServerView(
                    onAdded: { remotes = RcloneRemoteStore.remotes },
                    picksFolder: false)
            }
            .onAppear { remotes = RcloneRemoteStore.remotes }
        }
    }
}

/// Shared cancel flag for an in-flight download.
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

/// Browse ONE directory of a server, a level at a time, and pick a `.psychebak` to restore from.
struct ServerPackageListView: View {
    let remote: RcloneRemoteStore.Remote
    var onPicked: (URL) -> Void
    /// Directory being listed, relative to the remote root.
    @State private var path = ""

    /// This view is now pushed from the restore screen's destination list as well as from inside the server
    /// sheet, so it pops itself after handing the package over.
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
    /// What a confirmation alert is waiting on: downloading a package or deleting it.
    private enum PendingConfirm: Identifiable {
        case download(RcloneTransfer.RemotePackage)
        case delete(RcloneTransfer.RemotePackage)

        var id: String {
            switch self {
            case .download(let pkg): return "download:" + pkg.id
            case .delete(let pkg): return "delete:" + pkg.id
            }
        }
    }
    @State private var pendingConfirm: PendingConfirm?
    /// A finished download waiting for the progress sheet to finish closing before it is handed on.
    @State private var downloadedURL: URL?
    /// Set by Cancel; the transfer's poll loop reads it from a background thread.
    @StateObject private var cancelFlag = CancelFlag()

    var body: some View {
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
                            .settingsNovaListCardRow()
                    }

                    entryRows
                } footer: {
                    Text("Open folders to browse. Only .psychebak files are shown.")
                        .settingsSectionFooter()
                }
            }
            .listStyle(.plain)
            .settingsGroupedCanvas()
            .refreshable { await reload() }
        }
        .navigationTitle(remote.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: Binding(
            get: { downloadingKey != nil },
            set: { if !$0 { downloadingKey = nil } }),
            onDismiss: handOffDownload) {
            downloadSheet
        }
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

    /// Delete by the entry's full path (its key), so a package in a subfolder is addressed correctly, then
    /// re-list the same folder so the rows reflect the server.
    private func delete(_ pkg: RcloneTransfer.RemotePackage) async {
        let r = remote
        await RcloneRemoteStore.syncToRcloneAndWait()
        do {
            try await Task.detached(priority: .utility) {
                try RcloneTransfer.deletePackage(pkg, from: r)
            }.value
        } catch {
            await reload()
            errorText = error.localizedDescription
            return
        }
        await reload()
    }

    /// The location bar: a back chevron, then the path as tappable crumbs.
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
                                PsycheIconView(systemName: "chevron.compact.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                crumb(title: c.name, target: c.path,
                                      isLast: i == crumbs.count - 1)
                            }
                        }
                        .padding(.vertical, 2)
                        .id("crumbs")
                    }
                    .onChange(of: path) { _ in
                        withAnimation { proxy.scrollTo("crumbs", anchor: .trailing) }
                    }
                    .onAppear { proxy.scrollTo("crumbs", anchor: .trailing) }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PsycheColors.bgCanvas)

            Rectangle()
                .fill(PsycheSettingsHairline.dividerColor)
                .frame(height: 0.5)
        }
    }

    /// One crumb.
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
                            PsycheIconView(systemName: "folder")
                                .font(.system(size: 19, weight: .regular))
                                .foregroundStyle(PsycheColors.iconPrimary)
                                .frame(width: 24, height: 24, alignment: .center)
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
                        pendingConfirm = .download(e.asPackage)
                    } label: {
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
                    .buttonStyle(PsychePressableButtonStyle())
                    .disabled(downloadingKey != nil)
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
                    .font(PsycheTypography.sectionHeader)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .settingsNovaListCardRow()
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

            PsycheProgressBar(progress: downloadFraction)
            Text(progressText)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            if !speedText.isEmpty {
                Text(speedText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Button(role: .cancel) {
                cancelFlag.value = true
                progressText = AppLocalized("Cancelling…")
                speedText = ""
            } label: {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(cancelFlag.value)
        }
        .padding(24)
        .presentationDetents([.height(240)])
        .interactiveDismissDisabled(true)
    }

    /// Open a subdirectory in place.
    private func descend(into entry: RcloneTransfer.RemoteEntry) {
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

    /// "12.4 MB/s · about 3 min left".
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
        await RcloneRemoteStore.syncToRcloneAndWait()
        do {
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
                downloadedURL = dest
                downloadingKey = nil
            } catch is RcloneTransfer.TransferError where cancelFlag.value {
                downloadingKey = nil
                Self.discardScratch(dest)
            } catch {
                downloadingKey = nil
                errorText = cancelFlag.value ? nil : error.localizedDescription
                Self.discardScratch(dest)
            }
        }
    }

    /// Leave the browser and pass the downloaded package to the restore screen, AFTER the progress sheet
    /// has closed.
    private func handOffDownload() {
        guard let url = downloadedURL else { return }
        downloadedURL = nil
        dismiss()
        onPicked(url)
    }

    /// Remove the whole per-download scratch directory when a transfer does not hand its file onward.
    private static func discardScratch(_ fileURL: URL) {
        try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent())
    }
}

