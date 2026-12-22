import XCTest
@testable import Psyche

/// Regression coverage for the EXC_BREAKPOINT (SIGTRAP) crash reported 2026-08-14 21:26 on iOS 27
/// ("github triggered action").
final class ISHContinuationResumeRaceTests: XCTestCase {

    /// Verbatim copy of the guard installed in `ISHExecutionCoordinator.execute`.
    private final class ResumeClaim: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false
        func claim() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if resumed { return false }
            resumed = true
            return true
        }
    }

    /// The core invariant: under heavy multi-threaded contention exactly ONE caller is allowed to resume.
    func testExactlyOneClaimWinsUnderHeavyContention() {
        for round in 0..<500 {
            let claim = ResumeClaim()
            let winners = ManagedAtomicCounter()
            DispatchQueue.concurrentPerform(iterations: 8) { _ in
                if claim.claim() { winners.increment() }
            }
            XCTAssertEqual(winners.value, 1, "round \(round): expected exactly one winner")
        }
    }

    /// The four production call sites do not arrive simultaneously - completion and timeout typically land
    /// microseconds apart on DIFFERENT queues.
    func testClaimIsExclusiveAcrossDistinctQueues() {
        for _ in 0..<200 {
            let claim = ResumeClaim()
            let winners = ManagedAtomicCounter()
            let group = DispatchGroup()

            group.enter()
            DispatchQueue.main.async { if claim.claim() { winners.increment() }; group.leave() }
            group.enter()
            DispatchQueue.global(qos: .utility).async { if claim.claim() { winners.increment() }; group.leave() }
            group.enter()
            DispatchQueue.main.async { if claim.claim() { winners.increment() }; group.leave() }
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async { if claim.claim() { winners.increment() }; group.leave() }

            let done = expectation(description: "all racers finished")
            group.notify(queue: .global()) { done.fulfill() }
            wait(for: [done], timeout: 5)

            XCTAssertEqual(winners.value, 1, "exactly one queue may win the resume")
        }
    }

    /// A losing claimant must return false rather than throwing or blocking, so the production `guard
    /// claimResume() else { return }` simply falls through.
    func testClaimIsIdempotentAndPermanent() {
        let claim = ResumeClaim()
        XCTAssertTrue(claim.claim(), "first caller wins")
        XCTAssertFalse(claim.claim(), "same caller must not win twice")
        XCTAssertFalse(claim.claim(), "still refused on further attempts")
    }

    /// Minimal thread-safe counter - XCTest has no built-in, and using a bare `var` here would make the
    /// test itself racy and its failures meaningless.
    private final class ManagedAtomicCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }
}
