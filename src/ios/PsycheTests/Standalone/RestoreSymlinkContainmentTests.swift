//
//  RestoreSymlinkContainmentTests.swift
//  Psyche
//

import Foundation

// MARK: - Code under test (verbatim from BackupImporter+Categories.swift)

func isContained(_ url: URL, within root: URL) -> Bool {
    let base = root.standardizedFileURL.resolvingSymlinksInPath().path
    let target = url.standardizedFileURL.resolvingSymlinksInPath().path
    return target == base || target.hasPrefix(base.hasSuffix("/") ? base : base + "/")
}

// MARK: - Harness

var failures = 0
func check(_ label: String, _ actual: Bool, _ expected: Bool) {
    if actual == expected {
        print("  ✅ \(label)")
    } else {
        print("  ❌ \(label) — expected \(expected), got \(actual)")
        failures += 1
    }
}

let fm = FileManager.default
let sandbox = fm.temporaryDirectory
    .appendingPathComponent("restore-containment-\(UUID().uuidString)")
let root = sandbox.appendingPathComponent("category-root")
let outside = sandbox.appendingPathComponent("outside")

try! fm.createDirectory(at: root, withIntermediateDirectories: true)
try! fm.createDirectory(at: outside, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: sandbox) }

let victim = outside.appendingPathComponent("victim.txt")
try! "victim".write(to: victim, atomically: true, encoding: .utf8)

let normalDir = root.appendingPathComponent("sessions")
try! fm.createDirectory(at: normalDir, withIntermediateDirectories: true)

let escapeDir = root.appendingPathComponent("escape-dir")
try! fm.createSymbolicLink(at: escapeDir, withDestinationURL: outside)

let escapeLeaf = root.appendingPathComponent("escape-leaf.txt")
try! fm.createSymbolicLink(at: escapeLeaf, withDestinationURL: victim)

print("Path traversal (must still be rejected — no regression)")
check("1. ../ escapes root",
      isContained(root.appendingPathComponent("a/../../etc/passwd"), within: root), false)
check("2. absolute /etc/passwd",
      isContained(URL(fileURLWithPath: "/etc/passwd"), within: root), false)
check("6. sibling directory outside root",
      isContained(outside.appendingPathComponent("f.txt"), within: root), false)
let impostor = sandbox.appendingPathComponent("category-root-evil")
try! fm.createDirectory(at: impostor, withIntermediateDirectories: true)
check("7. prefix impostor (root-evil)",
      isContained(impostor.appendingPathComponent("f.txt"), within: root), false)

print("\nSymlink containment (the fix)")
check("3. parent symlink escaping root",
      isContained(escapeDir.appendingPathComponent("victim.txt"), within: root), false)
check("4. leaf symlink escaping root",
      isContained(escapeLeaf, within: root), false)
let innerLink = root.appendingPathComponent("inner-link")
try! fm.createSymbolicLink(at: innerLink, withDestinationURL: normalDir)
check("4b. symlink staying inside root is allowed",
      isContained(innerLink.appendingPathComponent("f.txt"), within: root), true)

print("\nLegitimate restores (must NOT be rejected — the regression that matters)")
check("5. non-existent leaf inside root",
      isContained(normalDir.appendingPathComponent("not-created-yet.json"), within: root), true)
check("5b. deep non-existent path inside root",
      isContained(root.appendingPathComponent("a/b/c/d.json"), within: root), true)
check("5c. root itself",
      isContained(root, within: root), true)
check("5d. existing directory inside root",
      isContained(normalDir, within: root), true)

print("\n/var <-> /private/var symmetry (asymmetric resolution would break all restores)")
let varRoot = URL(fileURLWithPath: "/var/folders")
let privateVarRoot = URL(fileURLWithPath: "/private/var/folders")
if fm.fileExists(atPath: varRoot.path), fm.fileExists(atPath: privateVarRoot.path) {
    check("8. /var/... root and /private/var/... root are the same place",
          isContained(varRoot, within: privateVarRoot), true)
    check("8b. and symmetrically",
          isContained(privateVarRoot, within: varRoot), true)
    check("8c. existing /var/folders/... target inside /private/var/folders root",
          isContained(fm.temporaryDirectory, within: privateVarRoot), true)
} else {
    print("  ⏭  skipped — no /var -> /private/var symlink on this host")
}
let linkedRoot = sandbox.appendingPathComponent("linked-root")
try! fm.createSymbolicLink(at: linkedRoot, withDestinationURL: root)
check("8d. symlinked root accepts an existing target under the real root",
      isContained(normalDir, within: linkedRoot), true)
check("8e. real root accepts an existing target reached via the symlinked root",
      isContained(linkedRoot.appendingPathComponent("sessions"), within: root), true)

print(failures == 0 ? "\n✅ all checks passed" : "\n❌ \(failures) check(s) failed")
exit(failures == 0 ? 0 : 1)
