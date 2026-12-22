//
//  FastToolsOffloadBridge.swift
//  PsycheApp
//
//  Native iOS ARM64 implementations of high-frequency shell utilities:
//    1. psyche-search  — Multi-core file & content search (rg-compatible flags)
//    2. psyche-fetch   — Native Apple NSURLSession HTTP/2+3 client
//    3. psyche-json    — Native JSON query, filter, format & surgical edit
//    4. psyche-archive — Hardware-accelerated Compression zip/unzip/gzip/gunzip/tar
//
//  Executing these directly on iOS APFS / NSURLSession / libcompression skips
//  guest ARM64 emulation, fakefs SQLite lookups per file, and software TLS,
//  giving 20x-200x faster wall-clock execution than emulated shell equivalents.
//

import Compression
import Darwin
import Foundation

// MARK: - Cancellation Registry

private final class FastToolCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var cancelHandler: (() -> Void)?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func setCancelHandler(_ handler: (() -> Void)?) {
        lock.lock()
        let already = cancelled
        cancelHandler = handler
        lock.unlock()
        if already { handler?() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let handler = cancelHandler
        cancelHandler = nil
        lock.unlock()
        handler?()
    }
}

private final class FastToolAbortRegistry: @unchecked Sendable {
    static let shared = FastToolAbortRegistry()
    private let lock = NSLock()
    private var active: [String: [ObjectIdentifier: FastToolCancellationToken]] = [:]

    func begin(_ command: String) -> FastToolCancellationToken {
        let token = FastToolCancellationToken()
        lock.lock()
        active[command, default: [:]][ObjectIdentifier(token)] = token
        lock.unlock()
        return token
    }

    func end(_ command: String, token: FastToolCancellationToken) {
        lock.lock()
        active[command]?.removeValue(forKey: ObjectIdentifier(token))
        lock.unlock()
    }

    func abort(_ command: String) -> Bool {
        lock.lock()
        let tokens = active[command]?.values.map { $0 } ?? []
        lock.unlock()
        guard !tokens.isEmpty else { return false }
        for t in tokens { t.cancel() }
        return true
    }
}

// MARK: - Low-level POSIX FD I/O

private enum FastToolIO {
    @discardableResult
    static func writeAll(fd: Int32, bytes: UnsafeRawPointer, count: Int) -> Bool {
        guard fd >= 0, count > 0 else { return true }
        var written = 0
        while written < count {
            let n = Darwin.write(fd, bytes.advanced(by: written), count - written)
            if n > 0 {
                written += n
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return false
            }
        }
        return true
    }

    @discardableResult
    static func writeAll(fd: Int32, data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        return data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            return writeAll(fd: fd, bytes: base, count: raw.count)
        }
    }

    @discardableResult
    static func writeAll(fd: Int32, text: String) -> Bool {
        guard !text.isEmpty else { return true }
        return writeAll(fd: fd, data: Data(text.utf8))
    }

    static func readAll(fd: Int32, maxBytes: Int = 64 * 1024 * 1024) -> Data {
        guard fd >= 0 else { return Data() }
        var out = Data()
        let chunkSize = 65536
        let buf = UnsafeMutableRawPointer.allocate(byteCount: chunkSize, alignment: 1)
        defer { buf.deallocate() }
        while out.count < maxBytes {
            let want = min(chunkSize, maxBytes - out.count)
            let n = Darwin.read(fd, buf, want)
            if n > 0 {
                out.append(buf.assumingMemoryBound(to: UInt8.self), count: n)
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                break
            }
        }
        return out
    }

    static func stdinHasPipedOrFileData(_ fd: Int32) -> Bool {
        guard fd >= 0 else { return false }
        var st = Darwin.stat()
        guard Darwin.fstat(fd, &st) == 0 else { return false }
        let kind = st.st_mode & S_IFMT
        return kind == S_IFIFO || kind == S_IFREG || kind == S_IFSOCK
    }

    /// Resolve a CLI path argument to a local host URL (supports already-translated
    /// absolute host paths, untranslated guest paths, and CWD-relative paths).
    static func resolveHostURL(_ path: String) -> URL {
        if path.hasPrefix("/") {
            if FileManager.default.fileExists(atPath: path) {
                return URL(fileURLWithPath: path)
            }
            if let mapped = noff_resolve_host_path(path) {
                return URL(fileURLWithPath: mapped)
            }
            return URL(fileURLWithPath: path)
        }
        let cwd = FileManager.default.currentDirectoryPath
        return URL(fileURLWithPath: cwd).appendingPathComponent(path).standardizedFileURL
    }

    /// Convert a host path back into a clean guest-facing path for display.
    static func displayPath(for hostPath: String, baseHostPath: String?, requestedPrefix: String?) -> String {
        if let base = baseHostPath, let prefix = requestedPrefix {
            let normBase = base.hasSuffix("/") ? base : base + "/"
            if hostPath == base {
                return prefix
            }
            if hostPath.hasPrefix(normBase) {
                let rel = String(hostPath.dropFirst(normBase.count))
                if prefix == "." || prefix == "./" { return rel }
                let cleanPrefix = prefix.hasSuffix("/") ? String(prefix.dropLast()) : prefix
                return "\(cleanPrefix)/\(rel)"
            }
        }
        if let guest = PsycheFsRouter.shared.guestPath(forHostPath: hostPath) {
            return guest
        }
        let docs = NSSearchPathForDirectoriesInDomains(.documentDirectory, .userDomainMask, true).first ?? ""
        let dataRoot = (docs as NSString).appendingPathComponent("alpine-rootfs/data")
        if hostPath.hasPrefix(dataRoot + "/") {
            return "/" + String(hostPath.dropFirst(dataRoot.count + 1))
        }
        return hostPath
    }
}

// MARK: - Objective-C Entry Points

@objc public class FastToolsOffloadBridge: NSObject {

    @objc public static func requestAbortForCommand(_ command: String) -> Bool {
        return FastToolAbortRegistry.shared.abort(command)
    }

    @objc public static func runSearchWithArgs(
        _ args: [String],
        stdinFd: Int32,
        stdoutFd: Int32,
        stderrFd: Int32
    ) -> Int32 {
        let token = FastToolAbortRegistry.shared.begin("psyche-search")
        defer { FastToolAbortRegistry.shared.end("psyche-search", token: token) }
        return FastSearchTool.run(args: args, stdinFd: stdinFd, stdoutFd: stdoutFd, stderrFd: stderrFd, token: token)
    }

    @objc public static func runFetchWithArgs(
        _ args: [String],
        stdinFd: Int32,
        stdoutFd: Int32,
        stderrFd: Int32
    ) -> Int32 {
        let token = FastToolAbortRegistry.shared.begin("psyche-fetch")
        defer { FastToolAbortRegistry.shared.end("psyche-fetch", token: token) }
        return FastFetchTool.run(args: args, stdinFd: stdinFd, stdoutFd: stdoutFd, stderrFd: stderrFd, token: token)
    }

    @objc public static func runJsonWithArgs(
        _ args: [String],
        stdinFd: Int32,
        stdoutFd: Int32,
        stderrFd: Int32
    ) -> Int32 {
        let token = FastToolAbortRegistry.shared.begin("psyche-json")
        defer { FastToolAbortRegistry.shared.end("psyche-json", token: token) }
        return FastJsonTool.run(args: args, stdinFd: stdinFd, stdoutFd: stdoutFd, stderrFd: stderrFd, token: token)
    }

    @objc public static func runArchiveWithArgs(
        _ args: [String],
        stdinFd: Int32,
        stdoutFd: Int32,
        stderrFd: Int32
    ) -> Int32 {
        let token = FastToolAbortRegistry.shared.begin("psyche-archive")
        defer { FastToolAbortRegistry.shared.end("psyche-archive", token: token) }
        return FastArchiveTool.run(args: args, stdinFd: stdinFd, stdoutFd: stdoutFd, stderrFd: stderrFd, token: token)
    }
}

// ============================================================================
// MARK: - 1. psyche-search (Native Multi-Core Ripgrep-Compatible Search)
// ============================================================================

private enum FastSearchTool {
    private static let helpText = """
    psyche-search - Native iOS multi-core file & text search (rg-compatible)

    USAGE:
      psyche-search [OPTIONS] <PATTERN> [PATH ...]
      psyche-search --files [OPTIONS] [PATH ...]

    OPTIONS:
      -n, --line-number        Print 1-based line numbers (default)
      -N, --no-line-number     Suppress line numbers
      -i, --ignore-case        Case-insensitive matching
      -F, --fixed-strings      Treat pattern as literal text (fastest)
      -w, --word-regexp        Match whole words only
      -v, --invert-match       Print lines that do not match
      -l, --files-with-matches Print only paths with matching lines
      -c, --count              Print match count per file
      -m, --max-count <N>      Stop after N matches per file
      --max-results <N>        Cap total output lines (default: 5000)
      -A <N>, -B <N>, -C <N>   After / before / surrounding context lines
      -g, --glob <GLOB>        Include or exclude (!glob) file names (repeatable)
      -t, --type <TYPE>        Filter by file type (swift, py, js, ts, md, json, c, m, go, sh, ...)
      --files                  List candidate files without searching content
      -., --hidden             Include hidden files and directories
      -u / -uu / -uuu          Unrestricted (skip default ignores / hidden / binary+size caps)
      -h, --help               Show this help
    """

    private static let defaultIgnoredDirs: Set<String> = [
        ".git", ".hg", ".svn", "node_modules", "__pycache__", ".build",
        "DerivedData", ".venv", "venv", ".mypy_cache", ".pytest_cache", ".DS_Store"
    ]

    private static let typeExtensions: [String: Set<String>] = [
        "swift": ["swift"],
        "py": ["py", "pyi", "pyw"], "python": ["py", "pyi", "pyw"],
        "js": ["js", "mjs", "cjs", "jsx"],
        "ts": ["ts", "mts", "cts", "tsx"],
        "md": ["md", "markdown"], "markdown": ["md", "markdown"],
        "json": ["json", "jsonl", "ndjson"],
        "c": ["c", "h"], "h": ["h", "hpp", "hh"],
        "cpp": ["cpp", "cc", "cxx", "hpp", "hh", "h"],
        "objc": ["m", "mm", "h"], "m": ["m", "mm"],
        "go": ["go"],
        "rs": ["rs"], "rust": ["rs"],
        "sh": ["sh", "bash", "zsh", "ash"],
        "yaml": ["yml", "yaml"], "yml": ["yml", "yaml"],
        "toml": ["toml"],
        "html": ["html", "htm"],
        "css": ["css", "scss", "less"],
        "xml": ["xml", "plist", "xcprivacy", "svg"],
        "sql": ["sql"],
        "txt": ["txt", "log", "csv"],
    ]

    private struct Options {
        var pattern: String?
        var paths: [String] = []
        var filesOnly = false
        var lineNumbers = true
        var ignoreCase = false
        var fixedStrings = false
        var wordRegexp = false
        var invertMatch = false
        var filesWithMatches = false
        var countOnly = false
        var maxCountPerFile = 0
        var maxTotalResults = 5000
        var beforeContext = 0
        var afterContext = 0
        var includeGlobs: [String] = []
        var excludeGlobs: [String] = []
        var allowedExts: Set<String> = []
        var hidden = false
        var unrestrictedLevel = 0
    }

