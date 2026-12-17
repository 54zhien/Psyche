//
//  SkillStore+Files.swift
//  PsycheApp
//
//  Skill file I/O, enabling, usage stats and prompt fragments (split from SkillStore.swift).
//

import Foundation
import SQLite3
import Compression
import zlib

extension SkillStore {
    func readSkillContent(_ skillId: String) -> String? {
        let skillFile = skillsDir.appendingPathComponent(skillId).appendingPathComponent("SKILL.md")
        return try? String(contentsOf: skillFile, encoding: .utf8)
    }

    /// Collect relative file paths from a directory, excluding "SKILL.md".
    /// Enumerate regular files under `dir` and return their paths relative to `dir`.
    /// "SKILL.md" is excluded (it is always added separately by the caller).
    func collectRelativePaths(in dir: URL) -> [String] {
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        let dirComponents = dir.standardizedFileURL.pathComponents
        var paths: [String] = []
        for case let fileURL as URL in enumerator {
            let isRegular = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile ?? false
            guard isRegular else { continue }
            let fileComponents = fileURL.standardizedFileURL.pathComponents
            guard fileComponents.count > dirComponents.count else { continue }
            let rel = fileComponents[dirComponents.count...].joined(separator: "/")
            if rel != "SKILL.md" { paths.append(rel) }
        }
        return paths
    }

    /// Returns relative paths of all files inside the skill directory.
    /// Merges files from both Library and rootfs directories.
    /// "SKILL.md" is always first; remaining files are sorted alphabetically.
    func listSkillFiles(_ skillId: String) -> [String] {
        let libraryDir = skillDirectoryURL(for: skillId)
        let rootfsDir = rootfsSkillsDir.appendingPathComponent(skillId)

        var others = Set(collectRelativePaths(in: libraryDir))
        others.formUnion(collectRelativePaths(in: rootfsDir))

        return ["SKILL.md"] + others.sorted()
    }

    /// Reads the content of any file inside the skill directory by relative path.
    /// Checks Library first, then falls back to rootfs.
    func readSkillFile(_ skillId: String, relativePath: String) -> String? {
        let libraryFile = skillDirectoryURL(for: skillId).appendingPathComponent(relativePath)
        if let content = try? String(contentsOf: libraryFile, encoding: .utf8) {
            return content
        }
        let rootfsFile = rootfsSkillsDir.appendingPathComponent(skillId).appendingPathComponent(relativePath)
        return try? String(contentsOf: rootfsFile, encoding: .utf8)
    }

