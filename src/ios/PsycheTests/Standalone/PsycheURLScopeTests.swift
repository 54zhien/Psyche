#!/usr/bin/env swift
// [T-ios-psycheurl-cross-session-isolation] A local HTML preview must only be
// able to read files from the conversation that owns it.
//
// Before: WebPreviewSheet registered the process-wide `psyche://` handler and
// set `allowUniversalAccessFromFileURLs`, so JS in a previewed file could
// fetch any other session's attachments. The handler called
// `resolvePsycheURL(url)` with no session, which fell back to the frontmost
// session and then scanned EVERY session directory.
//
// Fix: each WebViewHolder / browser tab builds a handler bound to its session;
// `resolvePsycheURL` requires explicit scope flags and rejects any candidate
// outside the root (which is what stops `../`). The universal file-access
// preference is gone; same-directory relative assets still load because
// `loadFileRequest` is scoped with `allowingReadAccessTo:`.
//
// [T-psycheurl-symlink-scope] A prefix check on the spelled path was not enough:
// a symlink inside SESSION-A pointing at SESSION-B passed it, and the reader
// followed the link. Containment now standardizes AND resolves symlinks on
// both sides, and the resolved URL is what callers get back.
//
// Run: swift PsycheURLScopeTests.swift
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

// MARK: - 1. containment (ported from PsycheURLScope.containedResolved)
print("▶️  1. containment rejects traversal, absolute escapes and symlink escapes")
func containedResolved(_ candidate: URL, in root: URL) -> URL? {
    let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
    let resolvedCandidate = candidate.standardizedFileURL.resolvingSymlinksInPath()
    let rootPath = resolvedRoot.standardizedFileURL.path
    let candidatePath = resolvedCandidate.standardizedFileURL.path
    guard !rootPath.isEmpty else { return nil }
    if candidatePath == rootPath { return resolvedCandidate }
    let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    guard candidatePath.hasPrefix(prefix) else { return nil }
    return resolvedCandidate
}
func isContained(path candidatePath: String, in rootPath: String) -> Bool {
    containedResolved(URL(fileURLWithPath: candidatePath), in: URL(fileURLWithPath: rootPath)) != nil
}
let sessionRoot = "/var/mobile/Containers/Data/Application/X/Library/PsycheChat/psyche/SESSION-A"
check("own file", isContained(path: sessionRoot + "/attachments/a.png", in: sessionRoot))
check("nested own file", isContained(path: sessionRoot + "/workspace/deep/x.html", in: sessionRoot))
check("the root itself", isContained(path: sessionRoot, in: sessionRoot))
check("traversal out is rejected",
      !isContained(path: sessionRoot + "/../SESSION-B/attachments/a.png", in: sessionRoot))
check("plain traversal is rejected",
      !isContained(path: sessionRoot + "/../../etc/passwd", in: sessionRoot))
check("sibling session is rejected",
      !isContained(path: "/var/mobile/Containers/Data/Application/X/Library/PsycheChat/psyche/SESSION-B/attachments/a.png",
                   in: sessionRoot))
check("name-prefix sibling is rejected", !isContained(path: sessionRoot + "-evil/x", in: sessionRoot))

// MARK: - 2. symlinks on a real filesystem
print("\n▶️  2. symlinks are resolved before the containment decision")
let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("psyche-scope-\(UUID().uuidString)", isDirectory: true)
defer { try? fm.removeItem(at: base) }

let sessionA = base.appendingPathComponent("SESSION-A", isDirectory: true)
let sessionB = base.appendingPathComponent("SESSION-B", isDirectory: true)
let aFiles = sessionA.appendingPathComponent("files", isDirectory: true)
let bFiles = sessionB.appendingPathComponent("files", isDirectory: true)
func writeFile(_ url: URL, _ text: String) -> Bool {
    do {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return true
    } catch {
        print("  (setup failed: \(error))")
        return false
    }
}

