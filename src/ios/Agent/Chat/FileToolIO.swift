import Foundation

/// The blocking half of file_read / file_write / file_edit, kept off the main thread.
enum FileToolIO {

    // MARK: - Limits

    /// Overall time allowed for one file tool's I/O, the iCloud download (inside the coordinated access)
    /// included.
    static let ioTimeout: TimeInterval = 45
    /// file_edit refuses files larger than this (the fuzzy matcher keeps an index per character); `sed` / a
    /// script in the shell handles those.
    static let maxEditBytes = 8 * 1024 * 1024

    enum IOError: Error, CustomStringConvertible {
        /// `cloudState`: the item's iCloud state when the timeout fired (nil for a file that is not in iCloud).
        case timedOut(operation: String, seconds: Int, mayHaveWritten: Bool, cloudState: String? = nil)
        /// iCloud reported that it cannot download the item.
        case downloadFailed(reason: String)

        var description: String {
            switch self {
            case let .timedOut(operation, seconds, mayHaveWritten, cloudState):
                let cause = cloudState.map { " The file is in iCloud: \($0)." }
                    ?? " The file may be in iCloud or another file provider that is not responding."
                return "\(operation) did not finish within \(seconds)s.\(cause)"
                    + (mayHaveWritten ? " The write may still complete; re-read the file before retrying." : " Retry in a moment; do not work from an older copy.")
            case let .downloadFailed(reason):
                return "the file is in iCloud and iCloud could not download it to this device: \(reason). Nothing was read or written."
            }
        }
    }

    // MARK: - Runner

    private static let queue = DispatchQueue(label: "psyche.filetool.io", qos: .userInitiated, attributes: .concurrent)

    /// Cancels a pending NSFileCoordinator wait when the runner times out.
    final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var coordinator: NSFileCoordinator?
        private var cancelled = false

        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

        func attach(_ c: NSFileCoordinator) {
            lock.lock()
            let alreadyCancelled = cancelled
            if !alreadyCancelled { coordinator = c }
            lock.unlock()
            if alreadyCancelled { c.cancel() }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let c = coordinator
            lock.unlock()
            c?.cancel()
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    /// Run blocking file work off the main thread; throw `IOError.timedOut` if it has not finished after
    /// `timeout` seconds.
    static func run<T: Sendable>(
        _ operation: String,
        timeout: TimeInterval = ioTimeout,
        writes: Bool = false,
        url: URL? = nil,
        _ work: @escaping @Sendable (Cancellation) throws -> T
    ) async throws -> T {
        let once = Once()
        let cancellation = Cancellation()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<T, Error>) in
            queue.async {
                let result = Result { try work(cancellation) }
                if once.claim() { cont.resume(with: result) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                guard once.claim() else { return }
                cancellation.cancel()
                let state = url.flatMap { isCloudBacked($0) ? cloudState($0) : nil }
                cont.resume(throwing: IOError.timedOut(operation: operation, seconds: Int(timeout),
                                                       mayHaveWritten: writes, cloudState: state))
            }
        }
    }

    // MARK: - iCloud / File Provider

