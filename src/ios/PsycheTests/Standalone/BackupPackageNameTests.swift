//
//  BackupPackageNameTests.swift
//  Psyche
//

import Foundation

// MARK: - Harness

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}
func checkEq<T: Equatable>(_ label: String, _ actual: T, _ expected: T) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}

let exporterPath: String = {
    let here = URL(fileURLWithPath: #filePath)
    return here.deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Agent/Backup/BackupExporter.swift").path
}()

let exporterSource = (try? String(contentsOfFile: exporterPath, encoding: .utf8)) ?? ""

// MARK: - Reproduced logic (verified against the shipping source below)

func sortableID(backupId: String, at date: Date) -> String {
    let alphabet = Array("0123456789abcdefghjkmnpqrstvwxyz")
    func encode(_ value: UInt64, width: Int) -> String {
        var v = value
        var out = [Character]()
        for _ in 0..<width {
            out.append(alphabet[Int(v & 31)])
            v >>= 5
        }
        return String(out.reversed())
    }
    let ms = UInt64(max(0, date.timeIntervalSince1970 * 1000))
    let time = encode(ms & 0xFF_FFFF_FFFF, width: 8)
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    for b in backupId.utf8 {
        h = (h ^ UInt64(b)) &* 0x1000_0000_01b3
    }
    return time + encode(h, width: 3)
}

func filenameDeviceToken(_ raw: String, fallback: String = "device") -> String {
    var out = ""
    var lastWasSeparator = false
    for ch in raw {
        if ch.isASCII && (ch.isLetter || ch.isNumber) {
            out.append(ch)
            lastWasSeparator = false
        } else if ch == "'" || ch == "\u{2019}" {
            continue
        } else if !out.isEmpty && !lastWasSeparator {
            out.append("-")
            lastWasSeparator = true
        }
    }
    while out.hasSuffix("-") { out.removeLast() }
    if out.count > 24 {
        out = String(out.prefix(24))
        while out.hasSuffix("-") { out.removeLast() }
    }
    return out.isEmpty ? fallback : out
}

let filenameFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyyMMdd"
    f.locale = Locale(identifier: "en_US_POSIX")
    return f
}()

func packageFileName(backupId: String, at date: Date, deviceName: String,
                     encrypted: Bool = false) -> String {
    let device = filenameDeviceToken(deviceName)
    let stamp = filenameFormatter.string(from: date)
    let suffix = encrypted ? "-encrypted" : ""
    return "\(device)-\(stamp)-\(sortableID(backupId: backupId, at: date))\(suffix).psychebak"
}

// MARK: - Ordering (the reason this change is safe)

print("\n▸ sortableID orders chronologically")
do {
    let base = Date(timeIntervalSince1970: 1_787_000_000)
    let a = sortableID(backupId: UUID().uuidString, at: base)
    let b = sortableID(backupId: UUID().uuidString, at: base.addingTimeInterval(60))
    let c = sortableID(backupId: UUID().uuidString, at: base.addingTimeInterval(3600))
    check("minute apart sorts later", a < b)
    check("hour apart sorts later", b < c)
    check("transitive", a < c)

    let m1 = sortableID(backupId: "x", at: base)
    let m2 = sortableID(backupId: "x", at: base.addingTimeInterval(0.001))
    check("1ms apart sorts later", m1 < m2)

    var monotonic = true
    var prev = sortableID(backupId: "id", at: base)
    for i in 1...2000 {
        let t = base.addingTimeInterval(Double(i) * 37.913)
        let cur = sortableID(backupId: "id", at: t)
        if cur <= prev { monotonic = false; break }
        prev = cur
    }
    check("2000 increasing instants stay strictly increasing", monotonic)

    var boundaryOK = true
    for shift in 5...39 {
        let edge = Double(UInt64(1) << UInt64(shift)) / 1000.0
        let before = sortableID(backupId: "id", at: Date(timeIntervalSince1970: edge - 0.002))
        let after = sortableID(backupId: "id", at: Date(timeIntervalSince1970: edge + 0.002))
        if before >= after { boundaryOK = false; break }
    }
    check("ordering holds across every power-of-two boundary", boundaryOK)
}

print("\n▸ full filename sorts chronologically")
do {
    let device = "Alexs iPhone"
    var names: [String] = []
    var t = Date(timeIntervalSince1970: 1_787_000_000)
    for _ in 0..<50 {
        names.append(packageFileName(backupId: UUID().uuidString, at: t, deviceName: device))
        t = t.addingTimeInterval(11 * 3600)
    }
    checkEq("name-sorted == time-sorted", names.sorted(), names)
}

