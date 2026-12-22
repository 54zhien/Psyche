import Foundation
import WebKit
import UIKit
import os.log

@MainActor
extension BrowserUseManager {
    // MARK: - User Navigation

    func goBack() {
        guard webView.canGoBack else { return }
        webView.goBack()
    }

    func goForward() {
        guard webView.canGoForward else { return }
        webView.goForward()
    }

    func reload() {
        webView.reload()
    }

    func stopLoading() {
        webView.stopLoading()
        isLoading = false
    }

    func loadURL(_ urlString: String) {
        var normalized = urlString
        if !normalized.contains("://") {
            normalized = "https://\(normalized)"
        }
        guard let url = URL(string: normalized) else { return }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.navigationTimeout)
        lastRequestedURL = url
        loadError = nil
        webView.load(request)
        isLoading = true
    }

    /// Retry the last requested URL after a failure.
    func retryFailedLoad() {
        loadError = nil
        if let url = lastRequestedURL {
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.navigationTimeout)
            webView.load(request)
            isLoading = true
        } else {
            webView.reload()
        }
    }

    // MARK: - JS Evaluation Helper

    func evaluateAndReturn(_ js: String) async throws -> BrowserActionResult {
        do {
            let result = try await evaluateJavaScriptBounded(js, timeout: Self.readActionTimeout)
            if let str = result as? String {
                if let data = str.data(using: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if let error = json["error"] as? String {
                        return .error(error)
                    }
                    return BrowserActionResult(text: Self.formatJSONResult(json))
                }
                return BrowserActionResult(text: str)
            }
            return BrowserActionResult(text: String(describing: result ?? "null"))
        } catch is JSEvalTimeout {
            browserUseLogger.warning("[ReadAction] JS timeout after \(Int(Self.readActionTimeout))s — the page's JS main thread appears pinned")
            return .error("Timed out after \(Int(Self.readActionTimeout))s reading the page: its JavaScript main thread appears to be blocked by a long-running script. Wait for it to finish, reload the page, or open a new tab.")
        } catch {
            return .error(BrowserJSErrorFormatter.message(error))
        }
    }

    /// Serialize whatever `callAsyncJavaScript` handed back into a string
    /// that round-trips as JSON whenever the JS side returned JSON-shaped
    /// data.
    ///
    /// Previous behaviour (now deleted) tried to be clever: when the JS
    /// script returned a string that happened to parse as a JSON object, we
    /// re-ran it through `formatJSONResult` and produced `"  key: value\n"`
    /// text; when the JS side returned a real object we used
    /// `String(describing:)` which produced NSDictionary's
    /// `"{\n    key = value;\n}"` plist-ish description. Either way the
    /// caller couldn't `JSON.parse` / `json.loads` the result. That's wrong
    /// for a tool whose whole job is to run user code and return whatever
    /// it produced.
    ///
    /// New rules:
    ///   - `String` → returned verbatim. A script that did
    ///     `return JSON.stringify(obj)` gets its exact string back.
    ///   - JSON-serialisable object/array (`NSDictionary` / `NSArray` /
    ///     `NSNumber` / `NSNull`) → serialised with `JSONSerialization`
    ///     (with `.fragmentsAllowed` so naked numbers/booleans round-trip
    ///     to `"42"` / `"true"` / `"null"` rather than NSNumber's
    ///     `String(describing:)` "1"/"0").
    ///   - Anything else (extremely rare — `callAsyncJavaScript` only
    ///     returns JSON-like types per WebKit's docs) → fall back to
    ///     `String(describing:)` so at least something is printed.
    ///
    /// Note: we no longer special-case `{"error": "..."}` as a tool-level
    /// failure. Users who want to signal a failure from their JS should
    /// `throw` — the surrounding do/catch already maps that to `.error(...)`
    /// via `WKJavaScriptExceptionMessage`. Silently hijacking any `error`
    /// key was a footgun: a script that happened to return
    /// `{error: null, data: ...}` or fetched a response body containing an
    /// `error` field turned into a fake tool failure.
    /// Wraps an `execute_js` script so its return value is converted to plain
    /// JSON-able data *inside the page*, before WebKit serializes it across the
    /// WebContent→UI IPC boundary.
    ///
    /// [T-ios-browseruse-domrect-clone] Six crash reports segfault in
    /// `WebCore::CloneDeserializer::readDOMRect` ← `readTerminal` ←
    /// `deserialize`, reached from
    /// `-[WKWebView _evaluateJavaScript:asAsyncFunction:…]`'s completion — i.e.
    /// while decoding the value a script RETURNED. Only `execute_js` can reach
    /// it: every in-tree script returns a `JSON.stringify` string, so the
    /// offending value is always LLM-authored (`return el.getBoundingClientRect()`
    /// is the obvious way to write it, and the tool schema never said not to).
    ///
    /// The fix has to live in JS. The crash is *inside* the deserializer, so it
    /// happens before any Swift code — `stringifyJSReturn` included — ever sees
    /// the value; nothing on our side can intercept it.
    ///
    /// Measured against a current WebKit (probe, 2026-08-22), a returned
    /// `DOMRect` does not crash but deserializes to **nil**, and
    /// `[DOMRect]`/`{r: DOMRect}` to `[null]`/`{}` — so on every device this
    /// silently drops the data the script was trying to report, while on the
    /// affected versions it segfaults. `.toJSON()` round-trips correctly. That
    /// makes this a data-loss fix first and a crash fix second.
    ///
    /// Rather than enumerate the DOM types with the bug, normalize structurally:
    /// anything exposing `toJSON()` is asked for it, and any remaining non-plain
    /// object is reduced to its own enumerable properties. Plain
    /// objects/arrays/primitives pass through untouched, so well-behaved scripts
    /// are unaffected. Cycles are tracked with a `WeakSet`, depth is capped, and
    /// the whole thing is wrapped in try/catch that falls back to the raw value
    /// — a normalizer that could itself throw would turn a working script into a
    /// tool error, which is a worse failure than the one being fixed.
    static func wrapExecuteJSReturn(_ script: String) -> String {
        """
        const __psycheNormalize = (function () {
            const MAX_DEPTH = 32;
            function norm(v, depth, seen) {
                if (v === null || v === undefined) return null;
                const t = typeof v;
                if (t === 'number') return isFinite(v) ? v : String(v);
                if (t === 'string' || t === 'boolean') return v;
                if (t === 'bigint') return String(v);
                if (t === 'function' || t === 'symbol') return undefined;
                if (depth >= MAX_DEPTH) return '[max depth]';
                if (seen.has(v)) return '[circular]';
                seen.add(v);
                try {
                    if (Array.isArray(v)) {
                        const out = [];
                        for (let i = 0; i < v.length; i++) out.push(norm(v[i], depth + 1, seen));
                        return out;
                    }
                    // DOMRect/DOMPoint/DOMMatrix and friends all implement
                    // toJSON(); so do Date and URL, whose JSON form is the
                    // useful one anyway.
                    if (typeof v.toJSON === 'function') {
                        return norm(v.toJSON(), depth + 1, seen);
                    }
                    if (v instanceof Error) {
                        return { name: v.name, message: v.message, stack: String(v.stack || '') };
                    }
                    if (typeof Node !== 'undefined' && v instanceof Node) {
                        return { nodeName: v.nodeName, id: v.id || null,
                                 text: String(v.textContent || '').substring(0, 200) };
                    }
                    if (typeof v[Symbol.iterator] === 'function' && !(v instanceof String)) {
                        const out = [];
                        for (const item of v) {
                            out.push(norm(item, depth + 1, seen));
                            if (out.length >= 1000) break;
                        }
                        return out;
                    }
                    // Plain object, or a host object whose own enumerable
                    // properties are the best available description.
                    const out = {};
                    for (const k in v) {
                        const got = norm(v[k], depth + 1, seen);
                        if (got !== undefined) out[k] = got;
                    }
                    return out;
                } finally {
                    seen.delete(v);
                }
            }
            return function (v) {
                try { return norm(v, 0, new WeakSet()); } catch (e) { return v; }
            };
        })();
        const __psycheResult = await (async () => {
        \(script)
        })();
        return __psycheNormalize(__psycheResult);
        """
    }

    static func stringifyJSReturn(_ value: Any?) -> String {
        guard let value else { return "null" }
        if let str = value as? String { return str }
        let sanitized = sanitizeForJSON(value)
        if JSONSerialization.isValidJSONObject(sanitized) {
            if let data = try? JSONSerialization.data(withJSONObject: sanitized, options: []),
               let s = String(data: data, encoding: .utf8) {
                return s
            }
        }
        if let data = try? JSONSerialization.data(
            withJSONObject: sanitized, options: [.fragmentsAllowed]
        ), let s = String(data: data, encoding: .utf8) {
            return s
        }
        return String(describing: value)
    }

    /// Maximum nesting depth walked by `sanitizeForJSON`.
    static let maxSanitizeDepth = 64

    /// Placeholder substituted for a subtree deeper than `maxSanitizeDepth`.
    static let sanitizeTruncationMarker = "[truncated: nesting deeper than \(maxSanitizeDepth) levels]"

    /// Recursively replace non-finite Doubles/Floats (NaN, ±Infinity) with NSNull so the result is safe to
    /// hand to `JSONSerialization`.
    static func sanitizeForJSON(_ value: Any, depth: Int = 0) -> Any {
        if depth > maxSanitizeDepth {
            browserUseLogger.warning("[JS] sanitizeForJSON hit the \(maxSanitizeDepth)-level depth cap — truncating the deeper subtree")
            return sanitizeTruncationMarker
        }
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict { out[k] = sanitizeForJSON(v, depth: depth + 1) }
            return out
        }
        if let array = value as? [Any] {
            return array.map { sanitizeForJSON($0, depth: depth + 1) }
        }
        if let number = value as? NSNumber {
            let typeID = CFNumberGetType(number as CFNumber)
            if typeID == .float32Type || typeID == .float64Type || typeID == .cgFloatType {
                let d = number.doubleValue
                if !d.isFinite { return NSNull() }
            }
            return number
        }
        return value
    }

    /// Format a JSON result dict from browser JS into human-readable lines.
    static func formatJSONResult(_ json: [String: Any]) -> String {
        var lines: [String] = []

        if json["clicked"] as? Bool == true {
            let tag = json["tag"] as? String ?? "?"
            lines.append("Clicked <\(tag)>")
            if let x = json["x"], let y = json["y"] {
                lines.append("  Position: (\(x), \(y))")
            }
            if let text = json["text"] as? String, !text.isEmpty {
                lines.append("  Text: \(text.prefix(200))")
            }
        }
        else if json["typed"] as? Bool == true {
            let sel = json["selector"] as? String ?? "?"
            let len = json["length"] as? Int ?? 0
            lines.append("Typed \(len) chars into \(sel)")
        }
        else if json["scrolled"] as? Bool == true {
            let dir = json["direction"] as? String ?? "?"
            let amt = json["amount"] as? Int ?? 0
            lines.append("Scrolled \(dir) \(amt)px")
            if let y = json["scrollY"] { lines.append("  Scroll Y: \(y)") }
            if let h = json["scrollHeight"] { lines.append("  Page height: \(h)") }
            if let vh = json["viewportHeight"] { lines.append("  Viewport height: \(vh)") }
        }
        else if let sel = json["scrolledTo"] as? String {
            let tag = json["tag"] as? String ?? "?"
            lines.append("Scrolled to <\(tag)> (\(sel))")
        }
        else if json["hovered"] as? Bool == true {
            let tag = json["tag"] as? String ?? "?"
            lines.append("Hovered <\(tag)>")
            if let text = json["text"] as? String, !text.isEmpty {
                lines.append("  Text: \(text.prefix(200))")
            }
        }
        else if let text = json["text"] as? String, json["length"] != nil {
            if let title = json["title"] as? String, !title.isEmpty {
                lines.append("Title: \(title)")
            }
            let len = json["length"] as? Int ?? text.count
            lines.append("Text (\(len) chars):")
            lines.append(String(text.prefix(10000)))
        }
        else if let count = json["count"] as? Int, let elements = json["elements"] as? [[String: Any]] {
            let shown = json["shown"] as? Int ?? elements.count
            lines.append("Found \(count) element(s) (showing \(shown)):")
            for el in elements {
                let idx = el["index"] as? Int ?? 0
                let tag = el["tag"] as? String ?? "?"
                let text = (el["text"] as? String ?? "").prefix(80)
                var desc = "  [\(idx)] <\(tag)>"
                if let id = el["id"] as? String, !id.isEmpty { desc += " #\(id)" }
                if !text.isEmpty { desc += " \"\(text)\"" }
                if let href = el["href"] as? String, !href.isEmpty { desc += " → \(href)" }
                lines.append(desc)
            }
        }
        else {
            for (key, value) in json.sorted(by: { $0.key < $1.key }) {
                lines.append("  \(key): \(value)")
            }
        }

        return lines.joined(separator: "\n")
    }
}
