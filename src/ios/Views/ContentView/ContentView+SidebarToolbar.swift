//
//  ContentView+SidebarToolbar.swift
//  Psyche - home screen (session list, navigation, settings entry)
//
//  ContentView, sidebar toolbar: toolbar items (new chat, tools, settings,
//  terminal, alarms), the navigation-title sync indicator and the migration /
//  sync subtitle with its self-cancelling refresh loop.
//
//  Map of the ContentView files: ContentView/ContentView.swift.
//

import SwiftUI

extension ContentView {
    // MARK: - Sidebar Toolbar

    /// Refresh cadence for the sidebar migration subtitle, in seconds.
    private static let migrationSubtitleRefreshInterval: UInt64 = 5

    /// [T-ios-migration-timer-sessionlist-uaf-crash] Self-cancelling refresh loop
    /// for `migrationSubtitle`, driven by `.task` on the identity-stable sidebar
    /// Group. Replaces the process-lived `Timer.publish().autoconnect()` +
    /// `.onReceive` that AttributeGraph could tear down mid-transaction (UAF).
    ///
    /// SwiftUI cancels this Task when the Group's identity ends, so the loop stops
    /// cleanly with no dangling subscription. It parks (no refresh, cheap poll)
    /// while the app is backgrounded — the crash reproduced with the app in the
    /// background, and a hidden sidebar has nothing to display anyway.
    @MainActor
    func migrationSubtitleLoop() async {
        // Mirror the old `.onAppear { refreshMigrationSubtitle() }`: refresh once
        // immediately so the subtitle is correct as soon as the sidebar appears.
        refreshMigrationSubtitle()
        while !Task.isCancelled {
            do {
                try await Task.sleep(nanoseconds: Self.migrationSubtitleRefreshInterval * 1_000_000_000)
            } catch {
                return  // cancelled during sleep
            }
            // Skip the refresh while backgrounded; keep looping so it resumes on
            // return to foreground without needing a separate scene-phase wake.
            // Read the process-level flag (kept current by the scenePhase observer)
            // rather than the `@Environment(\.scenePhase)` captured in this `.task`
            // closure's `self` snapshot, which would be stale.
            let backgrounded: Bool
            if #available(iOS 17.0, *) {
                backgrounded = SyncCore.shared.isAppInBackground
            } else {
                backgrounded = false
            }
            if !backgrounded {
                refreshMigrationSubtitle()
            }
        }
    }

    private func refreshMigrationSubtitle() {
        guard #available(iOS 17.0, *), SyncV2Bootstrap.isEnabled else {
            if migrationSubtitle != nil { migrationSubtitle = nil }
            return
        }
        Task { @MainActor in
            // Engine reports paused first regardless of dirty queue.
            if SyncCore.shared.pausedUntil != nil {
                if migrationSubtitle != .paused { migrationSubtitle = .paused }
                return
            }
            let counts = await ChatStore.shared.countDirtyRecords()
            let byType = Self.formatV2DirtyByType(counts.byType)
            let engineUp = SyncCore.shared.isRunning
            // Engine down but dirty queue is non-empty → stalled, not
            // syncing. The rotating icon would lie about progress.
            if !engineUp, !byType.isEmpty {
                if migrationSubtitle != .waiting { migrationSubtitle = .waiting }
                return
            }
            if let summary = await MigrationEngine.shared.progressSummary() {
                let pct = summary.pushTotal > 0 ? Int(Double(summary.pushDone) * 100.0 / Double(summary.pushTotal)) : 0
                let next: SyncSubtitleState = engineUp
                    ? .migrating(percent: pct, byType: byType)
                    : .waiting
                if migrationSubtitle != next { migrationSubtitle = next }
                return
            }
            if !byType.isEmpty {
                let next: SyncSubtitleState = engineUp ? .syncing(byType: byType) : .waiting
                if migrationSubtitle != next { migrationSubtitle = next }
            } else {
                // No active sync work — hide the subtitle entirely so the
                // "Psyche" title sits at its normal size.
                if migrationSubtitle != nil { migrationSubtitle = nil }
            }
        }
    }

    /// Map v2 dirty-by-type counts → display capsules. Only types with
    /// dirty>0 are returned, sorted by count desc, top 3.
    private static func formatV2DirtyByType(_ byType: [String: Int]) -> [(label: String, count: Int)] {
        let labels: [String: String] = [
            "SessionV2": "Ses",
            "MessageV2": "Msg",
            "SessionFileV2": "Fil",
            "CompactMarkerV2": "Cmp",
            "ProviderConfigV2": "Prv",
            "EnvVarV2": "Env",
            "SyncDeviceV2": "Dev",
            "SkillV2": "Skl",
        ]
        return byType
            .compactMap { (k, v) -> (String, Int)? in
                guard v > 0, let label = labels[k] else { return nil }
                return (label, v)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(3)
            .map { (label: $0.0, count: $0.1) }
    }

    /// Tiny indicator next to the "Psyche" title showing the sync state.
    @ViewBuilder
    func titleSyncIndicator(for state: SyncSubtitleState?) -> some View {
        switch state {
        case .none, .upToDate:
            PsycheIconView(systemName: "checkmark.circle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(PsycheColors.connectionReady)
                .accessibilityLabel(Text("Up to date"))
        case .paused:
            PsycheIconView(.pauseCircleFilled, size: 11)
                .foregroundStyle(PsycheColors.statusWarningText)
                .accessibilityLabel(Text("Sync paused"))
        case .migrating, .syncing:
            PulseRotateIcon()
        case .waiting:
            PsycheIconView(.clock, size: 11)
                .foregroundStyle(PsycheColors.statusWarningText)
                .accessibilityLabel(Text("Waiting"))
        }
    }

    @ViewBuilder
    private func syncSubtitleView(_ state: SyncSubtitleState) -> some View {
        HStack(spacing: PsycheSpacing.xs) {
            switch state {
            case .paused:
                PsycheIconView(.pauseCircleFilled, size: 9)
                    .foregroundStyle(PsycheColors.statusWarningText)
                    .accessibilityHidden(true)
                Text("Sync paused")
                    .font(.caption2)
                    .foregroundStyle(PsycheColors.textSecondary)
            case .migrating(let pct, let byType):
                PsycheIconView(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .accessibilityHidden(true)
                Text("\(pct)%")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(PsycheColors.textSecondary)
                ForEach(byType.indices, id: \.self) { i in
                    syncTypeChip(label: byType[i].label, count: byType[i].count)
                }
            case .syncing(let byType):
                PsycheIconView(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .accessibilityHidden(true)
                ForEach(byType.indices, id: \.self) { i in
                    syncTypeChip(label: byType[i].label, count: byType[i].count)
                }
            case .upToDate:
                PsycheIconView(systemName: "checkmark.circle.fill")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(PsycheColors.connectionReady)
                    .accessibilityHidden(true)
                Text("Up to date")
                    .font(.caption2)
                    .foregroundStyle(PsycheColors.textSecondary)
            case .waiting:
                PsycheIconView(.clock, size: 9)
                    .foregroundStyle(PsycheColors.statusWarningText)
                    .accessibilityHidden(true)
                Text("Waiting")
                    .font(.caption2)
                    .foregroundStyle(PsycheColors.textSecondary)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, PsycheSpacing.sm)
        .padding(.vertical, PsycheSpacing.xxs)
        .background(PsycheColors.bgSecondary, in: Capsule())
    }

    @ViewBuilder
    private func syncTypeChip(label: String, count: Int) -> some View {
        HStack(spacing: PsycheSpacing.xxs) {
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(PsycheColors.textSecondary)
            Text(formatCompact(count))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(PsycheColors.textSecondary)
        }
    }

    /// Compact integer formatting: 89,401 → "89k", 1,234 → "1.2k", 740 → "740".
    private func formatCompact(_ n: Int) -> String {
        if n < 1000 { return "\(n)" }
        if n < 10_000 {
            let v = Double(n) / 1000.0
            return String(format: "%.1fk", v)
        }
        return "\(n / 1000)k"
    }

    /// The toolbar's terminal icon, pre-scaled to 24pt.
    ///
    /// The asset is a 200x200 bitmap; handing `Image("TerminalCircle")` straight
    /// to the toolbar makes UIKit build the bar button at its 200pt intrinsic
    /// size (see the note at the label). Rendering it to a 24pt UIImage with
    /// UIGraphicsImageRenderer makes the intrinsic size correct at the source,
    /// so it is the same whether it goes through SwiftUI layout or the
    /// UIBarButtonItem bridge. `alwaysTemplate` preserves the asset's template
    /// rendering intent so it still follows the toolbar tint.
    private static let terminalCircleIcon: UIImage = {
        let side: CGFloat = 24
        guard let source = UIImage(named: "TerminalCircle") else {
            return UIImage()
        }
        let size = CGSize(width: side, height: side)
        let scaled = UIGraphicsImageRenderer(size: size).image { _ in
            source.draw(in: CGRect(origin: .zero, size: size))
        }
        return scaled.withRenderingMode(.alwaysTemplate)
    }()

    #if DEBUG
    func toggleDebugScreenAwake() {
        keepScreenAwake.toggle()
        IdleTimerLease.set(.debugMenu, held: keepScreenAwake, reason: "debug menu")
    }
    #endif

    @ToolbarContentBuilder
    var sidebarToolbarContent: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            let canOpenSync: Bool = {
                if #available(iOS 17.0, *) { return SyncV2Bootstrap.isEnabled }
                return false
            }()
            let sidebarTitle = (botStore.mainBot?.name.isEmpty == false ? botStore.mainBot?.name : nil) ?? soulName
            let titleLabel = Text(sidebarTitle)
                .font(.system(size: 18.5, weight: .semibold))
                .foregroundStyle(PsycheColors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .overlay(alignment: .leading) {
                    if canOpenSync {
                        Button {
                            activeToolSheet = .syncMigrationDetail
                        } label: {
                            titleSyncIndicator(for: migrationSubtitle)
                                .contentShape(Rectangle())
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                        .offset(x: -27)
                    }
                }

            Group {
                if canOpenSync {
                    Button {
                        activeToolSheet = .syncMigrationDetail
                    } label: {
                        titleLabel
                    }
                    .buttonStyle(.plain)
                } else {
                    titleLabel
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
        }
        ToolbarItem(placement: .topBarLeading) {
            Button {
                activeToolSheet = .settings
            } label: {
                PsycheIconView(systemName: "gear")
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if hasAlarms {
                Button {
                    showAlarmList = true
                } label: {
                    PsycheIconView(systemName: "alarm")
                        .font(.system(size: 15, weight: .medium))
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Button {
                    showTerminal = true
                } label: {
                    Label("Shell Terminal", image: "psyche_nav_terminal")
                }
                Button {
                    activeToolSheet = .rootfsManagement
                } label: {
                    Label("Rootfs Management", image: "psyche_nav_storage")
                }
                Divider()
                Button {
                    activeToolSheet = .browser
                } label: {
                    Label("Open Browser", image: PsycheIcon.navBrowser.rawValue)
                }
                Button {
                    activeToolSheet = .browserManagement
                } label: {
                    Label("Browser Settings", image: "psyche_nav_browser")
                }
                #if DEBUG
                Divider()
                Button(action: toggleDebugScreenAwake) {
                    Label("Keep Screen Awake", image: (keepScreenAwake ? PsycheIcon.checkCircleFilled : .sun).rawValue)
                }
                #endif
            } label: {
                Image(uiImage: Self.terminalCircleIcon)
            }
        }
    }
}