print("\n▸ sortableID is deterministic and distinguishing")
do {
    let t = Date(timeIntervalSince1970: 1_787_000_000)
    checkEq("same id + same instant → same output",
            sortableID(backupId: "abc", at: t), sortableID(backupId: "abc", at: t))
    check("different ids in the same ms differ",
          sortableID(backupId: "aaa", at: t) != sortableID(backupId: "bbb", at: t))
    checkEq("length is 11", sortableID(backupId: "abc", at: t).count, 11)

    let allowed = Set("0123456789abcdefghjkmnpqrstvwxyz")
    var allInSet = true
    for i in 0..<500 {
        let s = sortableID(backupId: UUID().uuidString,
                           at: t.addingTimeInterval(Double(i) * 997))
        if !s.allSatisfy(allowed.contains) { allInSet = false; break }
    }
    check("500 ids use only the Base32 alphabet", allInSet)

    var noAmbiguous = true
    for i in 0..<500 {
        let s = sortableID(backupId: UUID().uuidString,
                           at: t.addingTimeInterval(Double(i) * 1013))
        if s.contains(where: { "ilou".contains($0) }) { noAmbiguous = false; break }
    }
    check("no ambiguous i/l/o/u characters", noAmbiguous)

    var seen = Set<String>()
    for _ in 0..<1000 { seen.insert(sortableID(backupId: UUID().uuidString, at: t)) }
    check("≥970/1000 distinct ids at one instant", seen.count >= 970)
}

print("\n▸ device token is filename-safe")
do {
    checkEq("apostrophe + space", filenameDeviceToken("Alex's iPhone"), "Alexs-iPhone")
    checkEq("plain model name", filenameDeviceToken("iPhone"), "iPhone")
    checkEq("multi-word", filenameDeviceToken("iPad Pro 11"), "iPad-Pro-11")
    checkEq("slash is not a path separator",
            filenameDeviceToken("work/home iPhone"), "work-home-iPhone")
    checkEq("colon (illegal on SMB/HFS)", filenameDeviceToken("a:b"), "a-b")
    checkEq("runs collapse to one dash", filenameDeviceToken("a   ---   b"), "a-b")
    checkEq("leading junk is dropped", filenameDeviceToken("   iPhone"), "iPhone")
    checkEq("trailing junk is dropped", filenameDeviceToken("iPhone   "), "iPhone")

    checkEq("CJK is stripped, ASCII kept", filenameDeviceToken("小王的 iPad Pro"), "iPad-Pro")
    checkEq("pure CJK falls back", filenameDeviceToken("小王的手机"), "device")
    checkEq("pure emoji falls back", filenameDeviceToken("🚀🚀"), "device")
    checkEq("empty falls back", filenameDeviceToken(""), "device")
    checkEq("punctuation-only falls back", filenameDeviceToken("---"), "device")

    let long = filenameDeviceToken(String(repeating: "abcde ", count: 20))
    check("capped at 24", long.count <= 24)
    check("no trailing dash after truncation", !long.hasSuffix("-"))

    let edge = filenameDeviceToken("abcdefghijklmnopqrstuvwx yz")
    check("truncation boundary leaves no trailing dash", !edge.hasSuffix("-"))

    let illegal = CharacterSet(charactersIn: "/\\:*?\"<>|\0")
    var allSafe = true
    for raw in ["Alex's iPhone", "a/b\\c:d*e?f\"g<h>i|j", "小王的 iPad", "🚀 phone", "   "] {
        if filenameDeviceToken(raw).rangeOfCharacter(from: illegal) != nil { allSafe = false }
    }
    check("tokens contain no filesystem-illegal characters", allSafe)
}

print("\n▸ full filename shape")
do {
    let t = Date(timeIntervalSince1970: 1_787_000_000)
    let name = packageFileName(backupId: "F69C0012-3456", at: t, deviceName: "Alex's iPhone")
    check("starts with the device", name.hasPrefix("Alexs-iPhone-"))
    check("ends with the extension", name.hasSuffix(".psychebak"))
    check("no 'backup-' prefix any more", !name.hasPrefix("backup-"))
    let stamp = filenameFormatter.string(from: t)
    check("carries the yyyyMMdd date", name.contains("-\(stamp)-"))
    let simple = packageFileName(backupId: "F69C0012-3456", at: t, deviceName: "iPhone")
    let fields = simple.replacingOccurrences(of: ".psychebak", with: "").split(separator: "-")
    checkEq("exactly 3 dash-separated fields", fields.count, 3)
    checkEq("field 1 is the device", String(fields[0]), "iPhone")
    checkEq("field 2 is the date", String(fields[1]), stamp)
    checkEq("field 3 is the 11-char id", fields[2].count, 11)

    let a = packageFileName(backupId: "same", at: t, deviceName: "Alex's iPhone")
    let b = packageFileName(backupId: "same", at: t, deviceName: "Alex's iPad")
    check("two devices at one instant produce different names", a != b)
}


// MARK: - Encrypted marker

