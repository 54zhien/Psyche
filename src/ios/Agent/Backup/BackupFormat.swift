import Foundation

/// On-the-wire types for the `.psychebak` backup package.
enum BackupFormat {
    /// Format major version.
    static let current = "psychebak/1"

    /// File extension registered to the app for "open to import".
    static let fileExtension = "psychebak"

    /// Cap for a single JSONL shard (§2).
    static let maxShardBytes = 64 * 1024 * 1024
}

// MARK: - Categories

/// User-facing backup categories (§3).
enum BackupCategory: String, Codable, CaseIterable, Sendable {
    case chats
    case sharedFiles = "shared_files"
    case skills
    case memory
    /// First-class Bots: each profile (`data/bots.jsonl`) plus its whole `bots/<id>/` directory (SOUL.md,
    /// workspace, memory, browser, private_shared).
    case bots
    case providers
    case mcpServers = "mcp_servers"
    case voiceCorrections = "voice_corrections"
    /// Shell environment variables (`Library/PsycheChat/env-vars.json`).
    case environmentVariables = "environment_variables"

    /// Default checkbox state on the backup screen (§3 table).
    var defaultsOn: Bool { true }

    /// Categories a NEW backup may include.
    static var backupable: [BackupCategory] {
        allCases.filter { $0 != .voiceCorrections }
    }

    /// Categories that stream file trees through the blob store, i.e. the ones the §3.4 size cap applies
    /// to.
    var carriesFileTree: Bool {
        switch self {
        case .chats, .sharedFiles, .skills, .bots: return true
        case .memory, .providers, .mcpServers, .voiceCorrections,
             .environmentVariables: return false
        }
    }
}

extension BackupCategory {
    /// The category's name as the user sees it.
    var localizedName: String {
        switch self {
        case .chats: return AppLocalized("Chats")
        case .sharedFiles: return AppLocalized("Shared Files")
        case .skills: return AppLocalized("Skills")
        case .memory: return AppLocalized("Memory & Soul")
        case .bots: return AppLocalized("Bots")
        case .providers: return AppLocalized("Providers")
        case .mcpServers: return AppLocalized("MCP Servers")
        case .voiceCorrections: return AppLocalized("Voice Corrections")
        case .environmentVariables: return AppLocalized("Environment Variables")
        }
    }
}

// MARK: - Manifest

/// `manifest.json` - always plaintext, even in an encrypted package (§2.1), so the user can see what a
/// package holds before being asked for a passphrase.
struct BackupManifest: Codable {
    var format: String = BackupFormat.current
    var createdAt: Date
    /// Data cut-off for this package (review S7 / snapshot task): nothing modified after this instant is
    /// included.
    var snapshotAt: Date?
    var app: AppInfo
    /// Display-only.
    var deviceName: String
    var backupId: String
    var categories: [String: CategoryStat]
    var limits: Limits
    /// Absent on unencrypted packages (stage 1 always omits it).
    var encryption: Encryption?
    /// Path → SHA-256 of the bytes as stored in the package.
    var integrity: [String: String]
    var manifestMac: String?

    /// [review S2] snake_case on the wire, matching the design doc's §2.1 contract - that document is what
    /// the Android implementation will be written against, and §5.4 explicitly forbids inventing a second
    /// format.
    enum CodingKeys: String, CodingKey {
        case format
        case createdAt = "created_at"
        case snapshotAt = "snapshot_at"
        case app
        case deviceName = "device_name"
        case backupId = "backup_id"
        case categories
        case limits
        case encryption
        case integrity
        case manifestMac = "manifest_mac"
    }