    static func run(
        args: [String],
        stdinFd: Int32,
        stdoutFd: Int32,
        stderrFd: Int32,
        token: FastToolCancellationToken
    ) -> Int32 {
        if args.isEmpty || args.contains("-h") || args.contains("--help") {
            FastToolIO.writeAll(fd: stderrFd, text: helpText + "\n")
            return 0
        }

        var opts = Options()
        var idx = 0
        var endOfFlags = false
        var positionals: [String] = []

        func nextValue(_ flag: String) -> String? {
            guard idx + 1 < args.count else {
                FastToolIO.writeAll(fd: stderrFd, text: "psyche-search: missing value for \(flag)\n")
                return nil
            }
            idx += 1
            return args[idx]
        }

        while idx < args.count {
            let arg = args[idx]
            if endOfFlags || !arg.hasPrefix("-") || arg == "-" {
                positionals.append(arg)
                idx += 1
                continue
            }
            if arg == "--" {
                endOfFlags = true
                idx += 1
                continue
            }

            switch arg {
            case "--files": opts.filesOnly = true
            case "--line-number": opts.lineNumbers = true
            case "--no-line-number": opts.lineNumbers = false
            case "--ignore-case": opts.ignoreCase = true
            case "--fixed-strings": opts.fixedStrings = true
            case "--word-regexp": opts.wordRegexp = true
            case "--invert-match": opts.invertMatch = true
            case "--files-with-matches": opts.filesWithMatches = true
            case "--count": opts.countOnly = true
            case "--hidden": opts.hidden = true
            case "--glob", "-g":
                guard let g = nextValue(arg) else { return 2 }
                if g.hasPrefix("!") {
                    opts.excludeGlobs.append(String(g.dropFirst()))
                } else {
                    opts.includeGlobs.append(g)
                }
            case "--type", "-t":
                guard let t = nextValue(arg) else { return 2 }
                let key = t.lowercased()
                if let exts = typeExtensions[key] {
                    opts.allowedExts.formUnion(exts)
                } else {
                    opts.allowedExts.insert(key)
                }
            case "--max-count", "-m":
                guard let v = nextValue(arg), let n = Int(v), n > 0 else { return 2 }
                opts.maxCountPerFile = n
            case "--max-results":
                guard let v = nextValue(arg), let n = Int(v), n > 0 else { return 2 }
                opts.maxTotalResults = n
            case "-A", "--after-context":
                guard let v = nextValue(arg), let n = Int(v), n >= 0 else { return 2 }
                opts.afterContext = n
            case "-B", "--before-context":
                guard let v = nextValue(arg), let n = Int(v), n >= 0 else { return 2 }
                opts.beforeContext = n
            case "-C", "--context":
                guard let v = nextValue(arg), let n = Int(v), n >= 0 else { return 2 }
                opts.beforeContext = n
                opts.afterContext = n
            case "-e", "--regexp":
                guard let p = nextValue(arg) else { return 2 }
                opts.pattern = p
            default:
                if arg.hasPrefix("--") {
                    FastToolIO.writeAll(fd: stderrFd, text: "psyche-search: unknown option '\(arg)'\n")
                    return 2
                }
                // Combined short flags like -ni, -rn, -ril, -uuu, -nF
                let chars = Array(arg.dropFirst())
                var ci = 0
                while ci < chars.count {
                    let ch = chars[ci]
                    switch ch {
                    case "n": opts.lineNumbers = true
                    case "N": opts.lineNumbers = false
                    case "i": opts.ignoreCase = true
                    case "F": opts.fixedStrings = true
                    case "w": opts.wordRegexp = true
                    case "v": opts.invertMatch = true
                    case "l": opts.filesWithMatches = true
                    case "c": opts.countOnly = true
                    case ".": opts.hidden = true
                    case "u": opts.unrestrictedLevel += 1
                    case "r", "R", "E", "H": break // accepted no-ops for grep compatibility
                    default:
                        FastToolIO.writeAll(fd: stderrFd, text: "psyche-search: unknown flag '-\(ch)'\n")
                        return 2
                    }
                    ci += 1
                }
            }
            idx += 1
        }

        if opts.unrestrictedLevel >= 2 { opts.hidden = true }

        if opts.filesOnly {
            opts.paths = positionals.isEmpty ? ["."] : positionals
            return runFilesMode(opts: opts, stdoutFd: stdoutFd, stderrFd: stderrFd, token: token)
        }

        if opts.pattern == nil {
            guard !positionals.isEmpty else {
                FastToolIO.writeAll(fd: stderrFd, text: "psyche-search: missing pattern (use --help)\n")
                return 2
            }
            opts.pattern = positionals.removeFirst()
        }
        let pattern = opts.pattern!
        opts.paths = positionals

        // Compile matcher once before fan-out
        let matcher: LineMatcher
        do {
            matcher = try LineMatcher(
                pattern: pattern,
                fixedStrings: opts.fixedStrings,
                ignoreCase: opts.ignoreCase,
                wordRegexp: opts.wordRegexp
            )
        } catch {
            FastToolIO.writeAll(fd: stderrFd, text: "psyche-search: invalid pattern '\(pattern)': \(error.localizedDescription)\n")
            return 2
        }

        // Stdin mode when explicitly "-" or no paths and stdin is piped
        if opts.paths == ["-"] || (opts.paths.isEmpty && FastToolIO.stdinHasPipedOrFileData(stdinFd)) {
            let data = FastToolIO.readAll(fd: stdinFd)
            let result = searchData(data, displayName: nil, showFilename: false, opts: opts, matcher: matcher, token: token)
            if !result.output.isEmpty {
                FastToolIO.writeAll(fd: stdoutFd, text: result.output)
            }
            return result.matchCount > 0 ? 0 : 1
        }

        if opts.paths.isEmpty { opts.paths = ["."] }

        let targets = collectFiles(opts: opts, stderrFd: stderrFd, token: token)
        if token.isCancelled { return 130 }
        if targets.isEmpty { return 1 }

        let showFilename = targets.count > 1 || opts.paths.contains(where: { p in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: FastToolIO.resolveHostURL(p).path, isDirectory: &isDir) && isDir.boolValue
        })

        // Parallel search across iOS cores, keeping deterministic sorted file order
        var slotOutputs = Array(repeating: "", count: targets.count)
        var slotMatches = Array(repeating: 0, count: targets.count)
        let capLock = NSLock()
        var totalLinesEmitted = 0
        var capReached = false

        let slotLock = NSLock()
        DispatchQueue.concurrentPerform(iterations: targets.count) { i in
            if token.isCancelled { return }
            capLock.lock()
            let stopped = capReached
            capLock.unlock()
            if stopped { return }

            let target = targets[i]
            autoreleasepool {
                guard let data = try? Data(contentsOf: target.url, options: .mappedIfSafe) else { return }
                if opts.unrestrictedLevel < 3 && isBinaryData(data) { return }
                let res = searchData(
                    data,
                    displayName: target.displayPath,
                    showFilename: showFilename,
                    opts: opts,
                    matcher: matcher,
                    token: token
                )
                if res.matchCount > 0 {
                    slotLock.lock()
                    slotOutputs[i] = res.output
                    slotMatches[i] = res.matchCount
                    slotLock.unlock()

                    capLock.lock()
                    totalLinesEmitted += res.emittedLines
                    if totalLinesEmitted >= opts.maxTotalResults {
                        capReached = true
                    }
                    capLock.unlock()
                }
            }
        }

        if token.isCancelled { return 130 }

        var totalMatches = 0
        var emitted = 0
        var outBuf = ""
        outBuf.reserveCapacity(65536)

        for i in 0..<targets.count {
            if slotMatches[i] == 0 { continue }
            totalMatches += slotMatches[i]
            let chunk = slotOutputs[i]
            if chunk.isEmpty { continue }
            let chunkLines = chunk.reduce(into: 0) { if $1 == "\n" { $0 += 1 } }
            if emitted + chunkLines > opts.maxTotalResults {
                let remaining = max(0, opts.maxTotalResults - emitted)
                if remaining > 0 {
                    let lines = chunk.split(separator: "\n", omittingEmptySubsequences: false).prefix(remaining)
                    outBuf += lines.joined(separator: "\n") + "\n"
                    emitted += remaining
                }
                break
            }
            outBuf += chunk
            emitted += chunkLines
            if outBuf.utf8.count >= 65536 {
                if !FastToolIO.writeAll(fd: stdoutFd, text: outBuf) { return 0 }
                outBuf.removeAll(keepingCapacity: true)
            }
        }
        if !outBuf.isEmpty {
            FastToolIO.writeAll(fd: stdoutFd, text: outBuf)
        }
        return totalMatches > 0 ? 0 : 1
    }

    private struct SearchTarget {
        let url: URL
        let displayPath: String
    }

    private static func runFilesMode(
        opts: Options,
        stdoutFd: Int32,
        stderrFd: Int32,
        token: FastToolCancellationToken
    ) -> Int32 {
        let targets = collectFiles(opts: opts, stderrFd: stderrFd, token: token)
        if token.isCancelled { return 130 }
        var buf = ""
        buf.reserveCapacity(32768)
        var count = 0
        for t in targets {
            if count >= opts.maxTotalResults { break }
            buf += t.displayPath
            buf += "\n"
            count += 1
            if buf.utf8.count >= 32768 {
                if !FastToolIO.writeAll(fd: stdoutFd, text: buf) { return 0 }
                buf.removeAll(keepingCapacity: true)
            }
        }
        if !buf.isEmpty { FastToolIO.writeAll(fd: stdoutFd, text: buf) }
        return count > 0 ? 0 : 1
    }

    private static func matchesGlob(_ pattern: String, fileName: String, relPath: String) -> Bool {
        let target = pattern.contains("/") ? relPath : fileName
        return fnmatch(pattern, target, 0) == 0
    }

    private static func collectFiles(
        opts: Options,
        stderrFd: Int32,
        token: FastToolCancellationToken
    ) -> [SearchTarget] {
        let fm = FileManager.default
        let maxFileBytes = 32 * 1024 * 1024
        var results: [SearchTarget] = []

        for rawPath in opts.paths {
            if token.isCancelled { break }
            let url = FastToolIO.resolveHostURL(rawPath)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                FastToolIO.writeAll(fd: stderrFd, text: "psyche-search: \(rawPath): No such file or directory\n")
                continue
            }

            let requestedPrefix: String? = rawPath.hasPrefix("/") ? nil : rawPath

            if !isDir.boolValue {
                let disp = FastToolIO.displayPath(for: url.path, baseHostPath: url.path, requestedPrefix: requestedPrefix)
                results.append(SearchTarget(url: url, displayPath: disp))
                continue
            }

            let basePath = url.path
            var enumOpts: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
            if !opts.hidden { enumOpts.insert(.skipsHiddenFiles) }

            guard let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey],
                options: enumOpts
            ) else { continue }

            for case let fileURL as URL in enumerator {
                if token.isCancelled { break }
                let name = fileURL.lastPathComponent
                let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey])
                if vals?.isSymbolicLink == true { continue }

                if vals?.isDirectory == true {
                    if opts.unrestrictedLevel == 0 && defaultIgnoredDirs.contains(name) {
                        enumerator.skipDescendants()
                        continue
                    }
                    if !opts.excludeGlobs.isEmpty {
                        let rel = FastToolIO.displayPath(for: fileURL.path, baseHostPath: basePath, requestedPrefix: requestedPrefix)
                        if opts.excludeGlobs.contains(where: { matchesGlob($0, fileName: name, relPath: rel) }) {
                            enumerator.skipDescendants()
                            continue
                        }
                    }
                    continue
                }

                guard vals?.isRegularFile == true else { continue }
                if opts.unrestrictedLevel < 3, let sz = vals?.fileSize, sz > maxFileBytes { continue }

                if !opts.allowedExts.isEmpty {
                    let ext = fileURL.pathExtension.lowercased()
                    if !opts.allowedExts.contains(ext) { continue }
                }

                let disp = FastToolIO.displayPath(for: fileURL.path, baseHostPath: basePath, requestedPrefix: requestedPrefix)
                if !opts.excludeGlobs.isEmpty && opts.excludeGlobs.contains(where: { matchesGlob($0, fileName: name, relPath: disp) }) {
                    continue
                }
                if !opts.includeGlobs.isEmpty && !opts.includeGlobs.contains(where: { matchesGlob($0, fileName: name, relPath: disp) }) {
                    continue
                }
                results.append(SearchTarget(url: fileURL, displayPath: disp))
            }
        }

        results.sort { $0.displayPath < $1.displayPath }
        return results
    }

    private static func isBinaryData(_ data: Data) -> Bool {
        let probeLen = min(data.count, 8192)
        guard probeLen > 0 else { return false }
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            return memchr(base, 0, probeLen) != nil
        }
    }

    private struct LineMatcher {
        let fixedLiteral: String?
        let fixedLower: String?
        let regex: NSRegularExpression?
        let ignoreCase: Bool

        init(pattern: String, fixedStrings: Bool, ignoreCase: Bool, wordRegexp: Bool) throws {
            self.ignoreCase = ignoreCase
            if fixedStrings && !wordRegexp {
                self.fixedLiteral = pattern
                self.fixedLower = ignoreCase ? pattern.lowercased() : nil
                self.regex = nil
            } else {
                var pat = fixedStrings ? NSRegularExpression.escapedPattern(for: pattern) : pattern
                if wordRegexp { pat = "\\b(?:\(pat))\\b" }
                var rxOpts: NSRegularExpression.Options = []
                if ignoreCase { rxOpts.insert(.caseInsensitive) }
                self.regex = try NSRegularExpression(pattern: pat, options: rxOpts)
                self.fixedLiteral = nil
                self.fixedLower = nil
            }
        }

        func matches(_ line: String) -> Bool {
            if let lit = fixedLiteral {
                if ignoreCase, let lower = fixedLower {
                    return line.range(of: lower, options: .caseInsensitive) != nil
                }
                return line.contains(lit)
            }
            guard let regex else { return false }
            let nsRange = NSRange(location: 0, length: (line as NSString).length)
            return regex.firstMatch(in: line, options: [], range: nsRange) != nil
        }
    }

    private struct FileSearchResult {
        let matchCount: Int
        let emittedLines: Int
        let output: String
    }

    private static func searchData(
        _ data: Data,
        displayName: String?,
        showFilename: Bool,
        opts: Options,
        matcher: LineMatcher,
        token: FastToolCancellationToken
    ) -> FileSearchResult {
        guard !data.isEmpty else { return FileSearchResult(matchCount: 0, emittedLines: 0, output: "") }
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)

        // Fast whole-file precheck for fixed-string positive search: skip splitting lines entirely!
        if !opts.invertMatch, let lit = matcher.fixedLiteral {
            if matcher.ignoreCase {
                if text.range(of: lit, options: .caseInsensitive) == nil {
                    return FileSearchResult(matchCount: 0, emittedLines: 0, output: "")
                }
            } else if !text.contains(lit) {
                return FileSearchResult(matchCount: 0, emittedLines: 0, output: "")
            }
        }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { sub -> String in
            var s = String(sub)
            if s.hasSuffix("\r") { s.removeLast() }
            return s
        }
        // Drop trailing empty element created by final newline
        let lineCount = (lines.last == "" && text.hasSuffix("\n")) ? lines.count - 1 : lines.count
        guard lineCount > 0 else { return FileSearchResult(matchCount: 0, emittedLines: 0, output: "") }

        var matchedIndices: [Int] = []
        for idx in 0..<lineCount {
            if (idx & 0x3FF) == 0 && token.isCancelled { break }
            let hit = matcher.matches(lines[idx])
            let keep = opts.invertMatch ? !hit : hit
            if keep {
                matchedIndices.append(idx)
                if opts.filesWithMatches {
                    let out = (displayName ?? "(stdin)") + "\n"
                    return FileSearchResult(matchCount: 1, emittedLines: 1, output: out)
                }
                if opts.maxCountPerFile > 0 && matchedIndices.count >= opts.maxCountPerFile {
                    break
                }
            }
        }

        guard !matchedIndices.isEmpty else {
            return FileSearchResult(matchCount: 0, emittedLines: 0, output: "")
        }

        if opts.countOnly {
            let prefix = (showFilename && displayName != nil) ? "\(displayName!):" : ""
            return FileSearchResult(
                matchCount: matchedIndices.count,
                emittedLines: 1,
                output: "\(prefix)\(matchedIndices.count)\n"
            )
        }

        var out = ""
        var emitted = 0
        let prefixName = (showFilename && displayName != nil) ? displayName! : nil

        if opts.beforeContext == 0 && opts.afterContext == 0 {
            for idx in matchedIndices {
                if let name = prefixName { out += name; out += ":" }
                if opts.lineNumbers { out += "\(idx + 1):" }
                out += lines[idx]
                out += "\n"
                emitted += 1
            }
        } else {
            let matchedSet = Set(matchedIndices)
            var included = Set<Int>()
            for idx in matchedIndices {
                let lo = max(0, idx - opts.beforeContext)
                let hi = min(lineCount - 1, idx + opts.afterContext)
                for k in lo...hi { included.insert(k) }
            }
            let sorted = included.sorted()
            var prev = -2
            for idx in sorted {
                if prev >= 0 && idx > prev + 1 {
                    out += "--\n"
                    emitted += 1
                }
                let sep = matchedSet.contains(idx) ? ":" : "-"
                if let name = prefixName { out += name; out += sep }
                if opts.lineNumbers { out += "\(idx + 1)\(sep)" }
                out += lines[idx]
                out += "\n"
                emitted += 1
                prev = idx
            }
        }

        return FileSearchResult(matchCount: matchedIndices.count, emittedLines: emitted, output: out)
    }
}

