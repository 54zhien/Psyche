#!/usr/bin/env swift
import Foundation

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
    if rel == "Views/Providers/ProviderInstanceDetailView.swift" {
        return ["Views/Providers/ProviderInstanceDetailView.swift", "Views/Providers/ProviderInstanceDetailSheets.swift"].compactMap { try? String(contentsOf: here.appendingPathComponent($0), encoding: .utf8) }.joined(separator: "\n")
    }
    return (try? String(contentsOf: here.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
func codeOnly(_ src: String) -> String {
    src.components(separatedBy: "\n")
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
}

// MARK: - Ported model (ModelEntry.swift:195-208, :86-92)

struct Overrides: Equatable {
    var contextWindow: Int? = nil
    var supportsReasoning: Bool? = nil
    var modality: Set<String>? = nil
    var isEmpty: Bool { contextWindow == nil && supportsReasoning == nil && modality == nil }
}
struct Base {
    var contextWindow: Int?
    var supportsReasoning: Bool?
    var modality: Set<String>
}
struct Entry {
    var base: Base
    var overrides: Overrides
    /// `ModelEntry.model` - overrides overlaid on baseModel.
    var effectiveContextWindow: Int? { overrides.contextWindow ?? base.contextWindow }
    var effectiveSupportsReasoning: Bool? { overrides.supportsReasoning ?? base.supportsReasoning }
    var effectiveModality: Set<String> { overrides.modality ?? base.modality }
}

/// What `loadFromEntry` puts in the sheet (ProviderInstanceDetailView.swift ~:1686-1700): every
/// editable field comes from the EFFECTIVE value.
func sheetFields(_ e: Entry) -> (ctxText: String, thinking: Bool, modality: Set<String>) {
    (e.effectiveContextWindow.map(String.init) ?? "",
     e.effectiveSupportsReasoning ?? false,
     e.effectiveModality)
}

/// Verbatim port of the FIXED save gate (ProviderInstanceDetailView.swift ~:1800).
func saveGate(entry e: Entry, ctxText: String, thinking: Bool, modality: Set<String>) -> Overrides {
    var out = Overrides()
    let trimmed = ctxText.trimmingCharacters(in: .whitespaces)
    let typed: Int? = trimmed.isEmpty ? nil : Int(trimmed)

    let baselineModality = e.overrides.modality ?? e.base.modality
    if modality != baselineModality || e.overrides.modality != nil { out.modality = modality }

    out.contextWindow = typed

    let baselineThinking = e.effectiveSupportsReasoning ?? false
    if thinking != baselineThinking || e.overrides.supportsReasoning != nil {
        out.supportsReasoning = thinking
    }
    return out
}

/// The OLD gate, kept only to prove the tests are non-vacuous.
func oldSaveGate(entry e: Entry, ctxText: String, thinking: Bool, modality: Set<String>) -> Overrides {
    var out = Overrides()
    let trimmed = ctxText.trimmingCharacters(in: .whitespaces)
    let typed: Int? = trimmed.isEmpty ? nil : Int(trimmed)
    if modality != e.base.modality { out.modality = modality }
    if typed != e.base.contextWindow { out.contextWindow = typed }
    if thinking != (e.base.supportsReasoning ?? false) { out.supportsReasoning = thinking }
    return out
}

let textOnly: Set<String> = ["text"]

print("▶️  1. the reported bug: typing a value equal to the auto value")
do {
    let e = Entry(base: Base(contextWindow: 1_000_000, supportsReasoning: nil, modality: textOnly),
                  overrides: Overrides())
    let f = sheetFields(e)
    checkEq("the sheet prefills the auto value", f.ctxText, "1000000")

    let saved = saveGate(entry: e, ctxText: "1000000", thinking: f.thinking, modality: f.modality)
    checkEq("the override IS now recorded", saved.contextWindow, 1_000_000)

    let old = oldSaveGate(entry: e, ctxText: "1000000", thinking: f.thinking, modality: f.modality)
    check("PRE-FIX this recorded nothing (the device measurement)", old.contextWindow == nil)

    var bumped = e
    bumped.base.contextWindow = 1_048_576
    bumped.overrides = old
    checkEq("PRE-FIX a later vendor bump wins", bumped.effectiveContextWindow, 1_048_576)
    var fixed = e
    fixed.base.contextWindow = 1_048_576
    fixed.overrides = saved
    checkEq("POST-FIX the user's value survives the bump", fixed.effectiveContextWindow, 1_000_000)
}

print("\n▶️  2. empty is the documented way back to auto-detection")
do {
    let e = Entry(base: Base(contextWindow: 1_048_576, supportsReasoning: nil, modality: textOnly),
                  overrides: Overrides(contextWindow: 400_000))
    checkEq("the sheet shows the override, not the base", sheetFields(e).ctxText, "400000")

    let cleared = saveGate(entry: e, ctxText: "", thinking: false, modality: textOnly)
    check("clearing the field removes the override", cleared.contextWindow == nil)

    var after = e; after.overrides = cleared
    checkEq("…so the auto value takes over again", after.effectiveContextWindow, 1_048_576)
    let blank = saveGate(entry: e, ctxText: "   ", thinking: false, modality: textOnly)
    check("a whitespace-only field also means auto", blank.contextWindow == nil)
}

print("\n▶️  3. an existing override survives the vendor catching up")
do {
    let e = Entry(base: Base(contextWindow: 400_000, supportsReasoning: true, modality: textOnly),
                  overrides: Overrides(contextWindow: 400_000, supportsReasoning: true))
    let f = sheetFields(e)

    let saved = saveGate(entry: e, ctxText: f.ctxText, thinking: f.thinking, modality: f.modality)
    checkEq("ctx override survives a no-op re-save", saved.contextWindow, 400_000)
    checkEq("thinking override survives too", saved.supportsReasoning, true)

    let old = oldSaveGate(entry: e, ctxText: f.ctxText, thinking: f.thinking, modality: f.modality)
    check("PRE-FIX both were silently dropped",
          old.contextWindow == nil && old.supportsReasoning == nil)

    var flipped = e
    flipped.base.supportsReasoning = false
    flipped.overrides = old
    checkEq("PRE-FIX a later vendor flip wins", flipped.effectiveSupportsReasoning, false)
    var kept = e
    kept.base.supportsReasoning = false
    kept.overrides = saved
    checkEq("POST-FIX the user's toggle survives", kept.effectiveSupportsReasoning, true)
}

print("\n▶️  4. untouched fields still inherit vendor updates")
do {
    let e = Entry(base: Base(contextWindow: 128_000, supportsReasoning: false, modality: textOnly),
                  overrides: Overrides())
    let f = sheetFields(e)
    let saved = saveGate(entry: e, ctxText: f.ctxText, thinking: f.thinking, modality: f.modality)
    check("a toggle left alone records no override", saved.supportsReasoning == nil)
    check("modality left alone records no override", saved.modality == nil)

    var bumped = e
    bumped.base.supportsReasoning = true
    bumped.overrides = saved
    checkEq("…so a vendor capability bump still flows through",
            bumped.effectiveSupportsReasoning, true)

    let toggled = saveGate(entry: e, ctxText: f.ctxText, thinking: true, modality: f.modality)
    checkEq("flipping the toggle records it", toggled.supportsReasoning, true)
}

print("\n▶️  5. shipping source still carries the fix")
do {
    let src = codeOnly(source("Views/Providers/ProviderInstanceDetailView.swift"))
    if src.isEmpty { print("  ⏭  source not readable") } else {
        check("contextWindow is recorded unconditionally from the typed value",
              src.contains("newOverrides.contextWindow = typedContextWindow"))
        check("…and the old base comparison is gone",
              !src.contains("if typedContextWindow != entry.baseModel.contextWindow {"))
        check("modality baselines against the EFFECTIVE value",
              src.contains("let baselineModality = entry.model.modalityOverride"))
        check("…and keeps an existing override alive",
              src.contains("|| entry.overrides.modalityOverride != nil {"))
        check("thinking baselines against the EFFECTIVE value",
              src.contains("let baselineThinking = entry.model.supportsReasoning ?? false"))
        check("…and keeps an existing override alive",
              src.contains("|| entry.overrides.supportsReasoning != nil {"))
        check("baseModel is still copied through untouched",
              src.contains("contextWindow: entry.baseModel.contextWindow,"))
    }
}

print("")
if failures == 0 { print("✅ ALL PASSED") } else { print("❌ \(failures) FAILURE(S)") }
exit(failures == 0 ? 0 : 1)
