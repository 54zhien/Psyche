import Foundation
import CryptoKit

enum BotAPIAuthError: Error, Equatable, Sendable, LocalizedError {
    case missingKey
    case invalidKey
    case invalidTimestamp
    case timestampOutOfRange
    case missingSignature
    case invalidSignature

    var errorDescription: String? {
        switch self {
        case .missingKey, .invalidKey:
            return "Invalid key"
        case .invalidTimestamp, .timestampOutOfRange, .missingSignature, .invalidSignature:
            return "Invalid request signature"
        }
    }
}

/// Bot API key generation, hashing and request authentication.
///
/// Keys look like `bak_<base64url(32 random bytes)>` and are shown once.
/// Only the SHA-256 hex hash is stored. Requests authenticate with
/// `Authorization: Bearer <key>`; optional HMAC-SHA256 request signing uses
/// `X-Bot-Timestamp` and `X-Bot-Signature: sha256=<hex>` over
/// `"<timestamp>\n<body>"`, with a default 300 second tolerance.
enum BotAPIAuth {
    static let keyPrefix = "bak_"
    static let keyByteCount = 32
    static let keyHashCharacters = 64
    static let timestampHeader = "X-Bot-Timestamp"
    static let signatureHeader = "X-Bot-Signature"
    static let signaturePrefix = "sha256="
    static let defaultTolerance: TimeInterval = 300

    // MARK: - Keys

    static func generateKey() -> String {
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: keyByteCount)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0...255, using: &generator)
        }
        return keyPrefix + base64URLEncode(Data(bytes))
    }

    static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func hashKey(_ key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }

    static func isValidKeyHash(_ hash: String) -> Bool {
        let characters = Array(hash)
        guard characters.count == keyHashCharacters else { return false }
        return characters.allSatisfy { character in
            (character >= "0" && character <= "9")
                || (character >= "a" && character <= "f")
                || (character >= "A" && character <= "F")
        }
    }

    static func keyMatches(_ key: String, storedHashHex: String) -> Bool {
        guard !key.isEmpty else { return false }
        let hash = storedHashHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isValidKeyHash(hash) else { return false }
        return constantTimeEquals(hashKey(key), hash)
    }

    static func isValidBotIdentifier(_ value: String) -> Bool {
        let scalars = value.unicodeScalars
        guard !scalars.isEmpty, scalars.count <= 128 else { return false }
        return scalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122)
                || scalar.value == 95
                || scalar.value == 45
        }
    }

    // MARK: - Headers

    static func header(named name: String, in headers: [String: String]) -> String? {
        if let exact = headers[name] { return exact }
        let lowered = name.lowercased()
        for (key, value) in headers where key.lowercased() == lowered {
            return value
        }
        return nil
    }

    static func bearerToken(from authorization: String?) -> String? {
        guard let authorization else { return nil }
        let parts = authorization
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let token = String(parts[1])
        return token.isEmpty ? nil : token
    }

    static func bearerToken(from headers: [String: String]) -> String? {
        bearerToken(from: header(named: "Authorization", in: headers))
    }

    // MARK: - Timestamps and signatures

    static func parseTimestamp(_ raw: String) -> TimeInterval? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let seconds = Double(trimmed), seconds.isFinite {
            return seconds
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: trimmed) {
            return date.timeIntervalSince1970
        }
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: trimmed) {
            return date.timeIntervalSince1970
        }
        return nil
    }

    static func verifyTimestamp(
        _ raw: String,
        now: TimeInterval,
        tolerance: TimeInterval = defaultTolerance
    ) -> BotAPIAuthError? {
        guard let timestamp = parseTimestamp(raw) else { return .invalidTimestamp }
        if abs(now - timestamp) > tolerance { return .timestampOutOfRange }
        return nil
    }

    static func signaturePayload(timestamp: String, body: Data) -> Data {
        var payload = Data("\(timestamp)\n".utf8)
        payload.append(body)
        return payload
    }

    static func signature(key: String, timestamp: String, body: Data) -> String {
        let symmetricKey = SymmetricKey(data: Data(key.utf8))
        let code = HMAC<SHA256>.authenticationCode(
            for: signaturePayload(timestamp: timestamp, body: body),
            using: symmetricKey
        )
        return signaturePrefix + code.map { String(format: "%02x", $0) }.joined()
    }

    static func normalizeSignature(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let hex: String
        if trimmed.lowercased().hasPrefix(signaturePrefix) {
            hex = String(trimmed.dropFirst(signaturePrefix.count)).lowercased()
        } else {
            hex = trimmed.lowercased()
        }
        guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        return hex
    }

    static func verifySignature(
        key: String,
        timestamp: String,
        body: Data,
        signature supplied: String
    ) -> Bool {
        guard let normalized = normalizeSignature(supplied) else { return false }
        let expected = signature(key: key, timestamp: timestamp, body: body)
        let expectedHex = String(expected.dropFirst(signaturePrefix.count))
        return constantTimeEquals(expectedHex, normalized)
    }

    // MARK: - Authorization

    /// Returns `nil` when the request is authorized.
    ///
    /// Bearer key checking always applies. Timestamp/signature checking is
    /// optional unless `requiresSignature` is true; supplying either header
    /// opts into it, and both must then be valid.
    static func authorize(
        key: String?,
        storedHashHex: String,
        timestamp: String? = nil,
        signature suppliedSignature: String? = nil,
        body: Data = Data(),
        now: TimeInterval = Date().timeIntervalSince1970,
        tolerance: TimeInterval = defaultTolerance,
        requiresSignature: Bool = false
    ) -> BotAPIAuthError? {
        guard let key, !key.isEmpty else { return .missingKey }
        guard keyMatches(key, storedHashHex: storedHashHex) else { return .invalidKey }

        let trimCharacters = CharacterSet.whitespacesAndNewlines
        let hasTimestamp = timestamp.map { !$0.trimmingCharacters(in: trimCharacters).isEmpty } ?? false
        let hasSignature = suppliedSignature.map { !$0.trimmingCharacters(in: trimCharacters).isEmpty } ?? false

        if requiresSignature || hasTimestamp || hasSignature {
            guard hasTimestamp, let timestamp else { return .invalidTimestamp }
            let stamp = timestamp.trimmingCharacters(in: trimCharacters)
            if let error = verifyTimestamp(stamp, now: now, tolerance: tolerance) {
                return error
            }
            guard hasSignature, let suppliedSignature else { return .missingSignature }
            guard verifySignature(key: key, timestamp: stamp, body: body, signature: suppliedSignature) else {
                return .invalidSignature
            }
        }
        return nil
    }
}