// ============================================================================
// MARK: - 2. psyche-fetch (Native Apple NSURLSession HTTP/2 + HTTP/3 Client)
// ============================================================================

private final class FastFetchSessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let followRedirects: Bool
    init(followRedirects: Bool) { self.followRedirects = followRedirects }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(followRedirects ? request : nil)
    }
}

private enum FastFetchTool {
    private static let helpText = """
    psyche-fetch - Native Apple NSURLSession HTTP/2+3 client (hardware TLS)

    USAGE:
      psyche-fetch [OPTIONS] <URL>

    OPTIONS:
      -X, --request <METHOD>    HTTP method (default: GET, or POST with -d)
      -H, --header <K: V>       Add request header (repeatable)
      -d, --data <DATA>         Request body (use @<path> to read from file)
      --data-raw <DATA>         Request body literal (ignores leading @)
      --data-binary <DATA>      Binary request body (use @<path> to read file)
      -o, --output <FILE>       Stream response directly to file (low RAM)
      -O, --remote-name         Save response using filename from URL
      -I, --head                HEAD request and print response headers
      -i, --include             Include HTTP status and response headers in output
      -L, --location            Follow HTTP redirects (default: on)
      --no-redirect             Do not follow HTTP redirects
      -f, --fail                Exit 22 on HTTP status >= 400
      -s, --silent              Suppress progress/diagnostic messages
      -S, --show-error          Show errors even with -s
      -u, --user <USER:PASS>    HTTP Basic authentication
      -A, --user-agent <UA>     Custom User-Agent header
      -m, --max-time <SEC>      Request timeout in seconds (default: 60)
      --json                    Emit structured JSON summary (status, headers, bytes, elapsed_ms)
      -h, --help                Show this help
    """

    static func run(
        args: [String],
        stdinFd: Int32,
        stdoutFd: Int32,
        stderrFd: Int32,
        token: FastToolCancellationToken
    ) -> Int32 {
        if args.isEmpty || args.contains("-h") || args.contains("--help") {
            FastToolIO.writeAll(fd: stderrFd, text: helpText + "\n")
            return 0
        }

        var method: String?
        var headers: [(String, String)] = []
        var bodyData: Data?
        var outputPath: String?
        var remoteName = false
        var headOnly = false
        var includeHeaders = false
        var followRedirects = true
        var failOnError = false
        var silent = false
        var showError = false
        var jsonSummary = false
        var maxTime: TimeInterval = 60.0
        var urlString: String?

        var idx = 0
        func nextValue(_ flag: String) -> String? {
            guard idx + 1 < args.count else {
                FastToolIO.writeAll(fd: stderrFd, text: "psyche-fetch: missing value for \(flag)\n")
                return nil
            }
            idx += 1
            return args[idx]
        }

        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "-X", "--request":
                guard let v = nextValue(arg) else { return 2 }
                method = v.uppercased()
            case "-H", "--header":
                guard let v = nextValue(arg) else { return 2 }
                if let colon = v.firstIndex(of: ":") {
                    let k = String(v[..<colon]).trimmingCharacters(in: .whitespaces)
                    let val = String(v[v.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if !k.isEmpty { headers.append((k, val)) }
                }
            case "-d", "--data", "--data-binary":
                guard let v = nextValue(arg) else { return 2 }
                if v == "@-" {
                    bodyData = FastToolIO.readAll(fd: stdinFd)
                } else if v.hasPrefix("@") {
                    let fileURL = FastToolIO.resolveHostURL(String(v.dropFirst()))
                    guard let fileData = try? Data(contentsOf: fileURL) else {
                        FastToolIO.writeAll(fd: stderrFd, text: "psyche-fetch: cannot read '\(v.dropFirst())'\n")
                        return 26
                    }
                    bodyData = fileData
                } else {
                    bodyData = Data(v.utf8)
                }
            case "--data-raw":
                guard let v = nextValue(arg) else { return 2 }
                bodyData = Data(v.utf8)
            case "-o", "--output":
                guard let v = nextValue(arg) else { return 2 }
                outputPath = v
            case "-O", "--remote-name":
                remoteName = true
            case "-I", "--head":
                headOnly = true
                method = "HEAD"
            case "-i", "--include":
                includeHeaders = true
            case "-L", "--location":
                followRedirects = true
            case "--no-redirect":
                followRedirects = false
            case "-f", "--fail":
                failOnError = true
            case "-s", "--silent":
                silent = true
            case "-S", "--show-error":
                showError = true
            case "-u", "--user":
                guard let v = nextValue(arg) else { return 2 }
                let b64 = Data(v.utf8).base64EncodedString()
                headers.append(("Authorization", "Basic \(b64)"))
            case "-A", "--user-agent":
                guard let v = nextValue(arg) else { return 2 }
                headers.append(("User-Agent", v))
            case "-m", "--max-time", "--connect-timeout":
                guard let v = nextValue(arg), let sec = Double(v), sec > 0 else { return 2 }
                maxTime = sec
            case "--json":
                jsonSummary = true
            default:
                if arg.hasPrefix("-") && !arg.hasPrefix("--") && arg.count > 2 {
                    // Combined short flags like -fsSL, -sSL, -sL
                    for ch in arg.dropFirst() {
                        switch ch {
                        case "f": failOnError = true
                        case "s": silent = true
                        case "S": showError = true
                        case "L": followRedirects = true
                        case "i": includeHeaders = true
                        case "I": headOnly = true; method = "HEAD"
                        case "O": remoteName = true
                        default:
                            FastToolIO.writeAll(fd: stderrFd, text: "psyche-fetch: unknown flag '-\(ch)'\n")
                            return 2
                        }
                    }
                } else if arg.hasPrefix("-") {
                    FastToolIO.writeAll(fd: stderrFd, text: "psyche-fetch: unknown option '\(arg)'\n")
                    return 2
                } else {
                    urlString = arg
                }
            }
            idx += 1
        }

        guard let rawURL = urlString, let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(), (scheme == "http" || scheme == "https") else {
            FastToolIO.writeAll(fd: stderrFd, text: "psyche-fetch: valid http(s) URL required\n")
            return 3
        }

        if remoteName && outputPath == nil {
            let last = url.lastPathComponent
            outputPath = (last.isEmpty || last == "/") ? "index.html" : last
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: maxTime)
        request.httpMethod = method ?? (bodyData != nil ? "POST" : "GET")
        request.httpBody = bodyData
        var hasUserAgent = false
        for (k, v) in headers {
            if k.caseInsensitiveCompare("User-Agent") == .orderedSame { hasUserAgent = true }
            request.addValue(v, forHTTPHeaderField: k)
        }
        if !hasUserAgent {
            request.setValue("psyche-fetch/1.0 (iOS NSURLSession)", forHTTPHeaderField: "User-Agent")
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = maxTime
        config.timeoutIntervalForResource = max(maxTime * 2, 120)
        config.httpShouldSetCookies = false
        let delegate = FastFetchSessionDelegate(followRedirects: followRedirects)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let start = Date()
        let sem = DispatchSemaphore(value: 0)
        var capturedResponse: URLResponse?
        var capturedData: Data?
        var capturedBytes: Int64 = 0
        var capturedError: Error?
        var fileWriteError: Error?

        let task: URLSessionTask
        if let outPath = outputPath, !headOnly {
            let destURL = FastToolIO.resolveHostURL(outPath)
            task = session.downloadTask(with: request) { tempURL, response, error in
                capturedResponse = response
                capturedError = error
                if error == nil, let tempURL {
                    do {
                        let fm = FileManager.default
                        let parent = destURL.deletingLastPathComponent()
                        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
                        if fm.fileExists(atPath: destURL.path) {
                            try fm.removeItem(at: destURL)
                        }
                        try fm.moveItem(at: tempURL, to: destURL)
                        if let attrs = try? fm.attributesOfItem(atPath: destURL.path),
                           let sz = attrs[.size] as? Int64 {
                            capturedBytes = sz
                        }
                    } catch {
                        fileWriteError = error
                    }
                }
                sem.signal()
            }
        } else {
            task = session.dataTask(with: request) { data, response, error in
                capturedResponse = response
                capturedData = data
                capturedBytes = Int64(data?.count ?? 0)
                capturedError = error
                sem.signal()
            }
        }

        token.setCancelHandler { task.cancel() }
        task.resume()

        let waitResult = sem.wait(timeout: .now() + maxTime + 5.0)
        token.setCancelHandler(nil)

        if token.isCancelled {
            task.cancel()
            return 130
        }
        if waitResult == .timedOut {
            task.cancel()
            if !silent || showError {
                FastToolIO.writeAll(fd: stderrFd, text: "psyche-fetch: timed out after \(Int(maxTime))s\n")
            }
            return 28
        }
        if let err = capturedError {
            if !silent || showError {
                FastToolIO.writeAll(fd: stderrFd, text: "psyche-fetch: \(err.localizedDescription)\n")
            }
            return 7
        }
        if let fErr = fileWriteError {
            FastToolIO.writeAll(fd: stderrFd, text: "psyche-fetch: failed to save output: \(fErr.localizedDescription)\n")
            return 23
        }

        let elapsedMs = Int(Date().timeIntervalSince(start) * 1000)
        let httpResp = capturedResponse as? HTTPURLResponse
        let status = httpResp?.statusCode ?? 0

        if failOnError && status >= 400 {
            if !silent || showError {
                FastToolIO.writeAll(fd: stderrFd, text: "psyche-fetch: HTTP error \(status)\n")
            }
            return 22
        }

        if jsonSummary {
            var headerDict: [String: String] = [:]
            if let all = httpResp?.allHeaderFields {
                for (k, v) in all {
                    headerDict[String(describing: k)] = String(describing: v)
                }
            }
            var obj: [String: Any] = [
                "ok": status >= 200 && status < 400,
                "status": status,
                "url": httpResp?.url?.absoluteString ?? rawURL,
                "bytes": capturedBytes,
                "elapsed_ms": elapsedMs,
                "headers": headerDict,
            ]
            if let outPath = outputPath { obj["output_file"] = outPath }
            if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
                FastToolIO.writeAll(fd: stdoutFd, data: data)
                FastToolIO.writeAll(fd: stdoutFd, text: "\n")
            }
            return (status >= 400 && failOnError) ? 22 : 0
        }

        if (headOnly || includeHeaders), let httpResp {
            var hdr = "HTTP/1.1 \(httpResp.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: httpResp.statusCode))\r\n"
            let sortedKeys = httpResp.allHeaderFields.keys.map { String(describing: $0) }.sorted()
            for k in sortedKeys {
                if let v = httpResp.allHeaderFields[k] {
                    hdr += "\(k): \(v)\r\n"
                }
            }
            hdr += "\r\n"
            FastToolIO.writeAll(fd: stdoutFd, text: hdr)
        }

        if !headOnly && outputPath == nil, let data = capturedData {
            FastToolIO.writeAll(fd: stdoutFd, data: data)
        }

        return 0
    }
}

