//
//  BotAPIHTTP.swift
//  Psyche - minimal HTTP/1.1 wire layer for the Bot API host (Agent/Bots)
//
//  Pure Foundation: incremental request parsing + response serialization.
//  Kept separate from NWListener (BotAPIHost) so both can be checked on a
//  Mac with `swiftc` without a Network.framework listener and without the
//  rest of the app. Every response is `Connection: close` with an explicit
//  Content-Length; no keep-alive, no chunked bodies, no pipelining.
//

import Foundation

enum BotHTTPLimits {
    /// Largest accepted header block (request line + headers + CRLFCRLF).
    static let maxHeaderBytes = 32 * 1024
    /// Largest accepted single request line.
    static let maxRequestLineBytes = 4 * 1024
    /// Largest number of header fields accepted.
    static let maxHeaderCount = 64
    /// Largest accepted request body (matches the router's image/text caps
    /// with headroom; rejects oversized bodies before buffering them).
    static let maxBodyBytes = 1024 * 1024
    /// How long a connection may take to deliver a complete request.
    static let readTimeout: TimeInterval = 15
    /// How long a response write may take before the socket is closed.
    static let writeTimeout: TimeInterval = 15
}

/// A parsed inbound HTTP request. `target` keeps the raw request-target
/// (path + optional query) so `BotAPIRequest` can split it itself.
struct BotHTTPInboundRequest: Equatable, Sendable {
    let method: String
    let target: String
    /// Header names are lowercased; duplicate non-Content-Length fields are
    /// joined with ", " (HTTP list semantics).
    let headers: [String: String]
    let body: Data
}

enum BotHTTPParseOutcome: Equatable, Sendable {
    case incomplete
    case complete(BotHTTPInboundRequest)
    case failure(status: Int, message: String)
}

private struct BotHTTPFailure: Sendable {
    let status: Int
    let message: String
}

private struct BotHTTPHead: Sendable {
    let method: String
    let target: String
    let headers: [String: String]
    let bodyLength: Int
}

/// Incremental HTTP/1.1 request parser. Feed every received chunk to
/// `append(_:)` and call `nextOutcome()` after each chunk; it buffers until
/// the header terminator arrives and then until Content-Length bytes arrived.
struct BotHTTPRequestParser: Sendable {
    private(set) var buffer = Data()

    private var parsedHead: BotHTTPHead?
    private var bodyStartOffset: Int?
    private var terminalFailure: BotHTTPFailure?
    private var completed = false

    private let maxHeaderBytes: Int
    private let maxBodyBytes: Int
    private let maxHeaderCount: Int
    private let maxRequestLineBytes: Int

    init(
        maxHeaderBytes: Int = BotHTTPLimits.maxHeaderBytes,
        maxBodyBytes: Int = BotHTTPLimits.maxBodyBytes,
        maxHeaderCount: Int = BotHTTPLimits.maxHeaderCount,
        maxRequestLineBytes: Int = BotHTTPLimits.maxRequestLineBytes
    ) {
        self.maxHeaderBytes = maxHeaderBytes
        self.maxBodyBytes = maxBodyBytes
        self.maxHeaderCount = maxHeaderCount
        self.maxRequestLineBytes = maxRequestLineBytes
    }

    mutating func append(_ data: Data) {
        guard terminalFailure == nil, !completed, !data.isEmpty else { return }
        buffer.append(data)
    }

    mutating func nextOutcome() -> BotHTTPParseOutcome {
        if let terminalFailure {
            return .failure(status: terminalFailure.status, message: terminalFailure.message)
        }
        if completed {
            // Defensive: the host stops after the first `.complete`; a second
            // call means the caller ignored it.
            return .failure(status: 400, message: "Bad request")
        }

        if parsedHead != nil {
            return finishBodyIfPossible()
        }

        let delimiter = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let range = buffer.range(of: delimiter) else {
            if buffer.count > maxHeaderBytes {
                return fail(status: 431, message: "Request headers too large")
            }
            return .incomplete
        }

        let headerData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
        if headerData.count > maxHeaderBytes {
            return fail(status: 431, message: "Request headers too large")
        }
        guard let text = String(data: headerData, encoding: .utf8) else {
            return fail(status: 400, message: "Bad request")
        }
        if let failure = parseHead(text) {
            return fail(status: failure.status, message: failure.message)
        }
        bodyStartOffset = (range.upperBound - buffer.startIndex)
        return finishBodyIfPossible()
    }

    // MARK: - Parsing

    private mutating func parseHead(_ text: String) -> BotHTTPFailure? {
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            return BotHTTPFailure(status: 400, message: "Bad request")
        }
        if requestLine.utf8.count > maxRequestLineBytes {
            return BotHTTPFailure(status: 414, message: "Request target too long")
        }
        let parts = requestLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3 else {
            return BotHTTPFailure(status: 400, message: "Bad request")
        }
        let method = String(parts[0])
        let target = String(parts[1])
        let version = String(parts[2])

