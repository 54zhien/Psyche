import Foundation

enum BotWebhookStoreError: Error, Equatable, Sendable, LocalizedError {
    case invalidBotId
    case invalidName(String)
    case unreadable
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidBotId:
            return AppLocalized("The bot id isn't valid")
        case .invalidName(let reason):
            return reason
        case .unreadable:
            return AppLocalized("The Bot API webhook store could not be read; refusing to overwrite it")
        case .writeFailed(let reason):
            return AppLocalized("The Bot API webhook store could not be saved: \(reason)")
        }
    }
}

/// One Bot API webhook endpoint for a bot. The plaintext key is never stored:
/// only its SHA-256 hex hash is persisted, and the key is returned once at
/// creation or rotation.
struct BotWebhookEndpoint: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let botId: String
    var name: String
    var keyHash: String
    var enabled: Bool
    var policy: BotAPIFencePolicy
    let createdAt: Date
    var updatedAt: Date
    var keyCreatedAt: Date
    var lastCalledAt: Date?
    var callCount: Int

    var publicStatus: BotWebhookEndpointStatus {
        BotWebhookEndpointStatus(
            id: id,
            botId: botId,
            name: name,
            enabled: enabled,
            policy: policy,
            createdAt: createdAt,
            updatedAt: updatedAt,
            keyCreatedAt: keyCreatedAt,
            lastCalledAt: lastCalledAt,
            callCount: callCount
        )
    }
}

/// Safe-to-display endpoint snapshot; deliberately omits the key hash.
struct BotWebhookEndpointStatus: Codable, Equatable, Sendable {
    let id: String
    let botId: String
    let name: String
    let enabled: Bool
    let policy: BotAPIFencePolicy
    let createdAt: Date
    let updatedAt: Date
    let keyCreatedAt: Date
    let lastCalledAt: Date?
    let callCount: Int
}

enum BotWebhookAttemptOutcome: String, Codable, Equatable, Sendable {
    case accepted
    case rejected
    case ignored
    case duplicate
}

struct BotWebhookAttempt: Codable, Equatable, Sendable {
    let id: String
    let endpointId: String
    let botId: String
    let timestamp: Date
    let method: String
    let path: String
    let outcome: BotWebhookAttemptOutcome
    let status: Int
    let note: String?
}

private struct BotWebhookStoreFile: Codable {
    var version: Int
    var endpoints: [BotWebhookEndpoint]
    var attempts: [BotWebhookAttempt]
}

/// Foundation JSON-backed store for bot webhook endpoints and recent call
/// attempts. The directory is injectable for tests; the file is written
/// atomically with best-effort owner-only permissions. A corrupt file is
/// treated as read-only-unreadable so it is never silently overwritten.
final class BotWebhookStore: @unchecked Sendable {
    static let fileName = "bot-webhooks.json"
    static let attemptsLimit = 500

    let directory: URL
    let fileURL: URL

    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var endpoints: [BotWebhookEndpoint] = []
    private var attempts: [BotWebhookAttempt] = []
    private var loadFailure = false
    private var loadErrorMessage: String?

    init(
        directory: URL,
        fileName: String = BotWebhookStore.fileName,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent(fileName, isDirectory: false)
        self.now = now
        self.load()
    }

    // MARK: - Load / save

    private func load() {
        lock.lock()
        defer { lock.unlock() }
        loadLocked()
    }