    /// [review S1] Hand-written so the tolerance §2.2 rule 2 promises is real.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? BackupFormat.current
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date(timeIntervalSince1970: 0)
        snapshotAt = try c.decodeIfPresent(Date.self, forKey: .snapshotAt)
        app = try c.decodeIfPresent(AppInfo.self, forKey: .app)
            ?? AppInfo(platform: "unknown", version: "?", build: "?")
        deviceName = try c.decodeIfPresent(String.self, forKey: .deviceName) ?? "Unknown device"
        backupId = try c.decodeIfPresent(String.self, forKey: .backupId) ?? UUID().uuidString
        categories = try c.decodeIfPresent([String: CategoryStat].self, forKey: .categories) ?? [:]
        limits = try c.decodeIfPresent(Limits.self, forKey: .limits) ?? .unlimited
        encryption = try c.decodeIfPresent(Encryption.self, forKey: .encryption)
        integrity = try c.decodeIfPresent([String: String].self, forKey: .integrity) ?? [:]
        manifestMac = try c.decodeIfPresent(String.self, forKey: .manifestMac)
    }

    init(createdAt: Date, app: AppInfo, deviceName: String, backupId: String,
         categories: [String: CategoryStat], limits: Limits,
         encryption: Encryption?, integrity: [String: String], manifestMac: String?,
         snapshotAt: Date? = nil) {
        self.createdAt = createdAt
        self.snapshotAt = snapshotAt
        self.app = app
        self.deviceName = deviceName
        self.backupId = backupId
        self.categories = categories
        self.limits = limits
        self.encryption = encryption
        self.integrity = integrity
        self.manifestMac = manifestMac
    }

    struct AppInfo: Codable {
        var platform: String
        var version: String
        var build: String

        init(platform: String, version: String, build: String) {
            self.platform = platform; self.version = version; self.build = build
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            platform = try c.decodeIfPresent(String.self, forKey: .platform) ?? "unknown"
            version = try c.decodeIfPresent(String.self, forKey: .version) ?? "?"
            build = try c.decodeIfPresent(String.self, forKey: .build) ?? "?"
        }
    }

    /// Per-category counters shown in the picker before anything is decrypted.
    struct CategoryStat: Codable {
        var entries: Int
        var bytes: Int64
        var encrypted: Bool
        /// Chats only: split the single `entries` number so the UI can say "342 messages + 1204 files" (§2.1).
        var messages: Int?
        var files: Int?
        /// Providers only: user-authored thinking rules travelling in the same category, counted SEPARATELY
        /// rather than folded into `entries`.
        var thinkingRules: Int?
        /// Providers only: false marks a "shared copy" with credentials stripped, so the importer can warn up
        /// front (§3.3).
        var includesCredentials: Bool?

        enum CodingKeys: String, CodingKey {
            case entries, bytes, encrypted, messages, files
            case thinkingRules = "thinking_rules"
            case includesCredentials = "includes_credentials"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            entries = try c.decodeIfPresent(Int.self, forKey: .entries) ?? 0
            bytes = try c.decodeIfPresent(Int64.self, forKey: .bytes) ?? 0
            encrypted = try c.decodeIfPresent(Bool.self, forKey: .encrypted) ?? false
            messages = try c.decodeIfPresent(Int.self, forKey: .messages)
            files = try c.decodeIfPresent(Int.self, forKey: .files)
            thinkingRules = try c.decodeIfPresent(Int.self, forKey: .thinkingRules)
            includesCredentials = try c.decodeIfPresent(Bool.self, forKey: .includesCredentials)
        }

        init(entries: Int, bytes: Int64, encrypted: Bool,
             messages: Int? = nil, files: Int? = nil, thinkingRules: Int? = nil,
             includesCredentials: Bool? = nil) {
            self.entries = entries
            self.bytes = bytes
            self.encrypted = encrypted
            self.messages = messages
            self.files = files
            self.thinkingRules = thinkingRules
            self.includesCredentials = includesCredentials
        }
    }

    /// §3.4. `maxFileBytes == nil` means unlimited, which is the DEFAULT - unlike iCloud, which ships a
    /// finite cap.
    struct Limits: Codable {
        var maxFileBytes: Int64?
        var skippedFiles: Int
        var skippedBytes: Int64

        enum CodingKeys: String, CodingKey {
            case maxFileBytes = "max_file_bytes"
            case skippedFiles = "skipped_files"
            case skippedBytes = "skipped_bytes"
        }

        init(maxFileBytes: Int64?, skippedFiles: Int, skippedBytes: Int64) {
            self.maxFileBytes = maxFileBytes
            self.skippedFiles = skippedFiles
            self.skippedBytes = skippedBytes
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            maxFileBytes = try c.decodeIfPresent(Int64.self, forKey: .maxFileBytes)
            skippedFiles = try c.decodeIfPresent(Int.self, forKey: .skippedFiles) ?? 0
            skippedBytes = try c.decodeIfPresent(Int64.self, forKey: .skippedBytes) ?? 0
        }

        static let unlimited = Limits(maxFileBytes: nil, skippedFiles: 0, skippedBytes: 0)
    }

    struct Encryption: Codable {
        var scheme: String
        var kdf: KDF
        var verifier: String

        struct KDF: Codable {
            var alg: String
            var mKib: Int?
            var t: Int?
            var p: Int?
            var iterations: Int?
            var salt: String

            enum CodingKeys: String, CodingKey {
                case alg, t, p, iterations, salt
                case mKib = "m_kib"
            }

            init(alg: String, mKib: Int?, t: Int?, p: Int?, iterations: Int?, salt: String) {
                self.alg = alg; self.mKib = mKib; self.t = t
                self.p = p; self.iterations = iterations; self.salt = salt
            }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                alg = try c.decode(String.self, forKey: .alg)
                salt = try c.decode(String.self, forKey: .salt)
                mKib = try c.decodeIfPresent(Int.self, forKey: .mKib)
                t = try c.decodeIfPresent(Int.self, forKey: .t)
                p = try c.decodeIfPresent(Int.self, forKey: .p)
                iterations = try c.decodeIfPresent(Int.self, forKey: .iterations)
            }
        }
    }
}

