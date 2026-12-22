import Foundation

private let logger = AppLogger(category: "SyncCore")

/// Top-level entry point for the v2 sync stack.
enum SyncV2Bootstrap {

    /// Per-step guard for the deferred startup chain.
    @MainActor
    private static func runGuarded(_ step: String, _ body: @MainActor () async throws -> Void) async {
        do {
            try await body()
        } catch {
            logger.error("[SyncCore] v2 startup step=\(step) FAILED with Swift error: \(error) — continuing")
        }
    }


    /// User-facing toggle.
    static var isEnabled: Bool {
        let key = "cloudSync.v2.enabled"
        if UserDefaults.standard.object(forKey: key) == nil {
            let v1Key = "cloudSync.enabled"
            let inherited: Bool
            if let v1 = UserDefaults.standard.object(forKey: v1Key) as? Bool {
                inherited = v1
                logger.info("[SyncCore] v2 isEnabled bootstrap — inheriting v1 cloudSync.enabled=\(v1)")
            } else {
                inherited = false
                logger.info("[SyncCore] v2 isEnabled bootstrap — fresh install, defaulting OFF")
            }
            UserDefaults.standard.set(inherited, forKey: key)
            return inherited
        }
        return UserDefaults.standard.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool) {
        let prev = UserDefaults.standard.object(forKey: "cloudSync.v2.enabled") as? Bool ?? true
        UserDefaults.standard.set(enabled, forKey: "cloudSync.v2.enabled")
        logger.info("[SyncCore] v2 enabled flag set to \(enabled) (was \(prev))")
        if prev == true && enabled == false {
            if #available(iOS 17.0, *) {
                Task { await SyncCore.shared.stop() }
            }
        }
        if prev == false && enabled == true {
            if #available(iOS 17.0, *) {
                Task { @MainActor in
                    await SyncV2Bootstrap.startIfEnabled()
                }
            }
        }
    }

    /// Has the user explicitly requested migration of their pre-v2 history?
    private static let migrationRequestedKey = "cloudSync.v2.migrationRequested"
    static var isMigrationRequested: Bool {
        UserDefaults.standard.bool(forKey: migrationRequestedKey)
    }
    private static var provisionalRetryTask: Task<Void, Never>?
    static func setMigrationRequested(_ requested: Bool) {
        UserDefaults.standard.set(requested, forKey: migrationRequestedKey)
        logger.info("[SyncCore] migration requested=\(requested)")
    }

    /// Should v1 CloudSyncEngine be allowed to run?
    @MainActor
    static func shouldPauseV1() -> Bool {
        guard isEnabled else { return false }
        if #available(iOS 17.0, *) {
            switch MigrationEngine.shared.currentStatus() {
            case .pending:
                return true
            case .inProgress, .completed:
                return true
            case .failed:
                return false
            }
        }
        return false
    }

    /// Called once from PsycheApp launch (or on flag flip in debug builds).
    @MainActor
    static func startIfEnabled() async {
        guard isEnabled else {
            logger.debug("[SyncCore] v2 disabled (flag off) — staying on v1")
            return
        }
        guard #available(iOS 17.0, *) else {
            logger.warning("[SyncCore] v2 requires iOS 17+ — disabling")
            return
        }

        guard !DeviceIdentity.isProvisional else {
            logger.warning("[SyncCore] v2 startup deferred — device identity is provisional (keychain locked after reboot); retrying in 30s and on next activation")
            if provisionalRetryTask == nil {
                provisionalRetryTask = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 30 * 1_000_000_000)
                    provisionalRetryTask = nil
                    if !DeviceIdentity.isProvisional {
                        logger.info("[SyncCore] device identity now available — starting v2 (timed retry)")
                        await startIfEnabled()
                    } else {
                        logger.warning("[SyncCore] device identity still provisional after 30s; will retry again")
                        await startIfEnabled()
                    }
                }
            }
            return
        }

        logger.info("[SyncCore] v2 startup STEP=begin")

        SyncedTypesBootstrap.registerAll()
        logger.info("[SyncCore] v2 startup STEP=typesRegistered count=\(SyncableTypeRegistry.shared.count)")

        await ChatStore.shared.setSyncZoneName(DeviceIdentity.zoneName)
        logger.info("[SyncCore] v2 startup STEP=zoneNameSet")

        await ChatStoreSyncHydrators.registerAll()
        logger.info("[SyncCore] v2 startup STEP=hydratorsRegistered")

        let transport = ICloudSharedZoneTransport()
        SyncCore.shared.register(transport)
        logger.info("[SyncCore] v2 startup STEP=transportRegistered")

        let bootDelay: TimeInterval = 15
        let bootDeadline = Date().addingTimeInterval(bootDelay)
        SyncCore.shared.bootDelayUntil = bootDeadline
        logger.info("[SyncCore] v2 startup STEP=deferring network boot by \(Int(bootDelay))s")
        Task { @MainActor in
            do {
                try? await Task.sleep(nanoseconds: UInt64(bootDelay * 1_000_000_000))
                logger.info("[SyncCore] v2 startup STEP=coreStart begin (post-delay)")
                await runGuarded("coreStart") {
                    await SyncCore.shared.start()
                }
                SyncCore.shared.bootDelayUntil = nil
                logger.info("[SyncCore] v2 startup STEP=coreStart done")
                await runGuarded("deviceRegister") {
                    await ChatStore.shared.markDirty(
                        recordType: "SyncDeviceV2",
                        recordId: DeviceIdentity.deviceId
                    )
                    if let old = DeviceIdentity.takeRetiredDeviceId() {
                        await ChatStore.shared.recordDeletedRecordTombstone(type: "SyncDeviceV2", id: old)
                        await ChatStore.shared.markDirty(recordType: "SyncDeviceV2", recordId: old, operation: "delete")
                        logger.info("[SyncCore] retiring previous device id \(old.prefix(8)) (op=delete queued)")
                    }
                }
                logger.info("[SyncCore] v2 startup STEP=device registered (deviceId=\(DeviceIdentity.deviceId.prefix(8)))")
                logger.info("[SyncCore] v2 startup STEP=migration begin")
                await runGuarded("migration") {
                    await MigrationEngine.shared.runIfNeeded()
                }
                logger.info("[SyncCore] v2 startup STEP=migration done")
                SyncDirtyScanner.shared.start()
                logger.info("[SyncCore] v2 startup STEP=dirtyScanner started")
                await runGuarded("initialFlush") {
                    await SyncCore.shared.sendNow(trigger: .manual)
                }
                logger.info("[SyncCore] v2 startup STEP=initialFlush done")
                logger.info("[SyncCore] v2 startup complete")
            } catch {
                logger.error("[SyncCore] v2 startup aborted with Swift error: \(error)")
            }
        }
    }
}
