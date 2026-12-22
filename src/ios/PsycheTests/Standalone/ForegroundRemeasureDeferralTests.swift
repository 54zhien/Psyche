#!/usr/bin/env swift
import Foundation

/// CollectionViewMessageListV3.swift became the folder Agent/MessageList/CollectionViewMessageListV3/
/// (code moved verbatim); read all of it as one text, the way the single file used to be read.
func messageListV3Source() -> String {
    let ios = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let dir = ios.appendingPathComponent("Agent/MessageList/CollectionViewMessageListV3")
    let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
        .filter { $0.pathExtension == "swift" }
    return files.sorted { $0.path < $1.path }
        .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
}

var failures = 0
func check(_ label: String, _ cond: Bool) {
    print(cond ? "  ✅ \(label)" : "  ❌ \(label) — expected true, got false")
    if !cond { failures += 1 }
}
func checkEq<T: Equatable>(_ label: String, _ a: T, _ b: T) {
    print(a == b ? "  ✅ \(label)" : "  ❌ \(label) — expected \(b), got \(a)")
    if a != b { failures += 1 }
}

func source(_ rel: String) -> String {
    let here = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: here.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}

/// Strip `//` comment lines before matching, so a doc comment that QUOTES code is never mistaken for
/// the code itself - a trap an earlier guard in this code base fell into.
func codeOnly(_ src: String) -> String {
    src.components(separatedBy: "\n")
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
}

let listRaw = messageListV3Source()
guard !listRaw.isEmpty else {
    print("  ⏭  sources not readable from \(#filePath)")
    exit(0)
}
let list = codeOnly(listRaw)

print("▶️  1. the foreground re-measure is deferred off the transition tick")
do {
    let body: String = {
        guard let start = list.range(of: "publisher(for: UIApplication.willEnterForegroundNotification)"),
              let end = list.range(of: ".store(in: &subscriptions)", range: start.upperBound..<list.endIndex)
        else { return "" }
        return String(list[start.lowerBound..<end.upperBound])
    }()
    check("the willEnterForeground sink was located", !body.isEmpty)

    check("the sink yields before doing work", body.contains("await Task.yield()"))
    check("remeasureVisibleCells is called after the yield",
          body.range(of: "await Task.yield()").map { y in
              body.range(of: "remeasureVisibleCells").map { r in r.lowerBound > y.upperBound } ?? false
          } ?? false)
    check("a re-background check guards the deferred work",
          body.contains("applicationState != .background"))
    check("the delta is still read synchronously, before the Task",
          body.range(of: "self.contentLengthAtBackground = nil").map { c in
              body.range(of: "Task { @MainActor in").map { t in c.upperBound < t.lowerBound } ?? false
          } ?? false)
    check("the unchanged-content short circuit survives", body.contains("guard accumulated != 0 else {"))
}

print("\n▶️  2. caches are still NOT purged on background")
do {
    let bgSink: String = {
        guard let start = list.range(of: "publisher(for: UIApplication.didEnterBackgroundNotification)"),
              let end = list.range(of: ".store(in: &subscriptions)", range: start.upperBound..<list.endIndex)
        else { return "" }
        return String(list[start.lowerBound..<end.upperBound])
    }()
    check("the background sink was located", !bgSink.isEmpty)
    check("it does not drop the height caches",
          !bgSink.contains("attrStringHeightCache.removeAll()")
          && !bgSink.contains("userBubbleHeightCache.removeAll()"))
    check("it still only records the content length",
          bgSink.contains("self.contentLengthAtBackground = len"))
    check("the memory-warning purge is intact",
          list.contains("self.attrStringHeightCache.removeAll()"))
}

print("")
if failures == 0 {
    print("✅ ALL PASSED")
} else {
    print("❌ \(failures) FAILURE(S)")
}
exit(failures == 0 ? 0 : 1)
