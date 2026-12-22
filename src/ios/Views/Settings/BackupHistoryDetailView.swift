import SwiftUI

/// One backup run: what it produced, where it went, and what it logged.
struct BackupHistoryDetailView: View {
    let record: BackupHistory.Record

    @ObservedObject private var runController = BackupRunController.shared
    @State private var showDeleteConfirm = false
    /// Mirrors the live idle-timer state.
    @State private var keepScreenAwake = false
    @Environment(\.dismiss) private var dismiss

    /// True when this record is the run currently in flight.
    private var isLive: Bool {
        record.status == .running && runController.runningRecordId == record.id
    }

    var body: some View {
        List {
            if isLive { liveControlsSection }
            summarySection
            if !record.destinations.isEmpty { destinationsSection }
            logSection
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(PsycheColors.bgCanvas.ignoresSafeArea())
        .navigationTitle(record.startedAt.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { keepScreenAwake = BackupScreenAwake.isEnabled }
        .toolbar {
            if !isLive {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        showDeleteConfirm = true
                    } label: {
                        PsycheLabel("Delete", icon: .trash)
                    }
                }
            }
        }
        .confirmationDialog("Delete this backup record?",
                            isPresented: $showDeleteConfirm,
                            titleVisibility: .visible) {
            Button(AppLocalized("Delete Record Only"), role: .destructive) {
                removeRecord()
            }
            if canDeleteRemoteFiles {
                Button(AppLocalized("Delete Record and Files"), role: .destructive) {
                    Task { await removeRecordAndFiles() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(canDeleteRemoteFiles
                 ? AppLocalized("“Delete Record Only” removes this entry and leaves the backup files on your destinations. “Delete Record and Files” also deletes the package from each destination — that cannot be undone.")
                 : AppLocalized("This removes the record from this list. The backup files already saved to your destinations are not deleted."))
        }
    }

    /// Stop, shown only while this run is actually in flight.
    private var liveControlsSection: some View {
        Section {
            Button(role: .destructive) {
                BackupRunController.shared.stop()
            } label: {
                PsycheLabel("Stop Backup", icon: .stopCircle, iconSize: 16)
            }

            Toggle(isOn: Binding(
                get: { keepScreenAwake },
                set: { on in
                    keepScreenAwake = on
                    BackupScreenAwake.set(on)
                }
            )) {
                PsycheLabel("Keep Screen Awake", icon: .sun, iconSize: 16)
            }
        } footer: {
            Text("Stopping keeps what has been backed up so far, and this run can be resumed later. Deleting the record discards it.")
        }
    }

    private var summarySection: some View {
        Section {
            LabeledContent("Status") {
                HStack(spacing: 4) {
                    PsycheInlineIcon(BackupHistoryRow.statusIcon(record.status))
                    Text(BackupHistoryRow.statusText(record.status))
                }
                .foregroundStyle(BackupHistoryRow.statusColour(record.status))
            }
            LabeledContent("Started",
                           value: record.startedAt.formatted(date: .abbreviated, time: .shortened))
            if let d = record.duration {
                LabeledContent("Duration", value: durationText(d))
            }
            if record.totalBytes > 0 {
                LabeledContent("Size", value: ByteCountFormatter.string(
                    fromByteCount: record.totalBytes, countStyle: .file))
            }
            LabeledContent("Encrypted",
                           value: record.encrypted ? AppLocalized("Yes") : AppLocalized("No"))
            if let name = record.packageName {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("File")
                    Spacer(minLength: 0)
                    Text(name)
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(1)
                }
            }
            if record.skippedFiles > 0 {
                if record.skippedEntries.isEmpty {
                    LabeledContent("Files excluded", value: "\(record.skippedFiles) file(s)")
                } else {
                    NavigationLink {
                        BackupSkippedFilesView(record: record)
                    } label: {
                        LabeledContent("Files excluded",
                                       value: "\(record.skippedFiles) file(s)")
                    }
                }
            }
            if let e = record.errorMessage {
                Text(e).font(.footnote).foregroundStyle(.red)
            }
        } header: {
            Text("Summary")
        } footer: {
            Text("Included: \(record.categories.map(displayName).joined(separator: ", "))")
        }
    }

    /// Whether "Delete Record and Files" makes sense: the implementation need the package name to identify
    /// the file on each server, and at least one destination that actually received it.
    private var canDeleteRemoteFiles: Bool {
        (record.packageName?.isEmpty == false) && record.destinations.contains(where: \.succeeded)
    }

    /// Forget the record.
    private func removeRecord() {
        if let marker = BackupExportJournal.interrupted(),
           marker.backupId == record.backupId, !record.backupId.isEmpty {
            BackupExportJournal.finish(backupId: marker.backupId)
        }
        BackupHistory.shared.remove(record.id)
        dismiss()
    }

    /// Delete the package from every destination that received it, then forget the record.
    private func removeRecordAndFiles() async {
        guard let name = record.packageName, !name.isEmpty else {
            removeRecord()
            return
        }
        let remotes = RcloneRemoteStore.remotes
        for outcome in record.destinations where outcome.succeeded {
            guard let remote = remotes.first(where: { $0.name == outcome.name }) else { continue }
            do {
                await RcloneRemoteStore.syncToRcloneAndWait()
                try await Task.detached(priority: .utility) {
                    let pkg = RcloneTransfer.RemotePackage(
                        key: remote.join(name), displayName: name, size: 0, modified: nil)
                    try RcloneTransfer.deletePackage(pkg, from: remote)
                }.value
            } catch {
                Self.logger.error(
                    "[Backup] deleting '\(name)' from '\(outcome.name)' failed: \(error.localizedDescription)")
            }
        }
        removeRecord()
    }

    private static let logger = AppLogger(category: "BackupHistoryDetail")

    /// "SMB · /volume1/backups" - backend and folder, whichever are known.
    private func destinationSubtitle(_ d: BackupHistory.DestinationOutcome) -> String? {
        let kind = d.kind?.trimmingCharacters(in: .whitespaces).uppercased()
        let path = d.path?.trimmingCharacters(in: .whitespaces)
        switch (kind?.isEmpty == false ? kind : nil, path?.isEmpty == false ? path : nil) {
        case let (k?, p?): return "\(k) · \(p)"
        case let (k?, nil): return k
        case let (nil, p?): return p
        case (nil, nil):   return nil
        }
    }

    private var destinationsSection: some View {
        Section {
            ForEach(record.destinations) { d in
                if let remote = remote(for: d) {
                    NavigationLink {
                        BackupDestinationDetailView(target: .remote(remote), onChanged: {})
                    } label: {
                        destinationRow(d)
                    }
                } else {
                    destinationRow(d)
                }
            }
        } header: {
            Text("Destinations")
        }
    }

    private func destinationRow(_ d: BackupHistory.DestinationOutcome) -> some View {
        HStack(alignment: .center, spacing: 8) {
            PsycheInlineIcon(d.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(d.succeeded ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name)
                if let where_ = destinationSubtitle(d) {
                    Text(where_)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let detail = d.detail {
                    Text(detail).font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    /// The saved remote this outcome refers to, if it still exists.
    private func remote(for d: BackupHistory.DestinationOutcome) -> RcloneRemoteStore.Remote? {
        RcloneRemoteStore.remotes.first { $0.name == d.name }
    }

    private var logSection: some View {
        Section {
            if record.log.isEmpty {
                Text("No log for this run.").foregroundStyle(.secondary)
            } else {
                ForEach(record.log.reversed()) { e in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(e.at.formatted(date: .omitted, time: .standard))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Text(e.message)
                            .font(.caption)
                            .foregroundStyle(e.isProblem ? .red : .secondary)
                    }
                }
            }
        } header: {
            Text("Log")
        }
    }

    private func durationText(_ d: TimeInterval) -> String {
        d < 60 ? String(format: "%.0fs", d)
               : String(format: "%dm %ds", Int(d) / 60, Int(d) % 60)
    }

    private func displayName(_ raw: String) -> String {
        guard let c = BackupCategory(rawValue: raw) else { return raw }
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
}

/// A self-restarting "in progress" indicator for a history row.
private struct BackupRunningIndicator: View {
    /// One rotation per second, matching the `.linear(duration: 1)` this replaces.
    private static let secondsPerTurn: Double = 1

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let turns = t / Self.secondsPerTurn
            PsycheIconView(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .rotationEffect(.degrees(turns.truncatingRemainder(dividingBy: 1) * 360))
        }
        .frame(width: 28, height: 28)
        .background(BackupHistoryRow.statusColour(.running), in: Circle())
        .accessibilityLabel(BackupHistoryRow.statusText(.running))
    }
}

/// One row in the history list, shared by the list and its styling helpers.
struct BackupHistoryRow: View {
    let record: BackupHistory.Record

    var body: some View {
        HStack(spacing: 12) {
            if record.status == .running {
                BackupRunningIndicator()
            } else {
                PsycheIconView(systemName: Self.statusIcon(record.status), size: 13)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Self.statusColour(record.status),
                                in: Circle())
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(record.startedAt.formatted(date: .abbreviated, time: .shortened))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(record.status == .failed ? .red : .secondary)
                    .lineLimit(1)
            }
        }
    }

    /// While running, the subtitle is the live progress line; afterwards it is the outcome.
    private var subtitle: String {
        switch record.status {
        case .running:
            return record.log.last?.message ?? AppLocalized("Working…")
        case .failed:
            return record.errorMessage ?? AppLocalized("Failed")
        case .succeeded, .completedWithIssues:
            var bits: [String] = []
            if record.totalBytes > 0 {
                bits.append(ByteCountFormatter.string(fromByteCount: record.totalBytes,
                                                      countStyle: .file))
            }
            let ok = record.destinations.filter(\.succeeded).count
            if !record.destinations.isEmpty {
                bits.append(AppLocalized("\(ok)/\(record.destinations.count) destinations"))
            }
            if record.skippedFiles > 0 {
                bits.append(AppLocalized("\(record.skippedFiles) excluded"))
            }
            return bits.joined(separator: " · ")
        }
    }

    static func statusIcon(_ s: BackupHistory.Status) -> String {
        switch s {
        case .running: return "arrow.triangle.2.circlepath"
        case .succeeded: return "checkmark"
        case .completedWithIssues: return "exclamationmark"
        case .failed: return "xmark"
        }
    }

    static func statusColour(_ s: BackupHistory.Status) -> Color {
        switch s {
        case .running: return .blue
        case .succeeded: return .green
        case .completedWithIssues: return .orange
        case .failed: return .red
        }
    }

    static func statusText(_ s: BackupHistory.Status) -> String {
        switch s {
        case .running: return AppLocalized("In progress")
        case .succeeded: return AppLocalized("Completed")
        case .completedWithIssues: return AppLocalized("Completed with issues")
        case .failed: return AppLocalized("Failed")
        }
    }
}
