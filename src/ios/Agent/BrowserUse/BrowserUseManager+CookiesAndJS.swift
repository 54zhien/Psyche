import Foundation
import WebKit
import UIKit
import os.log

@MainActor
extension BrowserUseManager {
    // MARK: - Get Cookies

    func getCookies(keywords: [String]?, fuzzy: Bool, callerSessionId: String? = nil) async -> BrowserActionResult {
        guard let pageURL = webView.url else {
            return .error("No page is currently loaded")
        }

        // Extract host and root domain
        let host = pageURL.host ?? ""
        let rootDomain: String
        let parts = host.split(separator: ".").map(String.init)
        if parts.count >= 2 {
            rootDomain = parts.suffix(2).joined(separator: ".")
        } else {
            rootDomain = host
        }

        let store = webView.configuration.websiteDataStore.httpCookieStore
        let allCookies = await store.allCookies()

        // Restrict to current host / root domain only
        var filtered = allCookies.filter { cookie in
            let cookieDomain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            return cookieDomain == host || cookieDomain == rootDomain || host.hasSuffix("." + cookieDomain)
        }

        // Apply keywords filter on cookie name
        if let keywords, !keywords.isEmpty {
            let lowerKeywords = keywords.map { $0.lowercased() }
            filtered = filtered.filter { cookie in
                let name = cookie.name.lowercased()
                if fuzzy {
                    return lowerKeywords.allSatisfy { name.contains($0) }
                } else {
                    return lowerKeywords.contains(name)
                }
            }
        }

        if filtered.isEmpty {
            let msg: String
            if let keywords, !keywords.isEmpty {
                msg = "No cookies found for \(host) matching keywords=\"\(keywords.joined(separator: " "))\" (fuzzy=\(fuzzy))."
            } else {
                msg = "No cookies found for \(host)."
            }
            return BrowserActionResult(text: msg, pageURL: pageURL.absoluteString)
        }

        // Sanitize cookie name → shell-safe env var name
        func sanitizeEnvName(_ name: String) -> String {
            let upper = name.uppercased()
            var result = ""
            for ch in upper {
                if ch.isLetter || ch.isNumber || ch == "_" {
                    result.append(ch)
                } else {
                    result.append("_")
                }
            }
            return "COOKIE_\(result)"
        }

        // Shell-escape a value for single-quoted context
        func shellEscape(_ value: String) -> String {
            return value.replacingOccurrences(of: "'", with: "'\\''")
        }

        // Write env file
        let timestamp = Int(Date().timeIntervalSince1970)
        let safeDomain = rootDomain.replacingOccurrences(of: ".", with: "_")
        let envFilename = "env_cookies_\(safeDomain)_\(timestamp).sh"
        let envGuestPath = "/var/psyche/offloads/\(envFilename)"
        // A session shell resolves /var/psyche/offloads/<file> through
        // PsycheFsRouter to <psyche>/<sid>/offloads/<file>, so the host file
        // must be written there — the rootfs copy of /var/psyche/offloads is
        // invisible to it (the `source` line we hand the model would fail).
        // Fall back to the rootfs path only when no session id is known.
        let envFileURL: URL
        if let sid = (callerSessionId ?? sessionIdProvider?()), !sid.isEmpty,
           let mapped = PsycheFsRouter.shared.hostURL(forGuest: envGuestPath, sid: sid) {
            envFileURL = mapped
        } else {
            envFileURL = RootfsManager.shared.dataPath
                .appendingPathComponent("var/psyche/offloads", isDirectory: true)
                .appendingPathComponent(envFilename)
        }
        try? FileManager.default.createDirectory(at: envFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var envLines: [String] = ["#!/bin/sh"]
        var cookieHeaderParts: [String] = []
        var varEntries: [(originalName: String, envName: String, valueLength: Int)] = []

        for cookie in filtered {
            let envName = sanitizeEnvName(cookie.name)
            let escaped = shellEscape(cookie.value)
            envLines.append("export \(envName)='\(escaped)'")
            cookieHeaderParts.append("\(cookie.name)=\(cookie.value)")
            varEntries.append((originalName: cookie.name, envName: envName, valueLength: cookie.value.count))
        }

        let combinedHeader = shellEscape(cookieHeaderParts.joined(separator: "; "))
        envLines.append("export BROWSER_COOKIE_HEADER='\(combinedHeader)'")

        let envContent = envLines.joined(separator: "\n") + "\n"
        try? envContent.write(to: envFileURL, atomically: true, encoding: .utf8)

        // Build response (no raw values)
        var lines: [String] = []
        if let keywords, !keywords.isEmpty {
            lines.append("Retrieved \(filtered.count) cookie(s) for current site \(host) with filter keywords=\"\(keywords.joined(separator: " "))\" (fuzzy=\(fuzzy)).")
        } else {
            lines.append("Retrieved \(filtered.count) cookie(s) for current site \(host).")
        }
        lines.append("")
        lines.append("Stored env file:")
        lines.append("  \(envGuestPath)")
        lines.append("")
        lines.append("To use them in shell commands:")
        lines.append("  . \(envGuestPath) && command")
        lines.append("")
        lines.append("Available cookie variables:")
        for entry in varEntries {
            lines.append("- cookie: \(entry.originalName)")
            lines.append("  env: \(entry.envName)")
            lines.append("  value_length: \(entry.valueLength)")
            lines.append("")
        }
        lines.append("You may define your own alias variables when needed for compatibility, for example:")
        lines.append("  . \(envGuestPath) && MY_VAR=\"$\(varEntries.first?.envName ?? "COOKIE_NAME")\" && command")
        lines.append("")
        lines.append("The raw cookie values are stored only in the env file and are not included in this tool response.")

        return BrowserActionResult(text: lines.joined(separator: "\n"), pageURL: pageURL.absoluteString)
    }

    // MARK: - Set Cookies

    /// Write cookies into the WebView's cookie store via the native
    /// `WKHTTPCookieStore`, so even HttpOnly cookies (which JS cannot set) land.
    /// Symmetric with `getCookies`. Each entry needs `name` + `value`; `domain`
    /// defaults to the current page host, `path` to "/".
    func setCookies(_ cookies: [[String: Any]]?) async -> BrowserActionResult {
        guard let pageURL = webView.url else {
            return .error("set_cookies: no page is loaded (navigate first)")
        }
        // Distinguish "field omitted" from "field present but unparseable". The
        // latter is the common failure: the tool schema types `cookies` as a
        // string, so a model may send a JSON STRING that failed to re-parse, or
        // the CLI's shell-escaping mangled the array. Guide the caller in both
        // cases instead of returning a confusing empty result.
        guard let cookies else {
            return .error("set_cookies: 'cookies' must be a JSON array of cookie objects "
                + "(e.g. [{\"name\":\"foo\",\"value\":\"bar\"}]). It was missing or could not be "
                + "parsed — if you passed it as a string, ensure it is valid JSON; from the CLI "
                + "prefer --cookies-file <path> to avoid shell escaping.")
        }
        guard !cookies.isEmpty else {
            return .error("set_cookies: 'cookies' array is empty — provide at least one {name, value} object.")
        }

        let defaultDomain = pageURL.host ?? ""
        let store = webView.configuration.websiteDataStore.httpCookieStore

        var setNames: [String] = []
        var domainsTouched = Set<String>()
        var failures: [String] = []

        for raw in cookies {
            // Accept the field-name variants that common cookie exports use
            // (browser extensions like EditThisCookie / Cookie-Editor, and
            // Playwright / Puppeteer storage state). Look up each concept across
            // its known aliases, case-insensitively, so a model can paste cookies
            // verbatim from any of those sources. [set-cookies-formats]
            let str = { (aliases: [String]) in Self.cookieString(raw, aliases) }
            let bool = { (aliases: [String]) in Self.cookieBool(raw, aliases) }

            guard let name = str(["name"]), !name.isEmpty,
                  let value = str(["value"]) else {
                failures.append("(missing name/value)")
                continue
            }
            // Domain defaults to the current page host; path defaults to "/".
            let domain = str(["domain"]).flatMap { $0.isEmpty ? nil : $0 } ?? defaultDomain
            let path = str(["path"]).flatMap { $0.isEmpty ? nil : $0 } ?? "/"

            var properties: [HTTPCookiePropertyKey: Any] = [
                .name: name,
                .value: value,
                .domain: domain,
                .path: path,
            ]
            if bool(["secure"]) == true {
                properties[.secure] = "TRUE"
            }
            // HTTPCookie supports HttpOnly via the private-ish "HttpOnly" key;
            // WKHTTPCookieStore honors it when present. Accept camelCase
            // `httpOnly` (extensions / Playwright) and snake_case `http_only`.
            if bool(["http_only", "httpOnly"]) == true {
                properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
            }
            // Expiry in Unix seconds (optional). Aliases: `expires` (our form,
            // Puppeteer) and `expirationDate` (EditThisCookie / Cookie-Editor,
            // often fractional). Absent / <= 0 (e.g. Puppeteer's -1, or 0) → a
            // session cookie (no expiry).
            if let expires = Self.cookieNumber(raw, ["expires", "expirationDate"]), expires > 0 {
                properties[.expires] = Date(timeIntervalSince1970: expires)
            }
            // sameSite is accepted (Lax / Strict / None, any case) so exports
            // that include it aren't rejected, but is NOT yet applied: HTTPCookie
            // has no public SameSite property key honored by WKHTTPCookieStore.
            // TODO [set-cookies-samesite]: wire through once a write path exists.
            _ = str(["sameSite", "same_site"])

            guard let cookie = HTTPCookie(properties: properties) else {
                failures.append(name)
                continue
            }
            await store.setCookie(cookie)
            setNames.append(name)
            domainsTouched.insert(domain)
        }

        if setNames.isEmpty {
            return .error("set_cookies: no cookies were set (every entry was invalid: \(failures.joined(separator: ", ")))")
        }

        let domainLabel = domainsTouched.count == 1
            ? (domainsTouched.first ?? defaultDomain)
            : domainsTouched.sorted().joined(separator: ", ")
        var text = "Set \(setNames.count) cookie(s) for \(domainLabel): \(setNames.joined(separator: ", "))"
        if !failures.isEmpty {
            text += "\nSkipped \(failures.count) invalid entry(ies): \(failures.joined(separator: ", "))"
        }
        return BrowserActionResult(text: text, pageURL: pageURL.absoluteString)
    }

    // MARK: - Cookie field readers (format-tolerant)

    /// Look up `aliases` in `dict`: exact match first, then a case-insensitive
    /// scan, so `httpOnly` / `HttpOnly` / `http_only` all resolve. Returns the
    /// raw value for the first alias that matches.
    private static func cookieValue(_ dict: [String: Any], _ aliases: [String]) -> Any? {
        for key in aliases {
            if let v = dict[key] { return v }
        }
        let lowered = Set(aliases.map { $0.lowercased() })
        for (k, v) in dict where lowered.contains(k.lowercased()) {
            return v
        }
        return nil
    }

    /// String reader across aliases. Numbers are stringified so `value: 123`
    /// (some exports emit numeric values) still works.
    private static func cookieString(_ dict: [String: Any], _ aliases: [String]) -> String? {
        switch cookieValue(dict, aliases) {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    /// Bool reader across aliases. Tolerates JSON bool, NSNumber 0/1, and the
    /// stringified "true"/"false"/"TRUE" some extensions emit.
    private static func cookieBool(_ dict: [String: Any], _ aliases: [String]) -> Bool? {
        switch cookieValue(dict, aliases) {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String: return ["true", "1", "yes"].contains(s.lowercased())
        default: return nil
        }
    }

    /// Numeric (seconds) reader across aliases. Accepts JSON number or a numeric
    /// string. Used for expiry, where `expirationDate` is often fractional.
    private static func cookieNumber(_ dict: [String: Any], _ aliases: [String]) -> Double? {
        switch cookieValue(dict, aliases) {
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    // MARK: - Execute JS

    func executeJS(script: String?) async throws -> BrowserActionResult {
        guard let script, !script.isEmpty else {
            return .error("execute_js requires 'script'")
        }
        // Use callAsyncJavaScript so `await` and top-level `return` work natively.
        // Unlike evaluateJavaScript, callAsyncJavaScript:
        //   1. Wraps the script body in an async function — `await` is valid
        //   2. Automatically resolves returned Promises before delivering the result
        //   3. Supports top-level `return` without an explicit IIFE wrapper
        //
        // [T-browser-executejs-unbounded-ios] GH#234. Point 2 is exactly why this
        // call MUST be bounded: awaiting the returned promise means a script that
        // returns a never-settling promise (or whose page pins the JS main thread)
        // hangs the completion handler FOREVER. This was the single unbounded JS
        // call site left in this file, and it is the one the CLI drives in tight
        // loops, so it is where the tab actually wedged. A wedged action here holds
        // the pool's per-tab serial slot until the 300s dead ceiling, and every
        // later call — even a trivial get_page_info — then burns the full 60s
        // serial wait. That queueing is the reported "hangs past 60s, recovers
        // after 60-90s".
        do {
            let result = try await callAsyncJavaScriptBounded(
                Self.wrapExecuteJSReturn(script), timeout: Self.executeJSTimeout)
            return BrowserActionResult(text: Self.stringifyJSReturn(result))
        } catch is JSEvalTimeout {
            browserUseLogger.warning("[ExecJS] timeout after \(Int(Self.executeJSTimeout))s — script pinned the JS thread or returned a non-settling promise")
            return .error("JavaScript timed out after \(Int(Self.executeJSTimeout))s. The script may be blocking the page's main thread or awaiting a promise that never settles. Simplify the script, or split long work into smaller calls.")
        } catch {
            return .error(BrowserJSErrorFormatter.message(error))
        }
    }

    // MARK: - Wait for DOM Stable

    /// Polls the page every 0.5s using a MutationObserver to count DOM changes,
    /// then waits until the change-rate gradient has been stable (non-increasing)
    /// for 3 consecutive intervals or the timeout is reached.
    func waitForDomStable(timeout: Int?) async throws -> BrowserActionResult {
        let timeoutSec = Double(timeout ?? 10)
        let pollInterval: UInt64 = 500_000_000 // 0.5s in nanoseconds
        let stableThreshold = 3 // consecutive stable readings needed

        // Inject MutationObserver that accumulates a count we can read each poll
        let setupJS = """
        if (!window.__domStableObserver) {
            window.__domStableCounter = 0;
            window.__domStableObserver = new MutationObserver(function(mutations) {
                for (var i = 0; i < mutations.length; i++) {
                    window.__domStableCounter += mutations[i].addedNodes.length
                        + mutations[i].removedNodes.length
                        + (mutations[i].type === 'attributes' ? 1 : 0)
                        + (mutations[i].type === 'characterData' ? 1 : 0);
                }
            });
            window.__domStableObserver.observe(document.documentElement, {
                childList: true, subtree: true, attributes: true, characterData: true
            });
        }
        window.__domStableCounter = 0;
        return 'ok';
        """
        _ = try await webView.callAsyncJavaScript(setupJS, arguments: [:], contentWorld: .page)

        let startTime = CFAbsoluteTimeGetCurrent()
        var previousCount = Int.max
        var stableRuns = 0
        var samples: [(elapsed: Double, count: Int)] = []

        while true {
            try await Task.sleep(nanoseconds: pollInterval)

            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            if elapsed >= timeoutSec {
                // Cleanup observer
                _ = try? await webView.callAsyncJavaScript(
                    "if (window.__domStableObserver) { window.__domStableObserver.disconnect(); window.__domStableObserver = null; } return 'ok';",
                    arguments: [:], contentWorld: .page
                )
                let totalChanges = samples.map(\.count).reduce(0, +)
                return BrowserActionResult(
                    text: "DOM wait timed out after \(String(format: "%.1f", timeoutSec))s "
                        + "(still changing, \(totalChanges) total mutations in \(samples.count) samples)"
                )
            }

            // Read and reset the counter (may fail if page navigated away)
            let readJS = "var c = window.__domStableCounter || 0; window.__domStableCounter = 0; return c;"
            let count: Int
            do {
                let result = try await webView.callAsyncJavaScript(readJS, arguments: [:], contentWorld: .page)
                if let n = result as? Int {
                    count = n
                } else if let n = result as? Double {
                    count = Int(n)
                } else {
                    count = 0
                }
            } catch {
                // Page likely navigated — observer is gone, treat as stable
                return BrowserActionResult(
                    text: "DOM stable (page context changed after \(String(format: "%.1f", elapsed))s)"
                )
            }

            samples.append((elapsed: elapsed, count: count))

            // Stable = current interval's mutation count <= previous interval's count
            if count <= previousCount {
                stableRuns += 1
            } else {
                stableRuns = 0
            }
            previousCount = count

            if stableRuns >= stableThreshold && count == 0 {
                // Fully quiet: no mutations for 3 consecutive intervals
                _ = try? await webView.callAsyncJavaScript(
                    "if (window.__domStableObserver) { window.__domStableObserver.disconnect(); window.__domStableObserver = null; } return 'ok';",
                    arguments: [:], contentWorld: .page
                )
                let totalChanges = samples.map(\.count).reduce(0, +)
                return BrowserActionResult(
                    text: "DOM stable after \(String(format: "%.1f", elapsed))s "
                        + "(\(totalChanges) total mutations settled over \(samples.count) samples)"
                )
            }

            if stableRuns >= stableThreshold {
                // Gradient stable: mutations are non-increasing for 3+ intervals
                _ = try? await webView.callAsyncJavaScript(
                    "if (window.__domStableObserver) { window.__domStableObserver.disconnect(); window.__domStableObserver = null; } return 'ok';",
                    arguments: [:], contentWorld: .page
                )
                let totalChanges = samples.map(\.count).reduce(0, +)
                return BrowserActionResult(
                    text: "DOM stable after \(String(format: "%.1f", elapsed))s "
                        + "(\(totalChanges) total mutations, gradient settled at \(count)/interval over \(samples.count) samples)"
                )
            }
        }
    }

    // MARK: - Find Elements

    func findElements(selector: String?) async throws -> BrowserActionResult {
        guard let selector else { return .error("find_elements requires 'selector'") }
        return try await evaluateAndReturn(BrowserUseJS.findElements(selector: selector))
    }

    // MARK: - Hover

    func hover(selector: String?) async throws -> BrowserActionResult {
        guard let selector else { return .error("hover requires 'selector'") }
        return try await evaluateAndReturn(BrowserUseJS.hover(selector: selector))
    }

    // MARK: - Get Backbone

    func getBackbone(maxDepth: Int?) async throws -> BrowserActionResult {
        let depth = maxDepth ?? 5
        let js = BrowserUseJS.getBackbone(maxDepth: depth)
        do {
            let result = try await webView.evaluateJavaScript(js)
            guard let str = result as? String,
                  let data = str.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .error("Failed to parse backbone result")
            }
            if let error = json["error"] as? String {
                return .error(error)
            }
            return BrowserActionResult(text: Self.formatBackboneResult(json))
        } catch {
            return .error(BrowserJSErrorFormatter.message(error))
        }
    }

    /// Format backbone result as a compact readable tree.
    private static func formatBackboneResult(_ json: [String: Any]) -> String {
        let nodeCount = json["nodeCount"] as? Int ?? 0
        let depth = json["depth"] as? Int ?? 0
        let merged = json["merged"] as? Int ?? 0
        var lines: [String] = []
        lines.append("Page backbone: \(nodeCount) nodes, depth \(depth), \(merged) merged")

        if let backbone = json["backbone"] as? [[String: Any]] {
            for node in backbone {
                formatBackboneNode(node, indent: 0, lines: &lines)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// [T-ios-browseruse-sanitize-recursion] Same unbounded-recursion exposure
    /// as `sanitizeForJSON`, found while auditing this file: the tree walked
    /// here is parsed straight out of `getBackbone`'s JS return value. The JS
    /// takes a `maxDepth`, but that cap is enforced *by the page's own
    /// JavaScript* — a page that returns a deeper tree than it was asked for
    /// is exactly the input we cannot trust. Cap the native walk too.
    private static func formatBackboneNode(_ node: [String: Any], indent: Int, lines: inout [String]) {
        if indent > maxSanitizeDepth {
            lines.append("\(String(repeating: "  ", count: indent))\(sanitizeTruncationMarker)")
            return
        }
        let pad = String(repeating: "  ", count: indent)
        let tag = node["tag"] as? String ?? "?"
        let sel = node["sel"] as? String ?? ""
        let rect = node["rect"] as? String ?? ""

        // Compact single-line: <TAG> #id .cls [role] | sel | rect
        var header = "\(pad)<\(tag)>"
        if let id = node["id"] as? String, !id.isEmpty { header += " #\(id)" }
        if let cls = node["cls"] as? String, !cls.isEmpty { header += " .\(cls.replacingOccurrences(of: " ", with: "."))" }
        if let role = node["role"] as? String { header += " [\(role)]" }
        header += " | \(sel) | \(rect)"
        lines.append(header)

        // Content details on indented lines, only if present
        if let text = node["text"] as? String, !text.isEmpty {
            lines.append("\(pad)  \"\(text)\"")
        }
        if let href = node["href"] as? String, !href.isEmpty {
            lines.append("\(pad)  → \(href)")
        }
        if let img = node["img"] as? String, !img.isEmpty {
            lines.append("\(pad)  img: \(img)")
        }
        if let input = node["input"] as? String, !input.isEmpty {
            lines.append("\(pad)  input: \(input)")
        }

        if let children = node["children"] as? [[String: Any]] {
            for child in children {
                formatBackboneNode(child, indent: indent + 1, lines: &lines)
            }
        }
    }

    // MARK: - Fetch

    func fetch(url urlString: String?) async throws -> BrowserActionResult {
        guard let urlString, !urlString.isEmpty else {
            return .error("fetch requires 'url' parameter")
        }

        browserUseLogger.info("Fetching resource: \(urlString)")

        // Top-level script body — NO manual async-IIFE wrapper.
        // callAsyncJavaScript already wraps the script in an async function,
        // resolves a returned Promise, and supports top-level `return` (see the
        // executeJS notes above). The old `(async function(){…})()` wrapper
        // returned its Promise to a wrapper expression that itself returned
        // nothing, so the call always resolved to undefined and every fetch
        // failed with "Failed to parse fetch result".
        let js = """
        try {
            const resp = await fetch(\(Self.jsStringLiteral(urlString)));
            const buf = await resp.arrayBuffer();
            const bytes = new Uint8Array(buf);
            let binary = '';
            for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
            const b64 = btoa(binary);
            const ct = resp.headers.get('content-type') || '';
            const cd = resp.headers.get('content-disposition') || '';
            return JSON.stringify({
                base64: b64,
                contentType: ct,
                contentDisposition: cd,
                status: resp.status,
                url: resp.url,
                size: bytes.length
            });
        } catch(e) {
            return JSON.stringify({error: e.message});
        }
        """

        let rawResult: Any?
        do {
            rawResult = try await webView.callAsyncJavaScript(js, arguments: [:], contentWorld: .page)
        } catch {
            return .error("JavaScript fetch failed: \(error.localizedDescription)")
        }

        guard let jsonStr = rawResult as? String,
              let jsonData = jsonStr.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return .error("Failed to parse fetch result")
        }

        if let error = json["error"] as? String {
            return .error("Fetch failed: \(error)")
        }

        guard let base64 = json["base64"] as? String,
              let data = Data(base64Encoded: base64) else {
            return .error("Failed to decode fetched data")
        }

        let contentType = json["contentType"] as? String ?? ""
        let contentDisposition = json["contentDisposition"] as? String ?? ""
        let status = json["status"] as? Int ?? 0
        let finalURL = json["url"] as? String ?? urlString
        let size = json["size"] as? Int ?? data.count

        // Determine filename
        let filename: String
        if let cdFilename = Self.parseContentDispositionFilename(contentDisposition) {
            let timestamp = Int(Date().timeIntervalSince1970)
            filename = "\(timestamp)_\(cdFilename)"
        } else if let urlObj = URL(string: finalURL), !urlObj.lastPathComponent.isEmpty, urlObj.lastPathComponent != "/" {
            let timestamp = Int(Date().timeIntervalSince1970)
            filename = "\(timestamp)_\(urlObj.lastPathComponent)"
        } else {
            let ext = Self.extensionForMimeType(contentType)
            filename = "fetch_\(Int(Date().timeIntervalSince1970)).\(ext)"
        }

        var lines: [String] = []
        lines.append("Fetched \(finalURL)")
        lines.append("  Status: \(status)")
        lines.append("  Content-Type: \(contentType)")
        lines.append("  Size: \(Self.formatBytes(size))")
        lines.append("  Filename: \(filename)")

        return BrowserActionResult(
            text: lines.joined(separator: "\n"),
            fetchedFileData: data,
            fetchedFileName: filename
        )
    }

    /// Escape a Swift string into a JS string literal (with quotes).
    private static func jsStringLiteral(_ s: String) -> String {
        let escaped = s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }

    /// Parse filename from Content-Disposition header value.
    private static func parseContentDispositionFilename(_ cd: String) -> String? {
        guard !cd.isEmpty else { return nil }
        // Try filename*= (RFC 5987) first, then filename=
        let patterns = ["filename\\*=(?:UTF-8''|utf-8'')([^;\\s]+)", "filename=\"([^\"]+)\"", "filename=([^;\\s]+)"]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
               let match = regex.firstMatch(in: cd, range: NSRange(cd.startIndex..., in: cd)),
               match.numberOfRanges > 1,
               let range = Range(match.range(at: 1), in: cd) {
                let name = String(cd[range]).removingPercentEncoding ?? String(cd[range])
                if !name.isEmpty { return name }
            }
        }
        return nil
    }

    /// Map common MIME types to file extensions.
    private static func extensionForMimeType(_ mime: String) -> String {
        let lower = mime.lowercased().components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces) ?? ""
        switch lower {
        case "text/html": return "html"
        case "text/plain": return "txt"
        case "text/css": return "css"
        case "text/csv": return "csv"
        case "application/json": return "json"
        case "application/xml", "text/xml": return "xml"
        case "application/pdf": return "pdf"
        case "image/png": return "png"
        case "image/jpeg": return "jpg"
        case "image/gif": return "gif"
        case "image/webp": return "webp"
        case "image/svg+xml": return "svg"
        case "application/zip": return "zip"
        case "application/gzip": return "gz"
        default: return "bin"
        }
    }

    /// Format byte count as human-readable string.
    private static func formatBytes(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        if bytes < 1024 * 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
    }

    // MARK: - Set User Agent

    @discardableResult
    func setUserAgent(profile: UserAgentProfile, customString: String? = nil) -> BrowserActionResult {
        let newProfile = profile

        currentProfile = newProfile
        // Preserve the current viewport across UA switches so a user-set
        // custom viewport survives an agent-driven UA flip.
        let vp = currentViewport
        let newView = Self.makeWebView(profile: newProfile, customString: customString,
                                       viewportWidth: vp.width, viewportHeight: vp.height,
                                       psycheHandler: psycheSchemeHandler)
        newView.navigationDelegate = self
        newView.uiDelegate = self

        // If there's a current URL, reload in the new webview
        let oldURL = webView.url

        webView = newView

        if let url = oldURL {
            webView.load(URLRequest(url: url))
        }

        return BrowserActionResult(text: "Switched to \(newProfile.rawValue) (\(vp.width)x\(vp.height))")
    }

    // MARK: - Set Viewport

    /// Rebuild the WebView with a new viewport. Called by the pool when the
    /// global or session custom viewport changes.
    func setViewport(width: Int, height: Int,
                     profile: UserAgentProfile, customUA: String?) {
        currentProfile = profile
        currentViewport = (width, height)

        let newView = Self.makeWebView(profile: profile, customString: customUA,
                                       viewportWidth: width, viewportHeight: height,
                                       psycheHandler: psycheSchemeHandler)
        newView.navigationDelegate = self
        newView.uiDelegate = self

        let oldURL = webView.url
        webView = newView
        if let url = oldURL {
            webView.load(URLRequest(url: url))
        }
    }

    /// Restore the offscreen webView's frame to the configured viewport and
    /// force the page to re-layout at that width.
    ///
    /// The browser sheet (`BrowserSheetView`) hosts this same offscreen
    /// `webView` and stretches it to fill the sheet (~620pt wide). When the
    /// sheet closes, the frame is left at the sheet's width, so the page's CSS
    /// visual viewport stays reflowed to ~620 even though `currentViewport` is
    /// still 390. A later screenshot resizes the frame back to 390 but the
    /// page was already laid out at 620 and won't reflow on a bare frame
    /// change — producing a 620-wide layout squeezed into a 390 capture rect.
    ///
    /// This pins the frame back to `currentViewport`, lays it out
    /// synchronously, and dispatches a `resize` event so any width-dependent
    /// CSS / JS recomputes against 390. Safe to call repeatedly.
    /// (T-ios-browser-sheet-viewport-pollution)
    @MainActor
    func restoreViewportFrame() {
        // [T-ios-webview-phantom-keyboard] This runs when the browser sheet
        // closes / before a screenshot — i.e. the webView is going back
        // offscreen. Release any focused input's remote keyboard here too, so a
        // focus left by a `click` on a field (not just `type`) can't strand a
        // window-wide phantom keyboard placeholder.
        releaseWebViewKeyboard()
        let target = CGSize(width: CGFloat(currentViewport.width),
                            height: CGFloat(currentViewport.height))
        let current = webView.frame.size
        let needsResize = abs(current.width - target.width) > 0.5 ||
                          abs(current.height - target.height) > 0.5
        guard needsResize else { return }

        webView.frame = CGRect(origin: webView.frame.origin, size: target)
        webView.setNeedsLayout()
        webView.layoutIfNeeded()
        // Force the page's CSS visual viewport to recompute at the restored
        // width — a frame change alone does not reliably reflow an
        // already-laid-out page.
        webView.evaluateJavaScript("window.dispatchEvent(new Event('resize'));", completionHandler: nil)
        browserUseLogger.info("restoreViewportFrame: \(Int(current.width))x\(Int(current.height)) -> \(currentViewport.width)x\(currentViewport.height)")
    }

    /// [T-ios-webview-phantom-keyboard] Release any keyboard the offscreen
    /// agent webView is holding. When a browser action focuses a web input
    /// (`type`, or a `click` that lands on a field), WebKit raises a REMOTE
    /// keyboard for this webView. Because the webView is parked offscreen (and
    /// stays in the window's view hierarchy for rendering), that remote keyboard
    /// leaves a full-height `UIKeyboardItemContainerView` / assistant-bar
    /// placeholder in the scene — which SwiftUI's keyboard avoidance then
    /// reserves window-wide, compressing EVERY screen's content and leaving a
    /// black gap below the composer / home FAB row. It self-heals only after the
    /// user toggles a real keyboard (which recomputes the avoidance inset to 0).
    /// Blurring the focused element + `endEditing` here dismisses that phantom at
    /// the source so it never leaks to the SwiftUI layer. Safe/idempotent.
    @MainActor
    func releaseWebViewKeyboard() {
        webView.evaluateJavaScript(
            "if (document.activeElement && document.activeElement.blur) { document.activeElement.blur(); }",
            completionHandler: nil)
        webView.endEditing(true)
    }
}