print("\n▸ encrypted packages are marked")
do {
    let t = Date(timeIntervalSince1970: 1_787_000_000)
    let plain = packageFileName(backupId: "abc", at: t, deviceName: "iPhone")
    let enc = packageFileName(backupId: "abc", at: t, deviceName: "iPhone", encrypted: true)
    check("plain package carries no marker", !plain.contains("-encrypted"))
    check("encrypted package is marked", enc.contains("-encrypted"))
    check("marker sits before the extension", enc.hasSuffix("-encrypted.psychebak"))
    check("default is unencrypted", packageFileName(backupId: "abc", at: t,
                                                    deviceName: "iPhone") == plain)
    checkEq("marker is the ONLY difference",
            enc.replacingOccurrences(of: "-encrypted", with: ""), plain)

    var names: [String] = []
    var when = t
    for i in 0..<40 {
        names.append(packageFileName(backupId: UUID().uuidString, at: when,
                                     deviceName: "iPhone",
                                     encrypted: i % 3 == 0))
        when = when.addingTimeInterval(9 * 3600)
    }
    checkEq("mixed encrypted/plain still sorts chronologically", names.sorted(), names)

    check("still ends in .psychebak", enc.hasSuffix(".psychebak"))
    let fields = packageFileName(backupId: "abc", at: t, deviceName: "iPhone",
                                 encrypted: true)
        .replacingOccurrences(of: ".psychebak", with: "").split(separator: "-")
    checkEq("exactly 4 dash-separated fields when encrypted", fields.count, 4)
    checkEq("marker is the last field", String(fields[3]), "encrypted")
}

// MARK: - Anti-drift: the logic above must match what ships

// MARK: - The user-set device name reaches the filename

print("\n▸ custom device name")
do {
    let t = Date(timeIntervalSince1970: 1_787_000_000)
    let a = packageFileName(backupId: "same-id", at: t, deviceName: "Alex Work iPhone")
    let b = packageFileName(backupId: "same-id", at: t, deviceName: "Alex Home iPhone")
    check("two custom names → different filenames", a != b)
    check("custom name leads the filename", a.hasPrefix("Alex-Work-iPhone-"))

    checkEq("custom name with a slash is neutralised",
            filenameDeviceToken("home/work"), "home-work")
    checkEq("custom CJK name still falls back", filenameDeviceToken("我的手机"), "device")
    check("an over-long custom name is capped",
          filenameDeviceToken(String(repeating: "x", count: 200)).count <= 24)

    let identityPath = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Shared/DeviceIdentity.swift").path
    let identitySource = (try? String(contentsOfFile: identityPath, encoding: .utf8)) ?? ""
    check("DeviceIdentity.swift was readable", !identitySource.isEmpty)
    check("customName exists", identitySource.contains("static var customName: String?"))
    check("automaticName exists", identitySource.contains("static var automaticName: String"))
    check("displayName prefers the custom name",
          identitySource.contains("customName ?? automaticName"))
    check("blank input clears the override rather than storing it",
          identitySource.contains("removeObject(forKey: customNameKey)"))
    check("stored value is trimmed",
          identitySource.contains("trimmingCharacters(in: .whitespacesAndNewlines)"))
    check("stored value is length-capped",
          identitySource.contains("prefix(customNameMaxLength)"))
    check("sync deviceName routes through displayName",
          identitySource.contains("\"\\(displayName) · \\(shortId)\""))
    check("exporter uses DeviceIdentity.displayName",
          exporterSource.contains("DeviceIdentity.displayName"))
    let exporterCode = exporterSource
        .split(separator: "\n", omittingEmptySubsequences: false)
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
    check("exporter no longer READS UIDevice.current.name",
          !exporterCode.contains("UIDevice.current.name"))
}

print("\n▸ extracted from shipping source")
do {
    check("BackupExporter.swift was readable", !exporterSource.isEmpty)
    check("sortableID still ships",
          exporterSource.contains("static func sortableID(backupId: String, at date: Date)"))
    check("filenameDeviceToken still ships",
          exporterSource.contains("static func filenameDeviceToken("))
    check("alphabet matches",
          exporterSource.contains("\"0123456789abcdefghjkmnpqrstvwxyz\""))
    check("time field is still 8 chars",
          exporterSource.contains("width: 8"))
    check("id tail is still 3 chars",
          exporterSource.contains("encode(h, width: 3)"))
    check("apostrophes are still elided, not split on",
          exporterSource.contains("ch == \"'\""))
    check("cap is still 24", exporterSource.contains("out.count > 24"))
    check("encrypted marker still ships",
          exporterSource.contains("let suffix = encrypted ? \"-encrypted\" : \"\""))
    check("marker is appended after the id, not before the device",
          exporterSource.contains("\\(sortableID(backupId: backupId, at: date))\\(suffix)"))
    do {
        var passed = 0
        var searchFrom = exporterSource.startIndex
        while let r = exporterSource.range(of: "Self.packageFileName(",
                                           range: searchFrom..<exporterSource.endIndex) {
            let tail = exporterSource[r.upperBound...].prefix(220)
            if tail.contains("encrypted:") { passed += 1 }
            searchFrom = r.upperBound
        }
        checkEq("every packageFileName call passes an encrypted flag", passed, 2)
    }
    check("archive threads the flag through",
          exporterSource.contains("encrypted: Bool) async throws -> URL"))
    check("date format is yyyyMMdd (no HHmm)",
          exporterSource.contains("\"yyyyMMdd\"") && !exporterSource.contains("\"yyyyMMdd-HHmm\""))
    check("naming does not read the wall clock",
          !exporterSource.contains("filenameFormatter.string(from: Date())"))
}

print(failures == 0
      ? "\n✅ all checks passed"
      : "\n❌ \(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