let aSecret = aFiles.appendingPathComponent("secret.txt")
let bSecret = bFiles.appendingPathComponent("secret.txt")
_ = writeFile(aSecret, "A")
_ = writeFile(bSecret, "B")
// In-session link: SESSION-A/files/self -> SESSION-A/files/nested
let aNested = aFiles.appendingPathComponent("nested", isDirectory: true)
_ = writeFile(aNested.appendingPathComponent("x.txt"), "nested")
let inSessionLink = aFiles.appendingPathComponent("self", isDirectory: true)
try? fm.createSymbolicLink(at: inSessionLink, withDestinationURL: aNested)
// Cross-session link: SESSION-A/files/link -> SESSION-B/files
let crossSessionLink = aFiles.appendingPathComponent("link", isDirectory: true)
try? fm.createSymbolicLink(at: crossSessionLink, withDestinationURL: bFiles)

check("normal file inside the session passes",
      containedResolved(aSecret, in: sessionA) != nil)
check("symlink pointing inside the session passes",
      containedResolved(inSessionLink.appendingPathComponent("x.txt"), in: sessionA) != nil)
check("symlink into the session resolves to its real target",
      containedResolved(inSessionLink.appendingPathComponent("x.txt"), in: sessionA)?.path
      == aNested.appendingPathComponent("x.txt").resolvingSymlinksInPath().path)
check("symlink pointing at another session is rejected",
      containedResolved(crossSessionLink.appendingPathComponent("secret.txt"), in: sessionA) == nil)
check("traversal is still rejected on the resolved rule",
      containedResolved(sessionA.appendingPathComponent("../SESSION-B/files/secret.txt"), in: sessionA) == nil)
check("absolute path outside the root is rejected",
      containedResolved(URL(fileURLWithPath: "/etc/passwd"), in: sessionA) == nil)

// firstExisting / resolvedExisting: the returned URL is the resolved one.
let attachmentsLink = sessionA.appendingPathComponent("attachments", isDirectory: true)
try? fm.createSymbolicLink(at: attachmentsLink, withDestinationURL: aNested)
func firstExisting(host: String, subPaths: [String], under root: URL) -> URL? {
    for subPath in subPaths {
        let candidate = root
            .appendingPathComponent(host, isDirectory: true)
            .appendingPathComponent(subPath)
        guard let resolved = containedResolved(candidate, in: root) else { continue }
        if fm.fileExists(atPath: resolved.path) { return resolved }
    }
    return nil
}
let found = firstExisting(host: "attachments", subPaths: ["x.txt"], under: sessionA)
check("firstExisting follows an in-session host link",
      found != nil && fm.fileExists(atPath: found!.path))
check("firstExisting returns the resolved path, not the link",
      found?.path == aNested.appendingPathComponent("x.txt").resolvingSymlinksInPath().path)

// firstExisting must also reject a host directory that links out of the session.
let bAttachments = sessionB.appendingPathComponent("attachments", isDirectory: true)
_ = writeFile(bAttachments.appendingPathComponent("secret.txt"), "B")
try? fm.createSymbolicLink(at: sessionA.appendingPathComponent("leak", isDirectory: true),
                           withDestinationURL: bAttachments)
check("firstExisting rejects a host link that leaves the session",
      firstExisting(host: "leak", subPaths: ["secret.txt"], under: sessionA) == nil)

// sessionId attribution resolves links too: a link into B must not report A.
func sessionId(containing fileURL: URL, under base: URL) -> String? {
    let basePath = base.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
    let filePath = fileURL.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL.path
    let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
    guard filePath.hasPrefix(prefix) else { return nil }
    let relative = filePath.dropFirst(prefix.count)
    guard let sid = relative.split(separator: "/", maxSplits: 1).first else { return nil }
    let id = String(sid)
    return (!id.isEmpty && id != "." && id != ".." && !id.contains("/")) ? id : nil
}
check("sessionId reports the link's real owner",
      sessionId(containing: crossSessionLink.appendingPathComponent("secret.txt"), under: base) == "SESSION-B")
check("sessionId still reports the owning session for a normal file",
      sessionId(containing: aSecret, under: base) == "SESSION-A")