// MARK: - Fence policy

enum BotAPIFenceDecision: Equatable, Sendable {
    case allowed
    case denied(reason: String)

    var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }

    var reason: String? {
        if case .denied(let reason) = self { return reason }
        return nil
    }
}

/// Allow-only policy fence. Every list starts empty, so a fresh policy denies
/// all methods, paths, tools and parts until explicitly allowed.
struct BotAPIFencePolicy: Codable, Equatable, Sendable {
    var allowedMethods: [String]
    var allowedPaths: [String]
    var allowedTools: [String]
    var allowedParts: [String]

    init(
        allowedMethods: [String] = [],
        allowedPaths: [String] = [],
        allowedTools: [String] = [],
        allowedParts: [String] = []
    ) {
        self.allowedMethods = allowedMethods
        self.allowedPaths = allowedPaths
        self.allowedTools = allowedTools
        self.allowedParts = allowedParts
    }

    /// Explicitly allows nothing.
    static let denyAll = BotAPIFencePolicy()

    /// Policy used for bot webhook API endpoints: only the message send/poll
    /// and status endpoints, and only the `hooks` tool plus the bot API parts.
    static let botAPIDefault = BotAPIFencePolicy(
        allowedMethods: ["POST", "GET"],
        allowedPaths: [
            "/hooks/api/bots/*/messages",
            "/hooks/api/bots/*/status",
            "/hooks/api/bots/*/approvals"
        ],
        allowedTools: ["hooks"],
        allowedParts: ["memory", "webhook", "coordination"]
    )

    func allows(method: String, path: String) -> Bool {
        let normalizedMethod = BotAPIFence.normalizedMethod(method)
        guard allowedMethods.contains(where: { BotAPIFence.normalizedMethod($0) == normalizedMethod }) else {
            return false
        }
        let normalizedPath = BotAPIFence.normalizedPath(path)
        return allowedPaths.contains(where: { BotAPIFence.pathMatches(pattern: $0, path: normalizedPath) })
    }

    func allows(tool name: String) -> Bool {
        let normalized = BotAPIFence.normalizedTool(name)
        return allowedTools.contains(where: { BotAPIFence.normalizedTool($0) == normalized })
    }

    func allows(part: String) -> Bool {
        let normalized = BotAPIFence.normalizedTool(part)
        return allowedParts.contains(where: { BotAPIFence.normalizedTool($0) == normalized })
    }

