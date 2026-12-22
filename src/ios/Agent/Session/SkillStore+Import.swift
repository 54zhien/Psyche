//
//  SkillStore+Import.swift
//  Psyche
//

import Foundation
import SQLite3
import Compression
import zlib

extension SkillStore {
    // MARK: - Import

    @discardableResult
    func importSkill(content: String, source: SkillImportSource = .file) throws -> Skill {
        var parsed = Self.parse(skillMD: content)

        if parsed.name == Self.defaultSkillName {
            if case .url(let urlString) = source {
                parsed.name = Self.nameFromURL(urlString)
            }
        }

        let id = Self.slugify(parsed.name)
        let now = Date()

        let existingEnabled = skills.first(where: { $0.id == id })?.isEnabled ?? true

        let skill = Skill(
            id: id,
            name: parsed.name,
            description: parsed.description,
            version: parsed.version,
            importSource: source,
            isEnabled: existingEnabled,
            installedAt: skills.first(where: { $0.id == id })?.installedAt ?? now,
            updatedAt: now,
            body: parsed.body
        )

        let skillDir = skillsDir.appendingPathComponent(id)
        try fm.createDirectory(at: skillDir, withIntermediateDirectories: true)
        let skillFile = skillDir.appendingPathComponent("SKILL.md")
        let existingContent = try? String(contentsOf: skillFile, encoding: .utf8)
        let contentChanged = existingContent != content
        if contentChanged {
            try content.write(to: skillFile, atomically: true, encoding: .utf8)
        }

        dbInsertSkill(id: id, name: parsed.name, description: parsed.description,
                      version: parsed.version, importSource: source,
                      isEnabled: skill.isEnabled, installedAt: skill.installedAt, updatedAt: now)

        if contentChanged {
            syncToRootfs(skill: skill, content: content)
        }

        if let idx = skills.firstIndex(where: { $0.id == id }) {
            skills[idx] = skill
        } else {
            skills.append(skill)
        }

        if contentChanged {
            Task { await ChatStore.shared.markDirty(recordType: "Skill", recordId: id) }
        }

        return skill
    }

    /// Import a skill from iCloud sync using the remote's exact ID and metadata.
    @discardableResult
    func importSkillFromSync(
        skillId: String, content: String, source: SkillImportSource,
        isEnabled: Bool, installedAt: Date, updatedAt: Date,
        fallbackName: String? = nil
    ) -> Bool {
        if let local = skills.first(where: { $0.id == skillId }) {
            let slack: TimeInterval = 5
            if local.updatedAt.timeIntervalSince(updatedAt) > slack {
                AppLogger(category: "SkillSync").info("[IMPORT] '\(skillId)' SKIP (local newer): localUpdatedAt=\(local.updatedAt) remoteUpdatedAt=\(updatedAt)")
                return false
            }
        }
        var parsed = Self.parse(skillMD: content)

        if parsed.name == Self.defaultSkillName,
           let fallbackName,
           !fallbackName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           fallbackName != Self.defaultSkillName {
            AppLogger(category: "SkillSync").info(
                "[IMPORT] '\(skillId)' SKILL.md parse yielded the placeholder name; using caller-supplied name '\(fallbackName)'")
            parsed.name = fallbackName
        }

        let slugId = Self.slugify(parsed.name)
        if slugId != skillId, let oldIdx = skills.firstIndex(where: { $0.id == slugId }) {
            let oldId = skills[oldIdx].id
            skills.remove(at: oldIdx)
            dbDeleteSkill(id: oldId)
            let oldDir = skillsDir.appendingPathComponent(oldId)
            try? fm.removeItem(at: oldDir)
            let oldRootfs = rootfsSkillsDir.appendingPathComponent(oldId)
            try? fm.removeItem(at: oldRootfs)
        }

        let existingEnabled = skills.first(where: { $0.id == skillId })?.isEnabled ?? isEnabled

        let skill = Skill(
            id: skillId,
            name: parsed.name,
            description: parsed.description,
            version: parsed.version,
            importSource: source,
            isEnabled: existingEnabled,
            installedAt: skills.first(where: { $0.id == skillId })?.installedAt ?? installedAt,
            updatedAt: updatedAt,
            body: parsed.body
        )

        let skillDir = skillsDir.appendingPathComponent(skillId)
        try? fm.createDirectory(at: skillDir, withIntermediateDirectories: true)
        let skillFile = skillDir.appendingPathComponent("SKILL.md")
        try? content.write(to: skillFile, atomically: true, encoding: .utf8)

        dbInsertSkill(id: skillId, name: parsed.name, description: parsed.description,
                      version: parsed.version, importSource: source,
                      isEnabled: skill.isEnabled, installedAt: skill.installedAt, updatedAt: updatedAt)

        syncToRootfs(skill: skill, content: content)

        if let idx = skills.firstIndex(where: { $0.id == skillId }) {
            skills[idx] = skill
        } else {
            skills.append(skill)
        }

        return true
    }

