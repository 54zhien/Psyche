//
//  SkillStore+Import.swift
//  PsycheApp
//
//  Skill import / update / rename flows (split from SkillStore.swift).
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

        // Fallback: use source path as name when frontmatter has no name
        if parsed.name == Self.defaultSkillName {
            if case .url(let urlString) = source {
                parsed.name = Self.nameFromURL(urlString)
            }
        }

        let id = Self.slugify(parsed.name)
        let now = Date()

        // Preserve enabled state if skill already exists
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

        // Write SKILL.md to disk only if content changed
        let skillDir = skillsDir.appendingPathComponent(id)
        try fm.createDirectory(at: skillDir, withIntermediateDirectories: true)
        let skillFile = skillDir.appendingPathComponent("SKILL.md")
        let existingContent = try? String(contentsOf: skillFile, encoding: .utf8)
        let contentChanged = existingContent != content
        if contentChanged {
            try content.write(to: skillFile, atomically: true, encoding: .utf8)
        }

        // Save to DB (always update metadata like version/description)
        dbInsertSkill(id: id, name: parsed.name, description: parsed.description,
                      version: parsed.version, importSource: source,
                      isEnabled: skill.isEnabled, installedAt: skill.installedAt, updatedAt: now)

        // Sync to rootfs only if content changed
        if contentChanged {
            syncToRootfs(skill: skill, content: content)
        }

        // Update in-memory list
        if let idx = skills.firstIndex(where: { $0.id == id }) {
            skills[idx] = skill
        } else {
            skills.append(skill)
        }

        // Mark dirty for iCloud sync only if content changed
        if contentChanged {
            Task { await ChatStore.shared.markDirty(recordType: "Skill", recordId: id) }
        }

        return skill
    }

    /// Import a skill from iCloud sync using the remote's exact ID and metadata.
    /// Unlike `importSkill`, this preserves the remote `skillId` (no re-slugify)
    /// and does NOT mark dirty (to avoid sync ping-pong).
    /// Returns `true` if the remote skill was applied, `false` if it was
    /// skipped because the local copy is newer (LWW). Callers that also
    /// process a bundled-file ZIP (importSkillFromSyncWithAsset) MUST honour
    /// a `false` return and abort the ZIP unpack/prune — otherwise the prune
    /// step would still delete local bundled files against a stale record.
    ///
    /// `fallbackName` is a name the CALLER already knows from its own metadata,
    /// used only when parsing `content` fails to produce one. Backup restore
    /// passes the name recorded in skills.jsonl: if that skill's SKILL.md has
    /// malformed frontmatter (no leading `---`, broken YAML), `parse` yields
    /// `defaultSkillName` and the correct name sitting in the backup record
    /// would otherwise be thrown away — the skill restores as
    /// "Untitled Skill" even though the file is intact.
    /// [T-skill-restore-untitled] Sync callers pass nil and keep today's
    /// behaviour, since for them the SKILL.md body is the only source of truth.
    @discardableResult
    func importSkillFromSync(
        skillId: String, content: String, source: SkillImportSource,
        isEnabled: Bool, installedAt: Date, updatedAt: Date,
        fallbackName: String? = nil
    ) -> Bool {
        // [T-icloud-cloud-overwrites-local-edits] Local-newer guard. Skill
        // files (SKILL.md + bundled files) are user-editable; below we
        // overwrite the on-disk SKILL.md + rootfs copy + DB row
        // unconditionally. A stale cloud record arriving during the window
        // between a local edit and its push would silently revert the
        // user's just-saved skill (issue #41, same root cause as the
        // SessionFile path). Mirror the LWW used by mergeRemoteSession: if
        // the local skill's updated_at is newer than the inbound record
        // (+ slack for clock drift), keep local and skip. A skill that
        // doesn't exist locally always applies.
        if let local = skills.first(where: { $0.id == skillId }) {
            let slack: TimeInterval = 5
            if local.updatedAt.timeIntervalSince(updatedAt) > slack {
                AppLogger(category: "SkillSync").info("[IMPORT] '\(skillId)' SKIP (local newer): localUpdatedAt=\(local.updatedAt) remoteUpdatedAt=\(updatedAt)")
                return false
            }
        }
        var parsed = Self.parse(skillMD: content)

        // [T-skill-restore-untitled] Resolve the name BEFORE it is used, so the
        // slug below, the Skill struct and the DB row all agree. Only a parse
        // that fell back to the placeholder defers to the caller's name; a real
        // parsed name always wins, because the file is the source of truth
        // whenever it can actually be read.
        if parsed.name == Self.defaultSkillName,
           let fallbackName,
           !fallbackName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           fallbackName != Self.defaultSkillName {
            AppLogger(category: "SkillSync").info(
                "[IMPORT] '\(skillId)' SKILL.md parse yielded the placeholder name; using caller-supplied name '\(fallbackName)'")
            parsed.name = fallbackName
        }

        // If a local skill exists with the same slugified name but a different ID,
        // remove the old one to prevent duplicates.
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

        // Preserve local enabled state if skill already exists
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

        // Write SKILL.md to disk
        let skillDir = skillsDir.appendingPathComponent(skillId)
        try? fm.createDirectory(at: skillDir, withIntermediateDirectories: true)
        let skillFile = skillDir.appendingPathComponent("SKILL.md")
        try? content.write(to: skillFile, atomically: true, encoding: .utf8)

        // Save to DB
        dbInsertSkill(id: skillId, name: parsed.name, description: parsed.description,
                      version: parsed.version, importSource: source,
                      isEnabled: skill.isEnabled, installedAt: skill.installedAt, updatedAt: updatedAt)

        // Sync to rootfs
        syncToRootfs(skill: skill, content: content)

        // Update in-memory list
        if let idx = skills.firstIndex(where: { $0.id == skillId }) {
            skills[idx] = skill
        } else {
            skills.append(skill)
        }

        // Do NOT markDirty — this came from sync, avoid ping-pong
        return true
    }

    /// Download and parse SKILL.md without importing. Returns (name, id, content) for preflight checks.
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

    /// Commit import after preflight (or confirmation). Reuses already-downloaded content.
    /// The sibling-file recursion is detached to a top-level Task so leaving
    /// the import screen mid-download doesn't cancel it (T152). The user-
    /// facing return is the imported Skill — sibling-download progress lands
    /// in AppLogger and (via the next manual `Update from URL`) gets a
    /// chance to be surfaced as PartialSuccess.
    func commitGitHubImport(urlString: String, content: String) async throws -> Skill {
        let skill = try importSkill(content: content, source: .url(urlString))

        // After importing SKILL.md, discover and download sibling files from the same directory.
        // Uses the GitHub Contents API (no auth required for public repos).
        if let ghInfo = Self.parseGitHubURL(urlString) {
            let skillDir = skillsDir.appendingPathComponent(skill.id)
            // Detach: this used to run inline on the caller's Task. If the
            // SwiftUI .task was cancelled (sheet dismiss, navigation away)
            // mid-recursion, the sibling files were silently abandoned and
            // only SKILL.md persisted — that's the T152 root cause.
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

    /// Outcome of a `Update from URL` press — either a clean re-fetch or
    /// SKILL.md updated but sibling files (scripts/, references/, …) had
    /// trouble. Mirrors Android `UpdateResult.PartialSuccess`.
    enum UpdateFromURLOutcome {
        case success
        case partialSuccess(reason: String)
    }

    /// Re-fetch SKILL.md AND sibling files for an existing URL-imported
    /// skill. Throws on hard failures (skill not found, source URL missing,
    /// network down for SKILL.md itself); returns a `partialSuccess` when
    /// SKILL.md updated cleanly but the sibling-file recursion didn't.
    @discardableResult
    func updateFromURL(_ skillId: String) async throws -> UpdateFromURLOutcome {
        guard let skill = skills.first(where: { $0.id == skillId }),
              case .url(let urlString) = skill.importSource else { return .success }

        // Refresh SKILL.md content first via the existing import path. Keep
        // the throw so SKILL.md-level failures (auth, parse, network) still
        // bubble — they're meaningful "the update did not happen at all".
        let preflight = try await preflightGitHubImport(urlString: urlString)
        _ = try importSkill(content: preflight.content, source: .url(urlString))

        // Now re-run sibling download synchronously (the user is looking at
        // a spinner) so we can return the partial-success state directly.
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

        // Re-mark dirty after all bundled files are written so the sync cycle
        // picks up the complete skill (SKILL.md + scripts/assets).
        // The stability check (isSkillStable) ensures sync waits until writes settle.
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

        // Also update the SKILL.md frontmatter on disk
        if var content = readSkillContent(skillId) {
            let parsed = Self.parse(skillMD: content)
            if parsed.name != newName {
                // Replace name in frontmatter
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
    /// Useful when the AI agent has modified the file or when the user wants to refresh.
    func rescanFromDisk(_ skillId: String) {
        guard let content = readSkillContent(skillId),
              let idx = skills.firstIndex(where: { $0.id == skillId }) else { return }
        let parsed = Self.parse(skillMD: content)
        let old = skills[idx]

        // Frontmatter parse failure detection: parse(...) returns the default
        // name ("Untitled Skill") and an empty description when it can't find
        // a valid frontmatter block. In that case, keep the existing skill's
        // name / description / version so a rescan over a temporarily broken
        // SKILL.md (mid-edit save, accidental fence deletion, etc.) doesn't
        // wipe metadata the user has been relying on. The body is still
        // refreshed because that's the actual file content the user wants
        // re-synced to rootfs.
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

    /// Unconditionally mark this skill as dirty so the sync engine will
    /// push it to iCloud on the next send, even if no fields changed.
    /// Use this for skills that exist on disk (e.g. dropped in via shell)
    /// but never went through markDirty and so were silently absent from
    /// the sync queue.
    func forceMarkDirty(_ skillId: String) {
        guard skills.contains(where: { $0.id == skillId }) else { return }
        Task { await ChatStore.shared.markDirty(recordType: "Skill", recordId: skillId) }
    }

    /// [T-ios-shell-created-skill-not-syncing] Reconcile a skill directory that
    /// exists on disk (`<skillsDir>/<id>/SKILL.md`) but has no skills.db row and
    /// is absent from the in-memory `skills` array — e.g. a skill created purely
    /// via the iSH shell (`mkdir /var/psyche/skills/<id>` + write SKILL.md),
    /// bypassing the import UI. Such orphans were registered into the DB by
    /// `discoverNewSkillsOnDisk` at launch but never `markDirty`'d, so the
    /// CloudKit upload builder found the row yet the dirty queue never carried
    /// it — the skill silently never synced to other devices.
    ///
    /// Registers the orphan (parse frontmatter → DB row with `.session` source →
    /// in-memory array) AND markDirty so it enters the upload queue. The
    /// directory name is the id (NOT a re-slugified name) so the `psyche://` link
    /// keeps resolving. Idempotent: a no-op when the id is already loaded, and
    /// `dbInsertSkill`'s `ON CONFLICT` preserves `use_count`. Returns true if a
    /// new orphan was ingested.
    ///
    /// Shared by the launch reconcile (`discoverNewSkillsOnDisk`) and the
    /// `SyncDirtyScanner` backstop (skills that appear on disk mid-session).
    @discardableResult
    func reconcileOrphanSkill(id: String) -> Bool {
        // Idempotent: never duplicate an already-loaded skill.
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
        // The whole point: enter the upload queue so this reaches CloudKit.
        Task { await ChatStore.shared.markDirty(recordType: "Skill", recordId: id) }
        AppLogger(category: "SkillSync").info("[Reconcile] ingested orphan shell-created skill id=\(id) → markDirty for upload")
        return true
    }
}
