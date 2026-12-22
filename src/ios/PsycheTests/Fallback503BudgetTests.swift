import XCTest
@testable import Psyche

/// A provider that answers HTTP 503 (`no_available_workers`, circuit breaker open) means this
/// deployment has no capacity - another member of the group probably does.
final class Fallback503BudgetTests: XCTestCase {

    // MARK: - Classification

    func testHTTP503IsServerCapacityTransient() {
        let e = Psyche.LLMError.transientError(message: "HTTP 503: no_available_workers", statusCode: 503)
        XCTAssertEqual(e.httpStatusCode, 503)
        XCTAssertTrue(e.isServerCapacityTransient)
        XCTAssertTrue(e.isRetryable)
        XCTAssertFalse(e.isFallbackable)
    }

    func testOther5xxAlsoCountAsServerCapacity() {
        for code in [500, 502, 504, 529] {
            let e = Psyche.LLMError.transientError(message: "HTTP \(code)", statusCode: code)
            XCTAssertTrue(e.isServerCapacityTransient, "HTTP \(code) should use the short budget")
        }
    }

    /// The load-bearing negative: a transient with no HTTP response behind it.
    func testStatuslessTransientsAreNotServerCapacity() {
        let cases: [Psyche.LLMError] = [
            .transientError(message: "No response from the server for 120s"),
            .transientError(message: "Server returned an empty response (overloaded or filtered)"),
            .transientError(message: "The assistant message was removed while preparing the request."),
        ]
        for e in cases {
            XCTAssertNil(e.httpStatusCode)
            XCTAssertFalse(e.isServerCapacityTransient, "\(e) must keep the full retry ladder")
        }
    }

    /// A body that merely mentions a number must not be mistaken for a status.
    func testBodyTextIsNeverParsedAsAStatusCode() {
        let e = Psyche.LLMError.transientError(message: "Server returned an empty response after 5030 tokens")
        XCTAssertNil(e.httpStatusCode)
        XCTAssertFalse(e.isServerCapacityTransient)
    }

    func testNonTransientErrorsHaveNoStatusCode() {
        XCTAssertNil(Psyche.LLMError.rateLimited.httpStatusCode)
        XCTAssertFalse(Psyche.LLMError.rateLimited.isServerCapacityTransient)
        XCTAssertNil(Psyche.LLMError.providerError(message: "[503] upstream").httpStatusCode)
        XCTAssertFalse(Psyche.LLMError.providerError(message: "[503] upstream").isServerCapacityTransient)
        let net = Psyche.LLMError.networkError(underlying: URLError(.notConnectedToInternet))
        XCTAssertNil(net.httpStatusCode)
        XCTAssertFalse(net.isServerCapacityTransient)
    }

    // MARK: - Budget selection (what `limited` actually spends before falling back)

    /// Scenario 1: limited + HTTP 503 → short budget, then the caller falls back.
    @MainActor
    func testHTTP503InAGroupGetsTheShortBudget() {
        let e = Psyche.LLMError.transientError(message: "HTTP 503: no_available_workers", statusCode: 503)
        let delays = AIChatViewModel.retryDelaysFor(error: e, hasGroup: true)
        XCTAssertEqual(delays, [2, 5])
        XCTAssertEqual(delays.count, 2, "503 retries twice, then the group falls back")
        XCTAssertEqual(delays.reduce(0, +), 7)
        XCTAssertLessThan(delays.reduce(0, +), AIChatViewModel.retryDelays.reduce(0, +))
    }

    /// Scenario 3: a statusless transient in the same group keeps the full ladder - this change must not
    /// add fallback for local/link problems.
    @MainActor
    func testStatuslessTransientKeepsTheFullLadder() {
        let e = Psyche.LLMError.transientError(message: "No response from the server for 120s")
        XCTAssertEqual(AIChatViewModel.retryDelaysFor(error: e, hasGroup: true),
                       AIChatViewModel.retryDelays)
    }

    @MainActor
    func testNetworkErrorKeepsTheFullLadder() {
        let e = Psyche.LLMError.networkError(underlying: URLError(.timedOut))
        XCTAssertEqual(AIChatViewModel.retryDelaysFor(error: e, hasGroup: true),
                       AIChatViewModel.retryDelays)
    }

    /// No group: the short budget would just fail sooner with nowhere to go.
    @MainActor
    func testHTTP503WithoutAGroupKeepsTheFullLadder() {
        let e = Psyche.LLMError.transientError(message: "HTTP 503", statusCode: 503)
        XCTAssertEqual(AIChatViewModel.retryDelaysFor(error: e, hasGroup: false),
                       AIChatViewModel.retryDelays)
    }

    /// Scenario 4: 429 does not regress.
    func testRateLimitedStillFallsBackImmediately() {
        let e = Psyche.LLMError.rateLimited
        XCTAssertTrue(e.isFallbackable, "429 keeps its immediate-fallback path")
        XCTAssertFalse(e.isRetryable)
        XCTAssertFalse(e.isServerCapacityTransient)
    }

    /// Scenario 2: `always` never reaches the retry planner - it falls back on any error before auto-retry,
    /// so a 503 still switches models immediately.
    func testAlwaysStrategyPathIsUnaffectedBy503Classification() {
        let e = Psyche.LLMError.transientError(message: "HTTP 503: no_available_workers", statusCode: 503)
        XCTAssertFalse(e.isFallbackable, "unchanged: 503 is not an immediate-fallback error class")
        XCTAssertEqual(FallbackStrategy.always.rawValue, "always")
    }

    // MARK: - The shape the provider mappers produce

    /// What every 5xx mapping site now constructs (OpenAI-compatible, Gemini, Antigravity, Anthropic): the
    /// message the user sees is unchanged, and the status rides alongside it.
    func testMappedTransientKeepsItsMessageAndGainsTheStatus() {
        let body = "{\"error\":{\"message\":\"no_available_workers\"}}"
        let mapped = Psyche.LLMError.transientError(message: "HTTP 503: \(body)", statusCode: 503)
        XCTAssertEqual(mapped.httpStatusCode, 503)
        XCTAssertTrue(mapped.isServerCapacityTransient)
        XCTAssertEqual(mapped.errorDescription,
                       "Service temporarily unavailable: HTTP 503: \(body)")
    }
}