    /// True when `url` is served by iCloud or another file provider rather than being a plain local file.
    static func isCloudBacked(_ url: URL) -> Bool {
        let path = url.path
        if path.contains("/Library/Mobile Documents/") || path.contains("/Library/CloudStorage/")
            || path.contains("/File Provider Storage/") {
            return true
        }
        let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey])
        return values?.isUbiquitousItem == true
    }

    private static let cloudKeys: Set<URLResourceKey> = [
        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey,
        .ubiquitousItemDownloadingErrorKey, .ubiquitousItemHasUnresolvedConflictsKey,
    ]

    private static func cloudValues(_ url: URL) -> URLResourceValues? {
        var u = url
        u.removeAllCachedResourceValues()
        guard let v = try? u.resourceValues(forKeys: cloudKeys), v.isUbiquitousItem == true else { return nil }
        return v
    }

    /// Ask iCloud for the item's content when it is not on the device, and fail at once if iCloud reports
    /// it cannot download it.
    static func requestDownload(_ url: URL) throws {
        guard let v = cloudValues(url) else { return }
        if let s = v.ubiquitousItemDownloadingStatus, s == .current || s == .downloaded { return }
        if let error = v.ubiquitousItemDownloadingError {
            throw IOError.downloadFailed(reason: describe(error))
        }
        do {
            try FileManager.default.startDownloadingUbiquitousItem(at: url)
        } catch {
            throw IOError.downloadFailed(reason: describe(error))
        }
    }

    /// The item's iCloud state in a few words, for a timeout message; nil when the item is not ubiquitous
    /// (or its state cannot be read).
    static func cloudState(_ url: URL) -> String? {
        guard let v = cloudValues(url) else { return nil }
        var parts: [String] = []
        switch v.ubiquitousItemDownloadingStatus {
        case .current?: parts.append("downloaded (current)")
        case .downloaded?: parts.append("downloaded (an older version)")
        case .notDownloaded?: parts.append("not downloaded to this device")
        default: parts.append("download status unknown")
        }
        if v.ubiquitousItemIsDownloading == true { parts.append("download in progress") }
        else if v.ubiquitousItemDownloadingStatus == .notDownloaded { parts.append("no download running") }
        if let error = v.ubiquitousItemDownloadingError { parts.append("download error: \(describe(error))") }
        if v.ubiquitousItemHasUnresolvedConflicts == true { parts.append("has unresolved version conflicts") }
        return parts.joined(separator: ", ")
    }

    private static func describe(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.localizedDescription) (\(ns.domain) \(ns.code))"
    }

    /// Run `body` under a coordinated read of `url` when it is cloud-backed, or directly otherwise.
    private static func coordinatedRead<T>(_ url: URL, cancellation: Cancellation, _ body: (URL) throws -> T) throws -> T {
        guard isCloudBacked(url) else { return try body(url) }
        try requestDownload(url)
        let coordinator = NSFileCoordinator()
        cancellation.attach(coordinator)
        var coordError: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordError) { readURL in
            result = Result { try body(readURL) }
        }
        if let coordError { throw coordError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    /// Run `body` under a coordinated write of `url` when it is cloud-backed, or directly otherwise.
    private static func coordinatedWrite<T>(_ url: URL, cancellation: Cancellation, _ body: (URL) throws -> T) throws -> T {
        guard isCloudBacked(url) || isCloudBacked(url.deletingLastPathComponent()) else { return try body(url) }
        if FileManager.default.fileExists(atPath: url.path) {
            try requestDownload(url)
        }
        let coordinator = NSFileCoordinator()
        cancellation.attach(coordinator)
        var coordError: NSError?
        var result: Result<T, Error>?
        coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &coordError) { writeURL in
            result = Result { try body(writeURL) }
        }
        if let coordError { throw coordError }
        guard let result else { throw CocoaError(.fileWriteUnknown) }
        return try result.get()
    }

    // MARK: - Operations

    /// file_read: the whole file's bytes.
    static func readData(_ url: URL, cancellation: Cancellation) throws -> Data {
        try coordinatedRead(url, cancellation: cancellation) { try Data(contentsOf: $0) }
    }

    /// file_write: write or append `data`, creating the parent directory if it is missing (or `createDirs`
    /// asks for it).
    static func writeData(_ data: Data, to url: URL, append: Bool, createDirs: Bool, cancellation: Cancellation) throws {
        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        if createDirs || !fm.fileExists(atPath: parent.path) {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        try coordinatedWrite(url, cancellation: cancellation) { target in
            if append, fm.fileExists(atPath: target.path) {
                let handle = try FileHandle(forWritingTo: target)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: target)
            }
        }
    }

    enum EditOutcome: Sendable, Equatable {
        /// Written. `bytes` is the new file size.
        case edited(replacements: Int, bytes: Int, fuzzyNote: String?)
        /// Not written; `message` is the tool error text.
        case failed(String)
    }

    /// file_edit: read, replace and write back under one coordinated access, so the owner app.
    static func editFile(
        _ url: URL, path: String, oldString: String, newString: String, replaceAll: Bool,
        cancellation: Cancellation
    ) throws -> EditOutcome {
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int,
           size > maxEditBytes {
            return .failed("Error: \(path) is \(size) bytes; file_edit handles files up to \(maxEditBytes) bytes. Use the shell (e.g. sed or a script) for larger files.")
        }
        let body: (URL) throws -> EditOutcome = { target in
            guard let data = try? Data(contentsOf: target),
                  let fileContent = String(data: data, encoding: .utf8) else {
                return .failed("Error: Could not read \(path) as UTF-8 text")
            }
            switch applyEdit(fileContent: fileContent, oldString: oldString, newString: newString,
                             replaceAll: replaceAll, path: path) {
            case let .failure(failure):
                return .failed(failure.message)
            case let .success(edit):
                guard let writeData = edit.updated.data(using: .utf8) else {
                    return .failed("Error: Updated content is not valid UTF-8")
                }
                do {
                    try writeData.write(to: target)
                } catch {
                    return .failed("Error writing \(path): \(error.localizedDescription)")
                }
                return .edited(replacements: edit.replacements, bytes: writeData.count, fuzzyNote: edit.fuzzyNote)
            }
        }
        if isCloudBacked(url) {
            try requestDownload(url)
            let coordinator = NSFileCoordinator()
            cancellation.attach(coordinator)
            var coordError: NSError?
            var result: Result<EditOutcome, Error>?
            coordinator.coordinate(readingItemAt: url, options: [], writingItemAt: url, options: .forMerging,
                                   error: &coordError) { readURL, _ in
                result = Result { try body(readURL) }
            }
            if let coordError { throw coordError }
            guard let result else { throw CocoaError(.fileWriteUnknown) }
            return try result.get()
        }
        return try body(url)
    }

    // MARK: - file_edit matching (moved verbatim from AIChatViewModel+FileTools)

    struct EditResult { let updated: String; let replacements: Int; let fuzzyNote: String? }
    struct EditFailure: Error { let message: String }

    /// The replacement itself: strict match first, quote/whitespace-normalized fuzzy match as a fallback,
    /// one location unless `replaceAll`.
    static func applyEdit(fileContent: String, oldString: String, newString: String,
                          replaceAll: Bool, path: String) -> Result<EditResult, EditFailure> {
        let strictRanges = findAllRanges(of: oldString, in: fileContent)

        let fuzzyNote: String?
        let editRanges: [Range<String.Index>]
        if !strictRanges.isEmpty {
            editRanges = strictRanges
            fuzzyNote = nil
        } else {
            let (normFile, fileMap) = normalizeForFuzzyMatch(fileContent)
            let (normOld, _) = normalizeForFuzzyMatch(oldString)
            let normRanges = findAllRanges(of: normOld, in: normFile)
            if normRanges.isEmpty {
                let preview = buildFileEditPreview(
                    fileContent: fileContent,
                    oldString: oldString,
                    normFile: normFile,
                    normOld: normOld
                )
                return .failure(EditFailure(message: "Error: old_string not found in \(path). Use file_read to view current file contents before editing.\n\n\(preview)"))
            }
            var mapped: [Range<String.Index>] = []
            mapped.reserveCapacity(normRanges.count)
            for r in normRanges {
                let startOffset = normFile.distance(from: normFile.startIndex, to: r.lowerBound)
                let endOffset = normFile.distance(from: normFile.startIndex, to: r.upperBound)
                guard startOffset < fileMap.count else { continue }
                let originalStart = fileMap[startOffset]
                let originalEnd: String.Index
                if endOffset == 0 {
                    originalEnd = fileContent.startIndex
                } else if endOffset <= fileMap.count {
                    let lastIncluded = fileMap[endOffset - 1]
                    originalEnd = fileContent.index(after: lastIncluded)
                } else {
                    originalEnd = fileContent.endIndex
                }
                mapped.append(originalStart..<originalEnd)
            }
            editRanges = mapped
            fuzzyNote = "fuzzy-matched: quotes/whitespace normalized"
        }

        if editRanges.count > 1 && !replaceAll {
            return .failure(EditFailure(message: "Error: old_string matches \(editRanges.count) locations in \(path). Provide more surrounding context to make the match unique, or set replace_all: true to replace all occurrences."))
        }

        var updatedContent = fileContent
        for range in editRanges.reversed() {
            updatedContent.replaceSubrange(range, with: newString)
        }
        return .success(EditResult(updated: updatedContent, replacements: editRanges.count, fuzzyNote: fuzzyNote))
    }

    /// Find every (non-overlapping) range of `needle` in `haystack`, returning ranges in ascending order.
    static func findAllRanges(of needle: String, in haystack: String) -> [Range<String.Index>] {
        guard !needle.isEmpty else { return [] }
        var results: [Range<String.Index>] = []
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let r = haystack.range(of: needle, range: searchStart..<haystack.endIndex) {
            results.append(r)
            searchStart = r.upperBound
        }
        return results
    }

    /// Normalize text for fuzzy file_edit matching.
    static func normalizeForFuzzyMatch(_ text: String) -> (String, [String.Index]) {
        var out = String()
        out.reserveCapacity(text.count)
        var map: [String.Index] = []
        map.reserveCapacity(text.count)

        let chars = Array(text)
        let indices = Array(text.indices)
        var i = 0
        var atLineStart = true
        while i < chars.count {
            let ch = chars[i]
            if ch == "\n" {
                out.append(ch); map.append(indices[i])
                atLineStart = true
                i += 1
                continue
            }
            var emit: Character = ch
            switch ch {
            case "\u{201C}", "\u{201D}": emit = "\""
            case "\u{2018}", "\u{2019}": emit = "'"
            default: break
            }
            if ch == " " {
                var j = i
                while j < chars.count, chars[j] == " " { j += 1 }
                let isTrailing = (j == chars.count) || (chars[j] == "\n")
                if isTrailing {
                    i = j
                    continue
                }
                if atLineStart {
                    for k in i..<j {
                        out.append(" "); map.append(indices[k])
                    }
                    i = j
                    atLineStart = false
                    continue
                }
                out.append(" "); map.append(indices[i])
                i = j
                continue
            }
            out.append(emit); map.append(indices[i])
            atLineStart = false
            i += 1
        }
        return (out, map)
    }

    /// Build a context-rich preview for file_edit miss.
    static func buildFileEditPreview(
        fileContent: String,
        oldString: String,
        normFile: String,
        normOld: String
    ) -> String {
        let probeLen = min(60, normOld.count)
        let probeEnd = normOld.index(normOld.startIndex, offsetBy: probeLen)
        let probe = String(normOld[..<probeEnd])
        var anchorLine: Int? = nil
        if !probe.isEmpty, let r = normFile.range(of: probe) {
            let prefix = normFile[normFile.startIndex..<r.lowerBound]
            anchorLine = prefix.filter { $0 == "\n" }.count
        }
        let lines = fileContent.components(separatedBy: "\n")
        if let a = anchorLine {
            let start = max(0, a - 10)
            let end = min(lines.count, a + 11)
            var out = "Closest match in file (lines \(start + 1)–\(end), normalized old_string anchor at line \(a + 1)):\n"
            out += lines[start..<end].enumerated()
                .map { "\(start + $0.offset + 1): \($0.element)" }
                .joined(separator: "\n")
            out += "\n\nNote: file may use smart quotes (\u{201C}\u{201D}\u{2018}\u{2019}), tabs, or trailing whitespace your old_string omits. Re-read the file and copy the exact bytes."
            return out
        }
        let preview = lines.prefix(20).enumerated().map { "\($0.offset + 1): \($0.element)" }.joined(separator: "\n")
        return "First 20 lines:\n\(preview)"
    }
}