    private func loadLocked() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            endpoints = []
            attempts = []
            loadFailure = false
            loadErrorMessage = nil
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            let file = try decoder.decode(BotWebhookStoreFile.self, from: data)
            endpoints = file.endpoints
            attempts = file.attempts
            loadFailure = false
            loadErrorMessage = nil
        } catch {
            endpoints = []
            attempts = []
            loadFailure = true
            loadErrorMessage = error.localizedDescription
        }
    }

    private func saveLocked() throws {
        guard !loadFailure else { throw BotWebhookStoreError.unreadable }
        let file = BotWebhookStoreFile(version: 1, endpoints: endpoints, attempts: attempts)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let data: Data
        do {
            data = try encoder.encode(file)
        } catch {
            throw BotWebhookStoreError.writeFailed(error.localizedDescription)
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            throw BotWebhookStoreError.writeFailed(error.localizedDescription)
        }
    }

    var isUnreadable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return loadFailure
    }

    var loadErrorDescription: String? {
        lock.lock()
        defer { lock.unlock() }
        return loadErrorMessage
    }

    // MARK: - Endpoints

    /// Creates an endpoint and returns its plaintext key once. Only the key
    /// hash is stored and written to disk.
    @discardableResult
    func createEndpoint(
        botId: String,
        name: String? = nil,
        policy: BotAPIFencePolicy = .botAPIDefault,
        enabled: Bool = true
    ) throws -> (endpoint: BotWebhookEndpoint, key: String) {
        guard BotAPIAuth.isValidBotIdentifier(botId) else {
            throw BotWebhookStoreError.invalidBotId
        }
        let resolvedName: String
        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 80 else {
                throw BotWebhookStoreError.invalidName(AppLocalized("The endpoint name must be 1 to 80 characters"))
            }
            resolvedName = trimmed
        } else {
            resolvedName = "Bot API"
        }

        let timestamp = now()
        let key = BotAPIAuth.generateKey()
        let endpoint = BotWebhookEndpoint(
            id: "bwe_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            botId: botId,
            name: resolvedName,
            keyHash: BotAPIAuth.hashKey(key),
            enabled: enabled,
            policy: policy,
            createdAt: timestamp,
            updatedAt: timestamp,
            keyCreatedAt: timestamp,
            lastCalledAt: nil,
            callCount: 0
        )

        lock.lock()
        defer { lock.unlock() }
        guard !loadFailure else { throw BotWebhookStoreError.unreadable }
        endpoints.append(endpoint)
        do {
            try saveLocked()
        } catch {
            endpoints.removeLast()
            throw error
        }
        return (endpoint, key)
    }

    @discardableResult
    func updateEndpoint(
        id: String,
        name: String? = nil,
        enabled: Bool? = nil,
        policy: BotAPIFencePolicy? = nil
    ) throws -> BotWebhookEndpoint? {
        let trimmedName: String?
        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 80 else {
                throw BotWebhookStoreError.invalidName(AppLocalized("The endpoint name must be 1 to 80 characters"))
            }
            trimmedName = trimmed
        } else {
            trimmedName = nil
        }

        lock.lock()
        defer { lock.unlock() }
        guard !loadFailure else { throw BotWebhookStoreError.unreadable }
        guard let index = endpoints.firstIndex(where: { $0.id == id }) else { return nil }
        let previous = endpoints[index]
        var updated = previous
        if let trimmedName { updated.name = trimmedName }
        if let enabled { updated.enabled = enabled }
        if let policy { updated.policy = policy }
        updated.updatedAt = now()
        endpoints[index] = updated
        do {
            try saveLocked()
        } catch {
            endpoints[index] = previous
            throw error
        }
        return updated
    }

    /// Generates a new key, replaces the stored hash, and returns the new
    /// plaintext key once. The previous key stops working immediately.
    @discardableResult
    func rotateKey(id: String) throws -> (endpoint: BotWebhookEndpoint, key: String)? {
        let timestamp = now()
        let key = BotAPIAuth.generateKey()
        let keyHash = BotAPIAuth.hashKey(key)

        lock.lock()
        defer { lock.unlock() }
        guard !loadFailure else { throw BotWebhookStoreError.unreadable }
        guard let index = endpoints.firstIndex(where: { $0.id == id }) else { return nil }
        let previous = endpoints[index]
        var updated = previous
        updated.keyHash = keyHash
        updated.keyCreatedAt = timestamp
        updated.updatedAt = timestamp
        endpoints[index] = updated
        do {
            try saveLocked()
        } catch {
            endpoints[index] = previous
            throw error
        }
        return (updated, key)
    }

    @discardableResult
    func deleteEndpoint(id: String) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !loadFailure else { throw BotWebhookStoreError.unreadable }
        guard let index = endpoints.firstIndex(where: { $0.id == id }) else { return false }
        let removed = endpoints.remove(at: index)
        do {
            try saveLocked()
        } catch {
            endpoints.insert(removed, at: min(index, endpoints.count))
            throw error
        }
        return true
    }

    @discardableResult
    func deleteEndpoints(forBot botId: String) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        guard !loadFailure else { throw BotWebhookStoreError.unreadable }
        let previous = endpoints
        endpoints.removeAll { $0.botId == botId }
        let removedCount = previous.count - endpoints.count
        guard removedCount > 0 else { return 0 }
        do {
            try saveLocked()
        } catch {
            endpoints = previous
            throw error
        }
        return removedCount
    }

    func endpoint(id: String) -> BotWebhookEndpoint? {
        lock.lock()
        defer { lock.unlock() }
        return endpoints.first(where: { $0.id == id })
    }

    func endpoint(forBot botId: String) -> BotWebhookEndpoint? {
        endpoints(forBot: botId).first
    }

    func endpoints(forBot botId: String) -> [BotWebhookEndpoint] {
        lock.lock()
        defer { lock.unlock() }
        return endpoints.filter { $0.botId == botId }
    }

    func listEndpoints(botId: String? = nil) -> [BotWebhookEndpoint] {
        lock.lock()
        defer { lock.unlock() }
        if let botId {
            return endpoints.filter { $0.botId == botId }
        }
        return endpoints
    }

    func publicStatus(endpointId: String) -> BotWebhookEndpointStatus? {
        endpoint(id: endpointId)?.publicStatus
    }

    // MARK: - Authentication / call accounting

    func authorize(
        endpointId: String,
        key: String?,
        timestamp: String? = nil,
        signature: String? = nil,
        body: Data = Data(),
        now currentDate: Date? = nil,
        tolerance: TimeInterval = BotAPIAuth.defaultTolerance,
        requiresSignature: Bool = false
    ) -> BotAPIAuthError? {
        guard let endpoint = endpoint(id: endpointId) else {
            return .invalidKey
        }
        let current = currentDate ?? now()
        return BotAPIAuth.authorize(
            key: key,
            storedHashHex: endpoint.keyHash,
            timestamp: timestamp,
            signature: signature,
            body: body,
            now: current.timeIntervalSince1970,
            tolerance: tolerance,
            requiresSignature: requiresSignature
        )
    }

    @discardableResult
    func recordCall(endpointId: String, at date: Date? = nil) throws -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !loadFailure else { throw BotWebhookStoreError.unreadable }
        guard let index = endpoints.firstIndex(where: { $0.id == endpointId }) else { return false }
        let timestamp = date ?? now()
        let previous = endpoints[index]
        endpoints[index].callCount += 1
        endpoints[index].lastCalledAt = timestamp
        do {
            try saveLocked()
        } catch {
            endpoints[index] = previous
            throw error
        }
        return true
    }

    @discardableResult
    func recordAttempt(
        endpointId: String,
        botId: String,
        method: String,
        path: String,
        outcome: BotWebhookAttemptOutcome,
        status: Int,
        note: String? = nil,
        at date: Date? = nil
    ) throws -> BotWebhookAttempt {
        lock.lock()
        defer { lock.unlock() }
        guard !loadFailure else { throw BotWebhookStoreError.unreadable }
        let attempt = BotWebhookAttempt(
            id: "bwa_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
            endpointId: endpointId,
            botId: botId,
            timestamp: date ?? now(),
            method: method,
            path: path,
            outcome: outcome,
            status: status,
            note: note
        )
        let previousAttempts = attempts
        attempts.append(attempt)
        if attempts.count > BotWebhookStore.attemptsLimit {
            attempts.removeFirst(attempts.count - BotWebhookStore.attemptsLimit)
        }
        do {
            try saveLocked()
        } catch {
            // Restore the pre-append list: the evicted oldest entry must come
            // back too, not just the newest one being dropped.
            attempts = previousAttempts
            throw error
        }
        return attempt
    }

    func listAttempts(botId: String? = nil, endpointId: String? = nil, limit: Int? = nil) -> [BotWebhookAttempt] {
        lock.lock()
        defer { lock.unlock() }
        var result = attempts
        if let botId {
            result = result.filter { $0.botId == botId }
        }
        if let endpointId {
            result = result.filter { $0.endpointId == endpointId }
        }
        if let limit, limit >= 0, result.count > limit {
            result = Array(result.suffix(limit))
        }
        return result
    }
}
