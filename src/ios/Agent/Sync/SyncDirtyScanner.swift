import Foundation
import os.log

private let logger = AppLogger(category: "SyncDirtyScanner")

/// Periodically scans Skill files for changes that weren't caught by event-driven markDirty calls (e.g.
/// disk-discovered skills).
@available(iOS 17.0, *)
final class SyncDirtyScanner {
    static let shared = SyncDirtyScanner()

    private let fm = FileManager.default
    private let interval: TimeInterval = 180
    private var timer: Timer?

    /// Guards against overlapping scans: a scan that runs longer than the timer interval (slow disk / many
    /// skills) would otherwise be re-entered by the next tick while still suspended at an `await`.
    private var isScanning = false
    private let scanLock = NSLock()

    /// Last-known modification dates keyed by relative identifier (e.g. "skill:mySkill").
    private var knownModDates: [String: Date] = [:]

    private var skillsDir: URL {
        AIChatViewModel.psycheSkillsPersistentDir
    }

    private init() {}

    /// Start the periodic scanner on the main run loop.
    func start() {
        guard timer == nil else { return }
        logger.info("[SyncDirtyScanner] Starting (interval: \(self.interval)s)")
        Task { await scan() }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { await self.scan() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Scan

    /// Atomically take the single in-flight scan slot.
    private func claimScanSlot() -> Bool {
        scanLock.lock()
        defer { scanLock.unlock() }
        if isScanning { return false }
        isScanning = true
        return true
    }

    private func releaseScanSlot() {
        scanLock.lock()
        isScanning = false
        scanLock.unlock()
    }

    private func scan() async {
        guard claimScanSlot() else {
            logger.info("[SyncDirtyScanner] scan already in flight — skipping this tick")
            return
        }
        defer { releaseScanSlot() }

        await scanSkills()
        await scanConfigFiles()
        await scanMemoryFiles()
    }

    // MARK: - Skills

    /// Return the max file modification date for a given skill ID.
    static func maxModDate(inSkill skillId: String) -> Date {
        let dir = AIChatViewModel.psycheSkillsPersistentDir.appendingPathComponent(skillId)
        return SyncDirtyScanner.shared.maxModDate(in: dir)
    }

    /// Compute the max modification date across all files in a skill directory, excluding build artifacts,
    /// caches, and VCS directories.
    private func maxModDate(in dir: URL) -> Date {
        var maxDate = Date.distantPast
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return maxDate }
        for case let fileURL as URL in enumerator {
            if SkillStore.isExcludedDir(fileURL.lastPathComponent) {
                enumerator.skipDescendants()
                continue
            }
            let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true,
                  let fDate = values?.contentModificationDate, fDate > maxDate else { continue }
            maxDate = fDate
        }
        return maxDate
    }

    private func scanSkills() async {
        guard let entries = try? fm.contentsOfDirectory(
            at: skillsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        var currentSkillIds = Set<String>()

        for entry in entries {
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let skillId = entry.lastPathComponent
            currentSkillIds.insert(skillId)

            let skillFile = entry.appendingPathComponent("SKILL.md")
            guard fm.fileExists(atPath: skillFile.path) else { continue }

            let alreadyKnown = await MainActor.run { SkillStore.shared.skills.contains { $0.id == skillId } }
            if !alreadyKnown {
                await MainActor.run { _ = SkillStore.shared.reconcileOrphanSkill(id: skillId) }
            }

            let key = "skill:\(skillId)"
            let modDate = maxModDate(in: entry)
            guard modDate > .distantPast else { continue }

            if let known = knownModDates[key] {
                if modDate > known {
                    logger.info("[SyncDirtyScanner] Skill changed: \(skillId)")
                    await ChatStore.shared.markDirty(recordType: "Skill", recordId: skillId)
                    knownModDates[key] = modDate
                }
            } else {
                knownModDates[key] = modDate
            }
        }

        let trackedKeys = knownModDates.keys.filter { $0.hasPrefix("skill:") }
        for key in trackedKeys {
            let skillId = String(key.dropFirst("skill:".count))
            if !currentSkillIds.contains(skillId) {
                knownModDates.removeValue(forKey: key)
            }
        }
    }

    // MARK: - Config Files

    /// Scan provider-config.json and env-vars.json for changes not caught by event-driven markDirty (e.g.
    /// file modified by backup restore or share extension).
    private func scanConfigFiles() async {
        let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let files: [(path: String, recordType: String, recordId: String)] = [
            ("PsycheChat/provider-config.json", "ProviderConfig", "provider-config"),
            ("PsycheChat/env-vars.json", "EnvVar", "env-vars"),
        ]
        for file in files {
            let url = library.appendingPathComponent(file.path)
            guard fm.fileExists(atPath: url.path) else { continue }
            let key = "config:\(file.recordId)"
            guard let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
                  let modDate = attrs.contentModificationDate else { continue }
            if let known = knownModDates[key] {
                if modDate > known {
                    logger.info("[SyncDirtyScanner] Config changed: \(file.recordId)")
                    await ChatStore.shared.markDirty(recordType: file.recordType, recordId: file.recordId)
                    knownModDates[key] = modDate
                }
            } else {
                knownModDates[key] = modDate
            }
        }

        let mcpURL = MCPStore.syncFileURL
        if fm.fileExists(atPath: mcpURL.path),
           let attrs = try? mcpURL.resourceValues(forKeys: [.contentModificationDateKey]),
           let modDate = attrs.contentModificationDate {
            let key = "config:mcp-servers"
            if knownModDates[key] == nil || modDate > knownModDates[key]! {
                let isFirstScan = knownModDates[key] == nil
                knownModDates[key] = modDate
                if !isFirstScan {
                    logger.info("[SyncDirtyScanner] servers.json mtime moved — running per-server fingerprint scan")
                }
                await MainActor.run { MCPStore.shared.scanExternalChanges() }
            }
        }
    }

    // MARK: - Memory Files

    private func scanMemoryFiles() async {
        let memDir = AIChatViewModel.psycheMemoryPersistentDir
        guard fm.fileExists(atPath: memDir.path),
              let files = try? fm.contentsOfDirectory(at: memDir,
                                                       includingPropertiesForKeys: [.contentModificationDateKey],
                                                       options: [.skipsHiddenFiles])
        else { return }

        let fmt = DateFormatter(); fmt.dateFormat = "yyyy-MM-dd"
        let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()

        for fileURL in files {
            let name = fileURL.lastPathComponent
            guard fileURL.pathExtension == "md" else { continue }

            let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey])
                                .contentModificationDate) ?? Date.distantPast
            let cacheKey = "memory:\(name)"

            if name == "GLOBAL.md" {
                if let known = knownModDates[cacheKey] {
                    if modDate > known {
                        knownModDates[cacheKey] = modDate
                        await ChatStore.shared.markDirty(recordType: "MemoryGlobalV2",
                                                         recordId: "memory-global")
                        logger.info("[SyncDirtyScanner] GLOBAL.md changed, marked dirty")
                    } else if modDate != known {
                        knownModDates[cacheKey] = modDate
                    }
                } else {
                    knownModDates[cacheKey] = modDate
                }
            } else {
                let stem = (name as NSString).deletingPathExtension
                if let fileDate = fmt.date(from: stem), fileDate >= cutoff {
                    if let known = knownModDates[cacheKey] {
                        if modDate > known {
                            knownModDates[cacheKey] = modDate
                            await ChatStore.shared.markDirty(recordType: "MemoryDailyV2",
                                                             recordId: stem)
                            logger.info("[SyncDirtyScanner] \(name) changed, marked dirty")
                        } else if modDate != known {
                            knownModDates[cacheKey] = modDate
                        }
                    } else {
                        knownModDates[cacheKey] = modDate
                    }
                }
            }
        }
    }
}
