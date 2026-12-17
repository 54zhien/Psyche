//
//  SkillStore.swift
//  PsycheApp
//
//  Manages AI skill (SKILL.md) lifecycle: import, storage, session overrides,
//  and system prompt injection.  All metadata is stored in a SQLite database
//  (skills.db) so SKILL.md files stay untouched and compatible with the
//  official Anthropic skill format.
//

import Foundation
import SQLite3
import Compression
import zlib

// MARK: - Skill Model

// BEGIN SkillImportSource
enum SkillImportSource: Codable, Equatable {
    case url(String)
    case file       // imported via file picker / paste
    case bundled     // shipped with app
    case session     // created by the AI agent during a chat session

    /// Encode to a simple string for DB storage: "url:<value>", "file", "bundled", "session"
    var dbValue: String {
        switch self {
        case .url(let u): return "url:\(u)"
        case .file: return "file"
        case .bundled: return "bundled"
        case .session: return "session"
        }
    }

    static func fromDB(_ value: String) -> SkillImportSource {
        if value.hasPrefix("url:") {
            return .url(String(value.dropFirst(4)))
        } else if value == "bundled" {
            return .bundled
        } else if value == "session" {
            return .session
        }
        return .file
    }

    /// [T-skill-copy-source-url] The source URL as the long-press "Copy Source
    /// URL" action copies it, or nil when there is nothing worth copying.
    /// Only URL-installed skills qualify; file / bundled / session skills have
    /// no source, and a blank stored URL (a bare "url:" row) shows no action
    /// rather than putting an empty string on the clipboard.
    var copyableURL: String? {
        guard case .url(let raw) = self else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
// END SkillImportSource

struct Skill: Identifiable {
    let id: String
    var name: String
    var description: String
    var version: String
    var importSource: SkillImportSource
    var isEnabled: Bool
    var installedAt: Date
    var updatedAt: Date

    /// Raw body content (everything after YAML frontmatter)
    var body: String

    /// Normalized usage count (0–100 range after normalization, raw count before).
    var useCount: Double = 0

    var sourceURL: String? {
        if case .url(let u) = importSource { return u }
        return nil
    }
}

// MARK: - SkillStore

@MainActor
final class SkillStore: ObservableObject {
    static let shared = SkillStore()

    @Published var skills: [Skill] = []
    @Published var sessionOverrideVersion: Int = 0

    let fm = FileManager.default
    var db: OpaquePointer?

    var skillsDir: URL {
        AIChatViewModel.psycheSkillsPersistentDir
    }

    func skillDirectoryURL(for skillId: String) -> URL {
        return skillsDir.appendingPathComponent(skillId)
    }

    var dbPath: String {
        let library = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return library.appendingPathComponent("PsycheChat/skills.db").path
    }

    var rootfsSkillsDir: URL {
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("alpine-rootfs/data/var/psyche/skills")
    }

    private init() {
        openDatabase()
        createTables()
        loadSkills()
        installBundledSkills()
        migrateMarkBundledSkillsDirty()
    }

    deinit {
        sqlite3_close(db)
    }

    // MARK: - Reload / Close (for backup & restore)

    func closeDatabase() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    func reloadDatabase() {
        closeDatabase()
        openDatabase()
        createTables()
        loadSkills()
    }
}

// MARK: - Errors

enum SkillError: LocalizedError {
    case invalidURL
    case downloadFailed(statusCode: Int)
    case invalidContent
    case noSkillMDInArchive
    case invalidArchive

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid GitHub URL. Use a link to a SKILL.md file or directory."
        case .downloadFailed(let code): return "Download failed (HTTP \(code))."
        case .invalidContent: return "The downloaded file is empty or not valid text."
        case .noSkillMDInArchive: return "No SKILL.md found in the archive."
        case .invalidArchive: return "Could not read the archive file."
        }
    }
}
