#!/usr/bin/env swift
// [T-msglist-layout-cache-race] MessageListLayout's caches are read from
// UIKit's async-render/layout thread while the main thread rewrites them.
//
// crash-20260722-100621 (Thread 15: SwiftUICore render → CoreFoundation
// runloop → layout) faulted inside layout because a Swift Dictionary was
// replaced wholesale on main while `prepare()` was reading it: the old heap
// buffer was released under the reader. crash-...-100532 showed the matching
// retain/release churn as AttributeGraph / objc_destroyWeak hangs.
//
// This test:
//   1. compiles the SHIPPING lock helper (extracted block) and hammers shared
//      dictionaries/sets the way prepare() and a snapshot apply do, checking a
//      reader always sees a whole snapshot and an invalidation is visible;
//   2. pins the threading model in the source: every cache that both threads
//      touch is accessed inside `withLayoutCacheLock`, itemAttributes is
//      published in one assignment, the turn-spacing set has no unlocked
//      property left, and main-thread writers assert their thread in Debug.
//
// Run: swift MessageListLayoutCacheLockTests.swift   (needs swiftc / xcrun)
import Foundation

var failures = 0
func check(_ label: String, _ cond: Bool) {
    print(cond ? "  ✅ \(label)" : "  ❌ \(label)")
    if !cond { failures += 1 }
}
func run(_ exe: String, _ args: [String]) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (-1, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

let iosRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
func source(_ rel: String) -> String {
    if rel == "Agent/MessageList/MessageListLayout.swift" {
        return ["Agent/MessageList/MessageListLayout.swift", "Agent/MessageList/MessageListLayoutSupport.swift"].compactMap { try? String(contentsOf: iosRoot.appendingPathComponent($0), encoding: .utf8) }.joined(separator: "\n")
    }
    return (try? String(contentsOf: iosRoot.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
func between(_ s: String, _ a: String, _ b: String) -> String? {
    guard let r0 = s.range(of: a), let r1 = s.range(of: b, range: r0.upperBound..<s.endIndex) else { return nil }
    return String(s[r0.upperBound..<r1.lowerBound])
}

let layout = source("Agent/MessageList/MessageListLayout.swift")
let snapshot = source("Agent/MessageList/CollectionViewMessageListV3/Coordinator/MessageListV3Coordinator+Snapshot.swift")
guard !layout.isEmpty else { print("❌ MessageListLayout.swift not found"); exit(1) }
guard let lockBlock = between(layout, "// BEGIN MessageListLayoutCacheLock", "// END MessageListLayoutCacheLock"),
      !lockBlock.isEmpty else {
    print("❌ MessageListLayoutCacheLock block not found"); exit(1)
}

// Compile the shipping lock helper with a stress harness.
let harness = #"""
import Foundation
#if canImport(os)
import os
#else
// Linux CI (e.g. the swift:6.2 container) has no `os` module. Map the two
// unfair-lock calls onto NSLock so the SAME extracted shipping block runs and
// its mutual-exclusion/snapshot contract is still exercised here. macOS keeps
// the real os_unfair_lock.
struct os_unfair_lock_s {
    var lock = NSLock()
    init() {}
}
func os_unfair_lock_lock(_ p: UnsafeMutablePointer<os_unfair_lock_s>) {
    p.pointee.lock.lock()
}
func os_unfair_lock_unlock(_ p: UnsafeMutablePointer<os_unfair_lock_s>) {
    p.pointee.lock.unlock()
}
#endif

final class LockedCacheShim {
__LOCK_BLOCK__

    var heights: [Int: CGFloat] = [:]
    var confirmed: Set<Int> = []

    func height(_ i: Int) -> CGFloat? { withLayoutCacheLock { heights[i] } }
    func replace(_ v: [Int: CGFloat]) { withLayoutCacheLock { heights = v } }
    func clear() { withLayoutCacheLock { heights.removeAll() } }
    func confirm(_ s: Set<Int>) { withLayoutCacheLock { confirmed = s } }
    func orderSnapshot() -> Set<Int> { withLayoutCacheLock { confirmed } }
    func takeAndClearOrder() -> Set<Int> {
        withLayoutCacheLock {
            let v = confirmed
            confirmed = []
            return v
        }
    }

    /// Writers replace whole values; readers copy. Every snapshot must be whole.
    func runConcurrent(iterations: Int) -> Int {
        let group = DispatchGroup()
        let q = DispatchQueue(label: "layout-cache-stress", attributes: .concurrent)
        var violations = 0
        let vlock = NSLock()
        for t in 0..<8 {
            q.async(group: group) {
                for _ in 0..<iterations {
                    if t % 2 == 0 {
                        self.withLayoutCacheLock { self.heights = [0: 1, 1: 2, 2: 3] }
                        self.withLayoutCacheLock { self.heights.removeAll() }
                        self.withLayoutCacheLock { self.confirmed = [0, 1] }
                        self.withLayoutCacheLock { self.confirmed.removeAll() }
                    } else {
                        let h: [Int: CGFloat] = self.withLayoutCacheLock { self.heights }
                        if !h.isEmpty && h != [0: 1, 1: 2, 2: 3] {
                            vlock.lock(); violations += 1; vlock.unlock()
                        }
                        let c: Set<Int> = self.withLayoutCacheLock { self.confirmed }
                        if !c.isEmpty && c != [0, 1] {
                            vlock.lock(); violations += 1; vlock.unlock()
                        }
                    }
                }
            }
        }
        group.wait()
        return violations
    }
}

var fails = 0
func expect(_ label: String, _ cond: Bool) {
    print(cond ? "RESULT pass \(label)" : "RESULT fail \(label)")
    if !cond { fails += 1 }
}

// Deterministic semantics: a written value is visible, an invalidation is not.
do {
    let c = LockedCacheShim()
    c.replace([7: 42])
    expect("write is visible to the next read", c.height(7) == 42)
    c.clear()
    expect("invalidated height is not returned", c.height(7) == nil)
    c.confirm([3])
    expect("set insert is visible", c.orderSnapshot() == [3])
    let taken = c.takeAndClearOrder()
    expect("take-and-clear returns the old value once", taken == [3])
    expect("take-and-clear leaves nothing behind", c.orderSnapshot().isEmpty)
}

// Concurrent whole-value replacement vs snapshots.
do {
    let c = LockedCacheShim()
    let violations = c.runConcurrent(iterations: 20_000)
    expect("no reader observed a partial/torn snapshot", violations == 0)
}

if fails > 0 { print("RESULT fail \(fails) check(s)") }
"""#

let generated = harness.replacingOccurrences(of: "__LOCK_BLOCK__", with: lockBlock)
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("layout-cache-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmp) }
try generated.write(to: tmp.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
let bin = tmp.appendingPathComponent("t")

print("Locked cache semantics")
let xcrun = "/usr/bin/xcrun"
let useXcrun = FileManager.default.isExecutableFile(atPath: xcrun)
let compiler = useXcrun ? xcrun : "/usr/bin/swiftc"
let compilerPrefix = useXcrun ? ["swiftc"] : []
let (cc, ccOut) = run(compiler, compilerPrefix + ["-suppress-warnings", "-O",
                                                  tmp.appendingPathComponent("main.swift").path,
                                                  "-o", bin.path])
if cc != 0 { print(ccOut); exit(1) }
let (_, out) = run(bin.path, [])
for line in out.split(separator: "\n") where line.hasPrefix("RESULT") {
    check(String(line.dropFirst(12)), line.hasPrefix("RESULT pass"))
}

print("Threading model is pinned in the source")
check("one unfair lock guards every shared cache",
      layout.contains("private var _layoutCacheLock = os_unfair_lock_s()")
      && layout.contains("private func withLayoutCacheLock<T>(_ body: () -> T) -> T {"))
check("Debug writers assert the main queue",
      layout.contains("dispatchPrecondition(condition: .onQueue(.main))"))

let prepareBody = between(layout, "override func prepare() {", "/// Counter for prepare() calls") ?? ""
check("prepare reads heights under the lock",
      prepareBody.contains("withLayoutCacheLock {") && prepareBody.contains("heightCache[i] ?? precalcHeights[i] ?? estimatedHeights[i]"))
check("prepare reads footer/content-key/turn-spacing state under the lock",
      prepareBody.contains("withLayoutCacheLock { contentKeyByIndex[i + 1]?.hasPrefix(\"f:\")")
      && prepareBody.contains("withLayoutCacheLock { footerHugByIndex[i + 1] ?? true }")
      && prepareBody.contains("withLayoutCacheLock { (joinedBubbleIndices.contains(i), _turnSpacingAfterIndices.contains(i)) }"))
check("prepare builds attributes locally and publishes them in one assignment",
      prepareBody.contains("var attributes: [UICollectionViewLayoutAttributes] = []")
      && prepareBody.contains("itemAttributes = attributes")
      && !prepareBody.contains("itemAttributes.append")
      && !prepareBody.contains("itemAttributes.removeAll"))

let deferredBody = between(layout, "func applyDeferredHeights() {", "override func shouldInvalidateLayout(") ?? ""
check("applyDeferredHeights takes and clears pending values under the lock",
      deferredBody.contains("let pending = withLayoutCacheLock")
      && deferredBody.contains("deferredHeights = [:]")
      && deferredBody.contains("withLayoutCacheLock {")
      && !deferredBody.contains("deferredHeights.removeAll()"))

let shouldBody = between(layout, "override func shouldInvalidateLayout(", "private static let invIdxCountsLock") ?? ""
check("shouldInvalidateLayout reads the cache and writes deferredHeights under the lock",
      shouldBody.contains("withLayoutCacheLock { heightCache[index] != nil }")
      && shouldBody.contains("withLayoutCacheLock { deferredHeights[index] = preferred }")
      && shouldBody.contains("withLayoutCacheLock({ geometryReaderConfirmed.contains(index) })"))
check("the per-index invalidation counters are lock-protected",
      layout.contains("private static let invIdxCountsLock = NSLock()")
      && shouldBody.contains("Self.invIdxCountsLock.lock()"))

let invalidationBody = between(layout, "override func invalidationContext(", "/// [T-ios-footer-float-firstlayout] Coalescing flag") ?? ""
check("invalidationContext reads the source estimate and writes the height under the lock",
      invalidationBody.contains("withLayoutCacheLock {\n            estimateSrc = heightCache[index] != nil")
      && invalidationBody.contains("heightCache[index] = newHeight")
      && invalidationBody.contains("heightDeltaSincePrepare += delta"))
check("the streaming pin reads totalHeight + pending delta in one snapshot",
      invalidationBody.contains("(totalHeight, heightDeltaSincePrepare)"))
check("the coalesced reflow flag is claimed under the lock",
      invalidationBody.contains("withLayoutCacheLock({ () -> Bool in")
      && invalidationBody.contains("pendingFooterReflow = true")
      && invalidationBody.contains("self.withLayoutCacheLock { self.pendingFooterReflow = false }"))

let snapshotBody = between(layout, "func updateCacheForSnapshot(", "/// Invalidate the cached height") ?? ""
check("snapshot remap reads all four stores per item in one locked step",
      snapshotBody.contains("let old = withLayoutCacheLock { () -> (CGFloat?, CGFloat?, CGFloat?, Bool) in")
      && snapshotBody.contains("withLayoutCacheLock {\n            heightCache = newCache"))
check("invalidateHeight drops the cache and memo under the lock",
      (between(layout, "func invalidateHeight(at index: Int) {", "/// [T-user-ask-expand-anim]") ?? "")
        .contains("withLayoutCacheLock {"))
check("the async layout accessors copy/publish under the lock",
      (between(layout, "override var collectionViewContentSize: CGSize {", "override func prepare()") ?? "")
        .contains("withLayoutCacheLock { totalHeight }")
      && (between(layout, "override func layoutAttributesForElements(", "private static var lafeCallCount") ?? "")
        .contains("let attributes = withLayoutCacheLock { itemAttributes }")
      && (between(layout, "override func layoutAttributesForItem(", "// MARK: - Self-Sizing Support") ?? "")
        .contains("withLayoutCacheLock {"))

check("the turn-spacing set is no longer an unlocked stored property",
      !layout.contains("var turnSpacingAfterIndices: Set<Int>")
      && layout.contains("private var _turnSpacingAfterIndices: Set<Int> = []"))
check("the coordinator uses the locked turn-spacing mutators",
      snapshot.contains("layout.resetTurnSpacingAfterIndices(joinedAfter: joinedAfter)")
      && layout.contains("withLayoutCacheLock {\n            _turnSpacingAfterIndices.removeAll(keepingCapacity: true)\n            joinedBubbleIndices = joinedAfter")
      && !snapshot.contains("layout.joinedBubbleIndices")
      && snapshot.contains("layout.insertTurnSpacingAfter(i)")
      && !snapshot.contains("layout.turnSpacingAfterIndices"))
check("the width purge clears and updates settled state under the lock",
      (between(layout, "private func scheduleWidthPurge(for targetWidth: CGFloat) {", "/// [T-rotate-scroll-jank] Called after") ?? "")
        .contains("self.withLayoutCacheLock {"))

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
