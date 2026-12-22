import Foundation

private let logger = AppLogger(category: "Rclone")

/// User-configured rclone remotes (SMB / WebDAV / S3 / …) usable as backup destinations.
@MainActor
enum RcloneRemoteStore {

    /// A configured remote, minus its secret.
    struct Remote: Codable, Identifiable, Equatable, Sendable {
        var id: String { name }
        /// rclone remote name - also the Keychain account key.
        var name: String
        /// rclone backend type: "smb", "webdav", "s3", "sftp", ….
        var backend: String
        /// Non-secret backend parameters (host, url, user, share, region…).
        var params: [String: String]
        /// Directory inside the remote that backups are written to.
        var path: String
        var createdAt: Date
        /// Whether new backups are delivered here.
        var enabled: Bool = true

        /// Accept a self-signed / untrusted TLS certificate for this server.
        var allowInsecureTLS: Bool = false

        /// Bumped whenever the connection changes, to defeat rclone's Fs cache (see `fsSpec`).
        var revision: Int = 0

        /// The name this remote is registered under inside rclone.
        var configName: String { revision == 0 ? name : "\(name)__r\(revision)" }

        /// Join `name` under this remote's backup directory.
        func join(_ name: String) -> String {
            if RcloneBackendCatalog.usesAbsolutePaths(backend) {
                if path == "/" { return "/\(name)" }
                let base = path.hasSuffix("/") ? String(path.dropLast()) : path
                return base.isEmpty ? name : "\(base)/\(name)"
            }
            let base = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return base.isEmpty ? name : "\(base)/\(name)"
        }

        enum CodingKeys: String, CodingKey {
            case name, backend, params, path, createdAt, enabled, allowInsecureTLS, revision
        }

        init(name: String, backend: String, params: [String: String],
             path: String, createdAt: Date, enabled: Bool = true,
             allowInsecureTLS: Bool = false) {
            self.name = name; self.backend = backend; self.params = params
            self.path = path; self.createdAt = createdAt; self.enabled = enabled
            self.allowInsecureTLS = allowInsecureTLS
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            backend = try c.decode(String.self, forKey: .backend)
            params = try c.decodeIfPresent([String: String].self, forKey: .params) ?? [:]
            path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
            createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
            enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
            allowInsecureTLS = try c.decodeIfPresent(Bool.self, forKey: .allowInsecureTLS) ?? false
            revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        }
    }

    private static let defaultsKey = "backup.rclone.remotes"

