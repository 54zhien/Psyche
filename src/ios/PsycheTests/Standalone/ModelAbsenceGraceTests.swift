//
//  ModelAbsenceGraceTests.swift
//  Psyche
//

import Foundation

var failures = 0
func ck(_ l: String, _ ok: Bool) {
    if ok { print("  ✅ \(l)") } else { print("  ❌ \(l)"); failures += 1 }
}
func ckEq<T: Equatable>(_ l: String, _ a: T, _ b: T) {
    if a == b { print("  ✅ \(l)") } else { print("  ❌ \(l)\n     expected: \(b)\n     actual:   \(a)"); failures += 1 }
}

// MARK: - Model of the entry + the refresh rule

let gracePeriod: TimeInterval = 7 * 24 * 60 * 60

struct Entry: Equatable {
    var modelId: String
    var contextWindowOverride: Int?
    var isCustom: Bool = false
    var absentSince: Date? = nil
    var baseContextWindow: Int = 1_048_576

    var isUnavailableFromProvider: Bool { absentSince != nil }
    /// effective = override ??
    var effectiveContextWindow: Int { contextWindowOverride ?? baseContextWindow }
}

/// Mirrors the FIXED replaceEntries.
func replaceEntries(existing: [Entry], returned: [String], now: Date,
                    newBase: Int = 1_048_576) -> [Entry] {
    let returnedSet = Set(returned)
    var out: [Entry] = []
    for id in returned {
        let prior = existing.first { $0.modelId == id }
        out.append(Entry(modelId: id,
                         contextWindowOverride: prior?.contextWindowOverride,
                         isCustom: false,
                         absentSince: nil,
                         baseContextWindow: newBase))
    }
    for e in existing where !e.isCustom && !returnedSet.contains(e.modelId) {
        let since = e.absentSince ?? now
        if now.timeIntervalSince(since) > gracePeriod { continue }
        var kept = e
        kept.absentSince = since
        out.append(kept)
    }
    for e in existing where e.isCustom && !returnedSet.contains(e.modelId) {
        out.append(e)
    }
    return out
}

/// The OLD rule, kept so every behavioural claim below is falsifiable.
func replaceEntriesOLD(existing: [Entry], returned: [String], newBase: Int = 1_048_576) -> [Entry] {
    let returnedSet = Set(returned)
    var out: [Entry] = []
    for id in returned {
        let prior = existing.first { $0.modelId == id }
        out.append(Entry(modelId: id, contextWindowOverride: prior?.contextWindowOverride,
                         baseContextWindow: newBase))
    }
    for e in existing where e.isCustom && !returnedSet.contains(e.modelId) { out.append(e) }
    return out
}

let t0 = Date(timeIntervalSince1970: 1_800_000_000)
func find(_ list: [Entry], _ id: String) -> Entry? { list.first { $0.modelId == id } }

// MARK: - 1. The reported case

print("\n▶️  a catalog model the provider skips once is NOT deleted")
let target = "gemini-3.8-flash-high"
let before = [
    Entry(modelId: target, contextWindowOverride: 400_000),
    Entry(modelId: "gemini-3.8-flash"),
    Entry(modelId: "gpt-4o"),
]
let after1 = replaceEntries(existing: before, returned: ["gemini-3.8-flash", "gpt-4o"], now: t0)
ck("the entry survives the refresh", find(after1, target) != nil)
ck("it is marked unavailable", find(after1, target)?.isUnavailableFromProvider == true)
ckEq("and its override is intact", find(after1, target)?.contextWindowOverride, 400_000)

print("\n▶️  the OLD rule fails both (so the test cannot pass vacuously)")
let old1 = replaceEntriesOLD(existing: before, returned: ["gemini-3.8-flash", "gpt-4o"])
ck("OLD: the entry is gone", find(old1, target) == nil)
ck("OLD: the override went with it", find(old1, target)?.contextWindowOverride == nil)

// MARK: - 2. Coming back

print("\n▶️  when the provider lists it again, it is fully restored")
let after2 = replaceEntries(existing: after1, returned: [target, "gemini-3.8-flash", "gpt-4o"],
                            now: t0.addingTimeInterval(3600))
ck("absence mark cleared", find(after2, target)?.absentSince == nil)
ck("no longer unavailable", find(after2, target)?.isUnavailableFromProvider == false)
ckEq("override still 400000", find(after2, target)?.contextWindowOverride, 400_000)
ckEq("effective value is the override, not the vendor's", find(after2, target)?.effectiveContextWindow, 400_000)

print("\n▶️  the base IS refreshed for models that are listed")
let bumped = replaceEntries(existing: before, returned: [target, "gpt-4o"], now: t0, newBase: 2_000_000)
ckEq("base picked up the vendor's new value", find(bumped, target)?.baseContextWindow, 2_000_000)
ckEq("but the user's override still wins", find(bumped, target)?.effectiveContextWindow, 400_000)
ckEq("an un-overridden model follows the vendor", find(bumped, "gpt-4o")?.effectiveContextWindow, 2_000_000)