print("\n▶️  3. host segment rules (ported from isSafeHostSegment)")
func isSafeHostSegment(_ host: String) -> Bool {
    !host.isEmpty && host != "." && host != ".." && !host.contains("/")
}
check("attachments ok", isSafeHostSegment("attachments"))
check("empty rejected", !isSafeHostSegment(""))
check("dot rejected", !isSafeHostSegment("."))
check("dot-dot rejected", !isSafeHostSegment(".."))
check("slash rejected", !isSafeHostSegment("a/b"))

// MARK: - 4. wiring in the shipping source
print("\n▶️  4. handler is session-bound and has no cross-session fallback")
let scope = read("src/ios/Agent/Chat/PsycheURLScope.swift")
check("shared scope helper exists", scope.contains("enum PsycheURLScope"))
check("global hosts are an explicit whitelist",
      scope.contains("static let globalHosts: Set<String> = [\"skills\", \"memory\", \"shared\"]"))
check("containment resolves symlinks on both sides",
      scope.contains("root.standardizedFileURL.resolvingSymlinksInPath()")
      && scope.contains("candidate.standardizedFileURL.resolvingSymlinksInPath()"))
check("the resolved URL is what callers receive",
      scope.contains("return resolvedCandidate"))
check("firstExisting checks existence on the resolved path",
      scope.contains("fileManager.fileExists(atPath: url.path) { return url }"))
check("global-dir lookup resolves before containment and existence",
      scope.contains("static func resolvedExisting(")
      && read("src/ios/Agent/Chat/AIChatViewModel+RequestBudget.swift")
        .contains("PsycheURLScope.resolvedExisting(candidate, under: dir, fileManager: fm)"))
check("sessionId attribution resolves symlinks",
      scope.contains("fileURL.standardizedFileURL.resolvingSymlinksInPath()")
      && scope.contains("base.standardizedFileURL.resolvingSymlinksInPath()"))

let manager = read("src/ios/Agent/Chat/AIChatViewModel+RequestBudget.swift")
check("resolvePsycheURL takes explicit scope flags",
      manager.contains("allowActiveSessionFallback: Bool = true")
      && manager.contains("allowGlobalDirs: Bool = true")
      && manager.contains("allowCrossSessionFallback: Bool = false"))
check("cross-session scan is opt-in only",
      manager.contains("if allowCrossSessionFallback,"))
check("every session candidate is containment-checked",
      manager.contains("PsycheURLScope.firstExisting(host: host, subPaths: subPaths, under: sessionRoot)"))

let browser = ["src/ios/Agent/BrowserUse/BrowserUseManager.swift","src/ios/Agent/BrowserUse/BrowserUseManager+Navigation.swift","src/ios/Agent/BrowserUse/BrowserUseManager+CookiesAndJS.swift","src/ios/Agent/BrowserUse/BrowserUseManager+InputAndEval.swift","src/ios/Agent/BrowserUse/BrowserUseManager+Delegates.swift","src/ios/Agent/BrowserUse/BrowserUseManager+Support.swift"].map { read($0) }.joined(separator: "\n")
check("handler carries a session scope", browser.contains("var sessionId: String?"))
check("handler resolves with strict flags",
      browser.contains("sessionId: sessionId,")
      && browser.contains("allowActiveSessionFallback: false")
      && browser.contains("allowGlobalDirs: false")
      && browser.contains("allowCrossSessionFallback: false"))
check("no process-wide shared handler remains",
      !read("src/ios/Views/Chat/WebPreviewSheet.swift").contains("sharedPsycheSchemeHandler")
      && !browser.contains("sharedPsycheSchemeHandler"))

let preview = read("src/ios/Views/Chat/WebPreviewSheet.swift")
check("universal file access is no longer enabled",
      !preview.contains("allowUniversalAccessFromFileURLs"))
check("same-directory file access remains for relative assets",
      preview.contains("allowFileAccessFromFileURLs"))
check("read access stays scoped to the file's directory",
      preview.contains("allowingReadAccessTo: readAccess"))
check("preview holder binds a session",
      preview.contains("WebViewHolder(url: url, localFile: localFile, sessionId: sessionId)"))

print("")
if failures == 0 { print("✅ ALL PASSED") } else { print("❌ \(failures) FAILURE(S)") }
exit(failures == 0 ? 0 : 1)
