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

        var filtered = allCookies.filter { cookie in
            let cookieDomain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
            return cookieDomain == host || cookieDomain == rootDomain || host.hasSuffix("." + cookieDomain)
        }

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

        func shellEscape(_ value: String) -> String {
            return value.replacingOccurrences(of: "'", with: "'\\''")
        }

        let timestamp = Int(Date().timeIntervalSince1970)
        let safeDomain = rootDomain.replacingOccurrences(of: ".", with: "_")
        let envFilename = "env_cookies_\(safeDomain)_\(timestamp).sh"
        let envGuestPath = "/var/psyche/offloads/\(envFilename)"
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

    /// Write cookies into the WebView's cookie store via the native `WKHTTPCookieStore`, so even HttpOnly
    /// cookies (which JS cannot set) land.
    func setCookies(_ cookies: [[String: Any]]?) async -> BrowserActionResult {
        guard let pageURL = webView.url else {
            return .error("set_cookies: no page is loaded (navigate first)")
        }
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
            let str = { (aliases: [String]) in Self.cookieString(raw, aliases) }
            let bool = { (aliases: [String]) in Self.cookieBool(raw, aliases) }

            guard let name = str(["name"]), !name.isEmpty,
                  let value = str(["value"]) else {
                failures.append("(missing name/value)")
                continue
            }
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
            if bool(["http_only", "httpOnly"]) == true {
                properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
            }
            if let expires = Self.cookieNumber(raw, ["expires", "expirationDate"]), expires > 0 {
                properties[.expires] = Date(timeIntervalSince1970: expires)
            }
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

    /// Look up `aliases` in `dict`: exact match first, then a case-insensitive scan, so `httpOnly` /
    /// `HttpOnly` / `http_only` all resolve.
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

    /// String reader across aliases.
    private static func cookieString(_ dict: [String: Any], _ aliases: [String]) -> String? {
        switch cookieValue(dict, aliases) {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return nil
        }
    }

    /// Bool reader across aliases.
    private static func cookieBool(_ dict: [String: Any], _ aliases: [String]) -> Bool? {
        switch cookieValue(dict, aliases) {
        case let b as Bool: return b
        case let n as NSNumber: return n.boolValue
        case let s as String: return ["true", "1", "yes"].contains(s.lowercased())
        default: return nil
        }
    }

    /// Numeric (seconds) reader across aliases.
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

    /// Polls the page every 0.5s using a MutationObserver to count DOM changes, then waits until the
    /// change-rate gradient has been stable (non-increasing) for 3 consecutive intervals or the timeout is
    /// reached.
    func waitForDomStable(timeout: Int?) async throws -> BrowserActionResult {
        let timeoutSec = Double(timeout ?? 10)
        let pollInterval: UInt64 = 500_000_000
        let stableThreshold = 3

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
                return BrowserActionResult(
                    text: "DOM stable (page context changed after \(String(format: "%.1f", elapsed))s)"
                )
            }

            samples.append((elapsed: elapsed, count: count))

            if count <= previousCount {
                stableRuns += 1
            } else {
                stableRuns = 0
            }
            previousCount = count

            if stableRuns >= stableThreshold && count == 0 {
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

    /// Same unbounded-recursion exposure as `sanitizeForJSON`, found while auditing this file: the tree
    /// walked here is parsed straight out of `getBackbone`'s JS return value.
    private static func formatBackboneNode(_ node: [String: Any], indent: Int, lines: inout [String]) {
        if indent > maxSanitizeDepth {
            lines.append("\(String(repeating: "  ", count: indent))\(sanitizeTruncationMarker)")
            return
        }
        let pad = String(repeating: "  ", count: indent)
        let tag = node["tag"] as? String ?? "?"
        let sel = node["sel"] as? String ?? ""
        let rect = node["rect"] as? String ?? ""

        var header = "\(pad)<\(tag)>"
        if let id = node["id"] as? String, !id.isEmpty { header += " #\(id)" }
        if let cls = node["cls"] as? String, !cls.isEmpty { header += " .\(cls.replacingOccurrences(of: " ", with: "."))" }
        if let role = node["role"] as? String { header += " [\(role)]" }
        header += " | \(sel) | \(rect)"
        lines.append(header)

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
        let vp = currentViewport
        let newView = Self.makeWebView(profile: newProfile, customString: customString,
                                       viewportWidth: vp.width, viewportHeight: vp.height,
                                       psycheHandler: psycheSchemeHandler)
        newView.navigationDelegate = self
        newView.uiDelegate = self

        let oldURL = webView.url

        webView = newView

        if let url = oldURL {
            webView.load(URLRequest(url: url))
        }

        return BrowserActionResult(text: "Switched to \(newProfile.rawValue) (\(vp.width)x\(vp.height))")
    }

    // MARK: - Set Viewport

    /// Rebuild the WebView with a new viewport.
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

    /// Restore the offscreen webView's frame to the configured viewport and force the page to re-layout at
    /// that width.
    @MainActor
    func restoreViewportFrame() {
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
        webView.evaluateJavaScript("window.dispatchEvent(new Event('resize'));", completionHandler: nil)
        browserUseLogger.info("restoreViewportFrame: \(Int(current.width))x\(Int(current.height)) -> \(currentViewport.width)x\(currentViewport.height)")
    }

    /// Release any keyboard the offscreen agent webView is holding.
    @MainActor
    func releaseWebViewKeyboard() {
        webView.evaluateJavaScript(
            "if (document.activeElement && document.activeElement.blur) { document.activeElement.blur(); }",
            completionHandler: nil)
        webView.endEditing(true)
    }
}
