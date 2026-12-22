//
//  SkillStore+CloudSync.swift
//  Psyche
//

import Foundation
import SQLite3
import Compression
import zlib

// MARK: - CloudSync Helpers

extension SkillStore {
    /// Directory names to exclude when scanning/zipping a skill for sync.
    nonisolated private static let excludedDirNames: Set<String> = [
        ".venv", "venv", "__pycache__", ".mypy_cache", ".pytest_cache", ".ruff_cache",
        "node_modules", ".npm", "bower_components",
        ".git", ".svn", ".hg",
        ".tox", ".nox", "eggs",
        ".build", "build", "dist", "DerivedData",
        ".gradle", ".idea", ".vscode",
        "vendor", "Pods", "Carthage",
    ]

    /// Check if a directory name should be excluded (exact match or suffix pattern like .egg-info).
    nonisolated static func isExcludedDir(_ name: String) -> Bool {
        excludedDirNames.contains(name) || name.hasSuffix(".egg-info")
    }

    /// Returns true if no file in the skill directory has been modified within the last `quietSeconds`.
    func isSkillStable(_ skillId: String, quietSeconds: TimeInterval = 60) -> Bool {
        let syncLogger = AppLogger(category: "SkillSync")
        let skillDir = skillsDir.appendingPathComponent(skillId)
        guard fm.fileExists(atPath: skillDir.path) else {
            syncLogger.info("[STABLE] '\(skillId)' directory missing — not stable")
            return false
        }

        let cutoff = Date().addingTimeInterval(-quietSeconds)

        guard let enumerator = fm.enumerator(
            at: skillDir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return true }

        for case let fileURL as URL in enumerator {
            let lastComponent = fileURL.lastPathComponent
            if Self.isExcludedDir(lastComponent) {
                enumerator.skipDescendants()
                continue
            }

            let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            if let modDate = values?.contentModificationDate, modDate > cutoff {
                let age = Int(Date().timeIntervalSince(modDate))
                syncLogger.info("[STABLE] '\(skillId)' NOT stable — '\(lastComponent)' modified \(age)s ago (need >\(Int(quietSeconds))s)")
                return false
            }
        }
        syncLogger.info("[STABLE] '\(skillId)' is stable — all files older than \(Int(quietSeconds))s")
        return true
    }

    /// The skill's files as a ZIP on disk, for CloudSync: SKILL.md and all bundled files, excluding package
    /// manager dirs. nil if the skill directory does not exist or has no files.
    nonisolated static func skillZipFile(skillId: String, skillDir: URL) async -> URL? {
        await Task.detached(priority: .utility) {
            SkillZipPackager.shared.zipFile(
                skillId: skillId, skillDir: skillDir,
                isExcludedDir: { SkillStore.isExcludedDir($0) },
                log: { AppLogger(category: "SkillSync").info($0) })
        }.value
    }

    /// SKILL.md of the skill at `skillDir`, readable off the main thread.
    nonisolated static func readSkillContent(in skillDir: URL) -> String? {
        try? String(contentsOf: skillDir.appendingPathComponent("SKILL.md"), encoding: .utf8)
    }

    /// Import a skill from iCloud sync, unpacking bundled files from a ZIP asset.
    func importSkillFromSyncWithAsset(
        skillId: String, content: String, zipData: Data?,
        source: SkillImportSource,
        isEnabled: Bool, installedAt: Date, updatedAt: Date
    ) {
        let syncLogger = AppLogger(category: "SkillSync")

        if skills.contains(where: { $0.id == skillId }), !isSkillStable(skillId) {
            syncLogger.info("[IMPORT] '\(skillId)' SKIP — local files modified within stability window (user mid-edit); deferring inbound apply to protect local edits")
            return
        }

        if let local = skills.first(where: { $0.id == skillId }),
           abs(local.updatedAt.timeIntervalSince(updatedAt)) <= 1,
           readSkillContent(skillId) == content {
            syncLogger.info("[IMPORT] '\(skillId)' SKIP — echo of the local version (same updatedAt + same body)")
            return
        }

        syncLogger.info("[IMPORT] '\(skillId)' writing SKILL.md (\(content.count) chars) and updating DB")
        let applied = importSkillFromSync(
            skillId: skillId, content: content, source: source,
            isEnabled: isEnabled, installedAt: installedAt, updatedAt: updatedAt
        )
        guard applied else {
            syncLogger.info("[IMPORT] '\(skillId)' skipped ZIP unpack — local newer than remote record")
            return
        }

        guard let zipData, !zipData.isEmpty else {
            syncLogger.info("[IMPORT] '\(skillId)' complete — no bundled files (SKILL.md only)")
            return
        }
        do {
            let entries = try Self.readZipEntries(data: zipData)
            let bundledFiles = entries.filter { !$0.isDirectory && $0.name != "SKILL.md" && !$0.name.hasPrefix(".") }
            syncLogger.info("[IMPORT] '\(skillId)' unpacking ZIP: \(zipData.count) bytes, \(entries.count) entries total, \(bundledFiles.count) bundled files to extract")

            let skillDir = skillsDir.appendingPathComponent(skillId)
            let rootfsDir = rootfsSkillsDir.appendingPathComponent(skillId)

            let zipPaths = Set(bundledFiles.map { $0.name })
            let localBundled = collectRelativePaths(in: skillDir).filter { $0 != "SKILL.md" }
            var prunedCount = 0
            for rel in localBundled where !zipPaths.contains(rel) {
                let libFile = skillDir.appendingPathComponent(rel)
                try? fm.removeItem(at: libFile)
                let rootfsFile = rootfsDir.appendingPathComponent(rel)
                try? fm.removeItem(at: rootfsFile)
                let linuxPath = "/var/psyche/skills/\(skillId)/\(rel)"
                removeFakefsPathIfPresent(linuxPath)
                prunedCount += 1
                syncLogger.info("[IMPORT] '\(skillId)' pruned stale bundled file: \(rel)")
            }
            if prunedCount > 0 {
                syncLogger.info("[IMPORT] '\(skillId)' pruned \(prunedCount) local bundled file(s) missing from incoming ZIP")
            }

            var extractedCount = 0
            for entry in entries {
                guard !entry.isDirectory else { continue }
                let rel = entry.name
                if rel == "SKILL.md" { continue }
                if rel.hasPrefix(".") { continue }

                let destFile = skillDir.appendingPathComponent(rel)
                try? fm.createDirectory(at: destFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try entry.data.write(to: destFile)

                let rootfsFile = rootfsDir.appendingPathComponent(rel)
                try? fm.createDirectory(at: rootfsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? entry.data.write(to: rootfsFile)

                let linuxPath = "/var/psyche/skills/\(skillId)/\(rel)"
                ensureParentDirsInMetaDB(for: linuxPath)
                ensureFakefsMetadata(for: linuxPath, isDirectory: false)

                extractedCount += 1
                syncLogger.info("[IMPORT] '\(skillId)' extracted: \(rel) (\(entry.data.count) bytes)")
            }

            syncLogger.info("[IMPORT] '\(skillId)' complete — \(extractedCount) bundled files extracted, \(prunedCount) pruned")
        } catch {
            syncLogger.error("[IMPORT] '\(skillId)' failed to unpack ZIP: \(error)")
        }
    }

    /// Best-effort removal of a fakefs symlink/file for a given Linux guest path, mirroring how the rest of
    /// the import pipeline writes meta entries on the way in.
    private func removeFakefsPathIfPresent(_ linuxPath: String) {
        if #available(iOS 17.0, *) {
            RootfsManager.shared.removeFakefsPath(linuxPath)
        }
    }
}
