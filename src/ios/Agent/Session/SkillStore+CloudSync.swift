//
//  SkillStore+CloudSync.swift
//  PsycheApp
//
//  CloudSync helpers for SkillStore (split from SkillStore.swift).
//

import Foundation
import SQLite3
import Compression
import zlib

// MARK: - CloudSync Helpers

extension SkillStore {
    /// Directory names to exclude when scanning/zipping a skill for sync.
    /// Covers package managers, caches, build artifacts, and VCS directories.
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
    /// This prevents syncing a skill while it's still being written (e.g. mid-install or mid-edit).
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
            // Skip excluded directories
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

    /// [T-skill-zip-off-main] The skill's files as a ZIP on disk, for CloudSync:
    /// SKILL.md and all bundled files, excluding package manager dirs. nil if
    /// the skill directory doesn't exist or has no files.
    ///
    /// Never runs on the main thread. It used to: both sync engines called the
    /// builder inside `MainActor.run`, and for a 5 MB skill that was reading
    /// 106 files, a bit-by-bit CRC over every byte and assembling the archive -
    /// 2.4 to 2.7 s with no frame drawn, each time a sync batch carried the
    /// skill (once when a task ended and released the push, then again every
    /// ~13 s while CloudKit kept failing the batch). Now the work is on a
    /// background task, the CRC is zlib's, and an unchanged skill reuses the
    /// file built last time (see SkillZipPackager).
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
    /// Preserves the remote `updatedAt` to avoid sync ping-pong.
    func importSkillFromSyncWithAsset(
        skillId: String, content: String, zipData: Data?,
        source: SkillImportSource,
        isEnabled: Bool, installedAt: Date, updatedAt: Date
    ) {
        let syncLogger = AppLogger(category: "SkillSync")

        // [T-icloud-cloud-overwrites-local-edits] Symmetric edit-window
        // guard. The SEND (upload) path defers a skill whose files were
        // touched within the last 60s (isSkillStable) so we never push a
        // half-written skill. The IMPORT (download) path had NO such guard:
        // while the user is actively editing, the locally-newer upload keeps
        // deferring (unstable) yet a STALE cloud record keeps importing every
        // cycle — and its ZIP-as-truth prune deletes the sibling files the
        // user just created (e.g. cookies.env vanishing in the debug log,
        // issue #41 "改完又被覆盖"). Mirror the upload gate here: if the local
        // skill dir has any file modified within the stability window, the
        // user is mid-edit — skip this import entirely (SKILL.md write AND
        // ZIP unpack/prune). A later cycle, once edits settle >60s, applies
        // genuine peer changes normally. A skill that doesn't exist locally
        // has no edit window and always applies (first download on a new
        // device).
        if skills.contains(where: { $0.id == skillId }), !isSkillStable(skillId) {
            syncLogger.info("[IMPORT] '\(skillId)' SKIP — local files modified within stability window (user mid-edit); deferring inbound apply to protect local edits")
            return
        }

        // [T-icloud-local-edit-clobber] Echo short circuit. Applying a record
        // rewrites SKILL.md (+ ZIP unpack), bumping file mtimes; the dirty
        // scanner then re-pushes the skill with the SAME updatedAt, every peer
        // applies + rewrites + re-pushes in turn, and the identical record
        // ping-pongs between devices forever. An inbound record whose
        // updatedAt matches the local row (±1s) and whose body matches the
        // local SKILL.md is that echo — same version, nothing to do.
        if let local = skills.first(where: { $0.id == skillId }),
           abs(local.updatedAt.timeIntervalSince(updatedAt)) <= 1,
           readSkillContent(skillId) == content {
            syncLogger.info("[IMPORT] '\(skillId)' SKIP — echo of the local version (same updatedAt + same body)")
            return
        }

        // First import metadata + SKILL.md (reuses existing importSkillFromSync)
        syncLogger.info("[IMPORT] '\(skillId)' writing SKILL.md (\(content.count) chars) and updating DB")
        let applied = importSkillFromSync(
            skillId: skillId, content: content, source: source,
            isEnabled: isEnabled, installedAt: installedAt, updatedAt: updatedAt
        )
        // [T-icloud-cloud-overwrites-local-edits] Local copy is newer — the
        // SKILL.md write was skipped above. Abort the ZIP unpack too, or the
        // "ZIP-as-truth" prune below would delete local bundled files that
        // the user just added/edited, against this stale remote record.
        guard applied else {
            syncLogger.info("[IMPORT] '\(skillId)' skipped ZIP unpack — local newer than remote record")
            return
        }

        // If ZIP asset is provided, extract bundled files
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

            // ZIP-as-truth pruning: every bundled file that exists locally
            // but isn't in the incoming ZIP must have been deleted on the
            // sender. Without this step the receiver kept stale bundled
            // files forever (the import only wrote new entries, never
            // removed obsolete ones), so a delete in scripts/ or
            // references/ on peer A would silently fail to propagate to
            // peer B. SKILL.md is excluded from this — it's written by
            // importSkillFromSync above.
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
                if rel == "SKILL.md" { continue }   // already written by importSkillFromSync
                if rel.hasPrefix(".") { continue }

                // Write to Library skill dir
                let destFile = skillDir.appendingPathComponent(rel)
                try? fm.createDirectory(at: destFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try entry.data.write(to: destFile)

                // Write to rootfs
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

    /// Best-effort removal of a fakefs symlink/file for a given Linux
    /// guest path, mirroring how the rest of the import pipeline writes
    /// meta entries on the way in. We swallow errors because the
    /// canonical filesystem state is the Library/rootfs copy we just
    /// removed above — fakefs cleanup is a niceness, not a correctness
    /// requirement.
    private func removeFakefsPathIfPresent(_ linuxPath: String) {
        if #available(iOS 17.0, *) {
            RootfsManager.shared.removeFakefsPath(linuxPath)
        }
    }
}
