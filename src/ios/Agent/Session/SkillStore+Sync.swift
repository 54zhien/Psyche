//
//  SkillStore+Sync.swift
//  PsycheApp
//
//  Load / rescan / rootfs sync for SkillStore (split from SkillStore.swift).
//

import Foundation
import SQLite3
import Compression
import zlib

extension SkillStore {
    // MARK: - Load from DB

    /// Re-scan DB and disk for new/updated skills. Call after agent creates a skill file,
    /// or when returning to foreground.
    func reload() {
        loadSkills()
    }

    /// Rescan disk vs the previous in-memory snapshot, then markDirty
    /// for every skill whose on-disk state diverged (new SKILL.md
    /// appeared, contents changed, or the directory disappeared
    /// entirely). Intended to be called from the debounced fakefs
    /// notifier — a few seconds after iSH shell tools settle down.
    ///
    /// Unlike `reload()`, which only refreshes the in-memory list and
    /// silently absorbs disk changes, this method drives v2 sync:
    ///   • New SKILL.md on disk under <skillId>/ → INSERT into DB +
    ///     markDirty(Skill, op:upsert).
    ///   • Existing SKILL.md whose mtime is newer than the DB's
    ///     `updated_at` → bump updated_at and markDirty.
    ///   • DB row whose SKILL.md is gone from both the Library copy
    ///     and the rootfs copy → dbDeleteSkill + markDirty op=delete.
    ///   • Bundled file (non-SKILL.md content under <skillId>/) mtime
    ///     newer than DB updated_at → bump + markDirty so the ZIP
    ///     asset gets re-uploaded.
    func rescanAndMarkChangedSkillsDirty() {
        let syncLog = AppLogger(category: "SkillSync")
        // Snapshot the DB-side state before reloading so we can diff.
        var previousUpdatedAt: [String: Date] = [:]
        for skill in skills { previousUpdatedAt[skill.id] = skill.updatedAt }

        // reload() already detects new dirs (discoverNewSkillsOnDisk)
        // and drops orphans (the dbDeleteSkill branch inside loadSkills
        // when both Library and rootfs SKILL.md are missing). It just
        // doesn't markDirty for any of it — we layer that on top here.
        let previousIds = Set(previousUpdatedAt.keys)
        loadSkills()
        let currentIds = Set(skills.map { $0.id })

        // Net new skills (likely "agent wrote SKILL.md to a fresh dir").
        let added = currentIds.subtracting(previousIds)
        for id in added {
            Task { await ChatStore.shared.markDirty(
                recordType: "Skill", recordId: id, operation: "upsert"
            ) }
            syncLog.info("[SkillSync] fakefs rescan → markDirty upsert (new): id=\(id.prefix(8))")
        }

        // Removed skills (agent rm -rf'd the dir).
        let removed = previousIds.subtracting(currentIds)
        for id in removed {
            Task { await ChatStore.shared.markDirty(
                recordType: "Skill", recordId: id, operation: "delete"
            ) }
            syncLog.info("[SkillSync] fakefs rescan → markDirty delete (gone): id=\(id.prefix(8))")
        }

        // Existing skills: check if anything inside the dir is newer
        // than the recorded updated_at. Covers both SKILL.md edits and
        // bundled file additions/edits (so the next push refreshes
        // the ZIP asset too).
        for skill in skills where !added.contains(skill.id) {
            let dir = skillsDir.appendingPathComponent(skill.id)
            guard let latest = Self.latestMtime(in: dir) else { continue }
            // Compare with a small slack so we don't churn on
            // sub-second clock drift between the file write and the
            // updated_at column.
            let prev = previousUpdatedAt[skill.id] ?? .distantPast
            if latest.timeIntervalSince(prev) > 1.0 {
                // Bump the DB so subsequent passes don't keep firing,
                // and so the v2 builder serializes the new updatedAt
                // into the synced record.
                dbUpdateSkillMeta(
                    id: skill.id,
                    name: skill.name,
                    description: skill.description,
                    version: skill.version,
                    updatedAt: latest
                )
                Task { await ChatStore.shared.markDirty(
                    recordType: "Skill", recordId: skill.id, operation: "upsert"
                ) }
                syncLog.info("[SkillSync] fakefs rescan → markDirty upsert (mtime newer): id=\(skill.id.prefix(8)) prev=\(prev) latest=\(latest)")
            }
        }
    }

