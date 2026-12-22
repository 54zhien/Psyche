//
//  SheetKeyboardDismissTests.swift
//  Psyche
//

import Foundation

var failures = 0
func check(_ l: String, _ ok: Bool) {
    if ok { print("  ✅ \(l)") } else { print("  ❌ \(l)"); failures += 1 }
}
let root = FileManager.default.currentDirectoryPath + "/../../"
func src(_ p: String) -> String {
    if p == "Views/Providers/ProviderInstanceDetailView.swift" {
        return ["Views/Providers/ProviderInstanceDetailView.swift", "Views/Providers/ProviderInstanceDetailSheets.swift"].compactMap { try? String(contentsOfFile: root + $0, encoding: .utf8) }.joined(separator: "\n")
    }
    return (try? String(contentsOfFile: root + p, encoding: .utf8)) ?? ""
}
let detail = src("Views/Providers/ProviderInstanceDetailView.swift")
let group = src("Views/Providers/ModelGroupDetailView.swift")
check("sources readable", !detail.isEmpty && !group.isEmpty)

check("Model Details sheet dismisses the keyboard immediately on scroll",
      detail.contains(".scrollDismissesKeyboard(.immediately)\n            .toolbar {"))
check("Model Group detail (inside the Settings sheet) too",
      group.contains(".scrollDismissesKeyboard(.immediately)\n        .environment(\\.editMode, $editMode)"))
check("Cancel / Save end editing before the sheet goes away",
      detail.contains("Self.endEditing()\n                        dismiss()")
      && detail.contains("Self.endEditing()\n                        save()"))

let fm = FileManager.default
var offenders: [String] = []
for dir in ["Views", "Agent", "Shared"] {
    guard let e = fm.enumerator(atPath: root + dir) else { continue }
    for case let path as String in e where path.hasSuffix(".swift") {
        if src("\(dir)/\(path)").contains(".scrollDismissesKeyboard(.interactively)") { offenders.append("\(dir)/\(path)") }
    }
}
check("no `.scrollDismissesKeyboard(.interactively)` anywhere in the app (found: \(offenders))", offenders.isEmpty)

print(failures == 0 ? "\n🎉 all checks passed" : "\n❌ \(failures) FAILURE(S)")
exit(failures == 0 ? 0 : 1)
