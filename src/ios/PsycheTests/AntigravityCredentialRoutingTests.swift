import XCTest
@testable import Psyche

/// `computeHasAnyCredential` and `isAuthenticated` now share `AntigravityTokenStorage.isUsable`.
final class AntigravityCredentialRoutingTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testUnexpiredTokenIsUsable() {
        XCTAssertTrue(AntigravityTokenStorage.isUsable(
            accessToken: "access",
            refreshToken: nil,
            expireDate: now.addingTimeInterval(3600),
            now: now))
    }

    func testNoRecordedExpiryIsUsable() {
        XCTAssertTrue(AntigravityTokenStorage.isUsable(
            accessToken: "access", refreshToken: nil, expireDate: nil, now: now))
    }

    func testExpiredButRefreshableIsUsable() {
        XCTAssertTrue(AntigravityTokenStorage.isUsable(
            accessToken: "access",
            refreshToken: "refresh",
            expireDate: now.addingTimeInterval(-3600),
            now: now))
    }

    func testExpiredWithoutRefreshIsUnusable() {
        XCTAssertFalse(AntigravityTokenStorage.isUsable(
            accessToken: "access",
            refreshToken: nil,
            expireDate: now.addingTimeInterval(-3600),
            now: now))
    }

    func testMissingOrEmptyAccessTokenIsUnusable() {
        XCTAssertFalse(AntigravityTokenStorage.isUsable(
            accessToken: nil, refreshToken: "refresh", expireDate: nil, now: now))
        XCTAssertFalse(AntigravityTokenStorage.isUsable(
            accessToken: "", refreshToken: "refresh", expireDate: nil, now: now))
    }

    func testStorageUsesTheSameRule() {
        let expiredNoRefresh = AntigravityTokenStorage(
            accessToken: "access",
            refreshToken: nil,
            expireDate: now.addingTimeInterval(-1),
            lastRefresh: nil)
        XCTAssertFalse(expiredNoRefresh.isUsable)
    }
}
