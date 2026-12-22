#!/usr/bin/env swift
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
    (try? String(contentsOf: iosRoot.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}

let parserSource = source("iSH/Terminal/ANSIParser.swift")
guard !parserSource.isEmpty else {
    print("❌ ANSIParser.swift not found"); exit(1)
}

let harness = #"""
import Foundation

var fails = 0
func expect(_ label: String, _ cond: Bool) {
    print(cond ? "RESULT pass \(label)" : "RESULT fail \(label)")
    if !cond { fails += 1 }
}

func feed(_ parser: ANSIParser, _ bytes: [UInt8]) -> [ParsedAction] {
    var out: [ParsedAction] = []
    parser.feed(bytes) { out.append($0) }
    return out
}
func printed(_ actions: [ParsedAction]) -> String {
    var s = ""
    for a in actions {
        if case .printable(let c) = a { s.append(c) }
    }
    return s
}
func csiDispatches(_ actions: [ParsedAction]) -> [(params: [Int], intermediate: Character?, final: Character)] {
    actions.compactMap {
        if case .csiDispatch(let p, let i, let f) = $0 { return (p, i, f) }
        return nil
    }
}
func oscDispatches(_ actions: [ParsedAction]) -> [(command: Int, payload: String)] {
    actions.compactMap {
        if case .oscDispatch(let c, let p) = $0 { return (c, p) }
        return nil
    }
}

// [1] Ordinary sequences decode exactly as before.
do {
    let p = ANSIParser()
    let actions = feed(p, Array("\u{1B}[1;31m".utf8))
    let dispatches = csiDispatches(actions)
    expect("normal CSI emits one dispatch", dispatches.count == 1)
    if let d = dispatches.first {
        expect("normal CSI params [1,31]", d.params == [1, 31])
        expect("normal CSI intermediate nil", d.intermediate == nil)
        expect("normal CSI final m", d.final == "m")
    }
    expect("normal CSI returns to ground", printed(feed(p, Array("OK".utf8))) == "OK")
}
do {
    let p = ANSIParser()
    let actions = feed(p, Array("\u{1B}]0;hello\u{07}".utf8))
    let dispatches = oscDispatches(actions)
    expect("normal OSC emits one dispatch", dispatches.count == 1)
    expect("normal OSC command/payload", dispatches.first?.command == 0 && dispatches.first?.payload == "hello")
}
do {
    let p = ANSIParser()
    let actions = feed(p, Array("\u{1B}[?25h".utf8))
    let d = csiDispatches(actions).first
    expect("private-mode CSI keeps its intermediate and params",
           d?.params == [25] && d?.intermediate == "?" && d?.final == "h")
}

// [2] A 5000-digit parameter saturates instead of trapping.
do {
    let p = ANSIParser()
    var bytes = Array("\u{1B}[".utf8)
    bytes += [UInt8](repeating: 0x39, count: 5000) // '9' × 5000
    bytes += Array("m".utf8)
    let actions = feed(p, bytes)
    let d = csiDispatches(actions).first
    expect("5000-digit CSI is still dispatched", d != nil)
    expect("5000-digit CSI saturates at 65535", d?.params == [65_535])
    expect("parser recovers after a saturated parameter", printed(feed(p, Array("AB".utf8))) == "AB")
}

// [3] An over-long parameter list is dropped whole, then the parser recovers.
do {
    let p = ANSIParser()
    let many = Array(repeating: "1", count: 200).joined(separator: ";")
    let actions = feed(p, Array("\u{1B}[\(many)m".utf8))
    expect("over-long CSI is dropped, not truncated", csiDispatches(actions).isEmpty)
    expect("parser recovers after an over-long CSI", printed(feed(p, Array("Z".utf8))) == "Z")
    let normal = csiDispatches(feed(p, Array("\u{1B}[0m".utf8)))
    expect("a following normal CSI still dispatches", normal.first?.params == [0])
}

// [4] Unterminated OSC is capped, swallowed, then the parser recovers.
do {
    let p = ANSIParser()
    var bytes = Array("\u{1B}]0;".utf8)
    bytes += [UInt8](repeating: 0x41, count: 1_100_000) // 'A' × 1.1 MB, no terminator
    let actions = feed(p, bytes)
    expect("unterminated OSC does not dispatch a payload", oscDispatches(actions).isEmpty)
    // BEL closes the over-long sequence without delivering it.
    let closed = feed(p, Array("\u{07}".utf8))
    expect("over-long OSC is dropped at the terminator", oscDispatches(closed).isEmpty)
    expect("parser recovers after an over-long OSC", printed(feed(p, Array("Q".utf8))) == "Q")
    // A legitimate but large OSC payload still arrives intact.
    let p2 = ANSIParser()
    let big = String(repeating: "x", count: 10_000)
    let delivered = oscDispatches(feed(p2, Array("\u{1B}]0;\(big)\u{07}".utf8)))
    expect("a 10 KB OSC payload is delivered intact", delivered.first?.payload.count == 10_000)
}
do {
    let p = ANSIParser()
    var bytes = Array("\u{1B}]".utf8)
    bytes += [UInt8](repeating: 0x39, count: 5000) // command digits
    bytes += Array(";hi\u{07}".utf8)
    let d = oscDispatches(feed(p, bytes)).first
    expect("OSC command saturates and the payload survives", d?.command == 65_535 && d?.payload == "hi")
}

// [5] Invalid / partial UTF-8 does not crash the decoder.
do {
    let p = ANSIParser()
    expect("stray continuation/high bytes are ignored",
           printed(feed(p, [0xFF, 0xFE, 0x80, 0x41])) == "A")
    let p2 = ANSIParser()
    expect("valid 2-byte UTF-8 still prints", printed(feed(p2, Array("é".utf8))) == "é")
    let p3 = ANSIParser()
    expect("a lead byte with an invalid continuation is discarded and reprocessed",
           printed(feed(p3, [0xC3, 0x41])) == "A")
    let p4 = ANSIParser()
    let data = Data([0xFF, 0x00, 0x42])
    var out: [ParsedAction] = []
    p4.feed(data) { out.append($0) }
    expect("Data feed with invalid UTF-8 still emits the printable byte",
           printed(out) == "B")
}

// [6] reset() clears an overflowed parser.
do {
    let p = ANSIParser()
    _ = feed(p, Array("\u{1B}]0;".utf8) + [UInt8](repeating: 0x41, count: 1_100_000))
    p.reset()
    expect("reset() recovers an overflowed parser", printed(feed(p, Array("R".utf8))) == "R")
}

if fails > 0 { print("RESULT fail \(fails) check(s)") }
"""#

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ansi-parser-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmp) }
try parserSource.write(to: tmp.appendingPathComponent("ANSIParser.swift"), atomically: true, encoding: .utf8)
try harness.write(to: tmp.appendingPathComponent("main.swift"), atomically: true, encoding: .utf8)
let bin = tmp.appendingPathComponent("t")

print("ANSIParser behaviour")
let xcrun = "/usr/bin/xcrun"
let useXcrun = FileManager.default.isExecutableFile(atPath: xcrun)
let compiler = useXcrun ? xcrun : "/usr/bin/swiftc"
let compilerPrefix = useXcrun ? ["swiftc"] : []
let (cc, ccOut) = run(compiler, compilerPrefix + ["-suppress-warnings"]
                        + ["ANSIParser.swift", "main.swift"].map { tmp.appendingPathComponent($0).path }
                        + ["-o", bin.path])
if cc != 0 { print(ccOut); exit(1) }
let (_, out) = run(bin.path, [])
for line in out.split(separator: "\n") where line.hasPrefix("RESULT") {
    check(String(line.dropFirst(12)), line.hasPrefix("RESULT pass"))
}

print("Bounds are present at the call sites")
let terminalView = source("Views/Rootfs/ISHTerminalView.swift")
let kernel = source("iSH/ISHKernel.m")
check("parser saturates the CSI parameter instead of multiplying without a ceiling",
      parserSource.contains("if currentParam > (Self.maxParameterValue - digit) / 10")
      && parserSource.contains("private static let maxParameterValue = 65_535"))
check("parser caps the CSI parameter count",
      parserSource.contains("private static let maxCSIParameters = 64")
      && parserSource.contains("csiParams.count < Self.maxCSIParameters"))
check("parser caps the OSC payload and tracks its byte cost",
      parserSource.contains("private static let maxOSCPayloadBytes = 1_048_576")
      && parserSource.contains("guard oscPayloadBytes + cost <= Self.maxOSCPayloadBytes else"))
check("ISHTerminalView bounds its coalescing buffer",
      terminalView.contains("let maxPendingBytes = 4 << 20")
      && terminalView.contains("pendingData.count + data.count > maxPendingBytes"))
check("ISHKernel's tty write cannot hand nil to the command-completion buffer",
      kernel.contains("encoding:NSISOLatin1StringEncoding]\n        ?: @\"\""))

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
