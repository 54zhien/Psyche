//
//  VisionModalityFreshnessTests.swift
//  Psyche
//

import Foundation

var failures = 0
func check(_ l: String, _ a: Bool, _ e: Bool = true) {
    if a == e { print("  ✅ \(l)") } else { print("  ❌ \(l) — expected \(e), got \(a)"); failures += 1 }
}
func checkEq<T: Equatable>(_ l: String, _ a: T, _ b: T) {
    if a == b { print("  ✅ \(l)") } else { print("  ❌ \(l)\n     expected: \(b)\n     actual:   \(a)"); failures += 1 }
}

// MARK: - Ported types

struct Modality: OptionSet, Equatable {
    let rawValue: Int
    static let textInput  = Modality(rawValue: 1 << 0)
    static let imageInput = Modality(rawValue: 1 << 1)
    static let pdfInput   = Modality(rawValue: 1 << 2)
    static let textOutput = Modality(rawValue: 1 << 3)
    static let textOnly: Modality = [.textInput, .textOutput]
    static let vision: Modality = [.textInput, .imageInput, .pdfInput, .textOutput]
}

struct LLMModel {
    var id: String
    var displayName: String
    var provider: String
    var modalityOverride: Modality?
    /// Mirrors LLMModel.capabilities: an explicit modality wins, else the provider table, else textOnly.
    var capabilities: Modality {
        if let o = modalityOverride { return o }
        return ["Anthropic": .vision, "Google": .vision, "OpenAI": .vision][provider] ?? .textOnly
    }
}

struct Overrides: Equatable { var modalityOverride: Modality? = nil; var displayName: String? = nil
    var isEmpty: Bool { modalityOverride == nil && displayName == nil } }

struct ModelEntry {
    var uuid: String
    var providerInstanceId: String
    var baseModel: LLMModel
    var overrides = Overrides()
    var isCustom = false
    var isHidden = false

    /// The composite id the group's memberEntryIds hold.
    var id: String { uuid }
    /// Verbatim from ModelEntry.model - overrides layered over the fresh base.
    var model: LLMModel {
        guard !overrides.isEmpty else { return baseModel }
        var m = baseModel
        m.modalityOverride = overrides.modalityOverride ?? baseModel.modalityOverride
        m.displayName = overrides.displayName ?? baseModel.displayName
        return m
    }
    var hasImageInput: Bool { model.capabilities.contains(.imageInput) }
}

struct Instance { var id: String; var isEnabled = true }
enum Strategy { case fallback, loadBalance }
struct Group { var id: String; var memberEntryIds: [String]; var strategy: Strategy = .fallback }

final class Store {
    var entries: [ModelEntry] = []
    var instances: [Instance] = []
    var groups: [Group] = []
    var visionGroupId: String?

    func entry(for id: String) -> ModelEntry? { entries.first { $0.id == id } }
    func instance(for id: String) -> Instance? { instances.first { $0.id == id } }
    func group(for id: String) -> Group? { groups.first { $0.id == id } }

    /// Verbatim from VisionGroupResolver.candidates(seed:).
    func candidates(seed: Int = 0) -> [ModelEntry] {
        guard let gid = visionGroupId, let group = group(for: gid) else { return [] }
        var members = group.memberEntryIds.compactMap { entryId -> ModelEntry? in
            guard let entry = entry(for: entryId),
                  !entry.isHidden,
                  entry.model.capabilities.contains(.imageInput),
                  let instance = instance(for: entry.providerInstanceId),
                  instance.isEnabled else { return nil }
            return entry
        }
        if group.strategy == .loadBalance, members.count > 1 {
            let offset = abs(seed) % members.count
            members = Array(members[offset...] + members[..<offset])
        }
        return members
    }
    var isConfigured: Bool { !candidates().isEmpty }