// ============================================================================
// MARK: - 3. psyche-json (Native JSON Query, Filter, Format & Surgical Edit)
// ============================================================================

private enum FastJsonTool {
    private static let helpText = """
    psyche-json - Native iOS high-speed JSON query, filter, format & edit tool

    USAGE:
      psyche-json [OPTIONS] [FILTER] [FILE ...]
      psyche-json --set <PATH>=<JSON> [-i] [FILE]
      psyche-json --del <PATH> [-i] [FILE]

    OPTIONS:
      -r, --raw-output     Output strings without JSON quotes
      -c, --compact-output Compact single-line JSON
      -S, --sort-keys      Sort object keys
      -e, --exit-status    Exit 1 if final output is false/null/empty
      -s, --slurp          Read JSONL / multiple values into a single array
      --set <path>=<json>  Set a dot/bracket path (e.g. .a.b[0]=42 or .name="foo")
      --del <path>         Delete a dot/bracket path (e.g. .a.b)
      -i, --in-place       Write --set / --del result back to FILE
      -h, --help           Show this help

    SUPPORTED FILTERS:
      . | .key | .a.b[0] | .[-1] | .[1:3] | .[] | .items[] | .name
      keys, keys_unsorted, values, length, type, first, last, reverse, sort,
      unique, flatten, to_entries, from_entries, not, empty, tonumber, tostring,
      has("k"), contains("s"), startswith("s"), endswith("s"),
      select(.x == 1), map(.name), [.a, .b], {k: .v}
    """

    private enum JsonErr: Error, LocalizedError {
        case parse(String)
        case eval(String)
        var errorDescription: String? {
            switch self {
            case .parse(let m): return m
            case .eval(let m): return m
            }
        }
    }

