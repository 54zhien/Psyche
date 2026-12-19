import SwiftUI

/// iCloud Sync status sheet. Long-lived destination — used during the
/// v1→v2 migration to show migration progress, and after migration to
/// show ongoing sync activity (pending push, last send/fetch, totals).
///
/// The "Migration" sections are conditional on
/// `MigrationEngine.progressSummary()` returning non-nil; once status is
/// `completed` they disappear and only the day-to-day sync view remains.
struct SyncMigrationDetailView: View {
    @State private var vm: VM?
    @State private var showPauseDialog = false
    @State private var showRequestMigrationConfirm = false
    @State private var showCancelMigrationConfirm = false
    @State private var showForceDeleteV1Confirm = false
    @State private var showResetMigrationConfirm = false
    @State private var forceDeleteV1Status: String? = nil
    @State private var forceDeleteV1InProgress = false
    // iCloud Zones inventory section
    @State private var zonesList: [ZoneRow] = []
    @State private var zonesLoading = false
    @State private var zonesLoadError: String? = nil
    /// [T-icloud-zone-delete-resurrect] Delete failures are kept SEPARATE from
    /// `zonesLoadError`, which `refreshZones()` clears on every entry. Sharing
    /// one slot meant the refresh that follows a delete always erased the
    /// reason the delete failed.
    @State private var zoneDeleteError: String? = nil
    @State private var pendingZoneDelete: ZoneRow? = nil
    /// Second-stage confirmation. First dialog ("are you sure?") flips
    /// pendingZoneDelete → zoneSecondConfirm so the user has to
    /// acknowledge a more pointed warning before the actual API call
    /// fires. Two distinct sheets prevent muscle-memory taps from
    /// silently nuking a v2 zone that v2 sync is actively writing to.
    @State private var zoneSecondConfirm: ZoneRow? = nil
    @State private var zoneDeleteInProgress: String? = nil
    /// Persists the "v1 zone has been force-deleted" state so the
    /// confirmation row stays visible across app launches and the
    /// destructive button doesn't reappear after a successful delete.
    /// Reset by the "Delete iCloud Data" recovery flow if it ever
    /// re-creates a v1 zone.
    @AppStorage("cloudSync.v2.v1ZoneForceDeletedAt") private var v1ZoneForceDeletedAtTs: Double = 0
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("cloudSync.v2.tipsDismissed") private var tipsDismissed: Bool = false
    // [T-ios-migration-timer-sessionlist-uaf-crash] The 5s refresh cadence is
    // driven by a `.task` async loop (see refreshLoop), NOT a process-lived
    // `Timer.publish(every:5).autoconnect()` subscribed via `.onReceive`. A
    // graph-bound Combine publisher's sink is a SwiftUI attribute AttributeGraph
    // re-creates on every body transaction; a tick delivered while that attribute
    // is torn down/rebuilt releases the dangling `SubscriptionView` sink closure →
    // use-after-free (SubscriptionView.Subscriber.updateValue → MutableBox.value.setter
    // → destroy for SubscriptionView → swift_release_dealloc, CODESIGNING Invalid Page,
    // TestFlight crash1/crash2, 1.10(43)). This is the same mechanism 665c15fb fixed
    // in ContentView; that commit only converted the ContentView binding point, so
    // this sheet (and CloudSyncSettingsV2View) remained on the crashing pattern.
    private static let refreshIntervalSeconds: UInt64 = 5

    struct VM {
        var v2Enabled: Bool = false
        var isRunning: Bool = false
        var transportName: String = ""
        var pendingPush: Int = 0          // current V2 dirty count (sum)
        var pendingPushNew: Int = 0       // priority=0 (user-driven)
        var pendingPushMigration: Int = 0 // priority=1 (history backfill)
        var totalSent: Int = 0
        var totalReceived: Int = 0
        var lastSendAt: Date?
        var lastFetchAt: Date?
        var pausedUntil: Date?
        var bootDelayUntil: Date?
        var throttledUntil: Date?

        var migration: MigrationVM?
        // Opt-in migration: history left local until the user requests.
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
        // Removed: v1ZoneTotalAtStart / v1ZoneRemaining — the displayed
        // count was an unreliable estimate (snapshot at migration start
        // minus reclaimed, with the rolling cloud-side query layered on
        // top), and gave users a misleading sense of progress. The new
        // v1-zone control is a manual "Force Delete V1 Zone" button.
        let lastError: String?
        /// [T-icloud-migration-suspended-ui] Nothing is driving the migration
        /// until the app is relaunched. Distinct from `status`, which stays
        /// "in_progress" across a deferral.
        let isSuspended: Bool
        /// [T-icloud-migration-keeps-going] Why it suspended, the engine is
        /// driving right now, and what the Phase 3 drain is doing.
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
                        // Zero out the Form Section's default cell
                        // insets so the banner sits flush against the
                        // sheet edges. Banner provides its own 16pt
                        // horizontal + 12pt vertical padding inside the
                        // rounded yellow background.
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
            // Top status — always visible while v2 is enabled.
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
                            // boot deadline passed but SyncCore.start() is still
                            // mid-flight (CKDatabase ensureZonesExist + initial
                            // sendChanges take a few seconds after the delay
                            // expires). Show 'Starting…' until isRunning flips.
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
                                        .psycheThemeLabel()
                                        .frame(width: PsycheSpacing.xxxl, height: PsycheSpacing.xxxl)
                                        .background { PsycheCreamSurface(shape: Circle()) }
                                        .contentShape(Circle())
                                }
                                .buttonStyle(PsychePressableButtonStyle())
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