    /// Download and parse SKILL.md without importing.
    func preflightGitHubImport(urlString: String) async throws -> (name: String, id: String, content: String) {
        let rawURL = try Self.githubToRawURL(urlString)
        let (data, response) = try await URLSession.shared.data(from: rawURL)

        if let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode != 200 {
            throw SkillError.downloadFailed(statusCode: httpResponse.statusCode)
        }

        guard let content = String(data: data, encoding: .utf8), !content.isEmpty else {
            throw SkillError.invalidContent
        }

        var parsed = Self.parse(skillMD: content)
        if parsed.name == Self.defaultSkillName {
            parsed.name = Self.nameFromURL(urlString)
        }
        let id = Self.slugify(parsed.name)
        return (name: parsed.name, id: id, content: content)
    }

    func importFromGitHub(urlString: String) async throws -> Skill {
        let preflight = try await preflightGitHubImport(urlString: urlString)
        return try await commitGitHubImport(urlString: urlString, content: preflight.content)
    }

    /// Commit import after preflight (or confirmation).
    func commitGitHubImport(urlString: String, content: String) async throws -> Skill {
        let skill = try importSkill(content: content, source: .url(urlString))

        if let ghInfo = Self.parseGitHubURL(urlString) {
            let skillDir = skillsDir.appendingPathComponent(skill.id)
            Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                let outcome = await self.downloadSiblingFiles(ghInfo: ghInfo, destDir: skillDir, skill: skill)
                await MainActor.run {
                    if let idx = self.skills.firstIndex(where: { $0.id == skill.id }) {
                        self.skills[idx].updatedAt = Date()
                        self.dbUpdateSkillMeta(id: skill.id, name: self.skills[idx].name, description: self.skills[idx].description,
                                               version: self.skills[idx].version, updatedAt: self.skills[idx].updatedAt)
                    }
                }
                await ChatStore.shared.markDirty(recordType: "Skill", recordId: skill.id)
                if !outcome.isComplete {
                    AppLogger(category: "SkillStore").warning(
                        "[siblings] importFromGitHub partial for \(skill.id): \(outcome.reason ?? "\(outcome.filesFailed) file(s) failed")"
                    )
                }
            }
        }

