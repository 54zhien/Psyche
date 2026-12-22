//
//  ShellTimeoutPartialTailTests.swift
//  Psyche
//

import Foundation

var failures = 0
func check(_ label: String, _ ok: Bool) {
    if ok { print("  ✅ \(label)") } else { print("  ❌ \(label)"); failures += 1 }
}

let root = FileManager.default.currentDirectoryPath
func source(_ rel: String) -> String {
    var dir = URL(fileURLWithPath: root)
    for _ in 0..<7 {
        let p = dir.appendingPathComponent("src/ios/" + rel).path
        if let s = try? String(contentsOfFile: p, encoding: .utf8) { return s }
        dir = dir.deletingLastPathComponent()
    }
    print("  ⚠️  could not locate \(rel)")
    return ""
}

let coord = source("Agent/ISH/ISHExecutionCoordinator.swift")

let cap: Int = {
    guard let r = coord.range(of: "static let kMaxPartialOutputChars = ") else { return 256_000 }
    let digits = coord[r.upperBound...].prefix { $0.isNumber || $0 == "_" }.filter { $0 != "_" }
    return Int(String(digits)) ?? 256_000
}()

// MARK: - Model of the shipped mirror (head-keeping)

struct HeadMirror {
    var lines: [String] = []
    var chars = 0
    var truncated = false
    mutating func record(_ line: String) {
        guard chars < cap else { truncated = true; return }
        lines.append(line)
        chars += line.count + 1
    }
    func output() -> String {
        var out = lines.joined(separator: "\n")
        if truncated { out += "\n\n[Earlier output beyond \(cap) chars was dropped]" }
        return out
    }
}

let noisy = (0..<6000).map { "compiling unit \($0) ........................................" }
let fatal = "error: linker command failed — undefined symbol _foo"
var shipped = HeadMirror()
for l in noisy { shipped.record(l) }
shipped.record(fatal)
let shippedOut = shipped.output()

print("\n▶️  model of the shipped mirror, command printed > cap then hung (cap=\(cap))")
check("precondition: the run actually exceeded the cap", shipped.truncated)
check("the shipped mirror loses the last line before the hang (demonstrates the bug)",
      !shippedOut.contains(fatal))
check("…while its notice claims EARLIER output was dropped",
      shippedOut.contains("[Earlier output"))

// MARK: - Proposed behaviour: keep the tail

struct TailMirror {
    var lines: [String] = []
    var chars = 0
    var dropped = false
    mutating func record(_ line: String) {
        lines.append(line); chars += line.count + 1
        while chars > cap, lines.count > 1 {
            chars -= lines.removeFirst().count + 1
            dropped = true
        }
    }
    func output() -> String {
        (dropped ? "[Earlier output beyond \(cap) chars was dropped]\n\n" : "") + lines.joined(separator: "\n")
    }
}
var tail = TailMirror()
for l in noisy { tail.record(l) }
tail.record(fatal)
print("\n▶️  tail-keeping mirror (proposed fix)")
check("the error printed right before the hang survives", tail.output().contains(fatal))
check("the mirror stays bounded", tail.chars <= cap)
check("the notice precedes the kept output and matches what was dropped",
      tail.output().hasPrefix("[Earlier output"))

// MARK: - Source invariant on the shipping code

print("\n▶️  source invariants (ISHExecutionCoordinator)")
if !coord.isEmpty {
    let recordSrc: String = {
        guard let r = coord.range(of: "func recordPartial(_ line: String) {") else { return "" }
        return String(coord[r.lowerBound...].prefix(900))
    }()
    check("recordPartial exists", !recordSrc.isEmpty)
    let dropsNewLines = recordSrc.contains("guard partialChars < Self.kMaxPartialOutputChars else {")
        && recordSrc.contains("return\n")
    check("recordPartial keeps the TAIL once over the cap (BUG if this fails: newest lines are discarded)",
          !dropsNewLines)
}

print(failures == 0 ? "\n✅ ALL PASS" : "\n❌ \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