    func evaluate(method: String, path: String) -> BotAPIFenceDecision {
        allows(method: method, path: path) ? .allowed : .denied(reason: BotAPIFence.methodPathRefusal)
    }

    func evaluate(tool name: String) -> BotAPIFenceDecision {
        allows(tool: name) ? .allowed : .denied(reason: BotAPIFence.refusal)
    }

    func evaluate(part: String) -> BotAPIFenceDecision {
        allows(part: part) ? .allowed : .denied(reason: BotAPIFence.refusal)
    }
}

/// Constants and checks matching upstream `bot-api-fence.ts`: only the Bot API
/// webhook routes and the `hooks` tool are allowed by default; the internal
/// tool-result and engine-hook routes are never reachable through the Bot API.
enum BotAPIFence {
    static let refusal = "This call came in through the Bot API, so it can only answer from what this bot already knows."
    static let engineRefusal = "This thread came in through the Bot API, and this bot's AI can't work in it. Start a new conversation."
    static let methodPathRefusal = "This bot API endpoint does not allow this request."

    static let allowedTools = ["hooks"]
    static let botAPITools = ["hooks"]
    static let botAPIParts = ["memory", "webhook", "coordination"]

    static let alwaysAllowedRoutes: [(method: String, path: String)] = [
        (method: "GET", path: "/api/internal/tool-result"),
        (method: "POST", path: "/api/internal/tool-result"),
        (method: "POST", path: "/api/internal/hook")
    ]

    static func normalizedMethod(_ method: String) -> String {
        method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    static func normalizedTool(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func normalizedPath(_ path: String) -> String {
        let withoutQuery = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map(String.init) ?? path
        var normalized = withoutQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalized.hasPrefix("/") {
            normalized = "/" + normalized
        }
        while normalized.count > 1 && normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        return normalized
    }

    /// Segment-aware path matching: `*` matches one segment, `**` matches zero
    /// or more trailing segments.
    static func pathMatches(pattern: String, path: String) -> Bool {
        let patternSegments = normalizedPath(pattern)
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        let pathSegments = normalizedPath(path)
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        if patternSegments.isEmpty { return pathSegments.isEmpty }
        let patternCount = patternSegments.count
        let pathCount = pathSegments.count
        var dp = Array(
            repeating: Array(repeating: false, count: pathCount + 1),
            count: patternCount + 1
        )
        dp[0][0] = true
        for patternIndex in 1...patternCount {
            let segment = patternSegments[patternIndex - 1]
            if segment == "**" {
                dp[patternIndex][0] = dp[patternIndex - 1][0]
            }
            guard pathCount > 0 else { continue }
            for pathIndex in 1...pathCount {
                if segment == "**" {
                    dp[patternIndex][pathIndex] = dp[patternIndex - 1][pathIndex] || dp[patternIndex][pathIndex - 1]
                } else if segment == "*" || segment == pathSegments[pathIndex - 1] {
                    dp[patternIndex][pathIndex] = dp[patternIndex - 1][pathIndex - 1]
                }
            }
        }
        return dp[patternCount][pathCount]
    }

    /// True when the route is not one of the routes the Bot API may call at
    /// all (the upstream allow-only list).
    static func routeRefused(method: String, path: String) -> Bool {
        let normalizedMethodValue = normalizedMethod(method)
        let normalizedPathValue = normalizedPath(path)
        return !alwaysAllowedRoutes.contains { route in
            route.method == normalizedMethodValue && route.path == normalizedPathValue
        }
    }

    static func isToolAllowed(_ name: String) -> Bool {
        let normalized = normalizedTool(name)
        return allowedTools.contains(normalized)
    }

    static func toolCallDecision(
        toolName: String,
        part: String? = nil,
        policy: BotAPIFencePolicy = .botAPIDefault
    ) -> BotAPIFenceDecision {
        guard policy.allows(tool: toolName) else {
            return .denied(reason: refusal)
        }
        if let part, !part.isEmpty, !policy.allows(part: part) {
            return .denied(reason: refusal)
        }
        return .allowed
    }
}

// MARK: - Payload parsing

struct BotAPIImageInput: Equatable, Sendable {
    let mimeType: String
    let base64: String

    var data: Data? {
        Data(base64Encoded: base64)
    }

    var byteCount: Int {
        data?.count ?? 0
    }
}

struct BotAPIMessageInput: Equatable, Sendable {
    let message: String
    let image: BotAPIImageInput?
    let thread: String?
    let waitMilliseconds: Int

    init(
        message: String,
        image: BotAPIImageInput? = nil,
        thread: String? = nil,
        waitMilliseconds: Int = BotAPIPayloadParser.defaultWaitMilliseconds
    ) {
        self.message = message
        self.image = image
        self.thread = thread
        self.waitMilliseconds = waitMilliseconds
    }
}

enum BotAPIPayloadError: Error, Equatable, Sendable, LocalizedError {
    case invalidJSON
    case invalidSchema(String)
    case messageTooLong
    case invalidImageMime
    case invalidImageData
    case imageTooLarge
    case invalidThreadId
    case invalidWait

    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "The body isn't valid JSON"
        case .invalidSchema(let detail):
            return "The body isn't valid: \(detail)"
        case .messageTooLong:
            return "The message is too long (20,000 characters max)"
        case .invalidImageMime:
            return "The image must be JPEG or PNG"
        case .invalidImageData:
            return "The image data isn't valid base64"
        case .imageTooLarge:
            return "The image is too large (5 MB max)"
        case .invalidThreadId:
            return "The thread id isn't valid"
        case .invalidWait:
            return "The wait must be between 0 and 300 seconds"
        }
    }
}