    static func run(
        args: [String],
        stdinFd: Int32,
        stdoutFd: Int32,
        stderrFd: Int32,
        token: FastToolCancellationToken
    ) -> Int32 {
        if args.contains("-h") || args.contains("--help") {
            FastToolIO.writeAll(fd: stderrFd, text: helpText + "\n")
            return 0
        }

        var rawOutput = false
        var compact = false
        var sortKeys = false
        var exitStatus = false
        var slurp = false
        var inPlace = false
        var setSpecs: [(String, String)] = []
        var delSpecs: [String] = []
        var positionals: [String] = []

        var idx = 0
        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "-r", "--raw-output": rawOutput = true
            case "-c", "--compact-output": compact = true
            case "-S", "--sort-keys": sortKeys = true
            case "-e", "--exit-status": exitStatus = true
            case "-s", "--slurp": slurp = true
            case "-i", "--in-place": inPlace = true
            case "--set":
                guard idx + 1 < args.count else {
                    FastToolIO.writeAll(fd: stderrFd, text: "psyche-json: missing argument for --set\n")
                    return 2
                }
                idx += 1
                let spec = args[idx]
                guard let eq = spec.firstIndex(of: "=") else {
                    FastToolIO.writeAll(fd: stderrFd, text: "psyche-json: --set expects <path>=<json>\n")
                    return 2
                }
                setSpecs.append((String(spec[..<eq]), String(spec[spec.index(after: eq)...])))
            case "--del":
                guard idx + 1 < args.count else {
                    FastToolIO.writeAll(fd: stderrFd, text: "psyche-json: missing argument for --del\n")
                    return 2
                }
                idx += 1
                delSpecs.append(args[idx])
            default:
                if arg.hasPrefix("-") && !arg.hasPrefix("--") && arg.count > 2 {
                    for ch in arg.dropFirst() {
                        switch ch {
                        case "r": rawOutput = true
                        case "c": compact = true
                        case "S": sortKeys = true
                        case "e": exitStatus = true
                        case "s": slurp = true
                        case "i": inPlace = true
                        default:
                            FastToolIO.writeAll(fd: stderrFd, text: "psyche-json: unknown flag '-\(ch)'\n")
                            return 2
                        }
                    }
                } else if arg.hasPrefix("-") && arg != "-" {
                    FastToolIO.writeAll(fd: stderrFd, text: "psyche-json: unknown option '\(arg)'\n")
                    return 2
                } else {
                    positionals.append(arg)
                }
            }
            idx += 1
        }

        let isEditMode = !setSpecs.isEmpty || !delSpecs.isEmpty
        var filterExpr = "."
        var files: [String] = []
        if isEditMode {
            files = positionals
        } else if !positionals.isEmpty {
            filterExpr = positionals[0]
            files = Array(positionals.dropFirst())
        }

        // Load input data
        let inputDatas: [(path: String?, data: Data)]
        if files.isEmpty || files == ["-"] {
            inputDatas = [(nil, FastToolIO.readAll(fd: stdinFd))]
        } else {
            var loaded: [(String?, Data)] = []
            for f in files {
                let u = FastToolIO.resolveHostURL(f)
                guard let d = try? Data(contentsOf: u) else {
                    FastToolIO.writeAll(fd: stderrFd, text: "psyche-json: cannot read '\(f)'\n")
                    return 2
                }
                loaded.append((u.path, d))
            }
            inputDatas = loaded
        }

        var allOutputs: [Any] = []
        for item in inputDatas {
            if token.isCancelled { return 130 }
            let inputs: [Any]
            do {
                inputs = try parseJsonInputs(item.data, slurp: slurp)
            } catch {
                FastToolIO.writeAll(fd: stderrFd, text: "psyche-json: invalid JSON: \(error.localizedDescription)\n")
                return 4
            }

            if isEditMode {
                guard var root = inputs.first else { continue }
                do {
                    for (path, valStr) in setSpecs {
                        let newVal = try parseJsonFragment(valStr)
                        root = try applySet(root, path: path, value: newVal)
                    }
                    for path in delSpecs {
                        root = try applyDel(root, path: path)
                    }
                } catch {
                    FastToolIO.writeAll(fd: stderrFd, text: "psyche-json: \(error.localizedDescription)\n")
                    return 5
                }
                let formatted = formatOutput(root, raw: rawOutput, compact: compact, sortKeys: sortKeys) + "\n"
                if inPlace, let hostPath = item.path {
                    do {
                        try Data(formatted.utf8).write(to: URL(fileURLWithPath: hostPath), options: .atomic)
                    } catch {
                        FastToolIO.writeAll(fd: stderrFd, text: "psyche-json: write failed: \(error.localizedDescription)\n")
                        return 1
                    }
                } else {
                    FastToolIO.writeAll(fd: stdoutFd, text: formatted)
                }
                allOutputs.append(root)
                continue
            }

            for root in inputs {
                do {
                    let vals = try evalExpr(filterExpr, on: root)
                    for v in vals {
                        allOutputs.append(v)
                        let line = formatOutput(v, raw: rawOutput, compact: compact, sortKeys: sortKeys) + "\n"
                        if !FastToolIO.writeAll(fd: stdoutFd, text: line) { return 0 }
                    }
                } catch {
                    FastToolIO.writeAll(fd: stderrFd, text: "psyche-json: \(error.localizedDescription)\n")
                    return 5
                }
            }
        }

        if exitStatus {
            guard let last = allOutputs.last else { return 1 }
            if last is NSNull { return 1 }
            if let b = asBool(last), !b { return 1 }
        }
        return 0
    }

    private static func parseJsonInputs(_ data: Data, slurp: Bool) throws -> [Any] {
        let trimmed = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty { return slurp ? [[]] : [] }
        if let single = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: [.fragmentsAllowed]) {
            return slurp ? [[single]] : [single]
        }
        // Fallback: NDJSON / line-delimited JSON
        var items: [Any] = []
        for line in trimmed.split(separator: "\n") {
            let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.isEmpty { continue }
            let obj = try JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed])
            items.append(obj)
        }
        return slurp ? [items] : items
    }

    private static func parseJsonFragment(_ text: String) throws -> Any {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return try JSONSerialization.jsonObject(with: Data(t.utf8), options: [.fragmentsAllowed])
    }

    private static func asBool(_ value: Any) -> Bool? {
        guard let num = value as? NSNumber else { return nil }
        return CFGetTypeID(num) == CFBooleanGetTypeID() ? num.boolValue : nil
    }

    private static func isTruthy(_ value: Any) -> Bool {
        if value is NSNull { return false }
        if let b = asBool(value) { return b }
        return true
    }

    private static func formatOutput(_ value: Any, raw: Bool, compact: Bool, sortKeys: Bool) -> String {
        if raw, let s = value as? String { return s }
        if value is NSNull { return "null" }
        if let b = asBool(value) { return b ? "true" : "false" }
        if let num = value as? NSNumber { return num.stringValue }
        if let s = value as? String {
            if let d = try? JSONSerialization.data(withJSONObject: [s], options: []),
               let arr = String(data: d, encoding: .utf8), arr.count >= 2 {
                return String(arr.dropFirst().dropLast())
            }
            return "\"\(s)\""
        }
        var opts: JSONSerialization.WritingOptions = [.fragmentsAllowed]
        if !compact { opts.insert(.prettyPrinted) }
        if sortKeys { opts.insert(.sortedKeys) }
        if #available(iOS 13.0, *) { opts.insert(.withoutEscapingSlashes) }
        if let data = try? JSONSerialization.data(withJSONObject: value, options: opts),
           let str = String(data: data, encoding: .utf8) {
            return str
        }
        return "\(value)"
    }

    // MARK: Expression evaluator

    private static func splitTopLevel(_ s: String, delimiter: Character) -> [String] {
        var parts: [String] = []
        var cur = ""
        var depthParen = 0, depthBracket = 0, depthBrace = 0
        var inString = false
        var escaped = false
        for ch in s {
            if inString {
                cur.append(ch)
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
                continue
            }
            if ch == "\"" { inString = true; cur.append(ch); continue }
            if ch == "(" { depthParen += 1 }
            else if ch == ")" { depthParen -= 1 }
            else if ch == "[" { depthBracket += 1 }
            else if ch == "]" { depthBracket -= 1 }
            else if ch == "{" { depthBrace += 1 }
            else if ch == "}" { depthBrace -= 1 }
            if ch == delimiter && depthParen == 0 && depthBracket == 0 && depthBrace == 0 {
                parts.append(cur.trimmingCharacters(in: .whitespacesAndNewlines))
                cur = ""
            } else {
                cur.append(ch)
            }
        }
        let tail = cur.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty || !parts.isEmpty { parts.append(tail) }
        return parts
    }

    private static func evalExpr(_ expr: String, on value: Any) throws -> [Any] {
        let trimmed = expr.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." { return [value] }

        // Pipe: a | b | c
        let pipeStages = splitTopLevel(trimmed, delimiter: "|")
        if pipeStages.count > 1 {
            var current: [Any] = [value]
            for stage in pipeStages {
                var next: [Any] = []
                for v in current {
                    next.append(contentsOf: try evalExpr(stage, on: v))
                }
                current = next
            }
            return current
        }

        // Comma: a, b
        let commaParts = splitTopLevel(trimmed, delimiter: ",")
        if commaParts.count > 1 {
            var out: [Any] = []
            for p in commaParts {
                out.append(contentsOf: try evalExpr(p, on: value))
            }
            return out
        }

        // Parentheses
        if trimmed.hasPrefix("(") && trimmed.hasSuffix(")") {
            let inner = String(trimmed.dropFirst().dropLast())
            if isBalanced(inner) { return try evalExpr(inner, on: value) }
        }

        // Array construction: [...]
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
            let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            if isBalanced(inner) {
                if inner.isEmpty { return [[]] }
                return [try evalExpr(inner, on: value)]
            }
        }

        // Object construction: {k: expr, ...}
        if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") {
            let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            if isBalanced(inner) {
                var dict: [String: Any] = [:]
                if !inner.isEmpty {
                    for pair in splitTopLevel(inner, delimiter: ",") {
                        let kv = splitTopLevel(pair, delimiter: ":")
                        if kv.count == 2 {
                            var k = kv[0].trimmingCharacters(in: .whitespacesAndNewlines)
                            if k.hasPrefix("\"") && k.hasSuffix("\"") && k.count >= 2 {
                                k = String(k.dropFirst().dropLast())
                            }
                            let vals = try evalExpr(kv[1], on: value)
                            dict[k] = vals.first ?? NSNull()
                        } else if kv.count == 1 {
                            let k = kv[0].trimmingCharacters(in: .whitespacesAndNewlines)
                            if let d = value as? [String: Any] {
                                dict[k] = d[k] ?? NSNull()
                            } else {
                                dict[k] = NSNull()
                            }
                        }
                    }
                }
                return [dict]
            }
        }

        // Boolean operators: or / and
        if let (lhs, rhs) = splitKeyword(trimmed, keyword: " or ") {
            let lv = (try evalExpr(lhs, on: value)).first ?? NSNull()
            if isTruthy(lv) { return [true] }
            let rv = (try evalExpr(rhs, on: value)).first ?? NSNull()
            return [isTruthy(rv)]
        }
        if let (lhs, rhs) = splitKeyword(trimmed, keyword: " and ") {
            let lv = (try evalExpr(lhs, on: value)).first ?? NSNull()
            if !isTruthy(lv) { return [false] }
            let rv = (try evalExpr(rhs, on: value)).first ?? NSNull()
            return [isTruthy(rv)]
        }

        // Comparisons: ==, !=, >=, <=, >, <
        for op in ["==", "!=", ">=", "<=", ">", "<"] {
            if let (lhs, rhs) = splitOperator(trimmed, op: op) {
                let lv = (try evalExpr(lhs, on: value)).first ?? NSNull()
                let rv = (try evalExpr(rhs, on: value)).first ?? NSNull()
                return [compareValues(lv, rv, op: op)]
            }
        }

        // Parameterized builtins
        if trimmed.hasPrefix("select(") && trimmed.hasSuffix(")") {
            let cond = String(trimmed.dropFirst(7).dropLast())
            let res = (try evalExpr(cond, on: value)).first ?? NSNull()
            return isTruthy(res) ? [value] : []
        }
        if trimmed.hasPrefix("map(") && trimmed.hasSuffix(")") {
            let body = String(trimmed.dropFirst(4).dropLast())
            guard let arr = value as? [Any] else { throw JsonErr.eval("map() requires an array") }
            var out: [Any] = []
            for elem in arr { out.append(contentsOf: try evalExpr(body, on: elem)) }
            return [out]
        }
        if trimmed.hasPrefix("has(") && trimmed.hasSuffix(")") {
            let arg = String(trimmed.dropFirst(4).dropLast())
            let keyVal = (try evalExpr(arg, on: value)).first
            if let d = value as? [String: Any], let k = keyVal as? String {
                return [d[k] != nil]
            }
            if let a = value as? [Any], let n = keyVal as? NSNumber, asBool(n) == nil {
                let i = n.intValue
                return [i >= 0 && i < a.count]
            }
            return [false]
        }
        if trimmed.hasPrefix("contains(") && trimmed.hasSuffix(")") {
            let arg = String(trimmed.dropFirst(9).dropLast())
            let needle = (try evalExpr(arg, on: value)).first
            if let s = value as? String, let n = needle as? String { return [s.contains(n)] }
            if let a = value as? [Any], let n = needle {
                return [a.contains { compareValues($0, n, op: "==") }]
            }
            return [false]
        }
        if trimmed.hasPrefix("startswith(") && trimmed.hasSuffix(")") {
            let arg = String(trimmed.dropFirst(11).dropLast())
            let needle = (try evalExpr(arg, on: value)).first as? String ?? ""
            return [(value as? String)?.hasPrefix(needle) ?? false]
        }
        if trimmed.hasPrefix("endswith(") && trimmed.hasSuffix(")") {
            let arg = String(trimmed.dropFirst(9).dropLast())
            let needle = (try evalExpr(arg, on: value)).first as? String ?? ""
            return [(value as? String)?.hasSuffix(needle) ?? false]
        }

        // Zero-arg builtins
        switch trimmed {
        case "empty": return []
        case "not": return [!isTruthy(value)]
        case "type": return [jsonTypeName(value)]
        case "length":
            if let s = value as? String { return [s.count] }
            if let a = value as? [Any] { return [a.count] }
            if let d = value as? [String: Any] { return [d.count] }
            if value is NSNull { return [0] }
            throw JsonErr.eval("length not supported on \(jsonTypeName(value))")
        case "keys":
            if let d = value as? [String: Any] { return [d.keys.sorted()] }
            if let a = value as? [Any] { return [Array(0..<a.count)] }
            throw JsonErr.eval("keys requires object or array")
        case "keys_unsorted":
            if let d = value as? [String: Any] { return [Array(d.keys)] }
            if let a = value as? [Any] { return [Array(0..<a.count)] }
            throw JsonErr.eval("keys_unsorted requires object or array")
        case "values":
            if let d = value as? [String: Any] { return [d.keys.sorted().compactMap { d[$0] }] }
            if let a = value as? [Any] { return [a] }
            return [value]
        case "first":
            if let a = value as? [Any] { return [a.first ?? NSNull()] }
            return [value]
        case "last":
            if let a = value as? [Any] { return [a.last ?? NSNull()] }
            return [value]
        case "reverse":
            if let a = value as? [Any] { return [Array(a.reversed())] }
            if let s = value as? String { return [String(s.reversed())] }
            return [value]
        case "sort":
            if let a = value as? [Any] {
                return [a.sorted { compareValues($0, $1, op: "<") }]
            }
            return [value]
        case "unique":
            if let a = value as? [Any] {
                var seen: [Any] = []
                for x in a where !seen.contains(where: { compareValues($0, x, op: "==") }) {
                    seen.append(x)
                }
                return [seen]
            }
            return [value]
        case "flatten":
            if let a = value as? [Any] {
                var flat: [Any] = []
                func walk(_ arr: [Any]) {
                    for x in arr {
                        if let sub = x as? [Any] { walk(sub) } else { flat.append(x) }
                    }
                }
                walk(a)
                return [flat]
            }
            return [value]
        case "to_entries":
            if let d = value as? [String: Any] {
                return [d.keys.sorted().map { ["key": $0, "value": d[$0] ?? NSNull()] as [String: Any] }]
            }
            throw JsonErr.eval("to_entries requires an object")
        case "from_entries":
            if let a = value as? [[String: Any]] {
                var out: [String: Any] = [:]
                for entry in a {
                    if let k = (entry["key"] ?? entry["name"]) as? String {
                        out[k] = entry["value"] ?? NSNull()
                    }
                }
                return [out]
            }
            throw JsonErr.eval("from_entries requires an array of {key, value} objects")
        case "tostring":
            return [formatOutput(value, raw: true, compact: true, sortKeys: false)]
        case "tonumber":
            if let n = value as? NSNumber { return [n] }
            if let s = value as? String, let d = Double(s) { return [d] }
            throw JsonErr.eval("cannot convert to number")
        case "null": return [NSNull()]
        case "true": return [true]
        case "false": return [false]
        default: break
        }

        // JSON literal (string or number)
        if trimmed.hasPrefix("\"") || trimmed.first?.isNumber == true || (trimmed.hasPrefix("-") && trimmed.dropFirst().first?.isNumber == true) {
            if let lit = try? parseJsonFragment(trimmed) { return [lit] }
        }

        // Path traversal starting with '.'
        if trimmed.hasPrefix(".") {
            return try evalPath(trimmed, on: value)
        }

        throw JsonErr.parse("unsupported filter '\(trimmed)'")
    }

    private enum PathStep {
        case key(String, optional: Bool)
        case index(Int, optional: Bool)
        case slice(Int?, Int?, optional: Bool)
        case iterate(optional: Bool)
    }

    private static func parsePathSteps(_ path: String) throws -> [PathStep] {
        var steps: [PathStep] = []
        let chars = Array(path)
        var i = 0
        guard i < chars.count && chars[i] == "." else {
            throw JsonErr.parse("path must start with '.'")
        }
        i += 1
        while i < chars.count {
            let ch = chars[i]
            if ch == "." {
                i += 1
                continue
            }
            if ch == "[" {
                i += 1
                var content = ""
                var inQuote = false
                while i < chars.count && (inQuote || chars[i] != "]") {
                    if chars[i] == "\"" { inQuote.toggle() }
                    content.append(chars[i])
                    i += 1
                }
                guard i < chars.count && chars[i] == "]" else {
                    throw JsonErr.parse("unclosed '[' in '\(path)'")
                }
                i += 1
                var opt = false
                if i < chars.count && chars[i] == "?" { opt = true; i += 1 }
                let inner = content.trimmingCharacters(in: .whitespaces)
                if inner.isEmpty {
                    steps.append(.iterate(optional: opt))
                } else if inner.hasPrefix("\"") && inner.hasSuffix("\"") && inner.count >= 2 {
                    steps.append(.key(String(inner.dropFirst().dropLast()), optional: opt))
                } else if inner.contains(":") {
                    let parts = inner.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                    let a = parts[0].isEmpty ? nil : Int(parts[0])
                    let b = parts.count > 1 && !parts[1].isEmpty ? Int(parts[1]) : nil
                    steps.append(.slice(a, b, optional: opt))
                } else if let idx = Int(inner) {
                    steps.append(.index(idx, optional: opt))
                } else {
                    throw JsonErr.parse("invalid bracket expression '[\(inner)]'")
                }
            } else if ch == "\"" {
                i += 1
                var key = ""
                while i < chars.count && chars[i] != "\"" {
                    if chars[i] == "\\" && i + 1 < chars.count { i += 1 }
                    key.append(chars[i])
                    i += 1
                }
                guard i < chars.count && chars[i] == "\"" else {
                    throw JsonErr.parse("unclosed quote in '\(path)'")
                }
                i += 1
                var opt = false
                if i < chars.count && chars[i] == "?" { opt = true; i += 1 }
                steps.append(.key(key, optional: opt))
            } else {
                var key = ""
                while i < chars.count && chars[i] != "." && chars[i] != "[" && chars[i] != "?" {
                    key.append(chars[i])
                    i += 1
                }
                var opt = false
                if i < chars.count && chars[i] == "?" { opt = true; i += 1 }
                if !key.isEmpty { steps.append(.key(key, optional: opt)) }
            }
        }
        return steps
    }

    private static func evalPath(_ path: String, on root: Any) throws -> [Any] {
        let steps = try parsePathSteps(path)
        var current: [Any] = [root]
        for step in steps {
            var next: [Any] = []
            for v in current {
                switch step {
                case .key(let k, let opt):
                    if let d = v as? [String: Any] {
                        next.append(d[k] ?? NSNull())
                    } else if v is NSNull || opt {
                        if !opt { next.append(NSNull()) }
                    } else {
                        throw JsonErr.eval("cannot index \(jsonTypeName(v)) with string '\(k)'")
                    }
                case .index(let idx, let opt):
                    if let a = v as? [Any] {
                        let resolved = idx < 0 ? a.count + idx : idx
                        if resolved >= 0 && resolved < a.count {
                            next.append(a[resolved])
                        } else {
                            next.append(NSNull())
                        }
                    } else if !opt {
                        throw JsonErr.eval("cannot index \(jsonTypeName(v)) with number \(idx)")
                    }
                case .slice(let start, let end, let opt):
                    if let a = v as? [Any] {
                        let lo = max(0, (start ?? 0) < 0 ? a.count + (start ?? 0) : (start ?? 0))
                        let hi = min(a.count, (end ?? a.count) < 0 ? a.count + (end ?? a.count) : (end ?? a.count))
                        next.append(lo < hi ? Array(a[lo..<hi]) : [])
                    } else if let s = v as? String {
                        let chars = Array(s)
                        let lo = max(0, (start ?? 0) < 0 ? chars.count + (start ?? 0) : (start ?? 0))
                        let hi = min(chars.count, (end ?? chars.count) < 0 ? chars.count + (end ?? chars.count) : (end ?? chars.count))
                        next.append(lo < hi ? String(chars[lo..<hi]) : "")
                    } else if !opt {
                        throw JsonErr.eval("cannot slice \(jsonTypeName(v))")
                    }
                case .iterate(let opt):
                    if let a = v as? [Any] {
                        next.append(contentsOf: a)
                    } else if let d = v as? [String: Any] {
                        for k in d.keys.sorted() { next.append(d[k] ?? NSNull()) }
                    } else if !opt {
                        throw JsonErr.eval("cannot iterate over \(jsonTypeName(v))")
                    }
                }
            }
            current = next
        }
        return current
    }

    private static func applySet(_ root: Any, path: String, value: Any) throws -> Any {
        let steps = try parsePathSteps(path)
        guard !steps.isEmpty else { return value }
        return try setRecursive(root, steps: steps[...], value: value)
    }

    private static func setRecursive(_ node: Any, steps: ArraySlice<PathStep>, value: Any) throws -> Any {
        guard let first = steps.first else { return value }
        let rest = steps.dropFirst()
        switch first {
        case .key(let k, _):
            var dict = (node as? [String: Any]) ?? [:]
            if rest.isEmpty {
                dict[k] = value
            } else {
                let child = dict[k] ?? defaultContainer(for: rest.first)
                dict[k] = try setRecursive(child, steps: rest, value: value)
            }
            return dict
        case .index(let idx, _):
            guard var arr = node as? [Any] else { throw JsonErr.eval("cannot set index on non-array") }
            let resolved = idx < 0 ? arr.count + idx : idx
            guard resolved >= 0 && resolved <= arr.count else { throw JsonErr.eval("index \(idx) out of bounds") }
            if rest.isEmpty {
                if resolved == arr.count { arr.append(value) } else { arr[resolved] = value }
            } else {
                guard resolved < arr.count else { throw JsonErr.eval("index \(idx) out of bounds") }
                arr[resolved] = try setRecursive(arr[resolved], steps: rest, value: value)
            }
            return arr
        default:
            throw JsonErr.eval("--set only supports .key and [index] paths")
        }
    }

    private static func defaultContainer(for next: PathStep?) -> Any {
        if case .index = next { return [Any]() }
        return [String: Any]()
    }

    private static func applyDel(_ root: Any, path: String) throws -> Any {
        let steps = try parsePathSteps(path)
        guard !steps.isEmpty else { return NSNull() }
        return try delRecursive(root, steps: steps[...])
    }

    private static func delRecursive(_ node: Any, steps: ArraySlice<PathStep>) throws -> Any {
        guard let first = steps.first else { return node }
        let rest = steps.dropFirst()
        switch first {
        case .key(let k, _):
            guard var dict = node as? [String: Any] else { return node }
            if rest.isEmpty {
                dict.removeValue(forKey: k)
            } else if let child = dict[k] {
                dict[k] = try delRecursive(child, steps: rest)
            }
            return dict
        case .index(let idx, _):
            guard var arr = node as? [Any] else { return node }
            let resolved = idx < 0 ? arr.count + idx : idx
            guard resolved >= 0 && resolved < arr.count else { return node }
            if rest.isEmpty {
                arr.remove(at: resolved)
            } else {
                arr[resolved] = try delRecursive(arr[resolved], steps: rest)
            }
            return arr
        default:
            throw JsonErr.eval("--del only supports .key and [index] paths")
        }
    }

    private static func isBalanced(_ s: String) -> Bool {
        var dp = 0, db = 0, dc = 0, inStr = false, esc = false
        for ch in s {
            if inStr {
                if esc { esc = false } else if ch == "\\" { esc = true } else if ch == "\"" { inStr = false }
                continue
            }
            switch ch {
            case "\"": inStr = true
            case "(": dp += 1
            case ")": dp -= 1; if dp < 0 { return false }
            case "[": db += 1
            case "]": db -= 1; if db < 0 { return false }
            case "{": dc += 1
            case "}": dc -= 1; if dc < 0 { return false }
            default: break
            }
        }
        return !inStr && dp == 0 && db == 0 && dc == 0
    }

    private static func splitKeyword(_ s: String, keyword: String) -> (String, String)? {
        let chars = Array(s)
        let kw = Array(keyword)
        guard chars.count > kw.count else { return nil }
        var dp = 0, db = 0, dc = 0, inStr = false, esc = false
        for i in 0...(chars.count - kw.count) {
            let ch = chars[i]
            if inStr {
                if esc { esc = false } else if ch == "\\" { esc = true } else if ch == "\"" { inStr = false }
                continue
            }
            if ch == "\"" { inStr = true; continue }
            if ch == "(" { dp += 1 } else if ch == ")" { dp -= 1 }
            else if ch == "[" { db += 1 } else if ch == "]" { db -= 1 }
            else if ch == "{" { dc += 1 } else if ch == "}" { dc -= 1 }
            if dp == 0 && db == 0 && dc == 0 && Array(chars[i..<(i + kw.count)]) == kw {
                return (String(chars[0..<i]), String(chars[(i + kw.count)...]))
            }
        }
        return nil
    }

    private static func splitOperator(_ s: String, op: String) -> (String, String)? {
        let chars = Array(s)
        let opChars = Array(op)
        guard chars.count > opChars.count else { return nil }
        var dp = 0, db = 0, dc = 0, inStr = false, esc = false
        for i in 0...(chars.count - opChars.count) {
            let ch = chars[i]
            if inStr {
                if esc { esc = false } else if ch == "\\" { esc = true } else if ch == "\"" { inStr = false }
                continue
            }
            if ch == "\"" { inStr = true; continue }
            if ch == "(" { dp += 1 } else if ch == ")" { dp -= 1 }
            else if ch == "[" { db += 1 } else if ch == "]" { db -= 1 }
            else if ch == "{" { dc += 1 } else if ch == "}" { dc -= 1 }
            if dp == 0 && db == 0 && dc == 0 && Array(chars[i..<(i + opChars.count)]) == opChars {
                // Avoid splitting == or != or >= or <= when searching for > or <
                if op.count == 1 {
                    if i + 1 < chars.count && chars[i + 1] == "=" { continue }
                    if i > 0 && (chars[i - 1] == "!" || chars[i - 1] == "=" || chars[i - 1] == "<" || chars[i - 1] == ">") { continue }
                }
                return (String(chars[0..<i]), String(chars[(i + opChars.count)...]))
            }
        }
        return nil
    }

    private static func jsonTypeName(_ v: Any) -> String {
        if v is NSNull { return "null" }
        if asBool(v) != nil { return "boolean" }
        if v is NSNumber { return "number" }
        if v is String { return "string" }
        if v is [Any] { return "array" }
        if v is [String: Any] { return "object" }
        return "unknown"
    }

    private static func compareValues(_ lhs: Any, _ rhs: Any, op: String) -> Bool {
        let ord: Int
        if lhs is NSNull && rhs is NSNull {
            ord = 0
        } else if let lb = asBool(lhs), let rb = asBool(rhs) {
            ord = lb == rb ? 0 : (lb ? 1 : -1)
        } else if asBool(lhs) == nil, asBool(rhs) == nil, let ln = lhs as? NSNumber, let rn = rhs as? NSNumber {
            let d1 = ln.doubleValue, d2 = rn.doubleValue
            ord = d1 < d2 ? -1 : (d1 > d2 ? 1 : 0)
        } else if let ls = lhs as? String, let rs = rhs as? String {
            ord = ls < rs ? -1 : (ls > rs ? 1 : 0)
        } else {
            let ls = formatOutput(lhs, raw: false, compact: true, sortKeys: true)
            let rs = formatOutput(rhs, raw: false, compact: true, sortKeys: true)
            ord = ls < rs ? -1 : (ls > rs ? 1 : 0)
        }
        switch op {
        case "==": return ord == 0
        case "!=": return ord != 0
        case "<":  return ord < 0
        case "<=": return ord <= 0
        case ">":  return ord > 0
        case ">=": return ord >= 0
        default: return false
        }
    }
}

