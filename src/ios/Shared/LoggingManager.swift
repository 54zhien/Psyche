import Foundation

final class LoggingManager: ObservableObject {
    static let shared = LoggingManager()

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "loggingEnabled")
            if isEnabled {
                startCapture()
            } else {
                stopCapture()
            }
        }
    }

    let logDirectory: URL = {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
        let dir = lib.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var origStdout: Int32 = -1
    private var origStderr: Int32 = -1

    private var pipeFds: [Int32] = [-1, -1]
    private var readerThread: Thread?
    private var logFileHandle: FileHandle?
    private var currentLogDate: String = ""

    private let writerQueue = DispatchQueue(label: "LoggingManager.writer", qos: .utility)
    private var writeCount = 0

    private var pendingBytes = 0
    private var droppedChunks = 0
    private var droppedBytes = 0
    private let pendingLock = NSLock()
    /// Max bytes allowed to sit queued-but-not-yet-written before the implementation start dropping
    /// incoming chunks.
    private static let maxPendingBytes = 8 * 1024 * 1024

    private let fileDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private let timeDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// The recorded detail level.
    @Published var level: AppLogger.Level {
        didSet {
            AppLogger.level = level
            Self.applyKernelVerbose(level)
        }
    }

    /// Mirror the level into the iSH kernel's trace gate.
    private static func applyKernelVerbose(_ level: AppLogger.Level) {
        ish_set_verbose_trace(level <= .verbose)
    }

    private init() {
        isEnabled = UserDefaults.standard.bool(forKey: "loggingEnabled")
        level = AppLogger.level
        Self.applyKernelVerbose(AppLogger.level)
    }

    /// Called at app launch to restore capture if previously enabled.
    func startIfEnabled() {
        let dir = logDirectory
        DispatchQueue.global(qos: .utility).async {
            Self.pruneOldLogs(in: dir)
        }
        if isEnabled {
            startCapture()
        }
    }

    // MARK: - Capture

    private func startCapture() {
        guard origStdout == -1 else { return }

        origStdout = dup(STDOUT_FILENO)
        origStderr = dup(STDERR_FILENO)
        Self.setNonBlocking(origStdout, true)
        Self.setNonBlocking(origStderr, true)

        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else {
            origStdout = -1
            origStderr = -1
            return
        }
        pipeFds = fds

        dup2(pipeFds[1], STDOUT_FILENO)
        dup2(pipeFds[1], STDERR_FILENO)
        close(pipeFds[1])
        pipeFds[1] = -1

        rotateLogFileIfNeeded()

        let thread = Thread { [weak self] in
            self?.readLoop()
        }
        thread.name = "LoggingManager.reader"
        thread.qualityOfService = .utility
        readerThread = thread
        thread.start()
    }

    private func stopCapture() {
        guard origStdout != -1 else { return }

        Self.setNonBlocking(origStdout, false)
        Self.setNonBlocking(origStderr, false)
        // Restore original fds
        dup2(origStdout, STDOUT_FILENO)
        dup2(origStderr, STDERR_FILENO)
        close(origStdout)
        close(origStderr)
        origStdout = -1
        origStderr = -1

        if pipeFds[0] != -1 {
            close(pipeFds[0])
            pipeFds[0] = -1
        }

        readerThread?.cancel()
        readerThread = nil

        writerQueue.sync {
            self.logFileHandle?.closeFile()
            self.logFileHandle = nil
        }

        pendingLock.lock()
        pendingBytes = 0
        droppedChunks = 0
        droppedBytes = 0
        pendingLock.unlock()
    }

    private func readLoop() {
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }

        while !Thread.current.isCancelled {
            let bytesRead = read(pipeFds[0], buffer, bufferSize)
            if bytesRead <= 0 { break }

            let chunk = Data(bytes: buffer, count: bytesRead)
            let capturedAt = Date()
            let teeFd = origStdout

            pendingLock.lock()
            if pendingBytes + bytesRead > Self.maxPendingBytes {
                droppedChunks += 1
                droppedBytes += bytesRead
                pendingLock.unlock()
                if teeFd != -1 {
                    chunk.withUnsafeBytes { ptr in
                        if let base = ptr.baseAddress { _ = Darwin.write(teeFd, base, bytesRead) }
                    }
                }
                continue
            }
            pendingBytes += bytesRead
            pendingLock.unlock()

            writerQueue.async { [weak self] in
                self?.processChunk(chunk, capturedAt: capturedAt, teeFd: teeFd)
            }
        }
    }

    /// Runs on `writerQueue`.
    private func processChunk(_ data: Data, capturedAt: Date, teeFd: Int32) {
        defer {
            pendingLock.lock()
            pendingBytes = max(0, pendingBytes - data.count)
            pendingLock.unlock()
        }

        if teeFd != -1 {
            data.withUnsafeBytes { ptr in
                if let base = ptr.baseAddress {
                    _ = Darwin.write(teeFd, base, data.count)
                }
            }
        }

        rotateLogFileIfNeeded()

        flushDroppedSummaryIfNeeded()

        if let text = String(data: data, encoding: .utf8) {
            let timestamp = timeDateFormatter.string(from: capturedAt)
            let prefixBytes = Array("[\(timestamp)] ".utf8)
            var out = Data()
            out.reserveCapacity(data.count + prefixBytes.count * 4 + 16)
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                .dropLast(text.hasSuffix("\n") ? 1 : 0)
            for line in lines {
                out.append(contentsOf: prefixBytes)
                out.append(contentsOf: line.utf8)
                out.append(0x0A)
            }
            if !out.isEmpty { _ = safeWrite(out) }
        } else {
            _ = safeWrite(data)
        }

        writeCount += 1
        if writeCount % 1000 == 0 {
            truncateIfNeeded()
        }
    }

    /// If chunks were dropped during a writer saturation burst, emit a single accounting line once the
    /// queue drains and reset the counters.
    private func flushDroppedSummaryIfNeeded() {
        pendingLock.lock()
        let chunks = droppedChunks
        let bytes = droppedBytes
        if chunks > 0 {
            droppedChunks = 0
            droppedBytes = 0
        }
        pendingLock.unlock()
        guard chunks > 0 else { return }
        let ts = timeDateFormatter.string(from: Date())
        let note = "[\(ts)] [LoggingManager] dropped \(chunks) log chunk(s) (\(bytes) bytes) under writer backpressure\n"
        _ = safeWrite(Data(note.utf8))
    }

    /// Write `data` to the current log file handle, catching any ObjC NSException.
    @discardableResult
    private func safeWrite(_ data: Data) -> Bool {
        guard let handle = logFileHandle else { return false }
        var reason: NSString?
        let ok = PsycheFileHandleSafeWrite(handle, data, &reason)
        if !ok {
            logFileHandle = nil
            currentLogDate = ""
            if let reason {
                let msg = "[LoggingManager] writeData failed: \(reason as String)\n"
                msg.withCString { cstr in
                    if origStderr != -1 { _ = Darwin.write(origStderr, cstr, strlen(cstr)) }
                }
            }
        }
        return ok
    }

    /// Maximum size per log file (500 MB).
    private let maxLogFileSize: UInt64 = 500 * 1024 * 1024

    /// Last failed open of the day's log file; a failed open is retried at most this often instead of
    /// never.
    private var lastOpenFailure: Date?
    private static let reopenRetryInterval: TimeInterval = 5

    private static func setNonBlocking(_ fd: Int32, _ on: Bool) {
        guard fd >= 0 else { return }
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0 else { return }
        _ = fcntl(fd, F_SETFL, on ? (flags | O_NONBLOCK) : (flags & ~O_NONBLOCK))
    }

    private func rotateLogFileIfNeeded() {
        let today = fileDateFormatter.string(from: Date())
        guard today != currentLogDate || logFileHandle == nil else { return }
        let dayChanged = today != currentLogDate
        if !dayChanged, let last = lastOpenFailure,
           Date().timeIntervalSince(last) < Self.reopenRetryInterval { return }

        logFileHandle?.closeFile()

        let fileURL = logDirectory.appendingPathComponent("psyche-\(today).log")
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }
        logFileHandle = try? FileHandle(forWritingTo: fileURL)
        logFileHandle?.seekToEndOfFile()
        currentLogDate = today
        if logFileHandle == nil {
            lastOpenFailure = Date()
            let msg = "[LoggingManager] cannot open \(fileURL.lastPathComponent); retrying in \(Int(Self.reopenRetryInterval))s\n"
            msg.withCString { cstr in
                if origStderr != -1 { _ = Darwin.write(origStderr, cstr, strlen(cstr)) }
            }
            return
        }
        lastOpenFailure = nil
        guard dayChanged else { return }

        let dir = logDirectory
        DispatchQueue.global(qos: .utility).async {
            Self.pruneOldLogs(in: dir)
        }
    }

    /// Days of log history to keep.
    private static let logRetentionDays = 15

    /// The log's OWN date: parsed from the filename when it matches a known pattern
    /// (`psyche-YYYY-MM-DD.log`, `crash-YYYYMMDD-HHmmss.log`) - the filename day is the log's true content
    /// day.
    private static func logDate(of url: URL) -> Date? {
        let name = url.deletingPathExtension().lastPathComponent
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = .current
        if name.hasPrefix("psyche-") {
            df.dateFormat = "yyyy-MM-dd"
            if let d = df.date(from: String(name.dropFirst("psyche-".count))) { return d }
        } else if name.hasPrefix("crash-") {
            df.dateFormat = "yyyyMMdd-HHmmss"
            if let d = df.date(from: String(name.dropFirst("crash-".count))) { return d }
        }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
    }

    private static func pruneOldLogs(in directory: URL) {
        let cutoff = Date().addingTimeInterval(-TimeInterval(logRetentionDays) * 24 * 3600)
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return }
        var removed: [String] = []
        let recentWrite = Date().addingTimeInterval(-24 * 3600)
        for url in files where url.pathExtension == "log" {
            let date = logDate(of: url) ?? .distantFuture
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantFuture
            if date < cutoff && modified < recentWrite {
                do {
                    try fm.removeItem(at: url)
                    removed.append(url.lastPathComponent)
                } catch {
                    NSLog("[LoggingManager] prune failed for \(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }
        if !removed.isEmpty {
            NSLog("[LoggingManager] pruned \(removed.count) log file(s) older than \(logRetentionDays)d: \(removed.joined(separator: ","))")
        }
    }

    /// Truncates the current log file to its newest `maxLogFileSize/2` bytes once it exceeds
    /// `maxLogFileSize`.
    private func truncateIfNeeded() {
        guard let handle = logFileHandle else { return }
        let size = handle.offsetInFile
        guard size > maxLogFileSize, !currentLogDate.isEmpty else { return }

        let keepBytes = maxLogFileSize / 2
        let fm = FileManager.default
        let fileURL = logDirectory.appendingPathComponent("psyche-\(currentLogDate).log")
        let tmpURL = fileURL.appendingPathExtension("truncating")

        try? handle.close()
        logFileHandle = nil
        currentLogDate = ""

        do {
            try? fm.removeItem(at: tmpURL)
            let marker = "[log truncated: kept the newest \(keepBytes / 1024 / 1024) MB]\n"
            guard fm.createFile(atPath: tmpURL.path, contents: Data(marker.utf8)) else { return }
            let reader = try FileHandle(forReadingFrom: fileURL)
            defer { try? reader.close() }
            let writer = try FileHandle(forWritingTo: tmpURL)
            defer { try? writer.close() }
            try writer.seekToEnd()
            try reader.seek(toOffset: size - keepBytes)
            var copying = true
            while copying {
                try autoreleasepool {
                    guard let chunk = try reader.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty else {
                        copying = false
                        return
                    }
                    try writer.write(contentsOf: chunk)
                }
            }
            try writer.close()
            _ = try fm.replaceItemAt(fileURL, withItemAt: tmpURL)
        } catch {
            try? fm.removeItem(at: tmpURL)
        }
    }

    // MARK: - Log File Management

    /// Lists all `.log` files in the Logs directory, tagging each with a `type`: `"running"` for
    /// `psyche-*.log`, `"crash"` for `crash-*.log` (written by CrashReporter into the same directory),
    /// `"other"` for anything else.
    func logFiles() -> [(name: String, url: URL, date: Date, size: Int64, type: String)] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: logDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: .skipsHiddenFiles
        ) else { return [] }

        return files
            .filter { $0.pathExtension == "log" }
            .compactMap { url -> (String, URL, Date, Int64, String)? in
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let size = Int64(values?.fileSize ?? 0)
                let date = values?.contentModificationDate ?? Date.distantPast
                let name = url.lastPathComponent
                let type: String
                if name.hasPrefix("psyche-") {
                    type = "running"
                } else if name.hasPrefix("crash-") {
                    type = "crash"
                } else {
                    type = "other"
                }
                return (name, url, date, size, type)
            }
            .sorted { $0.2 > $1.2 } // newest first
    }

    /// Reads a log file.
    func readLog(at url: URL, maxBytes: Int = 2 * 1024 * 1024) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        if fileSize > maxBytes {
            handle.seek(toFileOffset: fileSize - UInt64(maxBytes))
            guard let data = try? handle.readToEnd() else { return "" }
            let text = String(data: data, encoding: .utf8) ?? ""
            if let firstNewline = text.firstIndex(of: "\n") {
                return "… (\(ByteCountFormatter.string(fromByteCount: Int64(fileSize), countStyle: .file)) total, showing last \(ByteCountFormatter.string(fromByteCount: Int64(maxBytes), countStyle: .file)))\n" + text[text.index(after: firstNewline)...]
            }
            return text
        } else {
            handle.seek(toFileOffset: 0)
            guard let data = try? handle.readToEnd() else { return "" }
            return String(data: data, encoding: .utf8) ?? ""
        }
    }

    func deleteLog(at url: URL) {
        try? FileManager.default.removeItem(at: url)
        writerQueue.async { [weak self] in
            guard let self else { return }
            let today = self.fileDateFormatter.string(from: Date())
            if url.lastPathComponent == "psyche-\(today).log" {
                self.logFileHandle?.closeFile()
                self.logFileHandle = nil
                self.currentLogDate = ""
            }
        }
    }

    func deleteAllLogs() {
        for file in logFiles() {
            try? FileManager.default.removeItem(at: file.url)
        }
        writerQueue.async { [weak self] in
            self?.logFileHandle?.closeFile()
            self?.logFileHandle = nil
            self?.currentLogDate = ""
        }
    }

    func totalLogSize() -> Int64 {
        logFiles().reduce(0) { $0 + $1.size }
    }

    func writeRawLine(category: String, level: String = "INFO", message: String) {
        guard isEnabled else { return }
        let timestamp = timeDateFormatter.string(from: Date())
        let line = "[\(timestamp)] [\(category)] [\(level)] \(message)\n"
        writerQueue.async { [weak self] in
            guard let self else { return }
            self.rotateLogFileIfNeeded()
            _ = self.safeWrite(Data(line.utf8))
        }
    }

    func flush() {
        guard isEnabled else { return }
        writerQueue.async { [weak self] in
            self?.performFsyncLocked()
        }
    }

    func flushSync() {
        guard isEnabled else { return }
        writerQueue.sync { [weak self] in
            self?.performFsyncLocked()
        }
    }

    private func performFsyncLocked() {
        guard let handle = logFileHandle else { return }
        do {
            try handle.synchronize()
        } catch {
            logFileHandle = nil
            currentLogDate = ""
        }
    }
}
