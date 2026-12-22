import SwiftUI

/// iCloud Sync status sheet.
struct SyncMigrationDetailView: View {
    @State private var vm: VM?
    @State private var showPauseDialog = false
    @State private var showRequestMigrationConfirm = false
    @State private var showCancelMigrationConfirm = false
    @State private var showForceDeleteV1Confirm = false
    @State private var showResetMigrationConfirm = false
    @State private var forceDeleteV1Status: String? = nil
    @State private var forceDeleteV1InProgress = false
    @State private var zonesList: [ZoneRow] = []
    @State private var zonesLoading = false
    @State private var zonesLoadError: String? = nil
    /// Delete failures are kept SEPARATE from `zonesLoadError`, which `refreshZones()` clears on every
    /// entry.
    @State private var zoneDeleteError: String? = nil
    @State private var pendingZoneDelete: ZoneRow? = nil
    /// Second-stage confirmation.
    @State private var zoneSecondConfirm: ZoneRow? = nil
    @State private var zoneDeleteInProgress: String? = nil
    /// Persists the "v1 zone has been force-deleted" state so the confirmation row stays visible across app
    /// launches and the destructive button does not reappear after a successful delete.
    @AppStorage("cloudSync.v2.v1ZoneForceDeletedAt") private var v1ZoneForceDeletedAtTs: Double = 0
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("cloudSync.v2.tipsDismissed") private var tipsDismissed: Bool = false
    private static let refreshIntervalSeconds: UInt64 = 5

    struct VM {
        var v2Enabled: Bool = false
        var isRunning: Bool = false
        var transportName: String = ""
        var pendingPush: Int = 0
        var pendingPushNew: Int = 0
        var pendingPushMigration: Int = 0
        var totalSent: Int = 0
        var totalReceived: Int = 0
        var lastSendAt: Date?
        var lastFetchAt: Date?
        var pausedUntil: Date?
        var bootDelayUntil: Date?
        var throttledUntil: Date?

        var migration: MigrationVM?
        var migrationRequested: Bool = false
        var unmigratedHistoryCount: Int = 0
        var lastFailureMessage: String?
        var isCanceledByUser: Bool = false
        var throttleLabel: String = ""
        var ratePerSecond: Double = 0
        var network: String = ""

        static var empty: VM { VM() }
    }
    struct MigrationVM {
        let phase: String
        let status: String
        let pushDone: Int
        let pushTotal: Int
        let v1Deleted: Int
        let v1DeletePending: Int
        let lastError: String?
        /// Nothing is driving the migration until the app is relaunched.
        let isSuspended: Bool
        /// Why it suspended, the engine is driving right now, and what the Phase 3 drain is doing.
        var suspendedReason: String? = nil
        var isDriving: Bool = false
        var activity: MigrationDrain.Activity? = nil
    }

