#!/usr/bin/env swift
import Foundation

var failures = 0
func check(_ label: String, _ cond: Bool) {
    print(cond ? "  ✅ \(label)" : "  ❌ \(label)")
    if !cond { failures += 1 }
}
let iosRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
func source(_ rel: String) -> String {
    (try? String(contentsOf: iosRoot.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}
func between(_ s: String, _ a: String, _ b: String) -> String? {
    guard let r0 = s.range(of: a), let r1 = s.range(of: b, range: r0.upperBound..<s.endIndex) else { return nil }
    return String(s[r0.upperBound..<r1.lowerBound])
}

let executor = source("iSH/ISHShellExecutor.m")
guard !executor.isEmpty else { print("❌ ISHShellExecutor.m not found"); exit(1) }

let body = between(executor, "+ (void)killProcessGroup:(int)pid {", "\n}\n\n#pragma mark - Finalisation") ?? ""
check("killProcessGroup body found", !body.isEmpty)

print("[1] Root group is NULL-checked")
let guardText = "if (rootTask->group != NULL) {"
let derefText = "pgid = rootTask->group->pgid;"
check("the root group is guarded", body.contains(guardText))
if let g = body.range(of: guardText), let d = body.range(of: derefText) {
    check("the guard precedes the root group dereference", g.lowerBound < d.lowerBound)
} else {
    check("root guard and dereference both present", false)
}
check("pid <= 1 is still refused before any lookup", body.contains("if (pid <= 1) {"))

print("[2] Every group deref in the file is guarded")
let groupLines = executor.split(separator: "\n").map(String.init).filter {
    let t = $0.trimmingCharacters(in: .whitespaces)
    return t.contains("->group") && !t.hasPrefix("//") && !t.hasPrefix("*") && !t.hasPrefix("/*")
}
var unguarded: [String] = []
var rootDerefs = 0
for line in groupLines {
    if line.contains("pgid = rootTask->group->pgid;") {
        rootDerefs += 1
        continue
    }
    if line.contains("->group->pgid") && !line.contains("group != NULL") {
        unguarded.append(line)
    }
}
check("exactly one root group dereference exists", rootDerefs == 1)
check("no unguarded group->pgid dereference remains in the file", unguarded.isEmpty)
if !unguarded.isEmpty { print(unguarded.joined(separator: "\n")) }

check("the SIGTERM sweep guards the per-task group",
      body.contains("BOOL byPgid = (pgid != 0 && t->group != NULL && t->group->pgid == pgid);"))
check("the deferred SIGKILL sweep guards the per-task group",
      body.contains("BOOL byPgid = (capturedPgid != 0 && t->group != NULL && t->group->pgid == capturedPgid);"))

print("[3] Deferred pass still re-verifies the pid identity")
check("the delayed block compares the task pointer before sweeping",
      body.contains("if (still != capturedRoot) {")
      && body.contains("struct task *still = pid_get_task((dword_t)capturedPid);"))

print("[4] The race window is documented")
check("the task_destroy window is named next to the guard",
      body.contains("task_destroy") && body.contains("zeroes"))

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
