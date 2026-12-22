import Foundation

private let logger = AppLogger(category: "Backup")

/// Restores a `.psychebak` package (docs/backup-restore-design.md §8).
actor BackupImporter {

    struct Options {
        /// nil = every category present in the package.
        var categories: Set<BackupCategory>?
        /// Skip the integrity pass.
        var skipIntegrityCheck = false
        /// §8.2's "keep both" option for session id collisions.
        var duplicateSessionsInsteadOfMerging = false
        /// Required when the package declares `encryption`; ignored otherwise.
        var passphrase: String?
    }

    struct CategoryReport {
        var category: String
        var imported = 0
        var updated = 0
        var skipped = 0
        var unreadable = 0
        var filesWritten = 0
        var bytesWritten: Int64 = 0
        /// §3.4 tombstones found in the package: the export excluded these, so the restore surfaces them rather
        /// than pretending the files exist.
        var sizeSkippedInPackage = 0
        /// [review S9] Tombstones for files that were in iCloud and not on the exporting device.
        var notDownloadedInPackage = 0
        /// [review S7] Index entries whose content blob is MISSING from the package - the export was not a
        /// snapshot, so a file added between the index write and the blob copy can be referenced but absent.
        var missingBlobs = 0
        /// Providers whose Keychain credentials were written back (§5.4).
        var credentialsRestored = 0
        /// Credentials left alone because a local one already exists - an old backup must not clobber a key the
        /// user has since rotated.
        var credentialsKept = 0
        var failed: String?
    }

    struct Report {
        var backupId: String
        var createdAt: Date?
        var sourcePlatform: String?
        var categories: [CategoryReport] = []
        var integrityChecked = 0
        var integrityFailed: [String] = []
        var rolledBack: [String] = []
        var wasEncrypted = false
        var warnings: [String] = []
        var duration: TimeInterval = 0

        var totalImported: Int { categories.reduce(0) { $0 + $1.imported } }
        var totalUpdated: Int { categories.reduce(0) { $0 + $1.updated } }
        var totalSkipped: Int { categories.reduce(0) { $0 + $1.skipped } }
        var totalUnreadable: Int { categories.reduce(0) { $0 + $1.unreadable } }
    }

    enum ImportError: LocalizedError {
        case unreadablePackage(String)
        case missingManifest
        case incompatibleFormat(found: String, supported: String)
        case integrityFailed([String])
        case insufficientDiskSpace(needed: Int64, available: Int64)
        case sessionsRunning([String])
        case passphraseRequired

        var errorDescription: String? {
            switch self {
            case .unreadablePackage(let m): return "Cannot read backup package: \(m)"
            case .missingManifest: return "Package has no manifest.json"
            case .incompatibleFormat(let f, let s):
                return "This backup was written in format \(f); this app supports \(s). Please update the app."
            case .integrityFailed(let paths):
                return "Integrity check failed for \(paths.count) file(s): \(paths.prefix(3).joined(separator: ", "))"
            case .insufficientDiskSpace(let need, let have):
                return "Not enough free space: needs ~\(need / 1_000_000)MB, \(have / 1_000_000)MB available"
            case .sessionsRunning(let ids):
                return "\(ids.count) session(s) are currently running. Stop them before restoring."
            case .passphraseRequired:
                return "This backup is encrypted. Enter its passphrase to restore."
            }
        }
    }

    private let fm = FileManager.default

    // MARK: - Entry point

    /// [review I3] Serialised process-wide.
    func `import`(from packageURL: URL,
                  options: Options = Options(),
                  progress: (@Sendable (String) -> Void)? = nil) async throws -> Report {
        try await BackupActivityLock.shared.withLock(.restore) {
            try await importBody(from: packageURL, options: options, progress: progress)
        }
    }

    private func importBody(from packageURL: URL,
                            options: Options,
                            progress: (@Sendable (String) -> Void)?) async throws -> Report {
        let started = Date()

        progress?(AppLocalized("Opening package…"))
        let work = fm.temporaryDirectory
            .appendingPathComponent("psychebak-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        let root = try unpack(packageURL, to: work)

        progress?(AppLocalized("Reading manifest…"))
        let manifest = try readManifest(at: root)
        try checkFormat(manifest)

        var report = Report(backupId: manifest.backupId,
                            createdAt: manifest.createdAt,
                            sourcePlatform: manifest.app.platform)

        if !options.skipIntegrityCheck {
            progress?(AppLocalized("Verifying integrity…"))
            let (checked, failed) = verifyIntegrity(manifest: manifest, root: root)
            report.integrityChecked = checked
            report.integrityFailed = failed
            guard failed.isEmpty else { throw ImportError.integrityFailed(failed) }
        }

        if let encryption = manifest.encryption {
            progress?(AppLocalized("Decrypting…"))
            guard encryption.scheme == BackupCrypto.scheme else {
                throw BackupCrypto.CryptoError.unsupportedScheme(encryption.scheme)
            }
            guard let passphrase = options.passphrase, !passphrase.isEmpty else {
                throw ImportError.passphraseRequired
            }
            let keys = try BackupCrypto.deriveKeys(passphrase: passphrase, kdf: encryption.kdf)
            guard BackupCrypto.verifierMatches(encryption.verifier, keys: keys) else {
                throw BackupCrypto.CryptoError.wrongPassphrase
            }
            let sidecarURL = root.appendingPathComponent("manifest.mac")
            if let expected = try? String(contentsOf: sidecarURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !expected.isEmpty,
               let raw = try? Data(contentsOf: root.appendingPathComponent("manifest.json")) {
                try BackupCrypto.verifyManifestMAC(rawBytes: raw, expected: expected,
                                                   key: keys.macKey)
            } else {
                try BackupCrypto.verifyManifestMAC(manifest, key: keys.macKey)
            }
            try decryptStagedMembers(in: root, keys: keys)
            report.wasEncrypted = true
        }

        if manifest.encryption == nil, hasEncryptedMembers(in: root) {
            throw ImportError.unreadablePackage(
                "This package contains encrypted content but its manifest declares none — it may have been modified.")
        }

        progress?(AppLocalized("Preparing…"))
        try preflight(manifest: manifest, options: options)

        let wanted = options.categories
            ?? Set(manifest.categories.keys.compactMap(BackupCategory.init(rawValue:)))

        let fileIndex = readFileIndex(at: root)

        let runId = UUID().uuidString.prefix(8).lowercased()
        let staging = BackupRestoreJournal.stagingRoot(runId: String(runId))
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        BackupRestoreJournal.begin(backupId: manifest.backupId,
                                   categories: orderedCategories(wanted).map(\.rawValue))
        defer { BackupRestoreJournal.finish(runId: String(runId)) }

        for category in orderedCategories(wanted) {
            progress?(String(format: AppLocalized("Restoring %@…"), category.localizedName))
            var snapshot: BackupRollbackSnapshot?
            do {
                snapshot = try snapshotForRollback(category: category, staging: staging)
                var cat = try await importCategory(category, root: root, fileIndex: fileIndex,
                                                   options: options)
                cat.sizeSkippedInPackage = fileIndex
                    .filter { $0.category == category.rawValue && $0.skipped == "size" }.count
                cat.notDownloadedInPackage = fileIndex
                    .filter { $0.category == category.rawValue && $0.skipped == "not_downloaded" }.count
                report.categories.append(cat)
            } catch {
                logger.error("[Restore] category \(category.rawValue) failed: \(error.localizedDescription)")
                var cat = CategoryReport(category: category.rawValue)
                cat.failed = error.localizedDescription
                report.categories.append(cat)
                if let snapshot, (try? rollback(snapshot)) != nil {
                    report.rolledBack.append(category.rawValue)
                }
                continue
            }
        }

        progress?(AppLocalized("Reloading stores…"))
        await reloadStores(for: wanted)

        report.duration = Date().timeIntervalSince(started)
        logger.info("[Restore] done id=\(manifest.backupId) imported=\(report.totalImported) updated=\(report.totalUpdated) skipped=\(report.totalSkipped)")
        return report
    }

    /// Read a package's manifest without importing - powers the "show the user what's in here before they
    /// commit" step of §8.1.
    func inspect(packageURL: URL) throws -> BackupManifest {
        let work = fm.temporaryDirectory
            .appendingPathComponent("psychebak-peek-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: work) }
        let root = try unpack(packageURL, to: work)
        return try readManifest(at: root)
    }

    // MARK: - Package opening

    /// Expand the ZIP.
    private func unpack(_ packageURL: URL, to work: URL) throws -> URL {
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let dest = work.appendingPathComponent("unpacked", isDirectory: true)

        do {
            try BackupZipExtractor.extract(packageURL, to: dest)
        } catch {
            throw ImportError.unreadablePackage(error.localizedDescription)
        }

        let children = (try? fm.contentsOfDirectory(at: dest, includingPropertiesForKeys: [.isDirectoryKey]))
            ?? []
        if children.count == 1,
           (try? children[0].resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
           fm.fileExists(atPath: children[0].appendingPathComponent("manifest.json").path) {
            return children[0]
        }
        return dest
    }

    /// Decrypt every `.enc` member in place, restoring its original name, so the rest of the importer works
    /// on plaintext exactly as it does for an unencrypted package (§5.3).
    private func decryptStagedMembers(in root: URL, keys: BackupCrypto.Keys) throws {
        var members: [URL] = []
        if let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) {
            for case let url as URL in e where url.pathExtension == "enc" {
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                else { continue }
                members.append(url)
            }
        }
        for url in members {
            let rel = String(url.path.dropFirst(root.path.count + 1))
            let plain = url.deletingPathExtension()
            let isSecrets = plain.lastPathComponent == "secrets.json"
            try BackupCrypto.decryptFile(at: url, to: plain,
                                         key: isSecrets ? keys.secretsKey : keys.dataKey,
                                         path: rel)
            try fm.removeItem(at: url)
        }
        logger.info("[Restore] decrypted \(members.count) member(s)")
    }

    /// True when any `.enc` member is present on disk.
    private func hasEncryptedMembers(in root: URL) -> Bool {
        guard let e = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        else { return false }
        for case let url as URL in e where url.pathExtension == "enc" {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                return true
            }
        }
        return false
    }

    private func readManifest(at root: URL) throws -> BackupManifest {
        let url = root.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: url) else { throw ImportError.missingManifest }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(BackupManifest.self, from: data)
        } catch {
            throw ImportError.unreadablePackage("manifest.json is not valid: \(error.localizedDescription)")
        }
    }

    /// §2.2 rule 1 - major version mismatch is a hard refusal.
    private func checkFormat(_ manifest: BackupManifest) throws {
        guard Self.isFormatSupported(manifest.format) else {
            throw ImportError.incompatibleFormat(found: manifest.format,
                                                 supported: BackupFormat.current)
        }
    }

    /// The pure decision behind `checkFormat`, factored out so it can be tested directly (the actor method
    /// needs a whole package to reach).
    static func isFormatSupported(_ format: String) -> Bool {
        func parse(_ s: String) -> (prefix: String, major: Int)? {
            let parts = s.split(separator: "/", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let majorText = parts[1].split(separator: ".").first.map(String.init) ?? ""
            guard let major = Int(majorText) else { return nil }
            return (String(parts[0]), major)
        }
        guard let found = parse(format), let supported = parse(BackupFormat.current),
              found.prefix == supported.prefix, found.major == supported.major else {
            return false
        }
        return true
    }

    // MARK: - Integrity (§8.1)

    /// Streaming SHA-256 of every packaged file against `manifest.integrity`.
    private func verifyIntegrity(manifest: BackupManifest, root: URL) -> (Int, [String]) {
        var checked = 0
        var failed: [String] = []
        for (rel, expected) in manifest.integrity {
            let url = root.appendingPathComponent(rel)
            guard fm.fileExists(atPath: url.path) else {
                failed.append(rel)
                continue
            }
            guard let actual = try? BackupBlobStore.sha256OfFile(at: url) else {
                failed.append(rel)
                continue
            }
            checked += 1
            if actual != expected { failed.append(rel) }
        }
        return (checked, failed)
    }

    // MARK: - Preflight (§8.1)

    private func preflight(manifest: BackupManifest, options: Options) throws {
        let needed = Int64(Double(manifest.categories.values.reduce(0) { $0 + $1.bytes }) * 1.2)
        if needed > 0 {
            let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let free = (try? docs.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage ?? Int64.max
            if free < needed {
                throw ImportError.insufficientDiskSpace(needed: needed, available: free)
            }
        }
    }

    private func orderedCategories(_ wanted: Set<BackupCategory>) -> [BackupCategory] {
        let order: [BackupCategory] = [.bots, .chats, .sharedFiles, .skills, .memory,
                                       .providers, .environmentVariables,
                                       .mcpServers, .voiceCorrections]
        return order.filter { wanted.contains($0) }
    }
}