    var body: some View {
        Form {
            if !tipsDismissed, vm?.migration != nil {
                Section {
                    upgradeTipsBanner
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets())
                }
            }
            if vm == nil {
                Section {
                    HStack(spacing: PsycheSpacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Loading…")
                            .font(PsycheTypography.bodyMedium)
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .psycheSettingsFlatRow()
                }
            }
            let vm = vm ?? .empty
            Section {
                LabeledContent("iCloud Sync") {
                    PsycheStatusPill(
                        vm.v2Enabled ? "On" : "Off",
                        tone: vm.v2Enabled ? .success : .neutral,
                        dotColor: vm.v2Enabled ? PsycheColors.connectionReady : nil
                    )
                }
                .psycheSettingsFlatRow()
                if vm.v2Enabled {
                    HStack {
                        Text("Engine")
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.textPrimary)
                        Spacer()
                        if let until = vm.pausedUntil {
                            Text(pauseRemaining(until: until))
                                .font(PsycheTypography.bodyMedium)
                                .monospacedDigit()
                                .foregroundStyle(PsycheColors.textSecondary)
                        } else if let until = vm.bootDelayUntil, until > Date() {
                            Text(bootDelayRemaining(until: until))
                                .font(PsycheTypography.bodyMedium)
                                .monospacedDigit()
                                .foregroundStyle(PsycheColors.textSecondary)
                        } else if !vm.isRunning {
                            Text("Starting…")
                                .font(PsycheTypography.bodyMedium)
                                .foregroundStyle(PsycheColors.textSecondary)
                        } else if let until = vm.throttledUntil, until > Date() {
                            Text(throttleRemaining(until: until))
                                .font(PsycheTypography.bodyMedium)
                                .monospacedDigit()
                                .foregroundStyle(PsycheColors.statusWarningText)
                        } else {
                            Text("Running")
                                .font(PsycheTypography.bodyMedium)
                                .foregroundStyle(PsycheColors.textPrimary)
                        }
                        if vm.isRunning {
                            Spacer().frame(width: PsycheSpacing.md)
                            if vm.pausedUntil != nil {
                                Button {
                                    if #available(iOS 17.0, *) { SyncCore.shared.resume() }
                                    Task { await refresh() }
                                } label: {
                                    PsycheIconView(systemName: "play.fill")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(PsycheColors.interactivePrimaryLabel)
                                        .frame(width: PsycheSpacing.xxxl, height: PsycheSpacing.xxxl)
                                        .background(PsycheColors.interactivePrimaryBg, in: Circle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(Text("Resume"))
                            } else {
                                Button {
                                    showPauseDialog = true
                                } label: {
                                    PsycheIconView(systemName: "pause.fill")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(PsycheColors.iconPrimary)
                                        .frame(width: PsycheSpacing.xxxl, height: PsycheSpacing.xxxl)
                                        .background(PsycheColors.bgSecondary, in: Circle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(Text("Pause"))
                            }
                        }
                    }
                    .psycheSettingsFlatRow()
                    if !vm.transportName.isEmpty {
                        LabeledContent("Transport", value: vm.transportName)
                            .psycheSettingsFlatRow()
                    }
                    if !vm.network.isEmpty {
                        LabeledContent(AppLocalized("Network"), value: vm.network)
                            .psycheSettingsFlatRow()
                    }
                    if !vm.throttleLabel.isEmpty {
                        LabeledContent(AppLocalized("Throttle"), value: vm.throttleLabel)
                            .psycheSettingsFlatRow()
                    }
                    LabeledContent(AppLocalized("Rate (last 1 min)")) {
                        Text(formatRate(vm.ratePerSecond))
                            .monospacedDigit()
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .psycheSettingsFlatRow()
                }
            } header: {
                Text("Status")
                    .settingsSectionHeading()
            }

            if vm.v2Enabled {
                Section {
                    if vm.pendingPush > 0 {
                        LabeledContent(AppLocalized("Pending push")) {
                            Text("\(vm.pendingPush)")
                                .monospacedDigit()
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                        .psycheSettingsFlatRow()
                        if vm.pendingPushNew > 0 {
                            LabeledContent {
                                Text("\(vm.pendingPushNew)")
                                    .monospacedDigit()
                                    .foregroundStyle(PsycheColors.textSecondary)
                            } label: {
                                Text("· New writes")
                                    .foregroundStyle(PsycheColors.textSecondary)
                                    .font(PsycheTypography.bodyMedium)
                            }
                            .psycheSettingsFlatRow()
                        }
                        if vm.pendingPushMigration > 0 {
                            LabeledContent {
                                Text("\(vm.pendingPushMigration)")
                                    .monospacedDigit()
                                    .foregroundStyle(PsycheColors.textSecondary)
                            } label: {
                                Text("· Migration backlog")
                                    .foregroundStyle(PsycheColors.textSecondary)
                                    .font(PsycheTypography.bodyMedium)
                            }
                            .psycheSettingsFlatRow()
                        }
                    } else {
                        LabeledContent(AppLocalized("Pending push")) {
                            Text("Up to date")
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                        .psycheSettingsFlatRow()
                    }
                    LabeledContent(AppLocalized("Sent this session")) {
                        Text("\(vm.totalSent)")
                            .monospacedDigit()
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .psycheSettingsFlatRow()
                    LabeledContent(AppLocalized("Received this session")) {
                        Text("\(vm.totalReceived)")
                            .monospacedDigit()
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .psycheSettingsFlatRow()
                    LabeledContent(AppLocalized("Last send"), value: relative(vm.lastSendAt))
                        .psycheSettingsFlatRow()
                    LabeledContent(AppLocalized("Last fetch"), value: relative(vm.lastFetchAt))
                        .psycheSettingsFlatRow()
                } header: {
                    Text("Sync Activity")
                        .settingsSectionHeading()
                }
            }

            if vm.migration == nil, vm.v2Enabled,
               !vm.migrationRequested,
               vm.lastFailureMessage == nil, !vm.isCanceledByUser,
               vm.unmigratedHistoryCount > 0 {
                Section {
                    LabeledContent {
                        Text("\(vm.unmigratedHistoryCount)")
                            .monospacedDigit()
                            .foregroundStyle(PsycheColors.textSecondary)
                    } label: {
                        Text("Eligible records")
                    }
                    .psycheSettingsFlatRow()
                    Button {
                        showRequestMigrationConfirm = true
                    } label: {
                        Text("Migrate History to iCloud")
                            .font(PsycheTypography.labelLarge)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                    .psycheSettingsFlatRow()
                } header: {
                    Text("Historical Data")
                        .settingsSectionHeading()
                } footer: {
                    Text("Local chats and files created before this build are not pushed to iCloud automatically. Tap above to backfill them — this only needs to run once per device. Already-pushed records are skipped, so it's safe to re-run.")
                        .settingsSectionFooter()
                }
            }

            if vm.migration == nil, vm.v2Enabled,
               vm.lastFailureMessage != nil || vm.isCanceledByUser {
                Section {
                    if let err = vm.lastFailureMessage {
                        VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                            Text("Last attempt failed")
                                .font(PsycheTypography.labelMedium)
                                .foregroundStyle(PsycheColors.statusErrorText)
                            Text(err)
                                .font(PsycheTypography.code)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                        .psycheSettingsFlatRow()
                    } else if vm.isCanceledByUser {
                        Text("Migration canceled. Tap to resume backfilling local history.")
                            .font(PsycheTypography.bodySmall)
                            .foregroundStyle(PsycheColors.textSecondary)
                            .psycheSettingsFlatRow()
                    }
                    Button {
                        showRequestMigrationConfirm = true
                    } label: {
                        Text(vm.lastFailureMessage != nil ? "Retry Migration" : "Resume Migration")
                            .font(PsycheTypography.labelLarge)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                    .psycheSettingsFlatRow()
                } header: {
                    Text("Migration")
                        .settingsSectionHeading()
                }
            }

            if let m = vm.migration {
                Section {
                    LabeledContent("Phase", value: m.phase)
                        .psycheSettingsFlatRow()
                    LabeledContent("Status", value: m.status)
                        .psycheSettingsFlatRow()
                    progressRow(
                        title: AppLocalized("Records pushed"),
                        done: m.pushDone, total: m.pushTotal
                    )
                    .psycheSettingsFlatRow()
                    if m.isSuspended {
                        HStack(alignment: .top, spacing: PsycheSpacing.sm) {
                            PsycheIconView(systemName: "pause.circle.fill")
                                .foregroundStyle(PsycheColors.statusWarningText)
                                .accessibilityHidden(true)
                            Text("Paused — no progress for 30 minutes. Psyche continues automatically when you come back to the app.")
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                        .psycheSettingsFlatRow()
                        Button {
                            Task { await MigrationEngine.shared.resumeIfSuspended(trigger: "continueButton", force: true) }
                            Task {
                                try? await Task.sleep(nanoseconds: 500_000_000)
                                await refresh()
                            }
                        } label: {
                            Text("Continue Migration")
                                .font(PsycheTypography.labelLarge)
                                .frame(maxWidth: .infinity, alignment: .center)
                        }
                        .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                        .psycheSettingsFlatRow()
                    } else {
                        if let line = migrationActivityLine(m.activity) {
                            LabeledContent(AppLocalized("Activity"), value: line)
                                .psycheSettingsFlatRow()
                        }
                        LabeledContent(AppLocalized("Estimated time")) {
                            Text(estimateETA(remaining: max(0, m.pushTotal - m.pushDone), rps: vm.ratePerSecond))
                                .monospacedDigit()
                                .foregroundStyle(PsycheColors.textSecondary)
                        }
                        .psycheSettingsFlatRow()
                    }
                    Button(role: .destructive) {
                        showCancelMigrationConfirm = true
                    } label: {
                        Text("Cancel Migration")
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .psycheSettingsFlatRow()
                    Button {
                        showResetMigrationConfirm = true
                    } label: {
                        Text("Reset Migration Progress")
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.textAccent)
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .buttonStyle(PsychePressableButtonStyle())
                    .psycheSettingsFlatRow()
                } header: {
                    Text("Migration")
                        .settingsSectionHeading()
                } footer: {
                    Text("Backfilling pre-v2 history into v2's shared zone. Already-uploaded records stay on iCloud if you cancel.\n\nIf migration is stuck and retrying doesn't help, Reset Migration Progress clears the local progress so it can start over. Your iCloud data is not deleted.")
                        .settingsSectionFooter()
                }

                Section {
                    LabeledContent(AppLocalized("Reclaimed (v1 records deleted)")) {
                        Text("\(m.v1Deleted)")
                            .monospacedDigit()
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .psycheSettingsFlatRow()
                    LabeledContent(AppLocalized("Pending delete")) {
                        Text("\(m.v1DeletePending)")
                            .monospacedDigit()
                            .foregroundStyle(PsycheColors.textSecondary)
                    }
                    .psycheSettingsFlatRow()
                    if v1ZoneForceDeletedAtTs > 0 {
                        HStack(spacing: PsycheSpacing.sm) {
                            PsycheIconView(systemName: "checkmark.seal.fill")
                                .foregroundStyle(PsycheColors.connectionReady)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                                Text("V1 zone deleted")
                                    .font(PsycheTypography.bodyLarge)
                                    .foregroundStyle(PsycheColors.textPrimary)
                                Text(AppLocalized("Deleted \(deletedAtRelativeString())"))
                                    .font(PsycheTypography.labelSmall)
                                    .foregroundStyle(PsycheColors.textSecondary)
                            }
                        }
                        .psycheSettingsFlatRow()
                    } else {
                        Button(role: .destructive) {
                            showForceDeleteV1Confirm = true
                        } label: {
                            Group {
                                if forceDeleteV1InProgress {
                                    HStack(spacing: PsycheSpacing.sm) {
                                        ProgressView().controlSize(.small)
                                        Text("Deleting v1 zone…")
                                    }
                                } else {
                                    Text("Force Delete V1 Zone of This Device")
                                }
                            }
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .frame(maxWidth: .infinity, alignment: .center)
                        }
                        .buttonStyle(PsychePressableButtonStyle())
                        .disabled(forceDeleteV1InProgress)
                        .psycheSettingsFlatRow()
                        if let status = forceDeleteV1Status {
                            Text(status)
                                .font(PsycheTypography.bodySmall)
                                .foregroundStyle(status.hasPrefix("⚠️") ? PsycheColors.statusErrorText : PsycheColors.textSecondary)
                                .psycheSettingsFlatRow()
                        }
                    }
                } header: {
                    Text("Reclaim v1 space")
                        .settingsSectionHeading()
                } footer: {
                    Text("v1 records are deleted in batches of 100 as their v2 counterparts are confirmed saved, so iCloud usage doesn't double-up during migration.\n\n⚠️ Force-deleting the v1 zone permanently removes ALL legacy records from iCloud and CANNOT be undone. The cloud copy is gone for good. Only proceed if you've confirmed v2 push is at 100% AND every other device of yours has also finished migrating — peers that haven't yet may lose access to legacy data they hadn't received locally.")
                        .settingsSectionFooter()
                }

                if let err = m.lastError {
                    Section {
                        Text(err)
                            .font(PsycheTypography.code)
                            .foregroundStyle(PsycheColors.statusErrorText)
                            .psycheSettingsFlatRow()
                    } header: {
                        Text("Last error")
                            .settingsSectionHeading()
                    }
                }
            }

            iCloudZonesSection
        }
        .psycheSettingsFlatFormCanvas()
        .confirmationDialog("Request Migration", isPresented: $showRequestMigrationConfirm, titleVisibility: .visible) {
            Button("Start Migration") {
                if #available(iOS 17.0, *) {
                    MigrationEngine.shared.requestMigration()
                    Task {
                        await MigrationEngine.shared.runIfNeeded()
                        await refresh()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let count = vm?.unmigratedHistoryCount ?? 0
            let etaH = max(1, count / (50 * 60))
            Text(AppLocalized("About \(count) local records will upload to iCloud. Estimated time ~\(etaH) hr depending on iCloud throttling. You can pause or cancel any time."))
        }
        .confirmationDialog("Cancel Migration?", isPresented: $showCancelMigrationConfirm, titleVisibility: .visible) {
            Button("Cancel Migration", role: .destructive) {
                if #available(iOS 17.0, *) {
                    Task {
                        await MigrationEngine.shared.cancelMigration()
                        await refresh()
                    }
                }
            }
            Button("Keep Migrating", role: .cancel) {}
        } message: {
            Text("Already-uploaded records stay on iCloud. Pending history backfill stops; you can request again later.")
        }
        .confirmationDialog("Reset Migration Progress?", isPresented: $showResetMigrationConfirm, titleVisibility: .visible) {
            Button("Reset Progress", role: .destructive) {
                if #available(iOS 17.0, *) {
                    Task {
                        await MigrationEngine.shared.resetMigrationProgress()
                        await refresh()
                    }
                }
            }
            Button("Keep Current Progress", role: .cancel) {}
        } message: {
            Text("Clears this device's migration progress so it can start over — the phase, the pushed-record ledger and the backfill position.\n\nYour iCloud data is NOT deleted and the v1 zone is untouched. Records already uploaded may be re-sent, which iCloud absorbs harmlessly. Use this when migration is stuck and retrying doesn't help.")
        }
        .confirmationDialog(
            "Force Delete V1 Zone?",
            isPresented: $showForceDeleteV1Confirm,
            titleVisibility: .visible
        ) {
            Button("Delete V1 Zone", role: .destructive) {
                if #available(iOS 17.0, *) {
                    forceDeleteV1InProgress = true
                    forceDeleteV1Status = nil
                    Task {
                        do {
                            let myDeviceId = DeviceIdentity.deviceId
                            try await V1FetcherShim.deleteOwnZone(zoneName: "device-\(myDeviceId)")
                            forceDeleteV1Status = nil
                            v1ZoneForceDeletedAtTs = Date().timeIntervalSince1970
                        } catch {
                            forceDeleteV1Status = "⚠️ Failed: \(error.localizedDescription)"
                        }
                        forceDeleteV1InProgress = false
                        await refresh()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes ALL legacy v1 records from iCloud. The cloud copy is gone for good — there is no undo. Other devices that haven't finished migrating yet will lose access to any legacy data they hadn't already pulled locally.\n\nOnly proceed if v2 push is at 100% AND every device of yours has finished migrating.")
        }
        .sheet(isPresented: $showPauseDialog) {
            PauseSyncSheet { hours in
                if #available(iOS 17.0, *) {
                    SyncCore.shared.pause(for: TimeInterval(hours * 3600))
                }
                showPauseDialog = false
                Task { await refresh() }
            } onCancel: {
                showPauseDialog = false
            } pauseLabel: { pauseLabel(hours: $0) }
        }
        .safeAreaInset(edge: .bottom) {
            Color.clear.frame(height: 24)
        }
        .navigationTitle("iCloud Sync")
#if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
        .task { await refreshLoop() }
        .onAppear {
            if #available(iOS 17.0, *) { SyncCore.shared.userOnSyncSheet = true }
            updateIdleTimer()
        }
        .onDisappear {
            if #available(iOS 17.0, *) { SyncCore.shared.userOnSyncSheet = false }
            setIdleTimerDisabled(false)
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                setIdleTimerDisabled(false)
            } else {
                updateIdleTimer()
            }
        }
        .onChange(of: vm?.pendingPush ?? 0) { _ in
            updateIdleTimer()
        }
        .task { await loadZonesIfNeeded() }
        .confirmationDialog(
            zoneDeleteDialogTitle,
            isPresented: Binding(
                get: { pendingZoneDelete != nil },
                set: { if !$0 { pendingZoneDelete = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingZoneDelete
        ) { row in
            Button("Continue", role: .destructive) {
                let captured = row
                pendingZoneDelete = nil
                DispatchQueue.main.async {
                    zoneSecondConfirm = captured
                }
            }
            Button("Cancel", role: .cancel) { pendingZoneDelete = nil }
        } message: { row in
            Text(zoneDeleteMessage(for: row))
        }
        .confirmationDialog(
            zoneSecondConfirmTitle,
            isPresented: Binding(
                get: { zoneSecondConfirm != nil },
                set: { if !$0 { zoneSecondConfirm = nil } }
            ),
            titleVisibility: .visible,
            presenting: zoneSecondConfirm
        ) { row in
            Button("Permanently Delete", role: .destructive) {
                zoneSecondConfirm = nil
                deletePendingZone(row)
            }
            Button("Cancel", role: .cancel) { zoneSecondConfirm = nil }
        } message: { row in
            Text(zoneSecondConfirmMessage(for: row))
        }
    }

    // MARK: - iCloud Zones inventory

    /// Plain-Swift snapshot of one CKRecordZone for the UI.
    struct ZoneRow: Identifiable, Hashable {
        let name: String
        let kind: Kind
        let isOwn: Bool
        var id: String { name }
        enum Kind: String { case v2, v1, system, other }
    }

    @ViewBuilder
    private var iCloudZonesSection: some View {
        Section {
            if zonesLoading && zonesList.isEmpty {
                HStack(spacing: PsycheSpacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Loading zones…")
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
                .psycheSettingsFlatRow()
            } else if let err = zonesLoadError {
                Text(err)
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.statusErrorText)
                    .psycheSettingsFlatRow()
            } else if zonesList.isEmpty {
                Text("No zones found.")
                    .font(PsycheTypography.bodyMedium)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .psycheSettingsFlatRow()
            } else {
                ForEach(zonesList) { row in
                    zoneRowView(row)
                        .psycheSettingsFlatRow()
                }
            }
            if let zoneDeleteError {
                HStack(alignment: .top, spacing: PsycheSpacing.xsPlus) {
                    PsycheIconView(systemName: "exclamationmark.triangle.fill")
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.statusWarningText)
                        .accessibilityHidden(true)
                    Text(zoneDeleteError)
                        .font(PsycheTypography.bodySmall)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .psycheSettingsFlatRow()
            }
            Button {
                Task { await refreshZones(force: true) }
            } label: {
                HStack(spacing: PsycheSpacing.xsPlus) {
                    if zonesLoading {
                        ProgressView().controlSize(.small)
                    } else {
                        PsycheIconView(systemName: "arrow.clockwise")
                            .accessibilityHidden(true)
                    }
                    Text("Refresh")
                }
                .font(PsycheTypography.bodyLarge)
                .foregroundStyle(PsycheColors.textAccent)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .buttonStyle(PsychePressableButtonStyle())
            .disabled(zonesLoading)
            .psycheSettingsFlatRow()
        } header: {
            Text("iCloud Zones")
                .settingsSectionHeading()
        } footer: {
            Text("Every zone Psyche has created in your iCloud private database. **V2** holds the current sync engine's data; **V1** holds legacy per-device backups from older builds. Deleting a zone is permanent and removes everything inside (records + assets). Use this to reclaim space after migration completes.")
                .settingsSectionFooter()
        }
    }

    @ViewBuilder
    private func zoneRowView(_ row: ZoneRow) -> some View {
        let inFlight = zoneDeleteInProgress == row.name
        HStack(spacing: PsycheSpacing.smPlus) {
            PsycheStatusPill(localized: badgeText(for: row.kind), tone: badgeTone(for: row.kind))
            VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
                HStack(spacing: PsycheSpacing.xs) {
                    Text(row.name)
                        .font(PsycheTypography.code)
                        .foregroundStyle(PsycheColors.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if row.isOwn {
                        PsycheIconView(.personCropCircleFilled, size: 14)
                            .foregroundStyle(PsycheColors.textAccent)
                            .accessibilityLabel(Text("This device"))
                    }
                }
                Text(zoneDescription(for: row))
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: PsycheSpacing.sm)
            if inFlight {
                ProgressView().controlSize(.small)
            } else {
                Button(role: .destructive) {
                    pendingZoneDelete = row
                } label: {
                    PsycheIconView(systemName: "trash")
                        .foregroundStyle(row.kind == .system ? PsycheColors.iconTertiary : PsycheColors.statusErrorText)
                }
                .buttonStyle(.borderless)
                .disabled(row.kind == .system)
                .accessibilityLabel(Text("Delete"))
            }
        }
        .padding(.vertical, PsycheSpacing.xxs)
    }

    /// Human-readable explanation of what each zone stores.
    private func zoneDescription(for row: ZoneRow) -> String {
        switch row.name {
        case "psyche-shared":
            return AppLocalized("V2 sync · chat sessions, messages, compact markers, attachments, skills. Shared by all your devices.")
        case "psyche-devices":
            return AppLocalized("V2 sync · per-device presence records so each device knows the others online.")
        case "psyche-secrets":
            return AppLocalized("V2 sync · environment variables (API keys, etc.) used by your AI tools.")
        default:
            break
        }
        switch row.kind {
        case .v1:
            if row.isOwn {
                return AppLocalized("V1 sync (legacy) · this device's pre-v2 chat backup. Safe to delete after V2 migration completes.")
            }
            return AppLocalized("V1 sync (legacy) · another device's pre-v2 backup. Safe to delete if that device has migrated to V2.")
        case .system:
            return AppLocalized("CloudKit built-in zone. Not used by Psyche.")
        case .other:
            return AppLocalized("Legacy or unknown zone. Inspect before deleting.")
        case .v2:
            return AppLocalized("V2 sync zone.")
        }
    }

    private func badgeText(for kind: ZoneRow.Kind) -> String {
        switch kind {
        case .v2:     return "V2"
        case .v1:     return "V1"
        case .system: return "SYS"
        case .other:  return "?"
        }
    }
    private func badgeTone(for kind: ZoneRow.Kind) -> PsycheStatusPill.Tone {
        switch kind {
        case .v2:     return .success
        case .v1:     return .warning
        case .system: return .neutral
        case .other:  return .neutral
        }
    }

    private var zoneDeleteDialogTitle: String {
        guard let row = pendingZoneDelete else { return "" }
        return AppLocalized("Delete zone \"\(row.name)\"?")
    }

    private func zoneDeleteMessage(for row: ZoneRow) -> String {
        var lines: [String] = []
        lines.append(AppLocalized("This deletes every record + asset inside the zone. It cannot be undone."))
        if row.isOwn {
            lines.append(AppLocalized("⚠️ This is THIS device's own zone."))
        }
        if row.kind == .v2 {
            lines.append(AppLocalized("⚠️ This is a V2 sync zone. Deleting it will stop iCloud sync for the affected category and other devices will lose access to its data."))
        }
        return lines.joined(separator: "\n\n")
    }

    /// Second-stage hard-confirm title.
    private var zoneSecondConfirmTitle: String {
        guard let row = zoneSecondConfirm else { return "" }
        return AppLocalized("Permanently delete \"\(row.name)\"?")
    }

    /// Second-stage hard-confirm message.
    private func zoneSecondConfirmMessage(for row: ZoneRow) -> String {
        var lines: [String] = []
        lines.append(AppLocalized("Last chance. Permanently deleting this zone removes every record and asset Apple holds for it. There is no recovery — even Apple cannot restore this data."))
        if row.kind == .v2 {
            lines.append(AppLocalized("⚠️ Live sync warning: this is a V2 zone that this device may currently be writing to. Any in-flight backup, new chat data, or attachment upload could fail or appear corrupted on this device and its peers until the next full sync rebuilds state."))
        }
        if row.isOwn {
            lines.append(AppLocalized("This device created this zone. Other devices of yours that haven't fetched everything yet will lose access to whatever they haven't pulled locally."))
        }
        return lines.joined(separator: "\n\n")
    }

    private func loadZonesIfNeeded() async {
        if zonesList.isEmpty { await refreshZones(force: false) }
    }

    private func refreshZones(force: Bool) async {
        guard #available(iOS 17.0, *) else { return }
        guard !zonesLoading else { return }
        zonesLoading = true
        zonesLoadError = nil
        defer { zonesLoading = false }
        do {
            let zones = try await V1FetcherShim.listAllZones()
            zonesList = zones
                .filter { $0.name != "_defaultZone" }
                .map { ZoneRow(
                    name: $0.name,
                    kind: ZoneRow.Kind(rawValue: $0.kind.rawValue) ?? .other,
                    isOwn: $0.isOwn
                ) }
            .sorted { (a, b) in
                let order: (ZoneRow.Kind) -> Int = { k in
                    switch k {
                    case .v2: return 0
                    case .v1: return 1
                    case .other: return 2
                    case .system: return 3
                    }
                }
                if order(a.kind) != order(b.kind) {
                    return order(a.kind) < order(b.kind)
                }
                return a.name < b.name
            }
        } catch {
            zonesLoadError = error.localizedDescription
        }
    }

    private func deletePendingZone(_ row: ZoneRow) {
        guard #available(iOS 17.0, *) else { return }
        pendingZoneDelete = nil
        zoneDeleteInProgress = row.name
        zoneDeleteError = nil
        Task {
            var failure: String? = nil
            do {
                try await V1FetcherShim.purgeZone(zoneName: row.name)
            } catch {
                failure = error.localizedDescription
            }
            zoneDeleteInProgress = nil
            await refreshZones(force: true)
            if let failure {
                zoneDeleteError = failure
            }
        }
    }

    /// Decide whether the screen should stay awake based on whether sync has work to do.
    private func updateIdleTimer() {
        let hasWork = (vm?.pendingPush ?? 0) > 0
        setIdleTimerDisabled(hasWork && scenePhase == .active)
    }

    /// The sheet's own lease.
    private func setIdleTimerDisabled(_ disabled: Bool) {
#if canImport(UIKit) && !os(macOS)
        IdleTimerLease.set(.syncMigration, held: disabled, reason: "migration")
#endif
    }

    @ViewBuilder
    private var upgradeTipsBanner: some View {
        let shape = RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
        HStack(alignment: .top, spacing: PsycheSpacing.smPlus) {
            PsycheIconView(systemName: "lightbulb.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PsycheColors.statusWarningText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PsycheSpacing.xs) {
                Text("iCloud Sync upgraded to v2")
                    .font(PsycheTypography.labelMedium)
                    .foregroundStyle(PsycheColors.textPrimary)
                Text("To improve sync experience and reduce iCloud storage, we've upgraded the sync engine. Historical data is being migrated automatically — this may consume some extra battery or cellular data. You can cancel migration any time below.")
                    .font(PsycheTypography.bodySmall)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button {
                tipsDismissed = true
            } label: {
                PsycheIconView(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PsycheColors.iconSecondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(PsychePressableButtonStyle())
            .accessibilityLabel(Text("Dismiss"))
        }
        .padding(.horizontal, PsycheSpacing.lg)
        .padding(.vertical, PsycheSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(PsycheColors.statusWarningBg))
        .overlay {
            shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func actionRowLabel(
        systemImage: String,
        tint: Color,
        title: LocalizedStringKey,
        titleColor: Color? = nil
    ) -> some View {
        HStack(spacing: PsycheSpacing.smPlus) {
            PsycheSettingsIconBadge(systemImage: systemImage, tint: .neutral, outline: .circle)
            Text(title)
                .font(PsycheTypography.bodyLarge)
                .foregroundStyle(titleColor ?? PsycheColors.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func progressRow(title: String, done: Int, total: Int) -> some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.smPlus) {
            HStack {
                Text(title)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(PsycheColors.textPrimary)
                Spacer()
                if total > 0 {
                    let pct = Int(Double(min(done, total)) * 100 / Double(total))
                    Text("\(done) / \(total) (\(pct)%)")
                        .font(PsycheTypography.bodySmall)
                        .monospacedDigit()
                        .foregroundStyle(PsycheColors.textSecondary)
                } else {
                    Text("\(done)")
                        .font(PsycheTypography.bodySmall)
                        .monospacedDigit()
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            if total > 0 {
                PsycheProgressBar(progress: Double(min(done, total)) / Double(total))
            }
        }
        .padding(.vertical, PsycheSpacing.xs)
    }

    private func pauseLabel(hours: Int) -> String {
        if hours == 1 { return AppLocalized("1 hour") }
        if hours == 24 { return AppLocalized("1 day") }
        return AppLocalized("\(hours) hours")
    }

    private func throttleRemaining(until: Date) -> String {
        let secs = max(0, Int(until.timeIntervalSinceNow))
        if secs < 60 { return AppLocalized("Throttled · \(secs)s") }
        let mins = (secs + 30) / 60
        return AppLocalized("Throttled · \(mins)m")
    }

    /// ETA from current 1-min average rate.
    private func estimateETA(remaining: Int, rps: Double) -> String {
        guard remaining > 0 else { return AppLocalized("Done") }
        guard rps > 0.05 else { return "—" }
        let secs = Int(Double(remaining) / rps)
        if secs < 60 { return AppLocalized("<1 min") }
        let mins = secs / 60
        if mins < 60 { return AppLocalized("\(mins) min") }
        let hours = mins / 60
        if hours < 24 { return AppLocalized("\(hours) hr") }
        let days = hours / 24
        return AppLocalized("\(days) day")
    }

    private func formatRate(_ rps: Double) -> String {
        if rps < 0.05 { return AppLocalized("0 rec/s") }
        if rps < 10 { return String(format: "%.1f rec/s", rps) }
        return String(format: "%.0f rec/s", rps)
    }

    private func bootDelayRemaining(until: Date) -> String {
        let secs = max(0, Int(until.timeIntervalSinceNow))
        if secs < 60 { return AppLocalized("Starting in \(secs) sec") }
        let mins = (secs + 30) / 60
        return AppLocalized("Starting in \(mins) min")
    }

    private func pauseRemaining(until: Date) -> String {
        let secs = Int(until.timeIntervalSinceNow)
        if secs < 60 { return AppLocalized("Resume in <1 min") }
        let mins = secs / 60
        if mins < 60 { return AppLocalized("Resume in \(mins) min") }
        let hours = (mins + 30) / 60
        return AppLocalized("Resume in \(hours) hr")
    }

    private func relative(_ date: Date?) -> String {
        guard let date else { return AppLocalized("Never") }
        let secs = Int(Date().timeIntervalSince(date))
        if secs < 60 { return AppLocalized("Just now") }
        let mins = secs / 60
        if mins < 60 { return AppLocalized("\(mins) min ago") }
        let hours = mins / 60
        if hours < 24 { return AppLocalized("\(hours) hr ago") }
        let days = hours / 24
        return AppLocalized("\(days) day ago")
    }

    /// Renders the persisted v1-zone-deleted timestamp as a relative string (e.g. "2 min ago").
    private func deletedAtRelativeString() -> String {
        guard v1ZoneForceDeletedAtTs > 0 else { return AppLocalized("Just now") }
        return relative(Date(timeIntervalSince1970: v1ZoneForceDeletedAtTs))
    }

    /// Self-cancelling 5s refresh loop driven by `.task`, replacing the graph-bound
    /// `Timer.publish().autoconnect()` + `.onReceive` that AttributeGraph could tear down mid-transaction
    /// (UAF).
    @MainActor
    /// One line for what the Phase 3 drain is doing; nil when there is nothing to add to the status row.
    private func migrationActivityLine(_ activity: MigrationDrain.Activity?) -> String? {
        guard let activity else { return nil }
        let time: (Date) -> String = { $0.formatted(date: .omitted, time: .shortened) }
        switch activity {
        case .pushing(let window):
            return String(format: AppLocalized("Pushing (window %lld)"), window)
        case .blocked(.throttled(let until), _):
            return String(format: AppLocalized("Waiting — iCloud rate limit until %@"), time(until))
        case .blocked(.userPaused(let until), _):
            return String(format: AppLocalized("Paused by you until %@"), time(until))
        case .blocked(.offline, _):
            return AppLocalized("Waiting for network")
        }
    }

    private func refreshLoop() async {
        if #available(iOS 17.0, *) {
            Task { await MigrationEngine.shared.resumeIfSuspended(trigger: "syncSheet") }
        }
        await refresh()
        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: Self.refreshIntervalSeconds * 1_000_000_000)
            } catch {
                return
            }
            let backgrounded: Bool
            if #available(iOS 17.0, *) {
                backgrounded = SyncCore.shared.isAppInBackground
            } else {
                backgrounded = false
            }
            if !backgrounded {
                await refresh()
            }
        }
    }

    @MainActor
    private func refresh() async {
        guard #available(iOS 17.0, *) else { return }
        var next = VM()
        next.v2Enabled = SyncV2Bootstrap.isEnabled
        next.isRunning = SyncCore.shared.isRunning
        next.transportName = SyncCore.shared.transports.first?.name ?? ""
        next.totalSent = SyncCore.shared.totalSent
        next.totalReceived = SyncCore.shared.totalReceived
        next.lastSendAt = SyncCore.shared.lastSendAt
        next.lastFetchAt = SyncCore.shared.lastFetchAt
        next.pausedUntil = SyncCore.shared.pausedUntil
        next.bootDelayUntil = SyncCore.shared.bootDelayUntil
        next.throttledUntil = SyncCore.shared.nextEarliestSendAt
        next.migrationRequested = SyncV2Bootstrap.isMigrationRequested
        next.unmigratedHistoryCount = await MigrationEngine.shared.unmigratedHistoryCount()
        next.lastFailureMessage = await MigrationEngine.shared.lastErrorIfFailed()
        next.isCanceledByUser = await MigrationEngine.shared.isCanceledByUser()
        next.throttleLabel = SyncCore.shared.throttleLabel
        next.ratePerSecond = SyncCore.shared.recentRatePerSecond
        switch SyncCore.shared.networkClass {
        case .wifi: next.network = "Wi-Fi"
        case .cellular: next.network = "Cellular"
        case .other: next.network = "Other"
        }
        let counts = await ChatStore.shared.countDirtyRecords()
        next.pendingPush = counts.byType.filter { $0.key.hasSuffix("V2") }.values.reduce(0, +)
        let split = await ChatStore.shared.countDirtyV2ByPriority()
        next.pendingPushNew = split.newCount
        next.pendingPushMigration = split.migrationCount
        if let s = await MigrationEngine.shared.progressSummary() {
            next.migration = MigrationVM(
                phase: String(describing: s.phase),
                status: s.status.rawValue,
                pushDone: s.pushDone,
                pushTotal: s.pushTotal,
                v1Deleted: s.v1Deleted,
                v1DeletePending: s.v1DeletePending,
                lastError: s.lastError,
                isSuspended: s.isSuspended,
                suspendedReason: s.suspendedReason,
                isDriving: s.isDriving,
                activity: s.activity
            )
        }
        vm = next
    }
}

private struct PauseSyncSheet: View {
    let onPick: (Int) -> Void
    let onCancel: () -> Void
    let pauseLabel: (Int) -> String
    @Environment(\.dismiss) private var dismiss

    private let hoursOptions = [1, 3, 6, 12, 24]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(hoursOptions, id: \.self) { hours in
                        Button {
                            onPick(hours)
                        } label: {
                            HStack {
                                Text(pauseLabel(hours))
                                    .font(PsycheTypography.bodyLarge)
                                    .foregroundStyle(PsycheColors.textPrimary)
                                Spacer()
                                PsycheIconView(systemName: "chevron.right")
                                    .font(.system(size: PsycheMetrics.Settings.disclosureSize, weight: .semibold))
                                    .foregroundStyle(PsycheColors.iconDisclosure)
                                    .accessibilityHidden(true)
                            }
                        }
                        .buttonStyle(PsychePressableButtonStyle())
                        .psycheSettingsFlatRow()
                    }
                } footer: {
                    Text("Pending changes are preserved locally and pushed once the pause ends.")
                        .settingsSectionFooter()
                }
            }
            .psycheSettingsFlatListCanvas()
            .navigationTitle("Pause iCloud Sync")
#if !os(macOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel() }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}