        return skill
    }

    /// Outcome of a `Update from URL` press - either a clean re-fetch or SKILL.md updated but sibling files
    /// (scripts/, references/, …) had trouble.
    enum UpdateFromURLOutcome {
        case success
        case partialSuccess(reason: String)
    }

    /// Re-fetch SKILL.md AND sibling files for an existing URL-imported skill.
    @discardableResult
    func updateFromURL(_ skillId: String) async throws -> UpdateFromURLOutcome {
        guard let skill = skills.first(where: { $0.id == skillId }),
              case .url(let urlString) = skill.importSource else { return .success }

        let preflight = try await preflightGitHubImport(urlString: urlString)
        _ = try importSkill(content: preflight.content, source: .url(urlString))

        guard let ghInfo = Self.parseGitHubURL(urlString) else { return .success }
        let skillDir = skillsDir.appendingPathComponent(skill.id)
        let outcome = await downloadSiblingFiles(ghInfo: ghInfo, destDir: skillDir, skill: skill)

        if let idx = skills.firstIndex(where: { $0.id == skill.id }) {
            skills[idx].updatedAt = Date()
            dbUpdateSkillMeta(id: skill.id, name: skills[idx].name, description: skills[idx].description,
                              version: skills[idx].version, updatedAt: skills[idx].updatedAt)
        }
        Task { await ChatStore.shared.markDirty(recordType: "Skill", recordId: skill.id) }

        if !outcome.isComplete {
            let reason = outcome.reason ?? "\(outcome.filesFailed) sibling file(s) failed to download"
            return .partialSuccess(reason: reason)
        }
        return .success
    }

    @discardableResult
    func importFromArchive(at url: URL) throws -> Skill {
        let data = try Data(contentsOf: url)
        let entries = try Self.readZipEntries(data: data)

        guard let skillMDEntry = entries.first(where: {
            let name = $0.name
            return name == "SKILL.md" || (name.hasSuffix("/SKILL.md") && name.components(separatedBy: "/").count == 2)
        }) else {
            throw SkillError.noSkillMDInArchive
        }

        guard let skillContent = String(data: skillMDEntry.data, encoding: .utf8), !skillContent.isEmpty else {
            throw SkillError.invalidContent
        }

        let skill = try importSkill(content: skillContent, source: .file)

        let prefix: String
        if skillMDEntry.name == "SKILL.md" {
            prefix = ""
        } else {
            prefix = String(skillMDEntry.name.dropLast("SKILL.md".count))
        }

        let skillDir = skillsDir.appendingPathComponent(skill.id)
        let rootfsDir = rootfsSkillsDir.appendingPathComponent(skill.id)

        for entry in entries {
            guard !entry.isDirectory else { continue }
            var relativePath = entry.name
            if !prefix.isEmpty && relativePath.hasPrefix(prefix) {
                relativePath = String(relativePath.dropFirst(prefix.count))
            }
            if relativePath == "SKILL.md" { continue }
            if relativePath.hasPrefix(".") { continue }

            let destFile = skillDir.appendingPathComponent(relativePath)
            try fm.createDirectory(at: destFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try entry.data.write(to: destFile)

            let rootfsFile = rootfsDir.appendingPathComponent(relativePath)
            try? fm.createDirectory(at: rootfsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? entry.data.write(to: rootfsFile)

            let linuxPath = "/var/psyche/skills/\(skill.id)/\(relativePath)"
            ensureParentDirsInMetaDB(for: linuxPath)
            ensureFakefsMetadata(for: linuxPath, isDirectory: false)
        }

        let hasBundledFiles = entries.contains { !$0.isDirectory && $0.name != "SKILL.md" && !$0.name.hasPrefix(".") }
        if hasBundledFiles {
            if let idx = skills.firstIndex(where: { $0.id == skill.id }) {
                skills[idx].updatedAt = Date()
                dbUpdateSkillMeta(id: skill.id, name: skills[idx].name, description: skills[idx].description,
                                  version: skills[idx].version, updatedAt: skills[idx].updatedAt)
            }
            Task { await ChatStore.shared.markDirty(recordType: "Skill", recordId: skill.id) }
        }

        return skill
    }

    func updateSkillContent(_ skillId: String, newContent: String) throws {
        guard let idx = skills.firstIndex(where: { $0.id == skillId }) else { return }

        let parsed = Self.parse(skillMD: newContent)
        let now = Date()
        skills[idx].name = parsed.name
        skills[idx].description = parsed.description
        skills[idx].version = parsed.version
        skills[idx].body = parsed.body
        skills[idx].updatedAt = now

        let skillFile = skillsDir.appendingPathComponent(skillId).appendingPathComponent("SKILL.md")
        try newContent.write(to: skillFile, atomically: true, encoding: .utf8)

        dbUpdateSkillMeta(id: skillId, name: parsed.name, description: parsed.description,
                          version: parsed.version, updatedAt: now)
        syncToRootfs(skill: skills[idx], content: newContent)

        Task { await ChatStore.shared.markDirty(recordType: "Skill", recordId: skillId) }
    }

    /// Rename a skill (updates in-memory, DB, and SKILL.md frontmatter on disk).
    func renameSkill(_ skillId: String, newName: String) {
        guard let idx = skills.firstIndex(where: { $0.id == skillId }) else { return }
        skills[idx].name = newName
        skills[idx].updatedAt = Date()
        dbUpdateSkillMeta(id: skillId, name: newName, description: skills[idx].description,
                          version: skills[idx].version, updatedAt: skills[idx].updatedAt)

        if var content = readSkillContent(skillId) {
            let parsed = Self.parse(skillMD: content)
            if parsed.name != newName {
                if content.contains("name:") {
                    content = content.replacingOccurrences(
                        of: #"(?m)^name:.*$"#,
                        with: "name: \(newName)",
                        options: .regularExpression
                    )
                }
                let skillFile = skillsDir.appendingPathComponent(skillId).appendingPathComponent("SKILL.md")
                try? content.write(to: skillFile, atomically: true, encoding: .utf8)
                syncToRootfs(skill: skills[idx], content: content)
            }
        }

        Task { await ChatStore.shared.markDirty(recordType: "Skill", recordId: skillId) }
    }

    /// Re-read SKILL.md from disk and update metadata (name, description, version, body).
    func rescanFromDisk(_ skillId: String) {
        guard let content = readSkillContent(skillId),
              let idx = skills.firstIndex(where: { $0.id == skillId }) else { return }
        let parsed = Self.parse(skillMD: content)
        let old = skills[idx]

        let parseFailed = parsed.name == Self.defaultSkillName && parsed.description.isEmpty
        let resolvedName = parseFailed ? old.name : parsed.name
        let resolvedDescription = parseFailed ? old.description : parsed.description
        let resolvedVersion = parseFailed ? old.version : parsed.version

        let changed = old.name != resolvedName || old.description != resolvedDescription
                   || old.version != resolvedVersion || old.body != parsed.body
        skills[idx].name = resolvedName
        skills[idx].description = resolvedDescription
        skills[idx].version = resolvedVersion
        skills[idx].body = parsed.body
        if changed {
            let now = Date()
            skills[idx].updatedAt = now
            dbUpdateSkillMeta(id: skillId, name: resolvedName, description: resolvedDescription,
                              version: resolvedVersion, updatedAt: now)
            syncToRootfs(skill: skills[idx], content: content)
            Task { await ChatStore.shared.markDirty(recordType: "Skill", recordId: skillId) }
        }
    }

    /// Unconditionally mark this skill as dirty so the sync engine will push it to iCloud on the next send,
    /// even if no fields changed.
    func forceMarkDirty(_ skillId: String) {
        guard skills.contains(where: { $0.id == skillId }) else { return }
        Task { await ChatStore.shared.markDirty(recordType: "Skill", recordId: skillId) }
    }

    /// Reconcile a skill directory that exists on disk (`<skillsDir>/<id>/SKILL.md`) but has no skills.db
    /// row and is absent from the in-memory `skills` array - e.g.
    @discardableResult
    func reconcileOrphanSkill(id: String) -> Bool {
        guard !skills.contains(where: { $0.id == id }) else { return false }

        let skillFile = skillsDir.appendingPathComponent(id).appendingPathComponent("SKILL.md")
        guard let content = try? String(contentsOf: skillFile, encoding: .utf8),
              !content.isEmpty else { return false }

        let parsed = Self.parse(skillMD: content)
        let now = Date()
        let skill = Skill(
            id: id,
            name: parsed.name,
            description: parsed.description,
            version: parsed.version,
            importSource: .session,
            isEnabled: true,
            installedAt: now,
            updatedAt: now,
            body: parsed.body
        )
        dbInsertSkill(id: id, name: parsed.name, description: parsed.description,
                      version: parsed.version, importSource: .session,
                      isEnabled: true, installedAt: now, updatedAt: now)
        syncToRootfs(skill: skill, content: content)
        skills.append(skill)
        Task { await ChatStore.shared.markDirty(recordType: "Skill", recordId: id) }
        AppLogger(category: "SkillSync").info("[Reconcile] ingested orphan shell-created skill id=\(id) → markDirty for upload")
        return true
    }
}