    /// Writes content to any file inside the skill directory by relative path.
    /// For SKILL.md, also updates metadata via updateSkillContent.
    func writeSkillFile(_ skillId: String, relativePath: String, content: String) throws {
        if relativePath == "SKILL.md" {
            try updateSkillContent(skillId, newContent: content)
        } else {
            let fileURL = skillDirectoryURL(for: skillId).appendingPathComponent(relativePath)
            try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
            // Also sync to rootfs
            let rootfsFile = rootfsSkillsDir.appendingPathComponent(skillId).appendingPathComponent(relativePath)
            try? fm.createDirectory(at: rootfsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? content.write(to: rootfsFile, atomically: true, encoding: .utf8)

            // [T-ios-skill-backup-fakefs] A file at a NEW relative path needs a
            // meta.db row or the guest cannot see it until the next cold-start
            // mount walk — the same per-file registration importFromArchive
            // and the GitHub importer do. No-op for paths already registered.
            let linuxPath = "/var/psyche/skills/\(skillId)/\(relativePath)"
            ensureParentDirsInMetaDB(for: linuxPath)
            ensureFakefsMetadata(for: linuxPath, isDirectory: false)

            // Update skill's updatedAt and mark dirty so bundled file changes trigger iCloud sync
            if let idx = skills.firstIndex(where: { $0.id == skillId }) {
                skills[idx].updatedAt = Date()
                dbUpdateSkillMeta(id: skillId, name: skills[idx].name, description: skills[idx].description,
                                  version: skills[idx].version, updatedAt: skills[idx].updatedAt)
            }
            Task { await ChatStore.shared.markDirty(recordType: "Skill", recordId: skillId) }
        }
    }

    func deleteSkill(_ skillId: String) {
        skills.removeAll { $0.id == skillId }
        dbDeleteSkill(id: skillId)

        let skillDir = skillsDir.appendingPathComponent(skillId)
        try? fm.removeItem(at: skillDir)

        let rootfsDir = rootfsSkillsDir.appendingPathComponent(skillId)
        try? fm.removeItem(at: rootfsDir)

        // Propagate the deletion to peer devices. Earlier builds
        // intentionally suppressed this so accidental local removals
        // wouldn't nuke a shared library, but the practical UX was
        // worse: a delete on one device would silently revive next
        // time the user mutated anything else (the upsert path
        // re-pushed the skill the peer still had). markDirty op=delete
        // routes through ChatStoreSyncHydrators.applySkillDeletion on
        // the receiver.
        Task { await ChatStore.shared.markDirty(
            recordType: "Skill", recordId: skillId, operation: "delete"
        ) }
    }

    /// Hard-delete a skill locally without re-queueing a cloud delete.
    /// Called by the sync hydrator when a peer pushes op=delete for
    /// this skill id; the cloud already holds the tombstone so we
    /// must NOT echo it back. Mirrors the SessionV2 / EnvVarItem
    /// inbound-delete pattern.
    func applyRemoteDeletion(id skillId: String) {
        guard skills.contains(where: { $0.id == skillId }) else { return }
        skills.removeAll { $0.id == skillId }
        dbDeleteSkill(id: skillId)
        let skillDir = skillsDir.appendingPathComponent(skillId)
        try? fm.removeItem(at: skillDir)
        let rootfsDir = rootfsSkillsDir.appendingPathComponent(skillId)
        try? fm.removeItem(at: rootfsDir)
    }

    func setEnabled(_ skillId: String, enabled: Bool) {
        guard let idx = skills.firstIndex(where: { $0.id == skillId }) else { return }
        skills[idx].isEnabled = enabled
        dbSetEnabled(skillId: skillId, enabled: enabled)
        // Enable/disable is part of the skill's syncable state — peer
        // devices won't see the toggle otherwise.
        Task { await ChatStore.shared.markDirty(
            recordType: "Skill", recordId: skillId
        ) }
    }

    // MARK: - Session Overrides

    func isEnabledForSession(_ skillId: String, sessionId: String) -> Bool {
        if let override = dbSessionOverride(sessionId: sessionId, skillId: skillId) {
            return override
        }
        return skills.first(where: { $0.id == skillId })?.isEnabled ?? false
    }

    /// A counter that increments on every session override change to trigger SwiftUI updates.
    @Published private(set) var sessionOverrideVersion: Int = 0

    func setSessionOverride(skillId: String, sessionId: String, enabled: Bool) {
        let defaultEnabled = skills.first(where: { $0.id == skillId })?.isEnabled ?? true
        if enabled == defaultEnabled {
            dbDeleteSessionOverride(sessionId: sessionId, skillId: skillId)
        } else {
            dbSetSessionOverride(sessionId: sessionId, skillId: skillId, enabled: enabled)
        }
        sessionOverrideVersion += 1
    }

    // MARK: - Usage Tracking

    /// Record a skill usage when its SKILL.md is read via file_read.
    /// If any skill's count exceeds 1000, all counts are normalized to 0–100.
    func recordSkillUse(_ skillId: String) {
        guard let idx = skills.firstIndex(where: { $0.id == skillId }) else { return }
        skills[idx].useCount += 1

        let sql = "UPDATE skills SET use_count = use_count + 1 WHERE id = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (skillId as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
        sqlite3_step(stmt)

        // Check if normalization is needed
        if skills[idx].useCount > 1000 {
            normalizeAllUseCounts()
        }
    }

    /// Normalize all skill use_count values to 0–100, preserving relative order.
    private func normalizeAllUseCounts() {
        let maxCount = skills.map(\.useCount).max() ?? 0
        guard maxCount > 0 else { return }

        for i in skills.indices {
            skills[i].useCount = (skills[i].useCount / maxCount) * 100.0
        }

        // Batch update DB
        let sql = "UPDATE skills SET use_count = ? WHERE id = ?"
        for skill in skills {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { continue }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, skill.useCount)
            sqlite3_bind_text(stmt, 2, (skill.id as NSString).utf8String, -1, Self.SQLITE_TRANSIENT_DB)
            sqlite3_step(stmt)
        }
    }

    /// Usage frequency label based on normalized distribution.
    enum UsageFrequency: String {
        case never = "Never Used"
        case low = "Low Usage"
        case regular = "Regular Usage"
        case high = "High Usage"
    }

    func usageFrequency(for skillId: String) -> UsageFrequency {
        guard let skill = skills.first(where: { $0.id == skillId }) else { return .never }
        if skill.useCount == 0 { return .never }

        let maxCount = skills.map(\.useCount).max() ?? 0
        guard maxCount > 0 else { return .never }

        let normalized = skill.useCount / maxCount * 100.0
        if normalized < 20 { return .low }
        if normalized < 60 { return .regular }
        return .high
    }

    /// Extract skill ID from a Linux path like /var/psyche/skills/<skillId>/SKILL.md.
    /// Only matches SKILL.md reads (the trigger for skill usage), not sub-resource reads.
    func skillIdFromPath(_ path: String) -> String? {
        let prefix = "/var/psyche/skills/"
        guard path.hasPrefix(prefix) else { return nil }
        let rest = String(path.dropFirst(prefix.count))
        guard let slashIdx = rest.firstIndex(of: "/") else { return nil }
        let candidate = String(rest[rest.startIndex..<slashIdx])
        // Only count reads of SKILL.md itself
        guard rest.hasSuffix("SKILL.md") else { return nil }
        return skills.contains(where: { $0.id == candidate }) ? candidate : nil
    }

    // MARK: - Prompt Fragment (progressive disclosure: metadata only)