    static var remotes: [Remote] {
        get {
            guard let data = UserDefaults.standard.data(forKey: defaultsKey),
                  let list = try? JSONDecoder().decode([Remote].self, from: data)
            else { return [] }
            return list
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: defaultsKey)
        }
    }

    static func remote(named name: String) -> Remote? {
        remotes.first { $0.name == name }
    }

    // MARK: - Secrets

    private static let keychainService = "com.psyche.app.rclone"

    private static func storeSecret(_ secret: String, for name: String) {
        let account = name
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        guard !secret.isEmpty else { return }
        query[kSecValueData as String] = Data(secret.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        if status != errSecSuccess {
            logger.error("[Rclone] keychain write failed for '\(name)': \(status)")
        }
    }

    private static func loadSecret(for name: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: name,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// DEBUG only: a short, non-reversible fingerprint of the stored secret, so a test can tell "the
    /// password changed" from "the write silently failed" without ever printing the credential.
    static func debugSecretFingerprint(for name: String) -> String {
        guard let s = loadSecret(for: name) else { return "none" }
        var h: UInt64 = 5381
        for b in s.utf8 { h = (h &* 33) &+ UInt64(b) }
        return String(h % 100000)
    }

    private static func deleteSecret(for name: String) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: name,
        ] as CFDictionary)
    }

    // MARK: - Registration

    enum StoreError: LocalizedError {
        case nameTaken(String)
        case invalidName

        var errorDescription: String? {
            switch self {
            case .nameTaken(let n): return "A destination named “\(n)” already exists."
            case .invalidName: return "Choose a name using letters, numbers, - or _."
            }
        }
    }

    /// Add a remote. `secret` goes to the Keychain; everything else to defaults.
    static func add(name: String, backend: String, params: [String: String],
                    secret: String?, path: String,
                    allowInsecureTLS: Bool = false) throws {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: CharacterSet.alphanumerics.union(
                  CharacterSet(charactersIn: "-_")).inverted) == nil
        else { throw StoreError.invalidName }
        guard remote(named: trimmed) == nil else { throw StoreError.nameTaken(trimmed) }

        if let secret, !secret.isEmpty { storeSecret(secret, for: trimmed) }
        remotes.append(Remote(name: trimmed, backend: backend, params: params,
                              path: path, createdAt: Date(),
                              allowInsecureTLS: allowInsecureTLS))
        logger.info("[Rclone] remote added: \(trimmed) (\(backend))")
    }

    /// Remove a remote and its credential.
    static func remove(name: String) {
        remotes.removeAll { $0.name == name }
        deleteSecret(for: name)
        logger.info("[Rclone] remote removed: \(name)")
    }

    // MARK: - Handing config to rclone

    /// Which parameter carries the secret, per backend.
    private nonisolated static func secretNeedsObscuring(_ backend: String) -> Bool {
        switch backend {
        case "s3": return false
        default: return true
        }
    }

    /// `nonisolated`: pure mapping, see `secretNeedsObscuring`.
    private nonisolated static func secretKey(for backend: String) -> String {
        switch backend {
        case "s3": return "secret_access_key"
        case "sftp", "smb", "webdav", "ftp": return "pass"
        default: return "pass"
        }
    }

    /// One remote plus the secret read for it, ready to hand to a background thread.
    private struct PreparedRemote: Sendable {
        let remote: Remote
        let secret: String?
    }

    /// Push every configured remote into rclone's in-memory config.
    static func syncToRclone() {
        let prepared = prepareForSync()
        Task.detached(priority: .utility) {
            applySyncToRclone(prepared)
        }
    }

    /// Same work, but the caller waits for it.
    static func syncToRcloneAndWait() async {
        let prepared = prepareForSync()
        await Task.detached(priority: .utility) {
            applySyncToRclone(prepared)
        }.value
    }

    /// Main-actor half: snapshot the remotes and their secrets.
    private static func prepareForSync() -> [PreparedRemote] {
        remotes.map { PreparedRemote(remote: $0, secret: loadSecret(for: $0.name)) }
    }

    /// Off-main half: every blocking rclone RPC lives here.
    private nonisolated static func applySyncToRclone(_ prepared: [PreparedRemote]) {
        let configPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("rclone-ephemeral.conf").path
        _ = try? RcloneBridge.rpc("config/setpath", ["path": configPath])

        RcloneBridge.setInsecureTLS(prepared.contains { $0.remote.allowInsecureTLS })

        for entry in prepared {
            let r = entry.remote
            var params: [String: Any] = r.params
            params["type"] = r.backend

            if r.backend == "ftp", r.allowInsecureTLS {
                params["no_check_certificate"] = "true"
            }
            if r.backend == "smb",
               (r.params["user"] ?? "").trimmingCharacters(in: .whitespaces).isEmpty {
                params["user"] = ""
            }

            if r.backend == "smb" {
                params.removeValue(forKey: "share")
            }

            if r.backend != "s3",
               (params["pass"] as? String)?.isEmpty ?? true,
               entry.secret?.isEmpty ?? true {
                if let blank = try? RcloneBridge.rpc("core/obscure", ["clear": ""]),
                   let value = blank["obscured"] as? String {
                    params["pass"] = value
                }
            }
            if let secret = entry.secret, !secret.isEmpty {
                if secretNeedsObscuring(r.backend),
                   let obscured = try? RcloneBridge.rpc("core/obscure", ["clear": secret]),
                   let value = obscured["obscured"] as? String {
                    params[secretKey(for: r.backend)] = value
                } else {
                    params[secretKey(for: r.backend)] = secret
                }
            }
            do {
                _ = try RcloneBridge.rpc("config/create", [
                    "name": r.configName,
                    "type": r.backend,
                    "parameters": params,
                    "opt": ["nonInteractive": true],
                ])
            } catch {
                logger.error("[Rclone] config/create failed for '\(r.name)': \(error.localizedDescription)")
            }
        }
        logger.info("[Rclone] synced \(prepared.count) remote(s) into rclone config")
    }

    /// Remotes that new backups should actually be delivered to.
    static var enabledRemotes: [Remote] { remotes.filter(\.enabled) }

    /// Flip a remote on or off without touching its config or credential.
    @discardableResult
    static func update(name: String, newName: String? = nil,
                       newPath: String? = nil,
                       newParams: [String: String]? = nil,
                       newSecret: String? = nil) throws -> Remote? {
        var all = remotes
        guard let i = all.firstIndex(where: { $0.name == name }) else { return nil }

        if let newName {
            let trimmed = newName.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty,
                  trimmed.rangeOfCharacter(from: CharacterSet.alphanumerics.union(
                      CharacterSet(charactersIn: "-_")).inverted) == nil
            else { throw StoreError.invalidName }
            if trimmed != name {
                guard remote(named: trimmed) == nil else { throw StoreError.nameTaken(trimmed) }
                if let secret = loadSecret(for: name) {
                    storeSecret(secret, for: trimmed)
                    deleteSecret(for: name)
                }
                all[i].name = trimmed
            }
        }
        if let newPath {
            if RcloneBackendCatalog.usesAbsolutePaths(all[i].backend) {
                let trimmed = newPath.trimmingCharacters(in: .whitespaces)
                all[i].path = trimmed.count > 1 && trimmed.hasSuffix("/")
                    ? String(trimmed.dropLast())
                    : trimmed
            } else {
                all[i].path = newPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            }
        }
        if let newParams {
            for (k, v) in newParams {
                let trimmed = v.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { all[i].params.removeValue(forKey: k) }
                else { all[i].params[k] = trimmed }
            }
        }
        if newParams != nil || newSecret != nil {
            all[i].revision += 1
        }
        if let newSecret {
            if newSecret.isEmpty { deleteSecret(for: all[i].name) }
            else { storeSecret(newSecret, for: all[i].name) }
        }
        remotes = all
        syncToRclone()
        logger.info("[Rclone] remote updated: \(name) -> \(all[i].name):/\(all[i].path)")
        return all[i]
    }

    static func setEnabled(_ name: String, _ on: Bool) {
        var all = remotes
        guard let i = all.firstIndex(where: { $0.name == name }) else { return }
        all[i].enabled = on
        remotes = all
        logger.info("[Rclone] remote '\(name)' \(on ? "enabled" : "disabled")")
    }

    /// `remote:` as rclone expects it.
    nonisolated static func fsSpec(for r: Remote) -> String { "\(r.configName):" }
}
