//
//  SkillStore+Sync.swift
//  Psyche
//

import Foundation
import SQLite3
import Compression
import zlib

extension SkillStore {
    // MARK: - Load from DB

    /// Re-scan DB and disk for new/updated skills.
    func reload() {
        loadSkills()
    }

    /// Rescan disk vs the previous in-memory snapshot, then markDirty for every skill whose on-disk state
    /// diverged (new SKILL.md appeared, contents changed, or the directory disappeared entirely).
    func rescanAndMarkChangedSkillsDirty() {
        let syncLog = AppLogger(category: "SkillSync")
        var previousUpdatedAt: [String: Date] = [:]
        for skill in skills { previousUpdatedAt[skill.id] = skill.updatedAt }

        let previousIds = Set(previousUpdatedAt.keys)
        loadSkills()
        let currentIds = Set(skills.map { $0.id })

        let added = currentIds.subtracting(previousIds)
        for id in added {
            Task { await ChatStore.shared.markDirty(
                recordType: "Skill", recordId: id, operation: "upsert"
            ) }
            syncLog.info("[SkillSync] fakefs rescan → markDirty upsert (new): id=\(id.prefix(8))")
        }

        let removed = previousIds.subtracting(currentIds)
        for id in removed {
            Task { await ChatStore.shared.markDirty(
                recordType: "Skill", recordId: id, operation: "delete"
            ) }
            syncLog.info("[SkillSync] fakefs rescan → markDirty delete (gone): id=\(id.prefix(8))")
        }

        for skill in skills where !added.contains(skill.id) {
            let dir = skillsDir.appendingPathComponent(skill.id)
            guard let latest = Self.latestMtime(in: dir) else { continue }
            let prev = previousUpdatedAt[skill.id] ?? .distantPast
            if latest.timeIntervalSince(prev) > 1.0 {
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

    /// Walks the skill's directory and returns the latest mtime among SKILL.md + bundled files.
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
                    let nameStale = (name == Self.defaultSkillName && parsed.name != Self.defaultSkillName)
                    let descStale = (description == "|" || description == ">" || description.isEmpty)
                        && !parsed.description.isEmpty
                    if nameStale { resolvedName = parsed.name }
                    if descStale { resolvedDesc = parsed.description }
                    if nameStale || descStale {
                        dbUpdateSkillMeta(id: id, name: resolvedName, description: resolvedDesc, version: version, updatedAt: updatedAt)
                    }
                } else {
                    let rootfsFile = rootfsSkillsDir.appendingPathComponent(id).appendingPathComponent("SKILL.md")
                    if let rootfsContent = try? String(contentsOf: rootfsFile, encoding: .utf8) {
                        let parsed = Self.parse(skillMD: rootfsContent)
                        body = parsed.body
                    } else {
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

        discoverNewSkillsOnDisk(knownIds: knownIds)
    }

    /// Scan skills directory for subdirectories containing SKILL.md that aren't yet in the DB.
    func discoverNewSkillsOnDisk(knownIds: Set<String>) {
        guard let entries = try? fm.contentsOfDirectory(at: skillsDir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }

        for entry in entries {
            guard (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let id = entry.lastPathComponent
            guard !knownIds.contains(id) else { continue }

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