    /// The part of ProviderConfigStore.replaceEntries that matters here: the entry is REBUILT from the
    /// freshly fetched model, reusing the prior uuid, overrides, isHidden and userModifiedAt.
    func replaceEntries(for instanceId: String, models: [LLMModel]) {
        let existing = entries.filter { $0.providerInstanceId == instanceId }
        var existingByModelId: [String: ModelEntry] = [:]
        for e in existing {
            if let prev = existingByModelId[e.baseModel.id], e.isCustom && !prev.isCustom { continue }
            existingByModelId[e.baseModel.id] = e
        }
        entries.removeAll { $0.providerInstanceId == instanceId }
        let refreshedIds = Set(models.map(\.id))
        entries.append(contentsOf: models.map { model in
            let prior = existingByModelId[model.id]
            return ModelEntry(uuid: prior?.uuid ?? UUID().uuidString,
                              providerInstanceId: instanceId,
                              baseModel: model,
                              overrides: prior?.overrides ?? Overrides(),
                              isCustom: false,
                              isHidden: prior?.isHidden ?? false)
        })
        entries.append(contentsOf: existing.filter { $0.isCustom && !refreshedIds.contains($0.baseModel.id) })
    }
}

// MARK: - Fixture

let instanceId = "inst-deepseek"
func makeStore(flashSeesImages: Bool) -> Store {
    let s = Store()
    s.instances = [Instance(id: instanceId)]
    let flash = LLMModel(id: "deepseek-v4.1-flash", displayName: "DeepSeek V4.1 Flash",
                         provider: "DeepSeek",
                         modalityOverride: flashSeesImages ? .vision : .textOnly)
    let claude = LLMModel(id: "claude-opus-5", displayName: "Claude Opus 5",
                          provider: "Anthropic", modalityOverride: nil)
    s.entries = [
        ModelEntry(uuid: "u-flash", providerInstanceId: instanceId, baseModel: flash),
        ModelEntry(uuid: "u-claude", providerInstanceId: instanceId, baseModel: claude),
    ]
    s.groups = [Group(id: "g-vision", memberEntryIds: ["u-flash", "u-claude"])]
    s.visionGroupId = "g-vision"
    return s
}


print("\n[1] The reported case: a refresh that ADDS vision flips the resolver")

let store = makeStore(flashSeesImages: false)
check("before the refresh, Flash is text-only", store.entry(for: "u-flash")!.hasImageInput, false)
checkEq("…so it is not a Vision-Group candidate",
        store.candidates().map(\.uuid), ["u-claude"])

store.replaceEntries(for: instanceId, models: [
    LLMModel(id: "deepseek-v4.1-flash", displayName: "DeepSeek V4.1 Flash",
             provider: "DeepSeek", modalityOverride: .vision),
    LLMModel(id: "claude-opus-5", displayName: "Claude Opus 5", provider: "Anthropic"),
])
check("after the refresh, Flash reports image input", store.entry(for: "u-flash")!.hasImageInput)
checkEq("…and is now a candidate, in the group's own order",
        store.candidates().map(\.uuid), ["u-flash", "u-claude"])
check("the user never touched the group", store.group(for: "g-vision")!.memberEntryIds == ["u-flash", "u-claude"])

print("\n[2] Membership survives because the uuid is REUSED, not regenerated")

checkEq("the entry keeps its uuid across a refresh", store.entry(for: "u-flash")?.uuid, "u-flash")
check("…so the group's member id still resolves", store.entry(for: "u-flash") != nil)
checkEq("the base model was genuinely replaced, not merged",
        store.entry(for: "u-flash")?.baseModel.modalityOverride, .vision)

let dropped = makeStore(flashSeesImages: true)
dropped.replaceEntries(for: instanceId, models: [
    LLMModel(id: "claude-opus-5", displayName: "Claude Opus 5", provider: "Anthropic"),
])
check("a dropped model leaves its member id dangling", dropped.entry(for: "u-flash") == nil)
checkEq("…and candidates() skips it instead of failing",
        dropped.candidates().map(\.uuid), ["u-claude"])
check("the group still reads as configured thanks to the surviving member", dropped.isConfigured)

print("\n[3] A refresh that REMOVES vision flips it back")

let losing = makeStore(flashSeesImages: true)
checkEq("initially both members are candidates",
        losing.candidates().map(\.uuid), ["u-flash", "u-claude"])
