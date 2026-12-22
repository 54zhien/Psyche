#!/usr/bin/env swift
import Foundation

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool = true) {
    if actual == expected { print("  ✅ \(label)") }
    else { print("  ❌ \(label) — expected \(expected), got \(actual)"); failures += 1 }
}

let repo = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
func read(_ rel: String) -> String {
    (try? String(contentsOf: repo.appendingPathComponent(rel), encoding: .utf8)) ?? ""
}

// MARK: - 1. basename rule (ported)
print("▶️  1. argv[0] basename matches the kernel's dispatch rule")
func basename(_ argv0: String) -> String {
    let t = argv0.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return "" }
    return (t as NSString).lastPathComponent
}
check("absolute path", basename("/usr/local/bin/apple-healthkit") == "apple-healthkit")
check("arbitrary prefix", basename("/tmp/x/apple-photos") == "apple-photos")
check("dot-slash", basename("./apple-clipboard") == "apple-clipboard")
check("dot-dot traversal", basename("/bin/../usr/local/bin/apple-location") == "apple-location")
check("bare", basename("apple-calendar") == "apple-calendar")
check("similar name is a different program", basename("/usr/bin/apple-photos-extra") != "apple-photos")

// MARK: - 2. registrations use the gate
print("\n▶️  2. every offload registration goes through noff_add_gated_handler")
let offloadsDir = repo.appendingPathComponent("src/ios/NativeOffloads")
let mFiles = (try? FileManager.default.contentsOfDirectory(atPath: offloadsDir.path))?
    .filter { $0.hasSuffix(".m") } ?? []
var rawAdds: [String] = []
var gatedAdds = 0
for file in mFiles {
    let src = read("src/ios/NativeOffloads/" + file)
    if file != "NativeOffloadUtils.m" {
        for line in src.components(separatedBy: "\n")
        where line.contains("native_offload_add_handler(") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
            rawAdds.append("\(file): \(line.trimmingCharacters(in: .whitespaces))")
        }
    }
    gatedAdds += src.components(separatedBy: "noff_add_gated_handler(").count - 1
}
check("no un-gated registrations remain", rawAdds.isEmpty)
for r in rawAdds { print("     \(r)") }
check("gated registrations exist (\(gatedAdds))", gatedAdds >= 25)
check("NativeOffloadUtils implements the wrapper",
      read("src/ios/NativeOffloads/NativeOffloadUtils.m").contains("int noff_add_gated_handler("))

// MARK: - 3. the gate is real
print("\n▶️  3. NativeOffloadUtils asks the Swift gate on the guest thread")
let utils = read("src/ios/NativeOffloads/NativeOffloadUtils.m")
check("trampoline looks up the handler by argv[0] basename",
      utils.contains("noff_gated_basename") && utils.contains("strrchr(invoked, '/')"))
check("trampoline blocks before dispatch",
      utils.contains("if (!noff_offload_permission_allowed(basename, denial, sizeof(denial)))"))
check("permission check passes the caller's fs_context",
      utils.contains("[OffloadDispatchGate evaluateWithCommand:name")
      && utils.contains("fsContext:noff_current_fs_context()]"))
check("denied dispatch returns the auth-denied exit code",
      utils.contains("return NOFF_EXIT_AUTH_DENIED;"))
check("unknown registration fails closed",
      utils.contains("offload dispatch blocked: unrecognized command"))
check("handlers are registered as the trampoline",
      utils.contains("return native_offload_add_handler(name, noff_gated_trampoline);"))

let gate = read("src/ios/Agent/Offload/OffloadDispatchGate.swift")
check("gate resolves the issuing session from fs_context",
      gate.contains("ISHExecutionCoordinator.callerSessionId(fsContext: fsContext)"))
check("gate runs the blocking permission check",
      gate.contains("OffloadPermissionManager.shared.checkPermission("))
check("gate bounds the wait", gate.contains("semaphore.wait(timeout:"))
check("gate denies on timeout", gate.contains("\"allowed\": false"))

// MARK: - 4. safer default
print("\n▶️  4. unconfigured privacy commands default to Ask Once")
let manager = read("src/ios/Agent/Offload/OffloadPermissionManager.swift")
check("defaultLevel exists", manager.contains("static func defaultLevel(for command: String)"))
check("privacy commands default to askOnce",
      manager.contains("return info.showInSettings ? .askOnce : .bypass"))
check("explicit user choice is read as an object, not integer-for-key",
      manager.contains("defaults.object(forKey: defaultsKey(for: command)) as? Int"))
check("existing installs are migrated once",
      manager.contains("migrateUnsetDefaultsIfNeeded()")
      && manager.contains("offloadPermission.defaultsMigratedToAskOnce"))

print("")
if failures == 0 { print("✅ ALL PASSED") } else { print("❌ \(failures) FAILURE(S)") }
exit(failures == 0 ? 0 : 1)