        guard !method.isEmpty, method.count <= 16,
              method.unicodeScalars.allSatisfy({ $0.value >= 65 && $0.value <= 90 }) else {
            return BotHTTPFailure(status: 400, message: "Bad request")
        }
        guard target.hasPrefix("/"), target.utf8.count <= maxRequestLineBytes else {
            return BotHTTPFailure(status: 400, message: "Bad request")
        }
        guard !target.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return BotHTTPFailure(status: 400, message: "Bad request")
        }
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else {
            return BotHTTPFailure(status: 400, message: "Unsupported HTTP version")
        }

        let headerLines = lines.dropFirst()
        guard headerLines.count <= maxHeaderCount else {
            return BotHTTPFailure(status: 431, message: "Too many headers")
        }

        var headers: [String: String] = [:]
        for line in headerLines {
            if line.isEmpty { continue }
            guard let colon = line.firstIndex(of: ":") else {
                return BotHTTPFailure(status: 400, message: "Bad request")
            }
            let rawName = line[..<colon].trimmingCharacters(in: .whitespaces)
            let rawValue = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !rawName.isEmpty,
                  rawName.unicodeScalars.allSatisfy({ Self.tokenCharacters.contains($0) }) else {
                return BotHTTPFailure(status: 400, message: "Bad request")
            }
            guard !rawValue.unicodeScalars.contains(where: { ($0.value < 0x20 && $0.value != 0x09) || $0.value == 0x7F }) else {
                return BotHTTPFailure(status: 400, message: "Bad request")
            }
            let name = rawName.lowercased()
            if name == "transfer-encoding" {
                // No chunked bodies: only Content-Length framing is accepted.
                return BotHTTPFailure(status: 400, message: "Transfer-Encoding is not supported")
            }
            if let existing = headers[name] {
                if name == "content-length" {
                    guard existing == rawValue else {
                        return BotHTTPFailure(status: 400, message: "Bad request")
                    }
                } else {
                    headers[name] = existing + ", " + rawValue
                }
            } else {
                headers[name] = rawValue
            }
        }

        let bodyLength: Int
        if let rawLength = headers["content-length"] {
            guard !rawLength.isEmpty,
                  rawLength.unicodeScalars.allSatisfy({ $0.value >= 48 && $0.value <= 57 }) else {
                return BotHTTPFailure(status: 400, message: "Bad request")
            }
            if rawLength.count > 9 {
                return BotHTTPFailure(status: 413, message: "Request body too large")
            }
            guard let parsed = Int(rawLength) else {
                return BotHTTPFailure(status: 400, message: "Bad request")
            }
            guard parsed <= maxBodyBytes else {
                return BotHTTPFailure(status: 413, message: "Request body too large")
            }
            bodyLength = parsed
        } else {
            bodyLength = 0
        }

        parsedHead = BotHTTPHead(method: method, target: target, headers: headers, bodyLength: bodyLength)
        return nil
    }

    private mutating func finishBodyIfPossible() -> BotHTTPParseOutcome {
        guard let head = parsedHead, let bodyStart = bodyStartOffset else {
            return fail(status: 400, message: "Bad request")
        }
        let available = buffer.count - bodyStart
        guard available >= head.bodyLength else {
            if buffer.count > maxBodyBytes + maxHeaderBytes + 4 {
                return fail(status: 413, message: "Request body too large")
            }
            return .incomplete
        }
        var body = Data()
        if head.bodyLength > 0 {
            let start = buffer.startIndex + bodyStart
            let end = start + head.bodyLength
            body = buffer.subdata(in: start..<end)
        }
        completed = true
        return .complete(BotHTTPInboundRequest(
            method: head.method,
            target: head.target,
            headers: head.headers,
            body: body
        ))
    }

    private mutating func fail(status: Int, message: String) -> BotHTTPParseOutcome {
        let failure = BotHTTPFailure(status: status, message: message)
        terminalFailure = failure
        return .failure(status: status, message: message)
    }

    private static let tokenCharacters: CharacterSet = {
        var set = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~")
        set.formUnion(CharacterSet(charactersIn: "0123456789"))
        set.formUnion(CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz"))
        set.formUnion(CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ"))
        return set
    }()
}

/// Serializes a status/headers/body triple as an HTTP/1.1 response that
/// always carries `Content-Length` and `Connection: close`.
enum BotHTTPResponseSerializer {
    static func reasonPhrase(for status: Int) -> String {
        switch status {
        case 100: return "Continue"
        case 200: return "OK"
        case 202: return "Accepted"
        case 204: return "No Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 413: return "Payload Too Large"
        case 414: return "URI Too Long"
        case 415: return "Unsupported Media Type"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 502: return "Bad Gateway"
        case 503: return "Service Unavailable"
        default: return "Response"
        }
    }

    static func serialize(status: Int, headers: [String: String], body: Data) -> Data {
        var lines: [String] = []
        lines.append("HTTP/1.1 \(status) \(reasonPhrase(for: status))")

        var hasContentType = false
        for name in headers.keys.sorted(by: { $0.lowercased() < $1.lowercased() }) {
            let lowered = name.lowercased()
            if lowered == "content-length" || lowered == "connection" || lowered == "transfer-encoding" {
                continue
            }
            let safeName = name
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
            guard !safeName.isEmpty else { continue }
            let safeValue = (headers[name] ?? "")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            if lowered == "content-type" { hasContentType = true }
            lines.append("\(safeName): \(safeValue)")
        }
        if !hasContentType {
            lines.append("Content-Type: application/json; charset=utf-8")
        }
        lines.append("Content-Length: \(body.count)")
        lines.append("Connection: close")

        var output = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        output.append(body)
        return output
    }

    /// Serializes a JSON error object (`{"error": message}`) shaped like the
    /// router's own error payloads. Used for transport-level failures that
    /// never reach `BotAPIRouter`.
    static func errorResponse(status: Int, message: String) -> Data {
        let object: [String: Any] = ["error": message]
        let body: Data
        if JSONSerialization.isValidJSONObject(object),
           let encoded = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) {
            body = encoded
        } else {
            body = Data("{\"error\":\"Bad request\"}".utf8)
        }
        return serialize(
            status: status,
            headers: ["Content-Type": "application/json; charset=utf-8"],
            body: body
        )
    }
}