losing.replaceEntries(for: instanceId, models: [
    LLMModel(id: "deepseek-v4.1-flash", displayName: "DeepSeek V4.1 Flash",
             provider: "DeepSeek", modalityOverride: .textOnly),
    LLMModel(id: "claude-opus-5", displayName: "Claude Opus 5", provider: "Anthropic"),
])
checkEq("after the refresh only the vision model remains",
        losing.candidates().map(\.uuid), ["u-claude"])
losing.replaceEntries(for: instanceId, models: [
    LLMModel(id: "deepseek-v4.1-flash", displayName: "DeepSeek V4.1 Flash",
             provider: "DeepSeek", modalityOverride: .textOnly),
    LLMModel(id: "claude-opus-5", displayName: "Claude Opus 5",
             provider: "Anthropic", modalityOverride: .textOnly),
])
check("a group with no image-capable member reads as NOT configured", losing.isConfigured, false)
checkEq("…and offers no candidates", losing.candidates().count, 0)

print("\n[4] A user override still wins over the live catalog, in both directions")

let overridden = makeStore(flashSeesImages: false)
overridden.entries[0].overrides.modalityOverride = .vision
check("a user-forced vision override makes a text-only model a candidate",
      overridden.candidates().map(\.uuid).contains("u-flash"))
overridden.replaceEntries(for: instanceId, models: [
    LLMModel(id: "deepseek-v4.1-flash", displayName: "DeepSeek V4.1 Flash",
             provider: "DeepSeek", modalityOverride: .textOnly),
    LLMModel(id: "claude-opus-5", displayName: "Claude Opus 5", provider: "Anthropic"),
])
checkEq("the override survives the refresh",
        overridden.entry(for: "u-flash")?.overrides.modalityOverride, .vision)
check("…and still wins over the refreshed text-only base",
      overridden.entry(for: "u-flash")!.hasImageInput)
checkEq("…while the BASE still records what the catalog said",
        overridden.entry(for: "u-flash")?.baseModel.modalityOverride, .textOnly)

let forcedOff = makeStore(flashSeesImages: true)
forcedOff.entries[0].overrides.modalityOverride = .textOnly
check("a user-forced text-only override excludes an otherwise vision model",
      forcedOff.candidates().map(\.uuid).contains("u-flash"), false)
forcedOff.replaceEntries(for: instanceId, models: [
    LLMModel(id: "deepseek-v4.1-flash", displayName: "DeepSeek V4.1 Flash",
             provider: "DeepSeek", modalityOverride: .vision),
    LLMModel(id: "claude-opus-5", displayName: "Claude Opus 5", provider: "Anthropic"),
])
check("…and the refresh does not undo the user's choice",
      forcedOff.entry(for: "u-flash")!.hasImageInput, false)

print("\n[5] The other filter conditions are also read live, not snapshotted")

let live = makeStore(flashSeesImages: true)
checkEq("both members are candidates", live.candidates().count, 2)
live.instances[0].isEnabled = false
checkEq("disabling the instance empties the candidate list immediately",
        live.candidates().count, 0)
check("…so the group reads as not configured", live.isConfigured, false)
live.instances[0].isEnabled = true
checkEq("re-enabling restores it with no refresh", live.candidates().count, 2)
live.entries[0].isHidden = true
checkEq("hiding an entry removes just that member",
        live.candidates().map(\.uuid), ["u-claude"])
live.entries[0].isHidden = false
live.entries[0].isHidden = true
live.replaceEntries(for: instanceId, models: [
    LLMModel(id: "deepseek-v4.1-flash", displayName: "F", provider: "DeepSeek", modalityOverride: .vision),
    LLMModel(id: "claude-opus-5", displayName: "C", provider: "Anthropic"),
])
check("isHidden survives the refresh", live.entry(for: "u-flash")?.isHidden == true)
checkEq("…so the hidden member stays out", live.candidates().map(\.uuid), ["u-claude"])

let lb = makeStore(flashSeesImages: true)
lb.groups[0].strategy = .loadBalance
checkEq("seed 0 keeps author order", lb.candidates(seed: 0).map(\.uuid), ["u-flash", "u-claude"])
checkEq("seed 1 rotates", lb.candidates(seed: 1).map(\.uuid), ["u-claude", "u-flash"])
lb.entries[0].overrides.modalityOverride = .textOnly
checkEq("a member that drops out changes the rotation base, not just the order",
        lb.candidates(seed: 1).map(\.uuid), ["u-claude"])
