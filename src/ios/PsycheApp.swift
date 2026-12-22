import SwiftUI
import ObjectiveC
import FileProvider
import UserNotifications

private let shareLog = AppLogger(category: "Share")
private let lifecycleLog = AppLogger(category: "Lifecycle")

// MARK: - Bundle Language Override

/// Overrides `Bundle.main.localizedString(forKey:value:table:)` so that `String(localized:)` and UIKit
/// strings respect the in-app language setting without requiring an app restart.
extension Bundle {
    private static var overrideBundleKey: UInt8 = 0

    /// The language-specific `.lproj` bundle currently in use, or `nil` for system default.
    var languageBundle: Bundle? {
        get { objc_getAssociatedObject(self, &Self.overrideBundleKey) as? Bundle }
        set { objc_setAssociatedObject(self, &Self.overrideBundleKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// Call once at launch to swizzle `localizedString(forKey:value:table:)`.
    static func enableLanguageOverride() {
        let original = class_getInstanceMethod(Bundle.self, #selector(localizedString(forKey:value:table:)))!
        let swizzled = class_getInstanceMethod(Bundle.self, #selector(overrideLocalizedString(forKey:value:table:)))!
        method_exchangeImplementations(original, swizzled)
    }

    @objc private func overrideLocalizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        if self == Bundle.main, let bundle = languageBundle {
            return bundle.overrideLocalizedString(forKey: key, value: value, table: tableName)
        }
        return overrideLocalizedString(forKey: key, value: value, table: tableName)
    }

    /// Sets the override language.
    static func setLanguage(_ code: String?) {
        guard let code, !code.isEmpty,
              let path = Bundle.main.path(forResource: code, ofType: "lproj"),
              let bundle = Bundle(path: path) else {
            Bundle.main.languageBundle = nil
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            return
        }
        Bundle.main.languageBundle = bundle
        UserDefaults.standard.set([code], forKey: "AppleLanguages")
    }
}

extension Notification.Name {
    static let newChatRequested = Notification.Name("newChatRequested")
    /// Posted when a new session is persisted to the database. `object` is the session ID (`String`).
    static let sessionDidCreate = Notification.Name("sessionDidCreate")
    /// Posted when a session's title or messages are updated.
    static let sessionDidUpdate = Notification.Name("sessionDidUpdate")
    /// Posted once a previously unreadable chat database is readable again.
    static let chatStoreDidReopen = Notification.Name("chatStoreDidReopen")
    /// Posted after sessions were deleted outside the sidebar (Settings › Storage). userInfo: ["ids":
    /// [String]].
    static let sessionsDeletedElsewhere = Notification.Name("sessionsDeletedElsewhere")
    /// Posted when an agent loop ends on a VM that is not the currently-displayed one. `object` is the
    /// session ID (`String`).
    static let sessionAgentLoopDidEnd = Notification.Name("sessionAgentLoopDidEnd")
    /// Posted when the user wants to move input (text + attachments) to another session. userInfo:
    /// ["targetId": String].
    static let moveInputToSession = Notification.Name("moveInputToSession")
    /// Posted when a session's model binding changes (group or direct entry). userInfo: ["sessionId":
    /// String] and optionally ["groupId": String] when bound to a group.
    static let sessionModelBindingChanged = Notification.Name("sessionModelBindingChanged")

    /// Posted by any path that is about to take over the screen (incoming share, WebApp deep-link launch).
    static let dismissAllImmersivePresentations = Notification.Name("dismissAllImmersivePresentations")
}

@main
struct PsycheApp: App {
    /// Process launch instant, pinned in the App initializer (Swift statics are lazy - referencing it from
    /// init() makes it accurate).
    static let processLaunchedAt = Date()

    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage("appearanceMode") private var appearanceMode: Int = 0
    @AppStorage("appLanguage") private var appLanguage: String = AppBundle.defaultLanguageCode
    @StateObject private var shareCoordinator = ShareCoordinator.shared
    @ObservedObject private var fontSettings = FontSettings.shared
    @ObservedObject private var configConfirmGate = ConfigConfirmationGate.shared
    /// [review S14] Drives the root-level restore sheet for a `.psychebak` opened from outside the app.
    @ObservedObject private var openRouter = BackupOpenRouter.shared
    /// Observed so the restore sheet re-evaluates when the app locks/unlocks.
    @ObservedObject private var sessionLockStore = SessionLockStore.shared
    @Environment(\.scenePhase) private var scenePhase
    /// Set by the OpenWebAppIntent notification observer; drives a fullScreenCover presenting
    /// `WebAppWebViewScreen`.
    @State private var pendingWebAppPresentation: WebAppPresentation?
    @State private var pendingURLWhileLocked: URL?

    #if DEBUG
    let debugServer = DebugServer()
    #endif

    /// Tracks when the app entered background for duration logging.
    @State private var backgroundEntryDate: Date?

    init() {
        CrashSignalHandler.install()
        CrashBreadcrumbs.start()
        ResourceSampler.shared.start()
        UserDefaults.standard.register(defaults: ["autoGroupingEnabled": true])
        _ = Self.processLaunchedAt
        #if DEBUG
        try? debugServer.start(port: 8321)
        #endif
        NSTextContainerSetSizeGuard.install()
        Bundle.enableLanguageOverride()
        if UserDefaults.standard.object(forKey: "appLanguage") == nil {
            UserDefaults.standard.set(AppBundle.defaultLanguageCode, forKey: "appLanguage")
        }
        let lang = UserDefaults.standard.string(forKey: "appLanguage") ?? AppBundle.defaultLanguageCode
        Bundle.setLanguage(lang.isEmpty ? nil : lang)
        // [T-ios-soul-name-sidebar-stale] Pre-load cachedMetadata synchronously so
        // ContentView's `@State soulName` gets the real SOUL.md name on its very
        // first render instead of the `.default` stub ("Psyche"). Without this the
        // @State initializer (evaluated at ContentView instantiation, before any
        // .onAppear refresh) locks the sidebar title to the default even when the
        // user set a custom name. refreshCache() only reads the tiny SOUL.md file.
        SoulStore.refreshCache()
        KaTeXRenderer.shared.warmUp()
        BiometricAuth.prewarm()
        AgentLiveActivityManager.shared.cleanupStaleActivities(source: "PsycheApp.init")
        Task { @MainActor in
            KeepScreenAwakeController.shared.start()
            AlwaysOnController.shared.start()
        }
        Task.detached(priority: .background) {
            await ChatStore.shared.runDeferredMigrations()
            await ChatStore.shared.sweepZombieChildSessions()
        }
    }

    /// The sync bootstrap, factored out so the launch path and the protected-data-available retry call
    /// exactly the same thing.
    @available(iOS 17.0, *)
    @MainActor
    private static func startSyncEngines() async {
        await SyncV2Bootstrap.startIfEnabled()
        if !SyncV2Bootstrap.shouldPauseV1() {
            await CloudSyncEngine.shared.start()
        }
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                ContentView()
                    .overlay(alignment: .top) {
                        BackgroundInterruptionBanner()
                    }
                AudioPiPCapsule()
                SpeechPlayerControl()
                AppLockOverlay()
            }
                .onReceive(SessionLockStore.shared.$appIsLocked) { locked in
                    guard !locked, let url = pendingURLWhileLocked else { return }
                    pendingURLWhileLocked = nil
                    if BackupOpenRouter.handle(url) {
                    } else if ExternalFileImporter.canIngest(url) {
                        ExternalFileImporter.ingest(url, into: shareCoordinator)
                        return
                    }
                    DeepLinkRouter.handle(url: url, shareCoordinator: shareCoordinator)
                }
                .id(appLanguage)
                .sheet(item: Binding(
                    get: { sessionLockStore.appIsLocked ? nil : configConfirmGate.pending },
                    set: { _ in /* dismissal goes through gate.userReject() */ }
                )) { _ in
                    ConfigConfirmSheet(gate: configConfirmGate)
                }
                .sheet(item: Binding(
                    get: { sessionLockStore.appIsLocked ? nil : openRouter.pendingPackage },
                    set: { openRouter.pendingPackage = $0 }
                )) { pending in
                    NavigationStack {
                        BackupAndRestoreView(initialTab: .restore,
                                             initialPackageURL: pending.url)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Close") { openRouter.pendingPackage = nil }
                                }
                            }
                    }
                }
                .environmentObject(shareCoordinator)
                .preferredColorScheme(
                    appearanceMode == 1 ? .light : appearanceMode == 2 ? .dark : nil
                )
                .environment(\.locale, appLanguage.isEmpty ? .current : Locale(identifier: appLanguage))
                .dynamicTypeSize(fontSettings.appBaseScale.dynamicTypeSize)
                .onOpenURL { url in
                    shareLog.info("[Share] onOpenURL: \(url.absoluteString)")
                    guard !SessionLockStore.shared.appIsLocked else {
                        shareLog.info("[Share] onOpenURL deferred — app is locked")
                        pendingURLWhileLocked = url
                        return
                    }
                    if BackupOpenRouter.handle(url) {
                    } else if ExternalFileImporter.canIngest(url) {
                        ExternalFileImporter.ingest(url, into: shareCoordinator)
                        return
                    }
                    DeepLinkRouter.handle(url: url, shareCoordinator: shareCoordinator)
                }
                .fullScreenCover(item: $pendingWebAppPresentation) { pres in
                    WebAppWebViewScreen(shortcut: pres.shortcut, resolved: pres.resolved)
                        .ignoresSafeArea()
                        .statusBar(hidden: true)
                }
                .onReceive(NotificationCenter.default.publisher(for: .openWebAppDeepLink)) { note in
                    guard !SessionLockStore.shared.appIsLocked else { return }
                    guard let shortcut = note.userInfo?["shortcut"] as? WebAppShortcut else { return }
                    Task { @MainActor in
                        Self.presentWebAppDeepLink(shortcut: shortcut, into: $pendingWebAppPresentation)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: .dismissAllImmersivePresentations)) { _ in
                    if pendingWebAppPresentation != nil {
                        pendingWebAppPresentation = nil
                    }
                }
                .onAppear {
                    ConfigRegistry.shared.registerBuiltinsIfNeeded()
                    ShortcutNotificationDelegate.shared.register()
                    if #available(iOS 17.0, *) {
                        PsycheShortcutsProvider.updateAppShortcutParameters()
                    }
                    LoggingManager.shared.startIfEnabled()
                    StreamingHangLogger.shared.acquire(reason: "app-launch always-on")
                    BackupDelivery.migrateLegacySharedBackups()
                    BackupRestoreJournal.reconcileAtLaunch()
                    BackupExportJournal.sweepAbandoned()
                    BackupHistory.shared.reconcileInterrupted()
                    ProviderMigration.migrateIfNeeded(store: ProviderConfigStore.shared)
                    ProviderConfigStore.shared.refreshAllModelsIfNeeded()
                    ProviderConfigStore.shared.migrateVoiceModalityIfNeeded()
                    AgentToolSwitch.migrateLegacyIfNeeded()
                    Task { await ProviderConfigStore.shared.createDefaultGroupIfNeeded() }
                    shareLog.info("[Share] onAppear — checking for pending share")
                    shareCoordinator.checkForPendingShare()
                    BackgroundKeepAliveManager.shared.setup()
                    NetworkMonitor.shared.start()
                    QuotaStore.shared.start()
                    Self.registerFileProviderDomain()
                    Self.migrateSharedDirToAppGroup()
                    Self.logFPSyncTracePaths()
                    AppGroupChangeWatcher.shared.start()
                    MountedFoldersManager.shared.activateAll()
                    AIChatViewModel.refreshMountedFolderSymlinks()
                    // Start iCloud sync engine. v2 takes precedence when its
                    // feature flag is on (see SyncV2Bootstrap); v1 stays
                    // paused while v2 is active. When v2 is off, v1 boots
                    // exactly as before.
                    if #available(iOS 17.0, *) {
                        Task { @MainActor in
                            await Self.startSyncEngines()
                        }
                        NotificationCenter.default.addObserver(
                            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                            object: nil, queue: .main
                        ) { _ in
                            Task { @MainActor in
                                await Self.startSyncEngines()
                            }
                        }
                    }
                }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Chat") {
                    NotificationCenter.default.post(name: .newChatRequested, object: nil)
                }
                .keyboardShortcut("n", modifiers: .command)
            }
        }
        .onChange(of: scenePhase) { newPhase in
            handleScenePhaseChange(newPhase)
        }
    }

    // MARK: - Lifecycle Logging

    @MainActor
    private static func migrateLegacyAppIcon() {
        let application = UIApplication.shared
        let defaults = UserDefaults.standard
        let key = "appIconMode"
        let replacement: (name: String, mode: Int)

        switch application.alternateIconName {
        case "AppIcon-LegacyLight"?:
            replacement = ("AppIcon-Light", 1)
        case "AppIcon-LegacyDark"?:
            replacement = ("AppIcon-Dark", 2)
        default:
            if (3...4).contains(defaults.integer(forKey: key)) {
                let modes = ["AppIcon-Light": 1, "AppIcon-Dark": 2]
                defaults.set(application.alternateIconName.flatMap { modes[$0] } ?? 0, forKey: key)
            }
            return
        }

        guard application.supportsAlternateIcons else { return }
        application.setAlternateIconName(replacement.name) { error in
            if let error {
                lifecycleLog.error("Failed to migrate app icon: \(error.localizedDescription)")
                return
            }
            UserDefaults.standard.set(replacement.mode, forKey: key)
        }
    }

    private func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            BotAppServices.shared.start()
            BotAppServices.shared.appWillEnterForeground()
            let remaining = UIApplication.shared.backgroundTimeRemaining
            if let entry = backgroundEntryDate {
                let elapsed = Date().timeIntervalSince(entry)
                lifecycleLog.info("[Lifecycle] → Active (was background for \(String(format: "%.1f", elapsed))s, remaining: \(Self.formatTimeRemaining(remaining)))")
            } else {
                lifecycleLog.info("[Lifecycle] → Active (remaining: \(Self.formatTimeRemaining(remaining)))")
            }
            backgroundEntryDate = nil

            ProviderCredentialCache.shared.invalidateAll()
            ProviderRowCredentialCache.shared.invalidateAll()

            AudioSessionCoordinator.shared.reassertForForeground()

            Task { @MainActor in
                await Task.yield()

                Self.migrateLegacyAppIcon()
                ViewModelCache.shared.resumeAllStreamingUI()

                SessionLockStore.shared.evaluateAppLock()

                CrashReporter.shared.onAppLaunch()
                ResourceDiagnostics.start()
                PerfProbe.start()
                CrashReporter.shared.updateMarkerPhase(phase: "active")

                _ = SessionBadgeStore.shared
                let interruptedWithDates = await ChatStore.shared.interruptedSessionsWithTailDate()
                let interruptedSessions = Set(interruptedWithDates.keys)
                let activeNow = SessionActivityTracker.shared.activeSessions
                SessionBadgeStore.shared.repairPollutedPausedStamps(entryDates: interruptedWithDates)
                SessionBadgeStore.shared.reconcileInterruptedSessions(
                    interruptedSessions.subtracting(activeNow),
                    entryDates: interruptedWithDates,
                    trigger: "launch-or-foreground")
                ISHKernel.shared.refreshDns()

                #if DEBUG
                debugServer.restartIfDead(port: 8321)
                #endif

                BackgroundKeepAliveManager.shared.clearUnseenBadge()
                BackgroundInterruptionTracker.shared.checkOnForeground()
                Task { await ShortcutRunTracker.checkPendingOnForeground() }
                AgentLiveActivityManager.shared.cleanupStaleActivities(source: "scenePhase.active")
                AgentLiveActivityManager.shared.dismissFinishedActivityOnForeground()
                DispatchQueue.main.async { SkillStore.shared.reload() }

                if #available(iOS 17.0, *) {
                    SkillFilesystemNotifier.shared.drainIfDirtyAsync(reason: "scenePhase active")
                }

                Self.signalFileProvider()
                MountedFoldersManager.shared.refreshAllWritability()

                let credInstances: [(id: String, type: ProviderType, cred: String, enabled: Bool)] =
                    ProviderConfigStore.shared.instances.map {
                        ($0.id, $0.providerType, $0.credentialType.rawValue, $0.isEnabled)
                    }
                Task.detached(priority: .utility) {
                    let logger = AppLogger(category: "Provider")
                    for inst in credInstances {
                        let hasKey = ProviderKeychainHelper.loadAPIKey(instanceId: inst.id) != nil
                        let hasOAuthTok: Bool
                        switch inst.type {
                        case .anthropic: hasOAuthTok = ProviderKeychainHelper.loadOAuthToken(instanceId: inst.id, as: ClaudeTokenStorage.self) != nil
                        case .gemini: hasOAuthTok = ProviderKeychainHelper.loadOAuthToken(instanceId: inst.id, as: GeminiTokenStorage.self) != nil
                        case .openAI: hasOAuthTok = ProviderKeychainHelper.loadOAuthToken(instanceId: inst.id, as: CodexTokenStorage.self) != nil
                        case .xAI: hasOAuthTok = ProviderKeychainHelper.loadOAuthToken(instanceId: inst.id, as: XAITokenStorage.self) != nil
                        case .kimiCode: hasOAuthTok = ProviderKeychainHelper.loadOAuthToken(instanceId: inst.id, as: KimiTokenStorage.self) != nil
                        default: hasOAuthTok = false
                        }
                        let hasManual = ProviderKeychainHelper.loadOAuthString(instanceId: inst.id, account: "manual-oauth-token") != nil
                        logger.info("appPhase=active instanceId=\(inst.id.prefix(8)) type=\(inst.type.rawValue) cred=\(inst.cred) enabled=\(inst.enabled) hasApiKey=\(hasKey) hasOAuthToken=\(hasOAuthTok) hasManualOAuth=\(hasManual)")
                    }
                }
            }
            if #available(iOS 17.0, *) {
                Task { @MainActor in
                    if SyncV2Bootstrap.shouldPauseV1() {
                        if !DeviceIdentity.isProvisional {
                            await ChatStore.shared.markDirty(recordType: "SyncDeviceV2", recordId: DeviceIdentity.deviceId)
                        }
                        ProviderConfigStore.shared.refreshAllModelsIfNeeded()
                        await SyncCore.shared.fetchNow(trigger: .foregroundTimer)
                        await SyncCore.shared.sendNow(trigger: .foregroundTimer)
                    } else {
                        await CloudSyncEngine.shared.triggerFetch()
                        await CloudSyncEngine.shared.triggerSend()
                    }
                }
            }

        case .inactive:
            let remaining = UIApplication.shared.backgroundTimeRemaining
            lifecycleLog.info("[Lifecycle] → Inactive (remaining: \(Self.formatTimeRemaining(remaining)))")
            CrashReporter.shared.updateMarkerPhase(phase: "inactive")
            ViewModelCache.shared.suspendAllStreamingUI()
            if SessionLockStore.shared.appLockEnabled {
                SessionLockStore.shared.showPrivacyScreen = true
            }

        case .background:
            BotAppServices.shared.appDidEnterBackground()
            backgroundEntryDate = Date()
            let remaining = UIApplication.shared.backgroundTimeRemaining
            lifecycleLog.info("[Lifecycle] → Background (remaining: \(Self.formatTimeRemaining(remaining)))")
            CrashReporter.shared.updateMarkerPhase(phase: "background")
            shareCoordinator.clearBufferIfStale()
            BackgroundKeepAliveManager.shared.refreshActiveTaskBadge()
            if #available(iOS 17.0, *) {
                SkillFilesystemNotifier.shared.drainIfDirtyAsync(reason: "scenePhase background")
            }
            ConfigAuditLog.shared.checkpoint()
            if SessionLockStore.shared.idleTimeoutSeconds < 0 {
                SessionLockStore.shared.clearAllUnlocks()
            }
            if SessionLockStore.shared.appLockIdleSeconds < 0 {
                SessionLockStore.shared.noteAppBackgrounded()
            }

        @unknown default:
            lifecycleLog.warning("[Lifecycle] → Unknown scene phase")
        }
    }

    private static func formatTimeRemaining(_ remaining: TimeInterval) -> String {
        if remaining > 99999 {
            return "unlimited"
        }
        return String(format: "%.1fs", remaining)
    }

    // MARK: - FileProvider

    private static let fileProviderDomain = NSFileProviderDomain(
        identifier: NSFileProviderDomainIdentifier("com.psyche.app.files"),
        displayName: "Psyche"
    )

    /// Bumped when the implementation need to force-rebuild the FileProvider domain on next launch.
    private static let fileProviderResetGeneration = 3
    private static let fileProviderResetKey = "fileProviderResetGeneration"

    // MARK: FP launch-failure correlation trace

    /// Append one line to the FP extension's trace file (`AppGroup/PsycheConfig/fp-sync-trace.log`, same
    /// format as FPSyncTraceLog) when the installed bundle changes.
    private static func logAppUpdateMarkerForFPTrace() {
        let fm = FileManager.default
        let bundle = Bundle.main
        let ver = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        var execStamp = "?"
        if let execURL = bundle.executableURL,
           let mod = (try? fm.attributesOfItem(atPath: execURL.path))?[.modificationDate] as? Date {
            execStamp = ISO8601DateFormatter().string(from: mod)
        }
        let current = "\(ver)(\(build)) exec=\(execStamp)"
        let key = "fpTraceLastSeenBundleStamp"
        let previous = UserDefaults.standard.string(forKey: key)
        guard previous != current else { return }
        UserDefaults.standard.set(current, forKey: key)

        guard let container = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.com.imzhien.psyche") else { return }
        let dir = container.appendingPathComponent("PsycheConfig", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("fp-sync-trace.log")
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        let onMac = ProcessInfo.processInfo.isiOSAppOnMac
        let line = "[\(fmt.string(from: Date()))] [FPSyncTrace] app-updated old=\(previous ?? "none") new=\(current) mac=\(onMac)\n"
        if let data = line.data(using: .utf8) {
            if fm.fileExists(atPath: url.path), let h = try? FileHandle(forWritingTo: url) {
                defer { try? h.close() }
                _ = try? h.seekToEnd()
                try? h.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
        lifecycleLog.info("[FPSyncTrace] app-updated old=\(previous ?? "none") new=\(current) mac=\(onMac)")
    }

    private static func registerFileProviderDomain() {
        logAppUpdateMarkerForFPTrace()

        if FileProviderBootHealth.shouldWithholdRegistration() {
            lifecycleLog.warning("[FileProvider] withholding domain registration — appex failed to boot \(FileProviderBootHealth.tripThreshold)x in a row on this build (\(FileProviderBootHealth.describe())); removing any existing domain so fileproviderd stops relaunching it")
            NSFileProviderManager.getDomainsWithCompletionHandler { domains, _ in
                guard !domains.isEmpty else { return }
                for d in domains {
                    NSFileProviderManager.remove(d) { err in
                        if let err {
                            lifecycleLog.warning("[FileProvider] breaker deregister of \(d.identifier.rawValue) failed: \(err.localizedDescription)")
                        }
                    }
                }
            }
            return
        }
        let pending = FileProviderBootHealth.noteRegistrationAttempt()
        if pending > 1 {
            lifecycleLog.warning("[FileProvider] appex has not reported a successful boot since \(pending) registration(s) on this build")
        }

        let root = AIChatViewModel.psycheAppGroupRoot
        let fm = FileManager.default
        for sub in ["memory", "skills", "shared"] {
            try? fm.createDirectory(at: root.appendingPathComponent(sub, isDirectory: true),
                                    withIntermediateDirectories: true)
        }
        SoulStore.ensureExists()
        SoulStore.refreshCache()

        let staleDir = root.appendingPathComponent("shared/NSFileProviderWorkingSetContainerItemIdentifier")
        if fm.fileExists(atPath: staleDir.path) {
            try? fm.removeItem(at: staleDir)
            lifecycleLog.info("[FileProvider] cleaned up stale workingSet directory")
        }

        guard fm.containerURL(forSecurityApplicationGroupIdentifier: SharedContainerStore.appGroupID) != nil else {
            lifecycleLog.warning("[FileProvider] App Group container '\(SharedContainerStore.appGroupID)' unavailable — skipping FileProvider domain registration (using local sandbox fallback)")
            return
        }

        let defaults = UserDefaults.standard
        let lastReset = defaults.integer(forKey: fileProviderResetKey)
        let needsForceReset = lastReset < fileProviderResetGeneration

        NSFileProviderManager.getDomainsWithCompletionHandler { domains, error in
            if let error {
                lifecycleLog.warning("[FileProvider] getDomainsWithCompletionHandler failed: \(error.localizedDescription)")
            }

            let alreadyRegistered = domains.contains { $0.identifier == fileProviderDomain.identifier }

            if needsForceReset && alreadyRegistered {
                lifecycleLog.info("[FileProvider] force-reset gen=\(fileProviderResetGeneration) snapshotting providerRoot before remove(.removeAll)")
                let backupRoot = AIChatViewModel.psycheConfigRoot.appendingPathComponent("_reset_backup_v3", isDirectory: true)
                let snapshotResult = Self.snapshotProviderSubdirs(to: backupRoot)
                guard snapshotResult.ok else {
                    lifecycleLog.error("[FileProvider] force-reset SNAPSHOT FAILED — aborting reset to avoid risk of data loss")
                    return
                }
                lifecycleLog.info("[FileProvider] force-reset snapshot OK files=\(snapshotResult.files) bytes=\(snapshotResult.bytes)")

                NSFileProviderManager.remove(fileProviderDomain, mode: .removeAll) { preservedLocation, removeErr in
                    if let removeErr {
                        lifecycleLog.warning("[FileProvider] force-reset remove(.removeAll) failed: \(removeErr.localizedDescription) — leaving snapshot for next try")
                        return
                    }
                    let preservedPath = preservedLocation?.path ?? "nil"
                    lifecycleLog.info("[FileProvider] force-reset remove(.removeAll) OK preservedLocation=\(preservedPath)")

                    let providerRoot = AIChatViewModel.psycheAppGroupRoot
                    let fm = FileManager.default
                    let allSubdirsPresent = ["memory", "skills", "shared"].allSatisfy {
                        fm.fileExists(atPath: providerRoot.appendingPathComponent($0).path)
                    }
                    if !allSubdirsPresent {
                        lifecycleLog.warning("[FileProvider] force-reset detected missing providerRoot subdirs after .removeAll — restoring from snapshot")
                        Self.restoreProviderSubdirs(from: backupRoot)
                    } else {
                        lifecycleLog.info("[FileProvider] force-reset providerRoot data intact, no restore needed")
                    }

                    NSFileProviderManager.add(fileProviderDomain) { addErr in
                        if let addErr {
                            lifecycleLog.warning("[FileProvider] force-reset add failed: \(addErr.localizedDescription) — keeping snapshot for next try")
                            return
                        }
                        lifecycleLog.info("[FileProvider] force-reset add OK")

                        let postAddPresent = ["memory", "skills", "shared"].allSatisfy {
                            fm.fileExists(atPath: providerRoot.appendingPathComponent($0).path)
                        }
                        if !postAddPresent {
                            lifecycleLog.warning("[FileProvider] force-reset detected missing subdirs after add — restoring from snapshot")
                            Self.restoreProviderSubdirs(from: backupRoot)
                        }

                        if Self.providerSubdirsHaveContent(providerRoot: providerRoot,
                                                            backupRoot: backupRoot) {
                            try? fm.removeItem(at: backupRoot)
                            lifecycleLog.info("[FileProvider] force-reset removed snapshot \(backupRoot.lastPathComponent)")
                        } else {
                            lifecycleLog.warning("[FileProvider] force-reset KEEPING snapshot — providerRoot looks emptier than backup")
                        }

                        defaults.set(fileProviderResetGeneration, forKey: fileProviderResetKey)
                        lifecycleLog.info("[FileProvider] force-reset complete")
                        let mgr = NSFileProviderManager(for: fileProviderDomain)
                        mgr?.signalEnumerator(for: .rootContainer) { _ in }
                        mgr?.signalEnumerator(for: .workingSet) { _ in }
                    }
                }
                return
            }

            if alreadyRegistered {
                lifecycleLog.info("[FileProvider] domain already registered, signaling refresh")
                NSFileProviderManager(for: fileProviderDomain)?.signalEnumerator(for: .rootContainer) { signalErr in
                    if let signalErr {
                        lifecycleLog.warning("[FileProvider] signal failed: \(signalErr.localizedDescription)")
                    }
                }
                defaults.set(fileProviderResetGeneration, forKey: fileProviderResetKey)
                return
            }

            let stale = domains.filter { $0.identifier.rawValue.contains("com.psyche") }
            let group = DispatchGroup()
            for d in stale {
                group.enter()
                NSFileProviderManager.remove(d) { _ in group.leave() }
            }
            group.notify(queue: .main) {
                NSFileProviderManager.add(fileProviderDomain) { error in
                    if let error {
                        lifecycleLog.warning("[FileProvider] domain add failed: \(error.localizedDescription)")
                    } else {
                        lifecycleLog.info("[FileProvider] domain registered OK")
                        defaults.set(fileProviderResetGeneration, forKey: fileProviderResetKey)
                        NSFileProviderManager(for: fileProviderDomain)?.signalEnumerator(for: .rootContainer) { signalErr in
                            if let signalErr {
                                lifecycleLog.warning("[FileProvider] signal failed: \(signalErr.localizedDescription)")
                            }
                        }
                    }
                }
            }
        }
    }

    private static func signalFileProvider() {
        NSFileProviderManager(for: fileProviderDomain)?.signalEnumerator(for: .rootContainer) { error in
            if let error {
                lifecycleLog.warning("[FileProvider] signal failed: \(error.localizedDescription)")
            }
        }
    }

    /// Snapshot providerRoot's three user-data subdirs (`memory`, `skills`, `shared`) into `backupRoot/`.
    private static func snapshotProviderSubdirs(to backupRoot: URL) -> (ok: Bool, files: Int, bytes: Int64) {
        let fm = FileManager.default
        let providerRoot = AIChatViewModel.psycheAppGroupRoot

        if fm.fileExists(atPath: backupRoot.path) {
            try? fm.removeItem(at: backupRoot)
        }
        do {
            try fm.createDirectory(at: backupRoot, withIntermediateDirectories: true)
        } catch {
            lifecycleLog.warning("[FileProvider] snapshotProviderSubdirs: createDirectory failed: \(error.localizedDescription)")
            return (false, 0, 0)
        }

        var totalFiles = 0
        var totalBytes: Int64 = 0
        for sub in ["memory", "skills", "shared"] {
            let srcDir = providerRoot.appendingPathComponent(sub, isDirectory: true)
            guard fm.fileExists(atPath: srcDir.path) else { continue }
            let dstDir = backupRoot.appendingPathComponent(sub, isDirectory: true)
            do {
                try fm.copyItem(at: srcDir, to: dstDir)
            } catch {
                lifecycleLog.warning("[FileProvider] snapshotProviderSubdirs: copy '\(sub)' failed: \(error.localizedDescription)")
                return (false, totalFiles, totalBytes)
            }
            if let enumerator = fm.enumerator(at: dstDir,
                                              includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey]) {
                for case let url as URL in enumerator {
                    var isDir: ObjCBool = false
                    fm.fileExists(atPath: url.path, isDirectory: &isDir)
                    if isDir.boolValue { continue }
                    totalFiles += 1
                    if let size = (try? fm.attributesOfItem(atPath: url.path)[.size]) as? Int64 {
                        totalBytes += size
                    }
                }
            }
        }
        return (true, totalFiles, totalBytes)
    }

    /// Restore the three user-data subdirs from `backupRoot/` back into providerRoot.
    private static func restoreProviderSubdirs(from backupRoot: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: backupRoot.path) else {
            lifecycleLog.warning("[FileProvider] restoreProviderSubdirs: backup not found at \(backupRoot.path)")
            return
        }
        let providerRoot = AIChatViewModel.psycheAppGroupRoot
        for sub in ["memory", "skills", "shared"] {
            try? fm.createDirectory(at: providerRoot.appendingPathComponent(sub, isDirectory: true),
                                    withIntermediateDirectories: true)
        }

        var restored = 0
        var failed = 0
        guard let enumerator = fm.enumerator(at: backupRoot,
                                             includingPropertiesForKeys: [.isDirectoryKey],
                                             options: [.skipsHiddenFiles]) else {
            return
        }
        let backupPrefix = backupRoot.standardized.path
        for case let srcURL as URL in enumerator {
            let srcPath = srcURL.standardized.path
            guard srcPath.hasPrefix(backupPrefix) else { continue }
            var relative = String(srcPath.dropFirst(backupPrefix.count))
            if relative.hasPrefix("/") { relative.removeFirst() }
            if relative.isEmpty { continue }

            let destURL = providerRoot.appendingPathComponent(relative)
            var isDir: ObjCBool = false
            fm.fileExists(atPath: srcURL.path, isDirectory: &isDir)
            if isDir.boolValue {
                try? fm.createDirectory(at: destURL, withIntermediateDirectories: true)
                continue
            }
            if fm.fileExists(atPath: destURL.path) {
                let srcDate = ((try? fm.attributesOfItem(atPath: srcURL.path))?[.modificationDate] as? Date) ?? .distantPast
                let dstDate = ((try? fm.attributesOfItem(atPath: destURL.path))?[.modificationDate] as? Date) ?? .distantPast
                if dstDate >= srcDate { continue }
                try? fm.removeItem(at: destURL)
            }
            do {
                try fm.createDirectory(at: destURL.deletingLastPathComponent(),
                                       withIntermediateDirectories: true)
                try fm.copyItem(at: srcURL, to: destURL)
                restored += 1
            } catch {
                failed += 1
                lifecycleLog.warning("[FileProvider] restoreProviderSubdirs: copy '\(relative)' failed: \(error.localizedDescription)")
            }
        }
        lifecycleLog.info("[FileProvider] restoreProviderSubdirs: restored=\(restored) failed=\(failed)")
    }

    /// True if the providerRoot subdirs are at least as populated as the backup snapshot.
    private static func providerSubdirsHaveContent(providerRoot: URL, backupRoot: URL) -> Bool {
        let fm = FileManager.default
        for sub in ["memory", "skills", "shared"] {
            let backupSub = backupRoot.appendingPathComponent(sub)
            let liveSub = providerRoot.appendingPathComponent(sub)
            guard fm.fileExists(atPath: backupSub.path) else { continue }
            let backupCount = countFiles(in: backupSub)
            let liveCount = countFiles(in: liveSub)
            if liveCount < backupCount {
                lifecycleLog.warning("[FileProvider] providerSubdirsHaveContent: '\(sub)' live=\(liveCount) < backup=\(backupCount)")
                return false
            }
        }
        return true
    }

    private static func countFiles(in dir: URL) -> Int {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dir.path),
              let enumerator = fm.enumerator(at: dir,
                                             includingPropertiesForKeys: [.isDirectoryKey]) else {
            return 0
        }
        var n = 0
        for case let url as URL in enumerator {
            var isDir: ObjCBool = false
            fm.fileExists(atPath: url.path, isDirectory: &isDir)
            if !isDir.boolValue { n += 1 }
        }
        return n
    }

    /// One-time migration: move files from old locations to App Group container.
    private static func migrateSharedDirToAppGroup() {
        let fm = FileManager.default
        let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let container = fm.containerURL(forSecurityApplicationGroupIdentifier: SharedContainerStore.appGroupID)

        var migrations: [(source: URL, dest: URL, label: String)] = [
            (library.appendingPathComponent("PsycheChat/shared", isDirectory: true),
             AIChatViewModel.psycheSharedPersistentDir, "shared"),
            (library.appendingPathComponent("PsycheChat/memory", isDirectory: true),
             AIChatViewModel.psycheMemoryPersistentDir, "memory"),
            (library.appendingPathComponent("PsycheChat/skills", isDirectory: true),
             AIChatViewModel.psycheSkillsPersistentDir, "skills"),
        ]
        if let container {
            migrations.append(
                (container.appendingPathComponent("PsycheShared", isDirectory: true),
                 AIChatViewModel.psycheSharedPersistentDir, "PsycheShared→shared")
            )
        }

        for migration in migrations {
            guard fm.fileExists(atPath: migration.source.path) else { continue }
            try? fm.createDirectory(at: migration.dest, withIntermediateDirectories: true)
            guard let contents = try? fm.contentsOfDirectory(at: migration.source, includingPropertiesForKeys: nil) else { continue }
            for item in contents {
                let dest = migration.dest.appendingPathComponent(item.lastPathComponent)
                if !fm.fileExists(atPath: dest.path) {
                    try? fm.moveItem(at: item, to: dest)
                }
            }
            if (try? fm.contentsOfDirectory(at: migration.source, includingPropertiesForKeys: nil))?.isEmpty ?? true {
                try? fm.removeItem(at: migration.source)
            }
            lifecycleLog.info("[FileProvider] migrated \(migration.label) to App Group")
        }
    }

    /// Print the canonical AppGroup paths for the three FileProvider-exposed roots, plus a child count for
    /// each.
    private static func logFPSyncTracePaths() {
        let fm = FileManager.default
        let groupID = "group.com.imzhien.psyche"
        let containerURL = fm.containerURL(forSecurityApplicationGroupIdentifier: groupID)
        let containerPath = containerURL?.path ?? "<nil>"
        let resolvedContainer = containerURL?.resolvingSymlinksInPath().path ?? "<nil>"
        lifecycleLog.info("[FPSyncTrace] appGroup=\(groupID) container=\(containerPath) resolved=\(resolvedContainer)")

        let providerRoot = AIChatViewModel.psycheAppGroupRoot
        lifecycleLog.info("[FPSyncTrace] providerRoot=\(providerRoot.path) resolved=\(providerRoot.resolvingSymlinksInPath().path)")

        let roots: [(name: String, url: URL)] = [
            ("shared", AIChatViewModel.psycheSharedPersistentDir),
            ("skills", AIChatViewModel.psycheSkillsPersistentDir),
            ("memory", AIChatViewModel.psycheMemoryPersistentDir),
        ]
        for (name, url) in roots {
            let exists = fm.fileExists(atPath: url.path)
            let count = (try? fm.contentsOfDirectory(atPath: url.path).count) ?? -1
            lifecycleLog.info("[FPSyncTrace] root=\(name) path=\(url.path) exists=\(exists) childCount=\(count)")
        }
    }

    // MARK: - WebApp Presentation

    /// Identifiable wrapper passed to `fullScreenCover(item:)`.
    fileprivate struct WebAppPresentation: Identifiable {
        let id: String
        let shortcut: WebAppShortcut
        let resolved: WebAppPathResolver.Resolved
    }


    /// Resolves a transient `WebAppShortcut` reconstructed from a `psyche://open?
    @MainActor
    fileprivate static func presentWebAppDeepLink(shortcut: WebAppShortcut,
                                                  into binding: Binding<WebAppPresentation?>) {
        do {
            let resolved = try WebAppPathResolver.resolve(shortcut)
            binding.wrappedValue = WebAppPresentation(id: shortcut.id, shortcut: shortcut, resolved: resolved)
        } catch {
            lifecycleLog.error("[WebApp] deeplink resolve failed scope=\(shortcut.pathScope.rawValue) htmlPath=\(shortcut.htmlPath) error=\(error)")
        }
    }
}