// ============================================================================
// MARK: - 4. psyche-archive (Native Compression zip/unzip/gzip/gunzip/tar)
// ============================================================================

private enum FastArchiveTool {
    private static let helpText = """
    psyche-archive - Native Apple libcompression archive tool

    USAGE:
      psyche-archive unzip <archive.zip> [-d <dest_dir>] [-l]
      psyche-archive zip <archive.zip> <path1> [path2 ...]
      psyche-archive gzip <file> [-o <out.gz>] [-c]
      psyche-archive gunzip <file.gz> [-o <out>] [-c]
      psyche-archive tar-list <archive.tar[.gz]>
      psyche-archive tar-extract <archive.tar[.gz]> [-C <dest_dir>]
      psyche-archive tar-create <archive.tar[.gz]> <path1> [path2 ...]
    """

    private static let crc32Table: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func updateCRC32(_ crc: UInt32, bytes: UnsafeRawBufferPointer) -> UInt32 {
        var c = ~crc
        for b in bytes {
            c = crc32Table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8)
        }
        return ~c
    }

    private static func crc32(_ data: Data) -> UInt32 {
        return data.withUnsafeBytes { updateCRC32(0, bytes: $0) }
    }

    static func run(
        args: [String],
        stdinFd: Int32,
        stdoutFd: Int32,
        stderrFd: Int32,
        token: FastToolCancellationToken
    ) -> Int32 {
        guard let sub = args.first, sub != "-h", sub != "--help" else {
            FastToolIO.writeAll(fd: stderrFd, text: helpText + "\n")
            return 0
        }
        let rest = Array(args.dropFirst())
        do {
            switch sub {
            case "unzip":
                return try runUnzip(args: rest, stdoutFd: stdoutFd, stderrFd: stderrFd)
            case "zip":
                return try runZip(args: rest, stdoutFd: stdoutFd, stderrFd: stderrFd, token: token)
            case "gzip":
                return try runGzip(args: rest, stdinFd: stdinFd, stdoutFd: stdoutFd, stderrFd: stderrFd, token: token)
            case "gunzip":
                return try runGunzip(args: rest, stdinFd: stdinFd, stdoutFd: stdoutFd, stderrFd: stderrFd, token: token)
            case "tar-list":
                return try runTarList(args: rest, stdoutFd: stdoutFd, stderrFd: stderrFd, token: token)
            case "tar-extract":
                return try runTarExtract(args: rest, stdoutFd: stdoutFd, stderrFd: stderrFd, token: token)
            case "tar-create":
                return try runTarCreate(args: rest, stdoutFd: stdoutFd, stderrFd: stderrFd, token: token)
            default:
                FastToolIO.writeAll(fd: stderrFd, text: "psyche-archive: unknown subcommand '\(sub)' (use --help)\n")
                return 2
            }
        } catch {
            FastToolIO.writeAll(fd: stderrFd, text: "psyche-archive: \(error.localizedDescription)\n")
            return 1
        }
    }

    // MARK: Raw DEFLATE streaming via Apple libcompression

    private static func streamDeflate(
        readChunk: () throws -> Data?,
        writeChunk: (Data) throws -> Void,
        token: FastToolCancellationToken
    ) throws -> (crc: UInt32, inBytes: UInt32) {
        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        memset(streamPtr, 0, MemoryLayout<compression_stream>.size)
        defer { streamPtr.deallocate() }
        guard compression_stream_init(streamPtr, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw NSError(domain: "FastArchive", code: 1, userInfo: [NSLocalizedDescriptionKey: "compression_stream_init failed"])
        }
        defer { compression_stream_destroy(streamPtr) }

        let dstCap = 65536
        let dstBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: dstCap)
        defer { dstBuf.deallocate() }

        var crc: UInt32 = 0
        var totalIn: UInt32 = 0

        while true {
            if token.isCancelled {
                throw NSError(domain: "FastArchive", code: 130, userInfo: [NSLocalizedDescriptionKey: "cancelled"])
            }
            let chunk = try readChunk()
            let isEOF = (chunk == nil || chunk!.isEmpty)
            let flags = isEOF ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0

            if let chunk, !chunk.isEmpty {
                crc = chunk.withUnsafeBytes { updateCRC32(crc, bytes: $0) }
                totalIn &+= UInt32(truncatingIfNeeded: chunk.count)
                try chunk.withUnsafeBytes { raw in
                    streamPtr.pointee.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress!
                    streamPtr.pointee.src_size = raw.count
                    while streamPtr.pointee.src_size > 0 {
                        streamPtr.pointee.dst_ptr = dstBuf
                        streamPtr.pointee.dst_size = dstCap
                        let st = compression_stream_process(streamPtr, 0)
                        guard st != COMPRESSION_STATUS_ERROR else {
                            throw NSError(domain: "FastArchive", code: 2, userInfo: [NSLocalizedDescriptionKey: "deflate encode error"])
                        }
                        let produced = dstCap - streamPtr.pointee.dst_size
                        if produced > 0 {
                            try writeChunk(Data(bytes: dstBuf, count: produced))
                        }
                    }
                }
            } else {
                streamPtr.pointee.src_ptr = UnsafePointer(dstBuf)
                streamPtr.pointee.src_size = 0
                while true {
                    streamPtr.pointee.dst_ptr = dstBuf
                    streamPtr.pointee.dst_size = dstCap
                    let st = compression_stream_process(streamPtr, flags)
                    guard st != COMPRESSION_STATUS_ERROR else {
                        throw NSError(domain: "FastArchive", code: 2, userInfo: [NSLocalizedDescriptionKey: "deflate finalize error"])
                    }
                    let produced = dstCap - streamPtr.pointee.dst_size
                    if produced > 0 {
                        try writeChunk(Data(bytes: dstBuf, count: produced))
                    }
                    if st == COMPRESSION_STATUS_END { break }
                }
                break
            }
        }
        return (crc, totalIn)
    }

    private static func rawDeflateData(_ input: Data) throws -> Data {
        var out = Data()
        var sent = false
        let dummy = FastToolCancellationToken()
        _ = try streamDeflate(
            readChunk: {
                if sent { return nil }
                sent = true
                return input.isEmpty ? nil : input
            },
            writeChunk: { out.append($0) },
            token: dummy
        )
        return out
    }

    private static func rawInflateData(_ input: Data, maxOutputBytes: Int = 512 * 1024 * 1024) throws -> Data {
        if input.isEmpty { return Data() }
        let streamPtr = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        memset(streamPtr, 0, MemoryLayout<compression_stream>.size)
        defer { streamPtr.deallocate() }
        guard compression_stream_init(streamPtr, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw NSError(domain: "FastArchive", code: 3, userInfo: [NSLocalizedDescriptionKey: "inflate init failed"])
        }
        defer { compression_stream_destroy(streamPtr) }

        let dstCap = 65536
        let dstBuf = UnsafeMutablePointer<UInt8>.allocate(capacity: dstCap)
        defer { dstBuf.deallocate() }

        var out = Data()
        try input.withUnsafeBytes { raw in
            streamPtr.pointee.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress!
            streamPtr.pointee.src_size = raw.count
            while true {
                streamPtr.pointee.dst_ptr = dstBuf
                streamPtr.pointee.dst_size = dstCap
                let st = compression_stream_process(streamPtr, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                guard st != COMPRESSION_STATUS_ERROR else {
                    throw NSError(domain: "FastArchive", code: 4, userInfo: [NSLocalizedDescriptionKey: "inflate decode error"])
                }
                let produced = dstCap - streamPtr.pointee.dst_size
                if produced > 0 {
                    guard out.count + produced <= maxOutputBytes else {
                        throw NSError(domain: "FastArchive", code: 5, userInfo: [NSLocalizedDescriptionKey: "decompressed output exceeds safe limit"])
                    }
                    out.append(dstBuf, count: produced)
                }
                if st == COMPRESSION_STATUS_END { break }
                if produced == 0 && streamPtr.pointee.src_size == 0 { break }
            }
        }
        return out
    }

    // MARK: GZIP (RFC 1952)

    private static func gzipHeaderOffset(_ data: Data) throws -> Int {
        guard data.count >= 18 else {
            throw NSError(domain: "FastArchive", code: 10, userInfo: [NSLocalizedDescriptionKey: "truncated gzip stream"])
        }
        let bytes = [UInt8](data.prefix(min(data.count, 1024)))
        guard bytes[0] == 0x1F && bytes[1] == 0x8B && bytes[2] == 0x08 else {
            throw NSError(domain: "FastArchive", code: 11, userInfo: [NSLocalizedDescriptionKey: "not a gzip file"])
        }
        let flg = bytes[3]
        var pos = 10
        func byteAt(_ idx: Int) throws -> UInt8 {
            guard idx < data.count else {
                throw NSError(domain: "FastArchive", code: 10, userInfo: [NSLocalizedDescriptionKey: "truncated gzip header"])
            }
            return data[data.startIndex + idx]
        }
        if (flg & 0x04) != 0 { // FEXTRA
            let xlen = Int(try byteAt(pos)) | (Int(try byteAt(pos + 1)) << 8)
            pos += 2 + xlen
        }
        if (flg & 0x08) != 0 { // FNAME
            while (try byteAt(pos)) != 0 { pos += 1 }
            pos += 1
        }
        if (flg & 0x10) != 0 { // FCOMMENT
            while (try byteAt(pos)) != 0 { pos += 1 }
            pos += 1
        }
        if (flg & 0x02) != 0 { pos += 2 } // FHCRC
        guard pos <= data.count - 8 else {
            throw NSError(domain: "FastArchive", code: 10, userInfo: [NSLocalizedDescriptionKey: "truncated gzip payload"])
        }
        return pos
    }

    private static func gunzipData(_ gzData: Data) throws -> Data {
        let start = try gzipHeaderOffset(gzData)
        let body = gzData.subdata(in: start..<(gzData.count - 8))
        let inflated = try rawInflateData(body)
        let trailerStart = gzData.count - 8
        let expectedCRC = readLE32(gzData, trailerStart)
        let actualCRC = crc32(inflated)
        guard expectedCRC == actualCRC else {
            throw NSError(domain: "FastArchive", code: 12, userInfo: [NSLocalizedDescriptionKey: "gzip CRC32 mismatch"])
        }
        return inflated
    }

    private static func runGzip(
        args: [String],
        stdinFd: Int32,
        stdoutFd: Int32,
        stderrFd: Int32,
        token: FastToolCancellationToken
    ) throws -> Int32 {
        var toStdout = false
        var outPath: String?
        var inPath: String?
        var i = 0
        while i < args.count {
            switch args[i] {
            case "-c", "--stdout": toStdout = true
            case "-o":
                guard i + 1 < args.count else { return 2 }
                i += 1; outPath = args[i]
            default: inPath = args[i]
            }
            i += 1
        }

        let inURL = inPath.map { FastToolIO.resolveHostURL($0) }
        let outURL: URL? = toStdout ? nil : FastToolIO.resolveHostURL(outPath ?? ((inPath ?? "out") + ".gz"))
        let readHandle: FileHandle? = try inURL.map { try FileHandle(forReadingFrom: $0) }
        defer { try? readHandle?.close() }

        var writeHandle: FileHandle?
        if let outURL {
            FileManager.default.createFile(atPath: outURL.path, contents: nil)
            writeHandle = try FileHandle(forWritingTo: outURL)
        }
        defer { try? writeHandle?.close() }

        let header = Data([0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF])
        if let writeHandle { try writeHandle.write(contentsOf: header) }
        else { FastToolIO.writeAll(fd: stdoutFd, data: header) }

        var stdinReadDone = false
        let (crc, totalIn) = try streamDeflate(
            readChunk: {
                if let readHandle {
                    return try readHandle.read(upToCount: 65536)
                }
                if stdinReadDone { return nil }
                stdinReadDone = true
                let d = FastToolIO.readAll(fd: stdinFd)
                return d.isEmpty ? nil : d
            },
            writeChunk: { chunk in
                if let writeHandle { try writeHandle.write(contentsOf: chunk) }
                else { FastToolIO.writeAll(fd: stdoutFd, data: chunk) }
            },
            token: token
        )

        var trailer = Data(capacity: 8)
        appendLE32(&trailer, crc)
        appendLE32(&trailer, totalIn)
        if let writeHandle { try writeHandle.write(contentsOf: trailer) }
        else { FastToolIO.writeAll(fd: stdoutFd, data: trailer) }
        return 0
    }

    private static func runGunzip(
        args: [String],
        stdinFd: Int32,
        stdoutFd: Int32,
        stderrFd: Int32,
        token: FastToolCancellationToken
    ) throws -> Int32 {
        var toStdout = false
        var outPath: String?
        var inPath: String?
        var i = 0
        while i < args.count {
            switch args[i] {
            case "-c", "--stdout": toStdout = true
            case "-o":
                guard i + 1 < args.count else { return 2 }
                i += 1; outPath = args[i]
            default: inPath = args[i]
            }
            i += 1
        }
        let gzData: Data
        if let inPath {
            gzData = try Data(contentsOf: FastToolIO.resolveHostURL(inPath))
        } else {
            gzData = FastToolIO.readAll(fd: stdinFd)
        }
        if token.isCancelled { return 130 }
        let out = try gunzipData(gzData)
        if toStdout || (outPath == nil && inPath == nil) {
            FastToolIO.writeAll(fd: stdoutFd, data: out)
        } else {
            let defaultOut: String
            if let p = inPath, p.hasSuffix(".gz") {
                defaultOut = String(p.dropLast(3))
            } else {
                defaultOut = (inPath ?? "out") + ".out"
            }
            let dest = FastToolIO.resolveHostURL(outPath ?? defaultOut)
            try out.write(to: dest, options: .atomic)
        }
        return 0
    }

    // MARK: ZIP / UNZIP

    private static func runUnzip(args: [String], stdoutFd: Int32, stderrFd: Int32) throws -> Int32 {
        var listOnly = false
        var destPath = "."
        var zipPath: String?
        var i = 0
        while i < args.count {
            switch args[i] {
            case "-l", "--list": listOnly = true
            case "-d":
                guard i + 1 < args.count else { return 2 }
                i += 1; destPath = args[i]
            default: zipPath = args[i]
            }
            i += 1
        }
        guard let zipPath else {
            FastToolIO.writeAll(fd: stderrFd, text: "psyche-archive unzip: missing archive path\n")
            return 2
        }
        let zipURL = FastToolIO.resolveHostURL(zipPath)
        if listOnly {
            let handle = try FileHandle(forReadingFrom: zipURL)
            defer { try? handle.close() }
            let entries = try BackupZipExtractor.centralDirectory(handle: handle)
            var out = ""
            for e in entries {
                out += "\(e.uncompressedSize)\t\(e.name)\n"
            }
            FastToolIO.writeAll(fd: stdoutFd, text: out)
            return 0
        }
        let destURL = FastToolIO.resolveHostURL(destPath)
        try BackupZipExtractor.extract(zipURL, to: destURL)
        FastToolIO.writeAll(fd: stdoutFd, text: "Extracted \(zipPath) -> \(destPath)\n")
        return 0
    }

    private struct ZipCDRecord {
        let name: Data
        let crc: UInt32
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let method: UInt16
        let localOffset: UInt32
    }

    private static func runZip(
        args: [String],
        stdoutFd: Int32,
        stderrFd: Int32,
        token: FastToolCancellationToken
    ) throws -> Int32 {
        guard args.count >= 2 else {
            FastToolIO.writeAll(fd: stderrFd, text: "psyche-archive zip: usage: zip <archive.zip> <path1> [path2 ...]\n")
            return 2
        }
        let archiveURL = FastToolIO.resolveHostURL(args[0])
        let sources = Array(args.dropFirst())
        let fm = FileManager.default
        try fm.createDirectory(at: archiveURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: archiveURL.path, contents: nil)
        let sink = try FileHandle(forWritingTo: archiveURL)
        defer { try? sink.close() }

        var records: [ZipCDRecord] = []
        var offset: UInt32 = 0

        for src in sources {
            if token.isCancelled { return 130 }
            let srcURL = FastToolIO.resolveHostURL(src)
            let filesToAdd = collectArchiveEntries(rootURL: srcURL)
            for item in filesToAdd {
                if token.isCancelled { return 130 }
                let raw = try Data(contentsOf: item.url)
                let c = crc32(raw)
                let deflated = raw.isEmpty ? Data() : (try rawDeflateData(raw))
                let useDeflate = !raw.isEmpty && deflated.count < raw.count
                let payload = useDeflate ? deflated : raw
                let method: UInt16 = useDeflate ? 8 : 0
                let nameData = Data(item.archiveName.utf8)

                var lfh = Data(capacity: 30 + nameData.count)
                appendLE32(&lfh, 0x04034B50)
                appendLE16(&lfh, 20)
                appendLE16(&lfh, 0x0800) // UTF-8
                appendLE16(&lfh, method)
                appendLE16(&lfh, 0); appendLE16(&lfh, 0)
                appendLE32(&lfh, c)
                appendLE32(&lfh, UInt32(truncatingIfNeeded: payload.count))
                appendLE32(&lfh, UInt32(truncatingIfNeeded: raw.count))
                appendLE16(&lfh, UInt16(truncatingIfNeeded: nameData.count))
                appendLE16(&lfh, 0)
                lfh.append(nameData)

                try sink.write(contentsOf: lfh)
                try sink.write(contentsOf: payload)

                let nextOffset = UInt64(offset) + UInt64(lfh.count) + UInt64(payload.count)
                guard nextOffset <= UInt64(UInt32.max), records.count < Int(UInt16.max) else {
                    throw NSError(domain: "FastArchive", code: 21, userInfo: [NSLocalizedDescriptionKey: "ZIP exceeds 4 GB / 65535 entry classic limit"])
                }
                records.append(ZipCDRecord(
                    name: nameData,
                    crc: c,
                    compressedSize: UInt32(truncatingIfNeeded: payload.count),
                    uncompressedSize: UInt32(truncatingIfNeeded: raw.count),
                    method: method,
                    localOffset: offset
                ))
                offset = UInt32(nextOffset)
            }
        }

        let cdStart = offset
        var cdSize: UInt32 = 0
        for r in records {
            var cdh = Data(capacity: 46 + r.name.count)
            appendLE32(&cdh, 0x02014B50)
            appendLE16(&cdh, 20); appendLE16(&cdh, 20)
            appendLE16(&cdh, 0x0800)
            appendLE16(&cdh, r.method)
            appendLE16(&cdh, 0); appendLE16(&cdh, 0)
            appendLE32(&cdh, r.crc)
            appendLE32(&cdh, r.compressedSize)
            appendLE32(&cdh, r.uncompressedSize)
            appendLE16(&cdh, UInt16(truncatingIfNeeded: r.name.count))
            appendLE16(&cdh, 0); appendLE16(&cdh, 0); appendLE16(&cdh, 0); appendLE16(&cdh, 0)
            appendLE32(&cdh, 0)
            appendLE32(&cdh, r.localOffset)
            cdh.append(r.name)
            try sink.write(contentsOf: cdh)
            cdSize &+= UInt32(truncatingIfNeeded: cdh.count)
        }

        var eocd = Data(capacity: 22)
        appendLE32(&eocd, 0x06054B50)
        appendLE16(&eocd, 0); appendLE16(&eocd, 0)
        appendLE16(&eocd, UInt16(truncatingIfNeeded: records.count))
        appendLE16(&eocd, UInt16(truncatingIfNeeded: records.count))
        appendLE32(&eocd, cdSize)
        appendLE32(&eocd, cdStart)
        appendLE16(&eocd, 0)
        try sink.write(contentsOf: eocd)

        FastToolIO.writeAll(fd: stdoutFd, text: "Archived \(records.count) file(s) -> \(args[0])\n")
        return 0
    }

    // MARK: TAR (.tar / .tar.gz / .tgz)

    private struct TarEntry {
        let name: String
        let size: Int
        let typeFlag: UInt8
        let payloadOffset: Int
    }

    private static func loadTarBytes(_ url: URL) throws -> Data {
        let raw = try Data(contentsOf: url)
        if raw.count >= 2 && raw[raw.startIndex] == 0x1F && raw[raw.startIndex + 1] == 0x8B {
            return try gunzipData(raw)
        }
        return raw
    }

    private static func parseTarEntries(_ tar: Data) -> [TarEntry] {
        var entries: [TarEntry] = []
        var offset = 0
        var paxPathOverride: String?
        var gnuLongName: String?

        while offset + 512 <= tar.count {
            let hdr = tar.subdata(in: offset..<(offset + 512))
            if hdr.allSatisfy({ $0 == 0 }) { break }

            let nameStr = tarCString(hdr, offset: 0, maxLen: 100)
            let sizeStr = tarCString(hdr, offset: 124, maxLen: 12).trimmingCharacters(in: .whitespaces)
            let size = Int(sizeStr, radix: 8) ?? 0
            let typeFlag = hdr[156]
            let prefix = tarCString(hdr, offset: 345, maxLen: 155)
            let dataStart = offset + 512
            let padded = ((size + 511) / 512) * 512
            guard dataStart + size <= tar.count else { break }

            if typeFlag == UInt8(ascii: "L") { // GNU LongLink
                let bytes = tar.subdata(in: dataStart..<(dataStart + size))
                gnuLongName = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0\n"))
            } else if typeFlag == UInt8(ascii: "x") { // PAX extended header
                let pax = String(decoding: tar.subdata(in: dataStart..<(dataStart + size)), as: UTF8.self)
                for line in pax.split(separator: "\n") {
                    if let sp = line.firstIndex(of: " ") {
                        let kv = line[line.index(after: sp)...]
                        if kv.hasPrefix("path=") {
                            paxPathOverride = String(kv.dropFirst(5))
                        }
                    }
                }
            } else {
                let fullName: String
                if let p = paxPathOverride {
                    fullName = p
                } else if let g = gnuLongName {
                    fullName = g
                } else if !prefix.isEmpty {
                    fullName = "\(prefix)/\(nameStr)"
                } else {
                    fullName = nameStr
                }
                paxPathOverride = nil
                gnuLongName = nil
                if !fullName.isEmpty {
                    entries.append(TarEntry(name: fullName, size: size, typeFlag: typeFlag, payloadOffset: dataStart))
                }
            }
            offset = dataStart + padded
        }
        return entries
    }

    private static func safeJoin(root: URL, entryName: String) -> URL? {
        var clean = entryName
        while clean.hasPrefix("./") { clean = String(clean.dropFirst(2)) }
        guard !clean.isEmpty, !clean.hasPrefix("/") else { return nil }
        let parts = clean.split(separator: "/").map(String.init)
        guard !parts.contains(".."), !parts.isEmpty else { return nil }
        let dest = parts.reduce(root) { $0.appendingPathComponent($1) }
        let canonRoot = root.standardizedFileURL.path
        let canonDest = dest.standardizedFileURL.path
        guard canonDest == canonRoot || canonDest.hasPrefix(canonRoot + "/") else { return nil }
        return dest
    }

    private static func runTarList(
        args: [String],
        stdoutFd: Int32,
        stderrFd: Int32,
        token: FastToolCancellationToken
    ) throws -> Int32 {
        guard let path = args.first else {
            FastToolIO.writeAll(fd: stderrFd, text: "psyche-archive tar-list: missing archive path\n")
            return 2
        }
        let tar = try loadTarBytes(FastToolIO.resolveHostURL(path))
        if token.isCancelled { return 130 }
        let entries = parseTarEntries(tar)
        var out = ""
        for e in entries { out += "\(e.size)\t\(e.name)\n" }
        FastToolIO.writeAll(fd: stdoutFd, text: out)
        return 0
    }

    private static func runTarExtract(
        args: [String],
        stdoutFd: Int32,
        stderrFd: Int32,
        token: FastToolCancellationToken
    ) throws -> Int32 {
        var destPath = "."
        var tarPath: String?
        var i = 0
        while i < args.count {
            if args[i] == "-C" && i + 1 < args.count {
                i += 1; destPath = args[i]
            } else {
                tarPath = args[i]
            }
            i += 1
        }
        guard let tarPath else {
            FastToolIO.writeAll(fd: stderrFd, text: "psyche-archive tar-extract: missing archive path\n")
            return 2
        }
        let tar = try loadTarBytes(FastToolIO.resolveHostURL(tarPath))
        let destRoot = FastToolIO.resolveHostURL(destPath)
        let fm = FileManager.default
        try fm.createDirectory(at: destRoot, withIntermediateDirectories: true)

        let entries = parseTarEntries(tar)
        var extracted = 0
        for e in entries {
            if token.isCancelled { return 130 }
            guard let target = safeJoin(root: destRoot, entryName: e.name) else {
                throw NSError(domain: "FastArchive", code: 20, userInfo: [NSLocalizedDescriptionKey: "refusing unsafe tar path '\(e.name)'"])
            }
            if e.typeFlag == UInt8(ascii: "5") || e.name.hasSuffix("/") {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            } else if e.typeFlag == 0 || e.typeFlag == UInt8(ascii: "0") {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let slice = tar.subdata(in: e.payloadOffset..<(e.payloadOffset + e.size))
                try slice.write(to: target)
                extracted += 1
            }
        }
        FastToolIO.writeAll(fd: stdoutFd, text: "Extracted \(extracted) file(s) -> \(destPath)\n")
        return 0
    }

    private static func runTarCreate(
        args: [String],
        stdoutFd: Int32,
        stderrFd: Int32,
        token: FastToolCancellationToken
    ) throws -> Int32 {
        guard args.count >= 2 else {
            FastToolIO.writeAll(fd: stderrFd, text: "psyche-archive tar-create: usage: tar-create <archive.tar[.gz]> <path1> [...]\n")
            return 2
        }
        let outPath = args[0]
        let outURL = FastToolIO.resolveHostURL(outPath)
        let compressGzip = outPath.hasSuffix(".gz") || outPath.hasSuffix(".tgz")
        var tarData = Data()
        var count = 0

        for src in args.dropFirst() {
            let entries = collectArchiveEntries(rootURL: FastToolIO.resolveHostURL(src))
            for item in entries {
                if token.isCancelled { return 130 }
                let raw = try Data(contentsOf: item.url)
                let nameBytes = Data(item.archiveName.utf8)
                guard nameBytes.count <= 100 else {
                    // Emit GNU LongLink header for paths > 100 bytes
                    let longPayload = nameBytes + Data([0])
                    tarData.append(makeTarHeader(name: "././@LongLink", size: longPayload.count, typeFlag: UInt8(ascii: "L")))
                    tarData.append(longPayload)
                    let rem = longPayload.count % 512
                    if rem != 0 { tarData.append(Data(count: 512 - rem)) }
                    let trunc = String(decoding: nameBytes.prefix(100), as: UTF8.self)
                    tarData.append(makeTarHeader(name: trunc, size: raw.count, typeFlag: UInt8(ascii: "0")))
                    tarData.append(raw)
                    let r2 = raw.count % 512
                    if r2 != 0 { tarData.append(Data(count: 512 - r2)) }
                    count += 1
                    continue
                }
                tarData.append(makeTarHeader(name: item.archiveName, size: raw.count, typeFlag: UInt8(ascii: "0")))
                tarData.append(raw)
                let rem = raw.count % 512
                if rem != 0 { tarData.append(Data(count: 512 - rem)) }
                count += 1
            }
        }
        tarData.append(Data(count: 1024)) // EOF two zero blocks

        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if compressGzip {
            var gz = Data([0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF])
            let c = crc32(tarData)
            gz.append(try rawDeflateData(tarData))
            appendLE32(&gz, c)
            appendLE32(&gz, UInt32(truncatingIfNeeded: tarData.count))
            try gz.write(to: outURL, options: .atomic)
        } else {
            try tarData.write(to: outURL, options: .atomic)
        }
        FastToolIO.writeAll(fd: stdoutFd, text: "Archived \(count) file(s) -> \(outPath)\n")
        return 0
    }

    private static func makeTarHeader(name: String, size: Int, typeFlag: UInt8) -> Data {
        var hdr = Data(count: 512)
        func writeStr(_ s: String, at offset: Int, maxLen: Int) {
            let b = Array(s.utf8.prefix(maxLen))
            for (i, byte) in b.enumerated() { hdr[offset + i] = byte }
        }
        writeStr(name, at: 0, maxLen: 100)
        writeStr("0000644", at: 100, maxLen: 7)
        writeStr("0000000", at: 108, maxLen: 7)
        writeStr("0000000", at: 116, maxLen: 7)
        writeStr(String(format: "%011o", size), at: 124, maxLen: 11)
        writeStr(String(format: "%011o", Int(Date().timeIntervalSince1970)), at: 136, maxLen: 11)
        for i in 148..<156 { hdr[i] = 0x20 } // checksum placeholder spaces
        hdr[156] = typeFlag
        writeStr("ustar", at: 257, maxLen: 5)
        writeStr("00", at: 263, maxLen: 2)
        let checksum = hdr.reduce(0) { $0 + Int($1) }
        writeStr(String(format: "%06o", checksum), at: 148, maxLen: 6)
        hdr[154] = 0
        hdr[155] = 0x20
        return hdr
    }

    private static func collectArchiveEntries(rootURL: URL) -> [(url: URL, archiveName: String)] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue {
            return [(rootURL, rootURL.lastPathComponent)]
        }
        let baseName = rootURL.lastPathComponent
        let basePath = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
        var items: [(URL, String)] = []
        if let e = fm.enumerator(at: rootURL, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
            for case let u as URL in e {
                let vals = try? u.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard vals?.isRegularFile == true, vals?.isSymbolicLink != true else { continue }
                let rel = u.path.hasPrefix(basePath) ? String(u.path.dropFirst(basePath.count)) : u.lastPathComponent
                items.append((u, "\(baseName)/\(rel)"))
            }
        }
        items.sort { $0.1 < $1.1 }
        return items
    }

    private static func tarCString(_ data: Data, offset: Int, maxLen: Int) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(maxLen)
        for i in 0..<maxLen {
            let b = data[data.startIndex + offset + i]
            if b == 0 { break }
            bytes.append(b)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func appendLE16(_ d: inout Data, _ v: UInt16) {
        d.append(UInt8(v & 0xFF))
        d.append(UInt8((v >> 8) & 0xFF))
    }

    private static func appendLE32(_ d: inout Data, _ v: UInt32) {
        d.append(UInt8(v & 0xFF))
        d.append(UInt8((v >> 8) & 0xFF))
        d.append(UInt8((v >> 16) & 0xFF))
        d.append(UInt8((v >> 24) & 0xFF))
    }

    private static func readLE32(_ d: Data, _ offset: Int) -> UInt32 {
        let base = d.startIndex + offset
        return UInt32(d[base])
            | (UInt32(d[base + 1]) << 8)
            | (UInt32(d[base + 2]) << 16)
            | (UInt32(d[base + 3]) << 24)
    }
}