/// Parser for `POST /hooks/api/bots/<id>/messages` JSON bodies.
enum BotAPIPayloadParser {
    static let maxMessageCharacters = 20_000
    static let maxImageBytes = 5 * 1024 * 1024
    static let maxWaitSeconds: Double = 300
    static let defaultWaitMilliseconds = 50_000
    static let maxWaitMilliseconds = 300_000

    private struct RawPayload: Decodable {
        let message: String?
        let thread: String?
        let wait: Double?
        let image: RawImage?
    }

    private struct RawImage: Decodable {
        let mimeType: String?
        let mime_type: String?
        let data: String?
    }

    static func parse(_ data: Data) -> Result<BotAPIMessageInput, BotAPIPayloadError> {
        guard !data.isEmpty else { return .failure(.invalidJSON) }
        guard let object = try? JSONSerialization.jsonObject(with: data),
              object is [String: Any] else {
            return .failure(.invalidJSON)
        }
        let raw: RawPayload
        do {
            raw = try JSONDecoder().decode(RawPayload.self, from: data)
        } catch {
            return .failure(.invalidSchema("the payload has a field of the wrong type"))
        }

        guard let message = raw.message else {
            return .failure(.invalidSchema("message is required"))
        }
        guard !message.isEmpty else {
            return .failure(.invalidSchema("message must not be empty"))
        }
        guard message.utf16.count <= maxMessageCharacters else {
            return .failure(.messageTooLong)
        }

        var threadId: String?
        if let thread = raw.thread {
            let trimmed = thread.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isValidThreadId(trimmed) else {
                return .failure(.invalidThreadId)
            }
            threadId = trimmed
        }

        var waitMilliseconds = defaultWaitMilliseconds
        if let wait = raw.wait {
            guard wait.isFinite, wait >= 0, wait <= maxWaitSeconds else {
                return .failure(.invalidWait)
            }
            waitMilliseconds = Int((wait * 1000).rounded())
        }

        var image: BotAPIImageInput?
        if let rawImage = raw.image {
            let suppliedMime = rawImage.mimeType ?? rawImage.mime_type
            guard let mime = suppliedMime?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  mime == "image/jpeg" || mime == "image/png" else {
                return .failure(.invalidImageMime)
            }
            guard let encoded = rawImage.data else {
                return .failure(.invalidImageData)
            }
            let trimmed = encoded.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  trimmed.count % 4 == 0,
                  trimmed.range(of: "^[A-Za-z0-9+/]+={0,2}$", options: .regularExpression) != nil,
                  let decoded = Data(base64Encoded: trimmed) else {
                return .failure(.invalidImageData)
            }
            guard decoded.count <= maxImageBytes else {
                return .failure(.imageTooLarge)
            }
            image = BotAPIImageInput(mimeType: mime, base64: trimmed)
        }

        return .success(
            BotAPIMessageInput(
                message: message,
                image: image,
                thread: threadId,
                waitMilliseconds: waitMilliseconds
            )
        )
    }

    static func parse(_ json: String) -> Result<BotAPIMessageInput, BotAPIPayloadError> {
        parse(Data(json.utf8))
    }

    static func isValidThreadId(_ value: String) -> Bool {
        BotAPIAuth.isValidBotIdentifier(value)
    }
}