    /// Maximum number of skill metadata entries to include in the prompt.
    private static let maxSkillMetadataCount = 20

    /// Build a discovery-only prompt fragment with priority-based disclosure:
    /// 1. Bundled skills (always included)
    /// 2. Recently modified/created skills within last 7 days (up to 10)
    /// 3. Frequently used skills by normalized use count (fill remaining slots)
    func skillPromptFragment(for sessionId: String, allowedSkillIds: Set<String>? = nil) -> String? {
        let logger = AppLogger(category: "SkillDisclosure")
        let enabled = skills.filter { skill in
            guard isEnabledForSession(skill.id, sessionId: sessionId) else { return false }
            // [WP-4] A Bot with an allowlist only ever sees the listed skills.
            if let allowed = allowedSkillIds { return allowed.contains(skill.id) }
            return true
        }
        guard !enabled.isEmpty else { return nil }

        let totalCount = enabled.count
        let selected: [Skill]
        let hasMore: Bool
        // Track reasons per skill for debug logging
        var reasons: [String: String] = [:]

        if totalCount <= Self.maxSkillMetadataCount {
            selected = enabled.sorted { $0.updatedAt > $1.updatedAt }
            for s in selected { reasons[s.id] = "all-fit" }
            hasMore = false
        } else {
            var picked: [Skill] = []
            var seen = Set<String>()

            // Priority 1: Bundled skills
            for s in enabled where s.importSource == .bundled {
                if seen.insert(s.id).inserted {
                    picked.append(s)
                    reasons[s.id] = "bundled"
                }
            }

            // Priority 2: Recently modified/created (within 7 days), up to 10
            let oneWeekAgo = Date().addingTimeInterval(-7 * 24 * 3600)
            let recent = enabled
                .filter { $0.updatedAt > oneWeekAgo && !seen.contains($0.id) }
                .sorted { $0.updatedAt > $1.updatedAt }
            let recentLimit = min(10, Self.maxSkillMetadataCount - picked.count)
            for s in recent.prefix(recentLimit) {
                if seen.insert(s.id).inserted {
                    picked.append(s)
                    reasons[s.id] = "recent-7d"
                }
            }

            // Priority 3: By usage frequency (fill remaining slots, most-used first)
            if picked.count < Self.maxSkillMetadataCount {
                let remaining = Self.maxSkillMetadataCount - picked.count
                let byUsage = enabled
                    .filter { !seen.contains($0.id) }
                    .sorted { $0.useCount > $1.useCount }
                for s in byUsage.prefix(remaining) {
                    if seen.insert(s.id).inserted {
                        picked.append(s)
                        reasons[s.id] = s.useCount > 0 ? "frequent(\(String(format: "%.1f", s.useCount)))" : "fill"
                    }
                }
            }

            selected = picked
            hasMore = totalCount > selected.count
        }

        // Log skill disclosure decisions
        #if DEBUG
        for s in selected {
            logger.info("[Disclose] \(s.name) — \(reasons[s.id] ?? "?")")
        }
        if hasMore {
            let omittedNames = enabled.filter { s in !selected.contains(where: { $0.id == s.id }) }.map(\.name)
            logger.info("[Omitted] \(omittedNames.joined(separator: ", "))")
        }
        #else
        let names = selected.map(\.name).joined(separator: ", ")
        logger.info("[SkillDisclosure] \(selected.count)/\(totalCount) disclosed: \(names)")
        #endif

        // Cap each description to avoid bloating the system prompt.
        let maxDescLength = 200

        var xml = "<available_skills>\n"
        for skill in selected {
            let escapedName = skill.name.xmlEscaped
            var desc = skill.description
            if desc.count > maxDescLength {
                desc = String(desc.prefix(maxDescLength)) + "…"
            }
            let escapedDesc = desc.xmlEscaped
            xml += "  <skill>\n"
            xml += "    <name>\(escapedName)</name>\n"
            xml += "    <description>\(escapedDesc)</description>\n"
            xml += "    <path>/var/psyche/skills/\(skill.id)/SKILL.md</path>\n"
            xml += "  </skill>\n"
        }
        xml += "</available_skills>"

        var fragment = "Skills:\n"
        fragment += "Reusable instruction sets stored at /var/psyche/skills/<name>/SKILL.md. Read the SKILL.md file to load full instructions before using a skill.\n\n"
        fragment += xml

        if hasMore {
            let omitted = enabled.filter { s in !selected.contains(where: { $0.id == s.id }) }
            let maxUndisclosed = 100 - selected.count
            let undisclosedNames = omitted.prefix(maxUndisclosed).map(\.name).joined(separator: ", ")
            // [T-prompt-search-neutral] Names no search tool: "or grep to search all"
            // was a direct instruction that outweighed the rg guidance.
            fragment += "\n\n\(omitted.count) more skills not shown above: \(undisclosedNames). List or search /var/psyche/skills/ to find the rest."
        }

        return fragment
    }
}

// MARK: - XML Escape Helper

private extension String {
    var xmlEscaped: String {
        replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
