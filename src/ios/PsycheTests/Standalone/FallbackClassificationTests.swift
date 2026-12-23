import Foundation

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}
// MARK: - Ported: LLMError (Providers/LLMError.swift)

struct Underlying: Error { let text: String }

enum LLMError: LocalizedError {
    case invalidAPIKey(detail: String = "")
    case networkError(underlying: Error)
    case providerError(message: String)
    case transientError(message: String, statusCode: Int? = nil)
    case decodingError(underlying: Error)
    case rateLimited
    case cancelled
    case unknown(underlying: Error?)

    var errorDescription: String? {
        switch self {
        case .invalidAPIKey(let detail): return detail.isEmpty ? "Invalid API key" : "Invalid API key: \(detail)"
        case .networkError(let error): return "Network error: \(error.localizedDescription)"
        case .providerError(let message): return "Provider error: \(message)"
        case .transientError(let message, _): return "Service temporarily unavailable: \(message)"
        case .decodingError(let error): return "Decoding error: \(error.localizedDescription)"
        case .rateLimited: return "Rate limited — please try again later"
        case .cancelled: return "Request was cancelled"
        case .unknown(let error): return "Unknown error: \(error?.localizedDescription ?? "no details")"
        }
    }
    var isRetryable: Bool {
        switch self {
        case .networkError, .transientError: return true
        case .invalidAPIKey, .providerError, .decodingError, .rateLimited, .cancelled, .unknown: return false
        }
    }
    var httpStatusCode: Int? {
        if case .transientError(_, let code) = self { return code }
        return nil
    }
}

// MARK: - Ported: OpenAIProvider.mapHTTPError (OpenAIProvider.swift:2203-2220)

func mapHTTPError(statusCode: Int, body: String) -> LLMError {
    if statusCode == 401 || statusCode == 403 { return .invalidAPIKey(detail: "HTTP \(statusCode): \(String(body.prefix(200)))") }
    if statusCode == 429 { return .rateLimited }
    let transientStatusCodes: Set<Int> = [500, 502, 503, 504, 529]
    if transientStatusCodes.contains(statusCode) {
        return .transientError(message: "HTTP \(statusCode): \(body.prefix(200))", statusCode: statusCode)
    }
    if let data = body.data(using: .utf8),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let error = json["error"] as? [String: Any],
       let message = error["message"] as? String {
        return .providerError(message: "[\(statusCode)] \(message)")
    }
    return .providerError(message: "HTTP \(statusCode): \(body.prefix(500))")
}

do {
    let e = mapHTTPError(statusCode: 503, body: "{\"error\":{\"message\":\"no_available_workers\"}}")
    check("503 maps to a transient carrying its status", e.httpStatusCode == 503)
    check("…still retryable on the same model first", e.isRetryable)
    let statusless = LLMError.transientError(message: "Server returned an empty response after 5030 tokens")
    check("a body mentioning 5030 is not a status", statusless.httpStatusCode == nil)
    check("a network error is retryable", LLMError.networkError(underlying: Underlying(text: "offline")).isRetryable)
    for code in [400, 401, 403, 429] {
        check("HTTP \(code) does not retry", !mapHTTPError(statusCode: code, body: "bad").isRetryable)
    }
}
print("\n[3] An upstream 400's text reaches the final error message")
do {
    let body = "{\"error\":{\"message\":\"The `reasoning_text` in the thinking mode must be passed back to the API.\"}}"
    let e = mapHTTPError(statusCode: 400, body: body)
    check("400 with a JSON error is a providerError carrying the message",
          e.errorDescription == "Provider error: [400] The `reasoning_text` in the thinking mode must be passed back to the API.")
}

func source(_ rel: String) -> String {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
let errSrc = source("Providers/LLMError.swift")
let fb = source("Agent/Chat/AIChatViewModel+Fallback.swift")
let oai = source("Providers/OpenAI/OpenAIProvider.swift")
check("transientError carries statusCode structurally", errSrc.contains("case transientError(message: String, statusCode: Int? = nil)"))
check("the same provider is retried only on retryable errors", fb.contains("catch let error as LLMError where error.isRetryable"))
check("HTTP status is forwarded", oai.contains("statusCode: statusCode"))
print("\n\(failures == 0 ? "✅ ALL PASSED" : "❌ \(failures) FAILURE(S)")")
exit(failures == 0 ? 0 : 1)