let unbound = makeStore(flashSeesImages: true)
unbound.visionGroupId = nil
checkEq("no vision group pointer → no candidates", unbound.candidates().count, 0)
check("…and not configured", unbound.isConfigured, false)

print("\n[6] Source-grep drift guard")

func source(_ rel: String) -> String {
    var root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    while !FileManager.default.fileExists(atPath: root.appendingPathComponent(rel).path),
          root.pathComponents.count > 1 { root.deleteLastPathComponent() }
    return (try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
let resolver = source("src/ios/Providers/VisionGroupResolver.swift")
let storeSrc = ["ProviderConfig.swift","ProviderConfigStore.swift","ProviderConfigStore+Instances.swift","ProviderConfigStore+Entries.swift","ProviderConfigStore+Groups.swift","ProviderConfigStore+BulkUpdate.swift","ProviderConfigStore+ShadowVoice.swift","ProviderConfigStore+ModelRefresh.swift","ProviderConfigStore+ThinkingRules.swift","ModelRefreshSupport.swift","ProviderKeychainHelper.swift"].map { source("src/ios/Providers/" + $0) }.joined(separator: "\n")
let entrySrc = source("src/ios/Providers/ModelEntry.swift")
check("VisionGroupResolver read", !resolver.isEmpty)
check("ProviderConfigStore read", !storeSrc.isEmpty)
check("ModelEntry read", !entrySrc.isEmpty)

check("candidates() looks each member up in the store on every call",
      resolver.contains("guard let entry = store.entry(for: entryId),"))
check("…and reads the EFFECTIVE model's modalities, not baseModel's",
      resolver.contains("entry.model.capabilities.supportedModalities.contains(.imageInput)"))
check("…never entry.baseModel.capabilities",
      resolver.contains("entry.baseModel.capabilities"), false)
check("the store is read fresh inside candidates(), not captured",
      resolver.contains("let store = ProviderConfigStore.shared"))
check("there is no memoized candidate array",
      resolver.contains("cachedCandidates") || resolver.contains("private static var candidatesCache"), false)
check("isConfigured is derived from candidates() every read",
      resolver.contains("let configured = !candidates().isEmpty"))
check("the only cached value is the isConfigured mirror, set from the live read",
      resolver.contains("ConfiguredMirror.shared.set(configured)"))
check("…and it is refreshable from a MainActor context",
      resolver.contains("static func refreshConfiguredMirror()"))
check("candidates()' body still does not probe the Keychain", {
    guard let r = resolver.range(of: "static func candidates(seed: Int = 0) -> [ModelEntry] {") else { return true }
    let body = String(resolver[r.upperBound...]).prefix(900)
    return body.contains("hasAnyCredential")
}(), false)

check("replaceEntries reuses the prior uuid", storeSrc.contains("uuid: prior?.uuid ?? UUID().uuidString"))
check("…rebuilds the model from the freshly fetched one",
      storeSrc.contains("var resolved = model.withInferredModality()")
        && storeSrc.contains("model: resolved,"))
check("…and carries the user's overrides forward",
      storeSrc.contains("overrides: prior?.overrides ?? ModelOverrides(),"))
check("…and isHidden", storeSrc.contains("isHidden: prior?.isHidden ?? false,"))
check("the lookup that pairs old and new is by baseModel.id",
      storeSrc.contains("existingByModelId[entry.baseModel.id] = entry"))

check("ModelEntry.model applies the modality override over baseModel",
      entrySrc.contains("modalityOverride: overrides.modalityOverride ?? baseModel.modalityOverride"))
check("…and short-circuits to baseModel when there are no overrides",
      entrySrc.contains("guard !overrides.isEmpty else { return baseModel }"))

print("")
if failures == 0 { print("✅ ALL PASSED") } else { print("❌ \(failures) FAILED") }
exit(failures == 0 ? 0 : 1)