    /// Walks the skill's directory and returns the latest mtime among
    /// SKILL.md + bundled files. Used by rescanAndMarkChangedSkillsDirty
    /// to decide whether a v2 push is needed. Returns nil if the dir
    /// is empty or unreadable.
    private static func latestMtime(in dir: URL) -> Date? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        var latest: Date? = nil
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let m = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            else { continue }
            if latest == nil || m > latest! { latest = m }
        }
        return latest
    }

    func loadSkills() {
        skills.removeAll()

        // 1. Load skills already registered in the DB
        var knownIds = Set<String>()
        let sql = "SELECT id, name, description, version, import_source, is_enabled, installed_at, updated_at, use_count FROM skills"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = String(cString: sqlite3_column_text(stmt, 0))
                let name = String(cString: sqlite3_column_text(stmt, 1))
                let description = String(cString: sqlite3_column_text(stmt, 2))
                let version = String(cString: sqlite3_column_text(stmt, 3))
                let importSourceStr = String(cString: sqlite3_column_text(stmt, 4))
                let isEnabled = sqlite3_column_int(stmt, 5) != 0
                let installedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6))
                let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))
                let useCount = sqlite3_column_double(stmt, 8)

                let skillFile = skillsDir.appendingPathComponent(id).appendingPathComponent("SKILL.md")
                var resolvedName = name
                var resolvedDesc = description
                var body: String = ""
                if let content = try? String(contentsOf: skillFile, encoding: .utf8) {
                    let parsed = Self.parse(skillMD: content)
                    body = parsed.body
                    // Re-resolve name/description from disk when DB has stale values
                    let nameStale = (name == Self.defaultSkillName && parsed.name != Self.defaultSkillName)
                    // [T-ios-skill-empty-description-never-refreshes] GH#215.
                    // An EMPTY DB description is stale too, not just the literal
                    // "|" / ">" block-scalar indicators the original check knew
                    // about.
                    //
                    // How a skill gets stuck: the agent writes
                    // /var/psyche/skills/<name>/SKILL.md from the iSH shell, and
                    // `discoverNewSkillsOnDisk` → `reconcileOrphanSkill` can
                    // register it while the file is still being written and has
                    // no `description:` line yet. "" is then persisted, and
                    // because the stale test only matched "|" / ">", every later
                    // load trusted that "" forever. The reporter confirmed
                    // touch, rewriting the frontmatter, and even `rm -rf` +
                    // recreate all failed — nothing re-parses, because the DB
                    // row (keyed by directory name) survives. Only renaming the
                    // skill worked, since that mints a new DB id.
                    //
                    // Safe by construction against the a720585db concern
                    // (a mid-edit / malformed SKILL.md must never wipe good
                    // metadata): the refresh requires `!parsed.description
                    // .isEmpty`, and a parse failure yields exactly
                    // name == defaultSkillName && description == "" (see
                    // `parseFailed` in rescanFromDisk). So a failed parse can
                    // never satisfy this condition — it can only ever REPLACE an
                    // empty value with a real one, never the reverse.
                    //
                    // It also cannot overwrite a user's deliberate description:
                    // the DB value must be empty for this to fire, and an empty
                    // description is not something a user meaningfully "set".
                    let descStale = (description == "|" || description == ">" || description.isEmpty)
                        && !parsed.description.isEmpty
                    if nameStale { resolvedName = parsed.name }
                    if descStale { resolvedDesc = parsed.description }
                    if nameStale || descStale {
                        dbUpdateSkillMeta(id: id, name: resolvedName, description: resolvedDesc, version: version, updatedAt: updatedAt)
                    }
                } else {
                    // SKILL.md missing from Library — check rootfs as well
                    let rootfsFile = rootfsSkillsDir.appendingPathComponent(id).appendingPathComponent("SKILL.md")
                    if let rootfsContent = try? String(contentsOf: rootfsFile, encoding: .utf8) {
                        let parsed = Self.parse(skillMD: rootfsContent)
                        body = parsed.body
                    } else {
                        // [T-ios-skill-circuit-breaker] Circuit Breaker:
                        // Guard against mass pruning when container or rootfs mount is unready on cold start/crash.
                        var isDir: ObjCBool = false
                        let storageReady = fm.fileExists(atPath: skillsDir.path, isDirectory: &isDir) && isDir.boolValue
                        var totalCustom = 0
                        var missingCustom = 0
                        let sqlCount = "SELECT id, import_source FROM skills WHERE import_source != 'bundled'"
                        var cStmt: OpaquePointer?
                        if sqlite3_prepare_v2(db, sqlCount, -1, &cStmt, nil) == SQLITE_OK {
                            while sqlite3_step(cStmt) == SQLITE_ROW {
                                totalCustom += 1
                                let sId = String(cString: sqlite3_column_text(cStmt, 0))
                                let f1 = skillsDir.appendingPathComponent(sId).appendingPathComponent("SKILL.md")
                                let f2 = rootfsSkillsDir.appendingPathComponent(sId).appendingPathComponent("SKILL.md")
                                if !fm.fileExists(atPath: f1.path) && !fm.fileExists(atPath: f2.path) {
                                    missingCustom += 1
                                }
                            }
                            sqlite3_finalize(cStmt)
                        }
                        let tripped = storageReady && totalCustom >= 3 && missingCustom >= 3 && (Double(missingCustom) / Double(totalCustom) >= 0.40)
                        if !storageReady || tripped {
                            AppLogger(category: "SkillStore").error("Circuit breaker tripped or storage unready (\(missingCustom)/\(totalCustom) missing). Aborting dbDeleteSkill for \(id) to prevent mass data wipe.")
                        } else {
                            // Skill files deleted from both locations — remove from DB
                            dbDeleteSkill(id: id)
                            continue
                        }
                    }
                }

                let skill = Skill(
                    id: id,
                    name: resolvedName,
                    description: resolvedDesc,
                    version: version,
                    importSource: SkillImportSource.fromDB(importSourceStr),
                    isEnabled: isEnabled,
                    installedAt: installedAt,
                    updatedAt: updatedAt,
                    body: body,
                    useCount: useCount
                )
                skills.append(skill)
                knownIds.insert(id)
            }
        }

        // 2. Discover skills on disk that are not in the DB (e.g. created by agent in a session)
        discoverNewSkillsOnDisk(knownIds: knownIds)
    }

    /// Scan skills directory for subdirectories containing SKILL.md that aren't yet in the DB.
    /// These are treated as session-created skills.
    func discoverNewSkillsOnDisk(knownIds: Set<String>) {
        guard let entries = try? fm.contentsOfDirectory(at: skillsDir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }

        for entry in entries {
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let id = entry.lastPathComponent
            guard !knownIds.contains(id) else { continue }

            // [T-ios-shell-created-skill-not-syncing] Reuse the shared reconcile
            // so a disk-only skill (e.g. shell-created) is not just registered
            // into the DB but also markDirty'd — the previous inline version
            // ingested the row yet never queued it for CloudKit upload, so
            // shell-created skills silently never synced.
            reconcileOrphanSkill(id: id)
        }
    }

    // MARK: - Rootfs Sync

    func syncToRootfs(skill: Skill, content: String) {
        let destDir = rootfsSkillsDir.appendingPathComponent(skill.id)
        try? fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        let destFile = destDir.appendingPathComponent("SKILL.md")
        try? content.write(to: destFile, atomically: true, encoding: .utf8)

        let linuxSkillDir = "/var/psyche/skills/\(skill.id)"
        let linuxSkillFile = "\(linuxSkillDir)/SKILL.md"
        ensureParentDirsInMetaDB(for: linuxSkillFile)
        ensureFakefsMetadata(for: linuxSkillDir, isDirectory: true)
        ensureFakefsMetadata(for: linuxSkillFile, isDirectory: false)
    }
}
