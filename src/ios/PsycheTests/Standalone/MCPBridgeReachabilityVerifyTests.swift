//
//  MCPBridgeReachabilityVerifyTests.swift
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

// MARK: - Real filesystem reproduction of the #380 state

let fm = FileManager.default
let tmp = fm.temporaryDirectory.appendingPathComponent("mcp-bridge-\(UUID().uuidString)")
let persistent = tmp.appendingPathComponent("AppGroup/PsycheConfig/mcp-servers", isDirectory: true)
let guestLink = tmp.appendingPathComponent("fakefs/data/var/psyche/mcp-servers", isDirectory: true)
try! fm.createDirectory(at: persistent, withIntermediateDirectories: true)
try! fm.createDirectory(at: guestLink.deletingLastPathComponent(), withIntermediateDirectories: true)
defer { try? fm.removeItem(at: tmp) }

try! fm.createSymbolicLink(at: guestLink, withDestinationURL: persistent)

func materializeShipped(token: String) -> Bool {
    let url = persistent.appendingPathComponent("oauth/srv.json")
    do {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["access_token": token]).write(to: url, options: .atomic)
        let back = try Data(contentsOf: url)
        let obj = try JSONSerialization.jsonObject(with: back) as? [String: Any]
        return (obj?["access_token"] as? String) == token
    } catch { return false }
}
func guestSees(token: String) -> Bool {
    let url = guestLink.appendingPathComponent("oauth/srv.json")
    guard let d = try? Data(contentsOf: url),
          let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return false }
    return (o["access_token"] as? String) == token
}

print("\n▶️  healthy link")
check("shipped verify passes", materializeShipped(token: "t1"))
check("guest sees the token", guestSees(token: "t1"))

print("\n▶️  #380: a guest-created placeholder dir replaces the link")
try! fm.removeItem(at: guestLink)
try! fm.createDirectory(at: guestLink, withIntermediateDirectories: true)
let verified = materializeShipped(token: "t2")
check("the guest can NOT see the new token (precondition: the #380 state)", !guestSees(token: "t2"))
check("the shipped read-back still reports success (demonstrates the verification is a tautology)", verified)

func guestPathIsLinked() -> Bool {
    guard let attrs = try? fm.attributesOfItem(atPath: guestLink.path),
          attrs[.type] as? FileAttributeType == .typeSymbolicLink,
          let dest = try? fm.destinationOfSymbolicLink(atPath: guestLink.path) else { return false }
    return URL(fileURLWithPath: dest).standardizedFileURL == persistent.standardizedFileURL
}
check("a guest-side link check detects the shadow", !guestPathIsLinked())

// MARK: - Source invariant

print("\n▶️  source invariants (MCPOAuthController.materializeBridge)")
let oauth = source("Agent/Session/MCPOAuthController.swift")
if let r = oauth.range(of: "private static func materializeBridge(") {
    let fn = String(oauth[r.lowerBound...].prefix(4000))
    check("precondition: the read-back reads the same `url` it wrote",
          fn.contains("try data.write(to: url") && fn.contains("Data(contentsOf: url)"))
    let checksGuestSide = fn.contains("psycheMcpServersLinuxDir") || fn.contains("destinationOfSymbolicLink")
        || fn.contains("lstat(") || fn.contains("dataPath")
    check("verification observes the guest-visible path (BUG if this fails: #380 still reports success)",
          checksGuestSide)
}

print(failures == 0 ? "\n✅ ALL PASS" : "\n❌ \(failures) FAILED")
exit(failures == 0 ? 0 : 1)
