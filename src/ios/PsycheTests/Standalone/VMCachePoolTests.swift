//
//  VMCachePoolTests.swift
//  Psyche
//

import Foundation

/// The sources that used to be the single file Agent/Chat/AIChatViewModel.swift - the class body plus
/// the AIChatViewModel+<Concern>.swift files it was split into (the older extension files are not
/// included).
func chatViewModelSource() -> String {
    let chat = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Agent/Chat")
    let names = ["AIChatViewModel", "AIChatViewModel+Lifecycle", "AIChatViewModel+ContextUsage",
                 "AIChatViewModel+StreamingUI", "AIChatViewModel+Speech", "AIChatViewModel+AutoPlayAudio",
                 "AIChatViewModel+SystemPrompt", "AIChatViewModel+Send", "AIChatViewModel+Rerun",
                 "AIChatViewModel+EditMessage", "AIChatViewModel+Cancel", "AIChatViewModel+PromptQueue",
                 "AIChatViewModel+DebugDumps", "AIChatViewModel+TurnCompletion", "AIChatViewModel+AgentLoop",
                 "AIChatViewModel+ThinkingLevel", "LLMProviderError"]
    return names.compactMap { try? String(contentsOf: chat.appendingPathComponent($0 + ".swift"), encoding: .utf8) }
        .joined(separator: "\n")
}

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}
func checkEq<T: Equatable>(_ label: String, _ a: T, _ b: T) {
    if a == b { print("  ✅ \(label)") }
    else { print("  ❌ \(label)\n     expected: \(b)\n     actual:   \(a)"); failures += 1 }
}

// MARK: - Reproduced: two-pool LRU (ViewModelCache)

enum PoolKind: String { case normal, child }

final class Cache {
    var cache: [String: Int] = [:]
    var lruOrder: [String] = []
    var poolKinds: [String: PoolKind] = [:]
    var evicted: [String] = []
    var cancelled: [String] = []
    /// Sessions the guards refuse to evict.
    var processing: Set<String> = []
    var activeChildrenOf: Set<String> = []
    var foreground: String?

    static let softCap = 6
    static let childSoftCap = 10

    func poolKind(_ s: String) -> PoolKind { poolKinds[s] ?? .normal }

    func getOrCreate(_ s: String, kind: PoolKind = .normal) {
        if kind == .child, poolKinds[s] == nil, cache[s] == nil { poolKinds[s] = .child }
        if cache[s] == nil { cache[s] = 1 }
        touch(s)
        evictIfOverCap()
    }
    func touch(_ s: String) { lruOrder.removeAll { $0 == s }; lruOrder.append(s) }

    func isEvictable(_ s: String) -> Bool {
        if processing.contains(s) { return false }
        if s == foreground { return false }
        if activeChildrenOf.contains(s) { return false }
        return true
    }
    func evictIfOverCap() {
        evictPool(.normal, cap: Self.softCap)
        evictPool(.child, cap: Self.childSoftCap)
    }
    func evictPool(_ kind: PoolKind, cap: Int) {
        let members = lruOrder.filter { poolKind($0) == kind && cache[$0] != nil }
        guard members.count > cap else { return }
        var overflow = members.count - cap
        for s in members where overflow > 0 {
            guard cache[s] != nil, isEvictable(s) else { continue }
            evicted.append(s)
            cache.removeValue(forKey: s); poolKinds.removeValue(forKey: s)
            lruOrder.removeAll { $0 == s }
            overflow -= 1
        }
    }
    var normalCount: Int { cache.keys.filter { poolKind($0) == .normal }.count }
    var childCount: Int { cache.keys.filter { poolKind($0) == .child }.count }
}

print("\n[1] Normal pool holds exactly 6")
let a = Cache()
for i in 1...9 { a.getOrCreate("n\(i)") }
checkEq("resident normals capped at 6", a.normalCount, 6)
checkEq("the 3 oldest were evicted", a.evicted, ["n1", "n2", "n3"])
check("newest survives", a.cache["n9"] != nil)
check("capacity eviction cancelled nothing", a.cancelled.isEmpty)