// MARK: - 3. The clock starts once and does not drift

print("\n▶️  repeated absences keep the FIRST timestamp")
var rolling = before
var t = t0
for i in 0..<5 {
    t = t0.addingTimeInterval(Double(i) * 6 * 3600)
    rolling = replaceEntries(existing: rolling, returned: ["gemini-3.8-flash", "gpt-4o"], now: t)
}
ckEq("absentSince is still the first miss", find(rolling, target)?.absentSince, t0)
ck("still present after 5 consecutive misses", find(rolling, target) != nil)
ckEq("override untouched throughout", find(rolling, target)?.contextWindowOverride, 400_000)

// MARK: - 4. A genuinely removed model is eventually dropped

print("\n▶️  absence beyond the grace window finally deletes the entry")
let justInside = replaceEntries(existing: rolling, returned: ["gemini-3.8-flash", "gpt-4o"],
                                now: t0.addingTimeInterval(gracePeriod - 60))
ck("still kept 1 minute before the deadline", find(justInside, target) != nil)
let past = replaceEntries(existing: rolling, returned: ["gemini-3.8-flash", "gpt-4o"],
                          now: t0.addingTimeInterval(gracePeriod + 60))
ck("dropped 1 minute after the deadline", find(past, target) == nil)

print("\n▶️  the grace window spans many automatic refreshes")
ck("7d grace ≫ 6h refresh window", gracePeriod / (6 * 3600) >= 20)

// MARK: - 5. No collateral change

print("\n▶️  everything else behaves as before")
let normal = replaceEntries(existing: before, returned: [target, "gemini-3.8-flash", "gpt-4o"], now: t0)
ckEq("a full response keeps every entry", normal.count, 3)
ck("and marks none of them absent", normal.allSatisfy { !$0.isUnavailableFromProvider })

let withCustom = [
    Entry(modelId: "my-custom", contextWindowOverride: 123, isCustom: true),
    Entry(modelId: "gpt-4o"),
]
let customKept = replaceEntries(existing: withCustom, returned: ["gpt-4o"], now: t0)
ck("custom entries are still kept unconditionally", find(customKept, "my-custom") != nil)
ck("and are NOT marked absent (they never were listed)",
   find(customKept, "my-custom")?.isUnavailableFromProvider == false)

// MARK: - 6. Source invariants

print("\n▶️  source invariants")
func read(_ p: String) -> String? {
    if p.hasSuffix("Views/Providers/UnifiedModelPicker.swift") {
        let base = String(p.dropLast("UnifiedModelPicker.swift".count))
        let parts = ["UnifiedModelPicker.swift", "UnifiedModelPickerChrome.swift"]
            .compactMap { try? String(contentsOfFile: base + $0, encoding: .utf8) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
    return try? String(contentsOfFile: p, encoding: .utf8)
}
let storeSrc = ["ProviderConfig.swift","ProviderConfigStore.swift","ProviderConfigStore+Instances.swift","ProviderConfigStore+Entries.swift","ProviderConfigStore+Groups.swift","ProviderConfigStore+BulkUpdate.swift","ProviderConfigStore+ShadowVoice.swift","ProviderConfigStore+ModelRefresh.swift","ProviderConfigStore+ThinkingRules.swift","ModelRefreshSupport.swift","ProviderKeychainHelper.swift"].compactMap { read("../../Providers/" + $0) }.joined(separator: "\n")
guard !storeSrc.isEmpty,
      let entryS = read("../../Providers/ModelEntry.swift"),
      let picker = read("../../Views/Providers/UnifiedModelPicker.swift") else {
    print("  ❌ could not read sources"); failures += 1; exit(1)
}
let store = storeSrc

ck("the field exists", entryS.contains("var absentSince: Date?"))
ck("and a readable accessor", entryS.contains("var isUnavailableFromProvider: Bool { absentSince != nil }"))
let umRange = entryS.range(of: "var isUserModified: Bool {").map {
    String(entryS[$0.lowerBound...].prefix(160))
} ?? ""
ck("absence is NOT part of isUserModified", !umRange.contains("absentSince"))
ck("equality includes it", entryS.contains("lhs.absentSince == rhs.absentSince"))

ck("the grace constant exists", store.contains("static let modelAbsenceGracePeriod"))
ck("unlisted catalog entries are kept, not dropped",
   store.contains("let absentCatalog = existing.filter { !$0.isCustom && !refreshedModelIds.contains($0.baseModel.id) }"))
ck("being listed again clears the mark", store.contains("absentSince: nil"))
ck("expiry is measured against the grace period",
   store.contains("now.timeIntervalSince(since) > Self.modelAbsenceGracePeriod"))

ck("the picker reports it as unavailable",
   picker.contains("if entry.isUnavailableFromProvider { return AppLocalized(\"Not listed by provider\") }"))

print("\n" + String(repeating: "─", count: 60))
if failures == 0 {
    print("✅ All model-absence-grace tests passed")
    exit(0)
} else {
    print("❌ \(failures) failure(s)")
    exit(1)
}