// MARK: - File index

/// One line of `files.index.jsonl` - the directory-tree index (§2).
struct BackupFileIndexEntry: Codable {
    /// Package-relative logical path, e.g. `chats/<sid>/offloads/out.zip`.
    var path: String
    /// Original byte size - recorded even for skipped entries so the restore UI can say how big the missing
    /// file was.
    var size: Int64
    /// nil for directories and for size-skipped tombstones.
    var sha256: String?
    var category: String
    /// Why the content is absent from the package.
    var skipped: String?
    var isDirectory: Bool?

    static func file(path: String, size: Int64, sha256: String, category: BackupCategory) -> Self {
        .init(path: path, size: size, sha256: sha256, category: category.rawValue,
              skipped: nil, isDirectory: nil)
    }

    /// A file the size cap excluded.
    static func sizeSkipped(path: String, size: Int64, category: BackupCategory) -> Self {
        .init(path: path, size: size, sha256: nil, category: category.rawValue,
              skipped: "size", isDirectory: nil)
    }

    /// [review S9] A file that lives in iCloud (or another FileProvider) and is
    /// not downloaded to this device, which the export could not materialise in
    /// time.
    ///
    /// This MUST be a tombstone rather than a normal entry. A placeholder reads
    /// back as `size == 0` with no error, so the previous code packaged it as a
    /// genuinely empty file — and since every empty file hashes to the same
    /// digest, an entire folder of undownloaded documents deduped down to one
    /// shared empty blob. Restoring then overwrote the user's real files with
    /// 0 bytes, and the report called it a success. Silent data loss, reported
    /// as done.
    ///
    /// `size` is the true logical size reported by the provider, so the restore
    /// UI can still say how big the missing file was.
    static func notDownloaded(path: String, size: Int64, category: BackupCategory) -> Self {
        .init(path: path, size: size, sha256: nil, category: category.rawValue,
              skipped: "not_downloaded", isDirectory: nil)
    }

    /// Empty directories would otherwise vanish, since nothing references them.
    static func directory(path: String, category: BackupCategory) -> Self {
        .init(path: path, size: 0, sha256: nil, category: category.rawValue,
              skipped: nil, isDirectory: true)
    }
}

/// One line of `blobs.index.jsonl` - content-addressed payload map (§2).
struct BackupBlobIndexEntry: Codable {
    var sha256: String
    var size: Int64
    /// First logical path this content was seen at.
    var path: String
    var sessionId: String?
    var mime: String?
}

// MARK: - JSONL records

/// Envelope for every `data/*.jsonl` line (§2.2 rule 3): `t` dispatches, `v` allows per-record
/// migration on the way in.
struct BackupRecordEnvelope<Payload: Codable>: Codable {
    var t: String
    var v: Int
    var d: Payload

    init(t: String, v: Int = 1, d: Payload) {
        self.t = t
        self.v = v
        self.d = d
    }
}

/// One user-authored thinking rule, as carried in `data/thinking_rules.jsonl`.
struct BackupSubAgentRecord: Codable {
    var id: String
    var name: String
    var subAgentDescription: String
    var instructions: String
    var modelGroupId: String?
    /// ThinkingLevel raw value, nil = not set.
    var thinkingLevelOverride: String?
    var sortOrder: Int
    var updatedAt: Date
}

struct BackupThinkingRuleRecord: Codable {
    var id: String
    var instanceId: String
    var sortOrder: Int
    var scopeKind: String
    var scopePattern: String?
    var wireFormatJson: String
    var echoField: String?
    var echoTiming: String?
    var label: String
    var createdAt: Date
    var updatedAt: Date
}

// MARK: - Errors

enum BackupError: LocalizedError {
    case stagingFailed(String)
    case writeFailed(String, underlying: Error?)
    case archiveFailed(Error?)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .stagingFailed(let m): return "Backup staging failed: \(m)"
        case .writeFailed(let m, let e):
            return "Backup write failed: \(m)" + (e.map { " (\($0.localizedDescription))" } ?? "")
        case .archiveFailed(let e):
            return "Backup archive failed" + (e.map { ": \($0.localizedDescription)" } ?? "")
        case .cancelled: return "Backup cancelled"
        }
    }
}