print("\n[2] Child pool holds 10, independently")
let b = Cache()
for i in 1...14 { b.getOrCreate("c\(i)", kind: .child) }
checkEq("resident children capped at 10", b.childCount, 10)
checkEq("4 oldest children evicted", b.evicted.count, 4)

print("\n[3] Children never spend the normal budget (the point of the split)")
let c = Cache()
for i in 1...6 { c.getOrCreate("n\(i)") }
checkEq("6 normals resident", c.normalCount, 6)
for i in 1...10 { c.getOrCreate("c\(i)", kind: .child) }
checkEq("still 6 normals — none evicted by children", c.normalCount, 6)
checkEq("no normal session was evicted", c.evicted.filter { $0.hasPrefix("n") }.count, 0)
checkEq("children resident", c.childCount, 10)
for i in 7...12 { c.getOrCreate("n\(i)") }
checkEq("children untouched by normal churn", c.childCount, 10)

print("\n[4] Guards still refuse — including the 761be79da one")
let d = Cache()
for i in 1...6 { d.getOrCreate("n\(i)") }
d.activeChildrenOf.insert("n1")
d.processing.insert("n2")
d.foreground = "n3"
for i in 7...9 { d.getOrCreate("n\(i)") }
check("session with live children NOT evicted", d.evicted.contains("n1"), false)
check("processing session NOT evicted", d.evicted.contains("n2"), false)
check("foreground session NOT evicted", d.evicted.contains("n3"), false)
check("an unprotected older session WAS evicted", d.evicted.contains("n4"))
check("still nothing cancelled", d.cancelled.isEmpty)

print("\n[5] Re-entering a child does not promote it to the normal pool")
let e = Cache()
e.getOrCreate("c1", kind: .child)
e.getOrCreate("c1")
checkEq("c1 stays in the child pool", e.poolKind("c1").rawValue, "child")

print("\n[5b] A normal session cannot be re-tagged into the child pool (FIND-01)")
let f = Cache()
f.getOrCreate("n1")
f.getOrCreate("n1", kind: .child)
checkEq("stays in the normal pool", f.poolKind("n1").rawValue, "normal")
checkEq("still counted as a normal", f.normalCount, 1)
checkEq("and not as a child", f.childCount, 0)
f.getOrCreate("c1", kind: .child)
f.getOrCreate("c1")
checkEq("child not promoted to normal", f.poolKind("c1").rawValue, "child")
f.getOrCreate("c2", kind: .child)
checkEq("first-touch child tag applies", f.poolKind("c2").rawValue, "child")
let g = Cache()
for i in 1...6 { g.getOrCreate("n\(i)") }
g.getOrCreate("n1", kind: .child)
g.getOrCreate("n7")
checkEq("normal pool still capped at 6", g.normalCount, 6)
checkEq("no session leaked into the child pool", g.childCount, 0)
check("eviction victim is a normal session", g.evicted.allSatisfy { $0.hasPrefix("n") })
checkEq("exactly one normal was evicted", g.evicted.count, 1)
check("n1 still resident and still normal",
      g.cache["n1"] != nil && g.poolKind("n1") == .normal)

// MARK: - Reproduced: renderer LRU

final class RendererCache {
    var map: [UUID: Int] = [:]
    var lru: [UUID] = []
    let cap = 80
    func touch(_ id: UUID) {
        if let i = lru.firstIndex(of: id) { lru.remove(at: i) }
        lru.append(id)
        while lru.count > cap, let oldest = lru.first {
            lru.removeFirst(); map.removeValue(forKey: oldest)
        }
    }
    func put(_ id: UUID) { map[id] = 1; touch(id) }
    func drop(_ id: UUID) {
        guard map.removeValue(forKey: id) != nil else { return }
        if let i = lru.firstIndex(of: id) { lru.remove(at: i) }
    }
    func dropAll() -> Int { let n = map.count; map.removeAll(); lru.removeAll(); return n }
}

