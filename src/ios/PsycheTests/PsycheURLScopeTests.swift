import XCTest
@testable import Psyche

/// Scope rules shared by the UI resolver and the `psyche://` scheme handler.
final class PsycheURLScopeTests: XCTestCase {

    private let sessionRoot = URL(fileURLWithPath: "/tmp/psyche-base/SESSION-A", isDirectory: true)

    func testOwnSessionFileIsContained() {
        XCTAssertTrue(PsycheURLScope.isContained(
            path: sessionRoot.path + "/attachments/a.png", in: sessionRoot.path))
    }

    func testOtherSessionFileIsRejected() {
        XCTAssertFalse(PsycheURLScope.isContained(
            path: "/tmp/psyche-base/SESSION-B/attachments/a.png", in: sessionRoot.path))
    }

    func testSiblingPrefixIsRejected() {
        XCTAssertFalse(PsycheURLScope.isContained(
            path: sessionRoot.path + "-evil/a.png", in: sessionRoot.path))
    }

    func testDotDotTraversalIsRejected() {
        XCTAssertFalse(PsycheURLScope.isContained(
            path: sessionRoot.path + "/../SESSION-B/attachments/a.png", in: sessionRoot.path))
        XCTAssertFalse(PsycheURLScope.isContained(
            path: sessionRoot.path + "/../../etc/passwd", in: sessionRoot.path))
    }

    func testHostSegmentMustBeASingleComponent() {
        XCTAssertTrue(PsycheURLScope.isSafeHostSegment("attachments"))
        XCTAssertFalse(PsycheURLScope.isSafeHostSegment(""))
        XCTAssertFalse(PsycheURLScope.isSafeHostSegment("."))
        XCTAssertFalse(PsycheURLScope.isSafeHostSegment(".."))
        XCTAssertFalse(PsycheURLScope.isSafeHostSegment("a/b"))
    }

    func testCandidateRejectsEscapingSubPath() {
        XCTAssertNil(PsycheURLScope.candidate(
            host: "attachments", subPath: "../SESSION-B/x", under: sessionRoot))
        XCTAssertNotNil(PsycheURLScope.candidate(
            host: "attachments", subPath: "ok.png", under: sessionRoot))
    }

    func testSessionIdDerivedFromFilePath() {
        XCTAssertEqual(
            PsycheURLScope.sessionId(containing: URL(fileURLWithPath: "/tmp/psyche-base/SESSION-A/workspace/x.html"),
                                   under: URL(fileURLWithPath: "/tmp/psyche-base", isDirectory: true)),
            "SESSION-A")
        XCTAssertNil(
            PsycheURLScope.sessionId(containing: URL(fileURLWithPath: "/tmp/elsewhere/x.html"),
                                   under: URL(fileURLWithPath: "/tmp/psyche-base", isDirectory: true)))
    }

    // MARK: - [T-psycheurl-symlink-scope] Symlinks

    private func makeSessions() throws -> (base: URL, a: URL, b: URL, fm: FileManager) {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("psyche-scope-\(UUID().uuidString)", isDirectory: true)
        let a = base.appendingPathComponent("SESSION-A", isDirectory: true)
        let b = base.appendingPathComponent("SESSION-B", isDirectory: true)
        for root in [a, b] {
            try fm.createDirectory(at: root.appendingPathComponent("files", isDirectory: true),
                                   withIntermediateDirectories: true)
            try "x".write(to: root.appendingPathComponent("files/secret.txt"),
                          atomically: true, encoding: .utf8)
        }
        return (base, a, b, fm)
    }

    private func tearDownSessions(_ base: URL, _ fm: FileManager) {
        try? fm.removeItem(at: base)
    }

    func testSymlinkInsideSameSessionIsContained() throws {
        let (base, a, _, fm) = try makeSessions()
        defer { tearDownSessions(base, fm) }
        let nested = a.appendingPathComponent("files/nested", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        try "x".write(to: nested.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
        let link = a.appendingPathComponent("files/self", isDirectory: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: nested)

        XCTAssertNotNil(PsycheURLScope.containedResolved(
            link.appendingPathComponent("x.txt"), in: a))
    }

    func testSymlinkToAnotherSessionIsRejected() throws {
        let (base, a, b, fm) = try makeSessions()
        defer { tearDownSessions(base, fm) }
        let link = a.appendingPathComponent("files/link", isDirectory: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: b.appendingPathComponent("files"))

        XCTAssertNil(PsycheURLScope.containedResolved(
            link.appendingPathComponent("secret.txt"), in: a))
        XCTAssertNil(PsycheURLScope.firstExisting(
            host: "files", subPaths: ["link/secret.txt"], under: a))
    }

    func testFirstExistingReturnsResolvedURL() throws {
        let (base, a, _, fm) = try makeSessions()
        defer { tearDownSessions(base, fm) }
        let real = a.appendingPathComponent("real", isDirectory: true)
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try "x".write(to: real.appendingPathComponent("pic.png"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: a.appendingPathComponent("attachments", isDirectory: true),
                                  withDestinationURL: real)

        let found = PsycheURLScope.firstExisting(host: "attachments", subPaths: ["pic.png"], under: a)
        XCTAssertEqual(found?.resolvingSymlinksInPath().path,
                       real.appendingPathComponent("pic.png").resolvingSymlinksInPath().path)
    }

    func testSessionIdFollowsSymlinkToRealOwner() throws {
        let (base, a, b, fm) = try makeSessions()
        defer { tearDownSessions(base, fm) }
        let link = a.appendingPathComponent("files/link", isDirectory: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: b.appendingPathComponent("files"))

        XCTAssertEqual(
            PsycheURLScope.sessionId(containing: link.appendingPathComponent("secret.txt"), under: base),
            "SESSION-B")
    }
}
