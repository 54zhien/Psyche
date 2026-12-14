//
//  ContentView+SelectionToolbar.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  ContentView, multi-select toolbar: bulk actions on the selected sessions
//  (move to group, export, delete, force sync / pull).
//
//  Map of the ContentView files: ContentView/ContentView.swift.
//

import SwiftUI

extension ContentView {
    // MARK: - Selection Toolbar

    var selectionToolbar: some View {
        HStack(spacing: 0) {
            Menu {
                Button {
                    exportSessions(ids: selectedIds, format: .json)
                } label: {
                    Label("JSON", image: PsycheFileTypeIcon.doc.rawValue)
                }
                Button {
                    exportSessions(ids: selectedIds, format: .plainText)
                } label: {
                    PsycheLabel("Plain Text", icon: .textAlignLeft)
                }
            } label: {
                VStack(spacing: PsycheSpacing.xs) {
                    PsycheIconView(.share, size: 20)
                        .accessibilityHidden(true)
                    Text("Export")
                        .font(PsycheTypography.labelSmall)
                }
                .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard)
                .contentShape(Rectangle())
            }
            .disabled(selectedIds.isEmpty)

            Button {
                let anyFiled = sessions.contains { selectedIds.contains($0.id) && $0.isFiled }
                folderPickerRequest = FolderPickerRequest(
                    sessionIds: selectedIds, fromMultiSelect: true, anyFiled: anyFiled)
            } label: {
                VStack(spacing: PsycheSpacing.xs) {
                    PsycheIconView(systemName: "folder")
                        .font(.system(size: 20))
                        .accessibilityHidden(true)
                    Text("Move")
                        .font(PsycheTypography.labelSmall)
                }
                .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard)
                .contentShape(Rectangle())
            }
            .disabled(selectedIds.isEmpty)