print("\n[6] Renderer cache is bounded and drainable")
let r = RendererCache()
var ids: [UUID] = []
for _ in 0..<200 { let id = UUID(); ids.append(id); r.put(id) }
checkEq("bounded at the cap (was unbounded)", r.map.count, 80)
check("oldest entry evicted", r.map[ids[0]] == nil)
check("newest entry resident", r.map[ids[199]] != nil)
let keep = ids[150]
r.touch(keep)
for _ in 0..<40 { r.put(UUID()) }
check("recently used entry survives churn", r.map[keep] != nil)
r.drop(keep)
check("dropping one entry works", r.map[keep] == nil)
check("dropping an unknown id is a no-op", { r.drop(UUID()); return true }())
checkEq("dropAll clears everything", { _ = r.dropAll(); return r.map.count }(), 0)
checkEq("…and its LRU too", r.lru.count, 0)

print("\n[7] Shipping sources match these assumptions")
func source(_ rel: String) -> String {
    let here = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: here.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}

/// The markdown renderer module (Views/Chat/Markdown/, formerly the single file
/// SelectableMarkdownView.swift), read as one text with its files in path order.
func markdownModuleSource() -> String {
    let dir = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Views/Chat/Markdown")
    let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
        .filter { $0.pathExtension == "swift" }
        .sorted { $0.path < $1.path }
    return files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
}

let life = source("Agent/Chat/ChatLifecycleSupport.swift")
let vm = chatViewModelSource()
let md = markdownModuleSource()
let helper = source("Agent/Jobs/HelperRunner.swift")
let sheet = source("Views/Chat/HelperSheet.swift")
if life.isEmpty {
    print("  ⏭  sources not readable from this sandbox")
} else {
    check("caps are slots+4 (=10) and 10",
          life.contains("static var softCap: Int { ConcurrencyLimits.sessionSlots + normalIdleHeadroom }")
          && life.contains("static let normalIdleHeadroom = 4")
          && life.contains("static let shippingSessionSlots = 6")
          && life.contains("static let childSoftCap: Int = 10"))
    check("eviction releases, not cancels", life.contains("vm.releaseForEviction()"))
    check("no cancel remains on the capacity path",
          life.contains("private func evict(_ sessionId: String, vm: AIChatViewModel, reason: String) {\n        vm.cancel()"), false)
    check("session DELETE still cancels (deliberate)", life.contains("removed.cancel()"))
    check("761be79da active-child guard retained",
          life.contains("if AgentJobRegistry.shared.hasActiveChildren(parent: sessionId) { return false }"))
    check("pools swept separately", life.contains("evictPool(.normal, cap: Self.softCap, keeping: keeping)")
                                  && life.contains("evictPool(.child, cap: Self.childSoftCap, keeping: keeping)"))
    check("memory warning also drains renderers", life.contains("SelectableMarkdownView.dropAllRenderers()"))
    check("releaseForEviction exists and frees render state",
          vm.contains("func releaseForEviction()") && vm.contains("releaseRenderState()"))
    check("release does NOT touch the job registry",
          vm.contains("func releaseForEviction() {\n        releaseRenderState()"))
    check("renderer cache has a cap", md.contains("rendererCacheCap = 80"))
    check("renderer drop-one exists", md.contains("static func dropRenderer(for messageId: UUID)"))
    check("renderer drop-all exists", md.contains("static func dropAllRenderers() -> Int"))
    check("child VMs created in the child pool",
          helper.contains("getOrCreate(for: childId, kind: .child)"))
    check("pool tag is sticky (guarded on both nil checks)",
          life.contains("if poolKinds[sessionId] == nil, cache[sessionId] == nil,\n           kind == .child || Self.isChildJobSession(sessionId) {"))
    check("unconditional re-tag is gone",
          life.contains("if kind == .child { poolKinds[sessionId] = .child }"), false)
    check("child sheet schedules a deferred release, not an immediate one",
          sheet.contains("scheduleRenderStateRelease()"))
    check("immediate synchronous release is gone",
          sheet.contains("childVM?.releaseRenderState()\n        }"), false)
    check("release is skipped while the agent is streaming",
          sheet.contains("guard !vm.isProcessing else { return }"))
    check("release is cancellable and cancelled on reopen",
          sheet.contains("releaseTask?.cancel()") && sheet.contains(".onAppear {"))
    check("release waits out the dismiss animation",
          sheet.contains("try? await Task.sleep(nanoseconds: 700_000_000)"))
}

print("\n\(failures == 0 ? "✅ ALL PASSED" : "❌ \(failures) FAILURE(S)")")
exit(failures == 0 ? 0 : 1)