            // Opt-in section: V2 is enabled but the user has never
            // tapped "Request Migration", and there is local pre-v2
            // history sitting unsynced. Without this entry point, an
            // upgrading user has NO way to backfill their old chats
            // into V2 from the UI — progressSummary() short-circuits on
            // !isMigrationRequested, the Recovery section below requires
            // a prior failure/cancel, and CloudSyncSettingsV2View
            // doesn't surface migration directly. Surface a single
            // "Migrate Now" prompt with the eligible count so the user
            // can decide.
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

            // Recovery section: appears when migration is not running
            // and either (a) the last attempt failed, or (b) the user
            // canceled and there's still backlog to migrate. Lets them
            // resume.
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
                    // [T-icloud-migration-suspended-ui] A deferred phase leaves
                    // `status` at "in_progress" even though nothing is running,
                    // so the sheet used to show an active status over a frozen
                    // counter plus an ETA computed from a rate of zero. Say
                    // plainly that it is paused and name the one action that
                    // resumes it, and drop the meaningless estimate.
                    //
                    // [T-icloud-migration-keeps-going] Suspension now happens only
                    // after a whole window with no progress, resumes on its own
                    // (foreground, opening this page), and can be resumed here.
                    // While it runs, say what it is actually doing instead of
                    // letting a throttled wait read as "stuck".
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
                    // [T-icloud-migration-reset] Escape hatch for a migration
                    // that no retry can un-stick (Psyche#154). Distinct from
                    // "Force Delete V1 Zone" below: this only discards LOCAL
                    // progress, nothing on the server.
                    Button {
                        showResetMigrationConfirm = true
                    } label: {
                        Text("Reset Migration Progress")
                            .font(PsycheTypography.bodyLarge)
                            .foregroundStyle(PsycheColors.textAccent)
                            .psycheGoldOutline()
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
                        // Permanent confirmation row — once the user has
                        // force-deleted, the destructive action is no
                        // longer relevant on this device, so we hide
                        // the button and show a green confirmation
                        // instead. Survives relaunches via @AppStorage.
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

            // iCloud Zones inventory. Lists every CKRecordZone the user's
            // private database holds for this app, classified by kind
            // (v2 / v1 / system). Lets the user reclaim space by
            // deleting whole zones they no longer need.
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
            let etaH = max(1, count / (50 * 60))   // 50 records/min ballpark, hours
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
            // Bottom breathing room so the trailing section footer doesn't
            // butt up against the sheet edge / show-through content.
            Color.clear.frame(height: 24)
        }
        .navigationTitle("iCloud Sync")
#if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
        // [T-ios-migration-timer-sessionlist-uaf-crash] `.task` async refresh loop
        // replaces the old `.task { await refresh() }` + `.onReceive(timer)` pair.
        // SwiftUI owns this Task by view identity and cancels it deterministically on
        // teardown, so there is no graph-bound Combine sink to be released
        // mid-transaction (the crash that pattern caused — see refreshIntervalSeconds).
        .task { await refreshLoop() }
        .onAppear {
            if #available(iOS 17.0, *) { SyncCore.shared.userOnSyncSheet = true }
            updateIdleTimer()
        }
        .onDisappear {
            if #available(iOS 17.0, *) { SyncCore.shared.userOnSyncSheet = false }
            // Always release the idle-timer hold when the sheet goes away.
            setIdleTimerDisabled(false)
        }
        .onChange(of: scenePhase) { phase in
            // App backgrounded → release the hold so the OS can sleep
            // normally. Re-applies on return based on current activity.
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
            // First confirmation — explains what's about to happen. Tap
            // "Continue" to advance to the second, stronger dialog.
            Button("Continue", role: .destructive) {
                let captured = row
                pendingZoneDelete = nil
                // Defer to next runloop so the first sheet is fully
                // dismissed before the second one appears (SwiftUI
                // refuses to present overlapping confirmationDialogs).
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
            // Final hard-confirm. Spell out what cannot be undone.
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

    /// Plain-Swift snapshot of one CKRecordZone for the UI. Mirrors
    /// MigrationEngine.ZoneInfo but lives here so the section doesn't
    /// have to drag the engine type through SwiftUI conformances.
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
            // [T-icloud-zone-delete-resurrect] A delete that failed says so,
            // right under the list it failed to change. Previously the message
            // was written into a slot the following refresh cleared, so the
            // row silently stayed and the user was left retrying forever.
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
                .psycheGoldOutline()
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
                            .psycheGoldOutline()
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
                // The default _defaultZone is system-managed and can't
                // safely be deleted; gray it out.
                .disabled(row.kind == .system)
                .accessibilityLabel(Text("Delete"))
            }
        }
        .padding(.vertical, PsycheSpacing.xxs)
    }

    /// Human-readable explanation of what each zone stores. Branches on
    /// well-known zone names first (V2 zones have stable, code-defined
    /// names) and falls back to kind for V1 / other.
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

    /// Second-stage hard-confirm title. Mirrors the destructive verb
    /// of the final button so the user sees the same wording twice.
    private var zoneSecondConfirmTitle: String {
        guard let row = zoneSecondConfirm else { return "" }
        return AppLocalized("Permanently delete \"\(row.name)\"?")
    }

    /// Second-stage hard-confirm message. Spells out the irreversible
    /// nature in plain language + explicitly warns about live-sync
    /// disruption for V2 zones (the case most likely to surprise the
    /// user — V1 is legacy + likely already abandoned).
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
                // _defaultZone is CloudKit's built-in zone present in every
                // private database. Psyche never writes to it and CK refuses
                // to delete it, so showing it just adds noise + a disabled
                // trash button. Hide it.
                .filter { $0.name != "_defaultZone" }
                .map { ZoneRow(
                    name: $0.name,
                    kind: ZoneRow.Kind(rawValue: $0.kind.rawValue) ?? .other,
                    isOwn: $0.isOwn
                ) }
            .sorted { (a, b) in
                // v2 first, then v1, then system, then other; secondary
                // sort by name so output is stable.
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
                // [T-icloud-zone-delete-resurrect] purgeZone (not
                // deleteOwnZone) — it stops the engine that owns the zone,
                // deletes, then reads the zone list back to confirm the zone
                // is really gone instead of trusting the delete call.
                try await V1FetcherShim.purgeZone(zoneName: row.name)
            } catch {
                failure = error.localizedDescription
            }
            zoneDeleteInProgress = nil
            // Refresh FIRST, then publish the error. refreshZones() clears
            // `zonesLoadError` on entry, so setting it before the refresh —
            // as this did — wiped the message every time and made a failed
            // delete look exactly like a successful one: no error, and a row
            // that stubbornly stays put. That silence is why this shipped.
            await refreshZones(force: true)
            if let failure {
                zoneDeleteError = failure
            }
        }
    }

    /// Decide whether the screen should stay awake based on whether sync
    /// has work to do. While the sheet is the active foreground context
    /// AND there are pending pushes, hold the idle timer. Otherwise let
    /// the system sleep normally.
    private func updateIdleTimer() {
        let hasWork = (vm?.pendingPush ?? 0) > 0
        setIdleTimerDisabled(hasWork && scenePhase == .active)
    }

    /// [T-idle-timer-lease] The sheet's own lease. Writing the flag directly
    /// set it to false whenever there was no pending push, which also turned
    /// off Keep Screen Awake and the backup's lock.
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

    /// ETA from current 1-min average rate. Returns "—" when rate is
    /// effectively zero (heavy throttle window). Formats: "<1 min",
    /// "12 min", "3 hr", "2 day".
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

    /// Renders the persisted v1-zone-deleted timestamp as a relative
    /// string (e.g. "2 min ago"). Falls back to "just now" when the
    /// timestamp is in the future or missing.
    private func deletedAtRelativeString() -> String {
        guard v1ZoneForceDeletedAtTs > 0 else { return AppLocalized("Just now") }
        return relative(Date(timeIntervalSince1970: v1ZoneForceDeletedAtTs))
    }

    /// [T-ios-migration-timer-sessionlist-uaf-crash] Self-cancelling 5s refresh
    /// loop driven by `.task`, replacing the graph-bound `Timer.publish().autoconnect()`
    /// + `.onReceive` that AttributeGraph could tear down mid-transaction (UAF).
    /// SwiftUI cancels this Task on the sheet's teardown, so no dangling subscription
    /// survives. Refreshes once immediately (mirroring the old `.task { await refresh() }`)
    /// then every 5s. Skips the refresh while backgrounded — the sheet has nothing to
    /// display then, and it resumes on the next tick after return to foreground.
    @MainActor
    /// [T-icloud-migration-keeps-going] One line for what the Phase 3 drain is
    /// doing; nil when there is nothing to add to the status row.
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
        // [T-icloud-migration-keeps-going] Opening this page resumes a
        // suspended migration (subject to the auto-resume interval). Its own
        // Task: the run lasts far longer than the page, and must not end with it.
        if #available(iOS 17.0, *) {
            Task { await MigrationEngine.shared.resumeIfSuspended(trigger: "syncSheet") }
        }
        await refresh()
        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: Self.refreshIntervalSeconds * 1_000_000_000)
            } catch {
                return  // cancelled during sleep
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