            // Force Sync is gated to iOS 17+ — CloudKit features (queryable
            // record fields, fetchRecordZoneChanges async APIs) used by the
            // v2 sync engine require iOS 17. iOS 16 users see the action bar
            // without this button rather than seeing it hit a no-op.
            // Same gate as the single-session menu — drop the action bar
            // entry entirely when iCloud sync is off.
            if #available(iOS 17.0, *), iCloudSyncEnabled {
                Button {
                    runForceSyncOnSelection()
                } label: {
                    VStack(spacing: PsycheSpacing.xs) {
                        PsycheIconView(systemName: forceSyncInFlight ? "arrow.triangle.2.circlepath" : "icloud.and.arrow.up", size: 20)
                        .accessibilityHidden(true)
                        Text("Force Sync")
                            .font(PsycheTypography.labelSmall)
                    }
                    .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard)
                    .contentShape(Rectangle())
                }
                .disabled(selectedIds.isEmpty || forceSyncInFlight)
            }

            Button(role: .destructive) {
                deleteInfo = nil
                isComputingDelete = true
                showDeleteConfirm = true
                let ids = selectedIds
                Task { @MainActor in
                    let info = await Self.computeDeleteInfoExpanded(for: ids)
                    deleteInfo = info
                    isComputingDelete = false
                }
            } label: {
                VStack(spacing: PsycheSpacing.xs) {
                    PsycheIconView(systemName: "trash")
                        .font(.system(size: 20))
                        .accessibilityHidden(true)
                    Text("Delete")
                        .font(PsycheTypography.labelSmall)
                }
                .frame(maxWidth: .infinity, minHeight: PsycheControlHeight.standard)
                .contentShape(Rectangle())
                .foregroundStyle(selectedIds.isEmpty ? PsycheColors.textTertiary : PsycheColors.statusErrorText)
            }
            .disabled(selectedIds.isEmpty)
        }
        .foregroundStyle(PsycheColors.textPrimary)
        .tint(PsycheColors.textPrimary)
        .padding(.vertical, PsycheSpacing.xs)
        .background {
            if isWideLayout {
                PsycheColors.bgElevatedPrimary
                    .overlay(alignment: .top) {
                        PsycheColors.borderLight.frame(height: PsycheSpacing.px)
                    }
            } else {
                Rectangle().fill(.ultraThinMaterial)
            }
        }
    }

    /// Force-sync the given sessions: bumps each session, its messages,
    /// compact markers, and SessionFiles into the v2 dirty queue, and
    /// tells SyncCore to push immediately. Shows a transient
    /// confirmation toast with the total record count and auto-
    /// dismisses selection mode if engaged.
    ///
    /// Pass `singleSession` for the row-level swipe-action / context-
    /// menu path; falls back to `selectedIds` for the multi-select
    /// toolbar.
    func runForceSyncOnSelection(singleSession: String? = nil) {
        let ids: Set<String> = singleSession.map { Set([$0]) } ?? selectedIds
        guard !ids.isEmpty, !forceSyncInFlight else { return }
        forceSyncInFlight = true
        Task {
            var totalMarked = 0
            for sid in ids {
                let n = await ChatStore.shared.forceSyncSession(sid)
                totalMarked += n
            }
            // Kick the v2 transport so the freshly-marked rows leave
            // local SQLite in this minute rather than waiting for the
            // ambient debounce.
            if #available(iOS 17.0, *) {
                await MainActor.run { SyncCore.shared.scheduleSend(delay: 0.5) }
            }
            await MainActor.run {
                let sessionCount = ids.count
                forceSyncToast = AppLocalized("Marked \(sessionCount) sessions (\(totalMarked) records) for sync. iCloud is syncing now.")
                forceSyncInFlight = false
                if singleSession == nil {
                    // Multi-select path also exits selection mode for the user.
                    isSelecting = false
                    selectedIds.removeAll()
                }
            }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            await MainActor.run {
                if forceSyncToast != nil { forceSyncToast = nil }
            }
        }
    }

    /// Force Pull a single session from iCloud: queries cloud for the
    /// session's MessageV2 / CompactMarkerV2 / SessionV2 records, and
    /// only commits the local swap if cloud returned a non-empty set.
    /// Reuses the toast banner from runForceSyncOnSelection.
    func runForcePullOnSession(_ sessionId: String) {
        guard !forceSyncInFlight else { return }
        forceSyncInFlight = true
        forceSyncToast = AppLocalized("Pulling from iCloud…")
        // [T-ios-sessionrow-destroy-crash] Isolate the whole Task to @MainActor.
        // This is the site 6687cf1a (T-ios-state-publish-offmain-crash) MISSED:
        // a bare `Task {}` started from this non-isolated func inherits a
        // background cooperative thread, so the `sessions =` @State write after
        // the `forcePullSession` actor-hop await lands off-main → it concurrently
        // mutates the [ChatSession] AttributeGraph state while the main thread is
        // mid-transaction destroying the old SessionRow value graph (the crash:
        // BodyAccessor.setBody → assignWithCopy for Button → release →
        // `outlined destroy of SessionRow` → freed ChatSession backing). Forcing
        // the Task onto MainActor makes the @State write main-thread, matching
        // every other session-write site fixed in 6687cf1a.
        Task { @MainActor in
            let outcome = await ChatStore.shared.forcePullSession(sessionId: sessionId)
            switch outcome {
            case .applied(let pulled, let deleted):
                forceSyncToast = AppLocalized("Pulled \(pulled) records · removed \(deleted) local")
            case .cloudEmpty:
                forceSyncToast = AppLocalized("iCloud has no records for this chat — local messages preserved")
            case .failed(let msg):
                forceSyncToast = AppLocalized("Force Pull failed: \(msg) — local messages preserved")
            }
            forceSyncInFlight = false
            // Refresh sessions so any title/updatedAt that came down from
            // the SessionV2 record reflects in the list.
            refreshSessionList()
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if forceSyncToast != nil { forceSyncToast = nil }
        }
    }
}
