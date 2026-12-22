import Foundation

/// Bridges the existing `HangDetector` (ObjC, main-thread stack capture) to the streaming lifecycle.
final class StreamingHangLogger {

    static let shared = StreamingHangLogger()

    private let logger = AppLogger(category: "HangDetector")
    private let queue = DispatchQueue(label: "com.psyche.app.StreamingHangLogger")
    private var refCount: Int = 0
    private var flushTimer: DispatchSourceTimer?


    /// Cap each event's frame list when writing to the log so a single deep stack does not bloat one line
    /// into multiple KB.
    private let maxFramesPerEvent: Int = 20
    /// Flush cadence.
    private let flushIntervalSeconds: Int = 10
    /// `HangDetector.start` threshold - captures stacks for hangs >= this.
    private let thresholdMs: Double = 2000

    // MARK: - Streaming content ring buffer

    private struct StreamingSample {
        let timestamp: TimeInterval
        let messageIdShort: String
        let blockIdShort: String
        let totalLen: Int
        /// Tail of the text (last `streamTailChars` chars) at this flush.
        let tail: String
        /// `cacheAttributedString` flag from the flush (final-flush marker).
        let finalFlush: Bool
    }

    private var streamBuffer: [StreamingSample] = []
    private let streamBufferCap: Int = 200
    private let streamTailChars: Int = 200

    /// Bumped each time `recordStreamingFlush` is called within the current streaming window.
    private var streamFlushCount: Int = 0

    // MARK: - Last assignedText snapshots per textView (REPRO-DIAG 2026-05-16)
    private struct AssignedSample {
        let timestamp: TimeInterval
        let messageIdShort: String
        let markdown: String
        let attrLen: Int
        let path: String
    }
    private var assignedBuffer: [AssignedSample] = []
    private let assignedBufferCap: Int = 10

    // MARK: - UITextView inventory snapshot (probe C)

    private struct TextViewSample {
        let ptr: String
        let attrLen: Int
        let bounds: CGSize
        let isHidden: Bool
        let head: String
        let attachTotal: Int
        let attachTable: Int
        let attachImage: Int
        let attachOther: Int
    }
    private struct VisibleCellSample {
        let indexPath: String
        let cellClass: String
        let bounds: CGSize
        let maxAttrLenInside: Int
    }
    private struct InventorySnapshot {
        let timestamp: TimeInterval
        let totalTextViews: Int
        let top: [TextViewSample]
        let visibleCells: [VisibleCellSample]
    }
    private var lastInventory: InventorySnapshot?
    private var inventoryTimer: DispatchSourceTimer?
    private let inventoryIntervalSec: Int = 2
    private let inventoryTopN: Int = 5

    private init() {}

    func acquire(reason: String) {
        queue.async {
            self.refCount += 1
            if self.refCount == 1 {
                let started = HangDetector.start(withThresholdMs: self.thresholdMs)
                self.streamBuffer.removeAll(keepingCapacity: true)
                self.streamFlushCount = 0
                LoggingManager.shared.writeRawLine(category: "HangDetector", level: "INFO", message: "[StreamHang] start reason=\(reason) started=\(started) thresholdMs=\(HangDetector.thresholdMs)")
                LoggingManager.shared.flush()
                self.startFlushTimerLocked()
                self.startInventoryTimerLocked()
            }
        }
    }

    func release(reason: String) {
        queue.async {
            self.refCount = max(0, self.refCount - 1)
            if self.refCount == 0 {
                self.flushEventsLocked(label: "final")
                HangDetector.stop()
                self.flushTimer?.cancel()
                self.flushTimer = nil
                self.inventoryTimer?.cancel()
                self.inventoryTimer = nil
                self.lastInventory = nil
                self.streamBuffer.removeAll(keepingCapacity: false)
                self.streamFlushCount = 0
                LoggingManager.shared.writeRawLine(category: "HangDetector", level: "INFO", message: "[StreamHang] stop reason=\(reason)")
                LoggingManager.shared.flush()
            }
        }
    }

    /// Schedule periodic UITextView inventory snapshots on the main thread.
    private func startInventoryTimerLocked() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .seconds(inventoryIntervalSec),
                   repeating: .seconds(inventoryIntervalSec),
                   leeway: .milliseconds(500))
        t.setEventHandler { [weak self] in
            self?.captureInventoryAsync()
        }
        t.resume()
        inventoryTimer = t
    }

    private func captureInventoryAsync() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let snap = Self.snapshotTextViews(top: self.inventoryTopN)
            self.queue.async {
                self.lastInventory = snap
            }
        }
    }

    /// Walk every connected scene's key window subtree, sample each UITextView's attributedText length, and
    /// keep the top-N largest.
    private static func snapshotTextViews(top: Int) -> InventorySnapshot {
        var all: [TextViewSample] = []
        var visible: [VisibleCellSample] = []
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows {
                walkSubviews(window, into: &all)
                collectVisibleCells(window, into: &visible)
            }
        }
        all.sort { $0.attrLen > $1.attrLen }
        return InventorySnapshot(
            timestamp: Date().timeIntervalSince1970,
            totalTextViews: all.count,
            top: Array(all.prefix(top)),
            visibleCells: visible
        )
    }

    private static func collectVisibleCells(_ view: UIView, into out: inout [VisibleCellSample]) {
        if let cv = view as? UICollectionView {
            for cell in cv.visibleCells {
                let ip = cv.indexPath(for: cell)
                let ipStr = ip.map { "\($0.section).\($0.item)" } ?? "?.?"
                var maxLen = 0
                walkForMaxAttrLen(cell, current: &maxLen)
                out.append(VisibleCellSample(
                    indexPath: ipStr,
                    cellClass: String(describing: type(of: cell)),
                    bounds: cell.bounds.size,
                    maxAttrLenInside: maxLen
                ))
            }
        }
        for sub in view.subviews { collectVisibleCells(sub, into: &out) }
    }

    private static func walkForMaxAttrLen(_ v: UIView, current: inout Int) {
        if let tv = v as? UITextView {
            let n = tv.textStorage.length
            if n > current { current = n }
        }
        for sub in v.subviews { walkForMaxAttrLen(sub, current: &current) }
    }

    private static func walkSubviews(_ view: UIView, into out: inout [TextViewSample]) {
        if let tv = view as? UITextView {
            let attrLen = tv.textStorage.length
            let head = attrLen > 0
                ? (tv.textStorage.string as NSString)
                    .substring(to: min(40, attrLen))
                    .replacingOccurrences(of: "\n", with: "⏎")
                : ""
            let ptr = String(format: "%p", Int(bitPattern: Unmanaged.passUnretained(tv).toOpaque()))
            var totalAtt = 0, tableAtt = 0, imageAtt = 0, otherAtt = 0
            if attrLen > 0 {
                tv.textStorage.enumerateAttribute(
                    .attachment,
                    in: NSRange(location: 0, length: attrLen),
                    options: []
                ) { value, _, _ in
                    guard let v = value as? NSTextAttachment else { return }
                    totalAtt += 1
                    let cls = String(describing: type(of: v))
                    if cls.contains("Table") {
                        tableAtt += 1
                    } else if v.image != nil {
                        imageAtt += 1
                    } else {
                        otherAtt += 1
                    }
                }
            }
            out.append(TextViewSample(
                ptr: ptr,
                attrLen: attrLen,
                bounds: tv.bounds.size,
                isHidden: tv.isHidden || tv.alpha < 0.01,
                head: head,
                attachTotal: totalAtt,
                attachTable: tableAtt,
                attachImage: imageAtt,
                attachOther: otherAtt
            ))
        }
        for sub in view.subviews { walkSubviews(sub, into: &out) }
    }

    /// Record one streaming-text flush.
    func recordStreamingFlush(
        messageId: UUID,
        blockId: UUID,
        text: String,
        finalFlush: Bool
    ) {
        let totalLen = text.count
        let tail: String = {
            if totalLen <= streamTailChars { return text }
            let startIdx = text.index(text.endIndex, offsetBy: -streamTailChars)
            return String(text[startIdx...])
        }()
        let now = Date().timeIntervalSince1970
        let mShort = String(messageId.uuidString.prefix(8))
        let bShort = String(blockId.uuidString.prefix(8))

        queue.async {
            guard self.refCount > 0 else { return }
            self.streamFlushCount &+= 1
            let sample = StreamingSample(
                timestamp: now,
                messageIdShort: mShort,
                blockIdShort: bShort,
                totalLen: totalLen,
                tail: tail,
                finalFlush: finalFlush
            )
            self.streamBuffer.append(sample)
            if self.streamBuffer.count > self.streamBufferCap {
                self.streamBuffer.removeFirst(self.streamBuffer.count - self.streamBufferCap)
            }
        }
    }

    /// REPRO-DIAG(2026-05-16): record the markdown that was just passed to `textView.attributedText =
    /// attributed` (or fast-append to its textStorage).
    func recordAssignedText(messageId: UUID?, markdown: String, attrLen: Int, path: String) {
        let mShort = messageId.map { String($0.uuidString.prefix(8)) } ?? "—"
        let now = Date().timeIntervalSince1970
        queue.async {
            let sample = AssignedSample(
                timestamp: now,
                messageIdShort: mShort,
                markdown: markdown,
                attrLen: attrLen,
                path: path
            )
            self.assignedBuffer.append(sample)
            if self.assignedBuffer.count > self.assignedBufferCap {
                self.assignedBuffer.removeFirst(self.assignedBuffer.count - self.assignedBufferCap)
            }
        }
    }

    private func startFlushTimerLocked() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .seconds(flushIntervalSeconds),
                   repeating: .seconds(flushIntervalSeconds),
                   leeway: .milliseconds(200))
        t.setEventHandler { [weak self] in
            self?.flushEventsLocked(label: "tick")
        }
        t.resume()
        flushTimer = t
    }

    /// Drain accumulated hang events from the detector.
    private func flushEventsLocked(label: String) {
        let events = HangDetector.dumpLast(0, clear: true)
        guard !events.isEmpty else { return }

        let cat = "HangDetector"
        let lvl = "WARN"
        let mgr = LoggingManager.shared

        let _diagRound = AIChatViewModel.currentDiagRound()
        mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang] 📸 \(label) round=\(_diagRound): \(events.count) main-thread hang event(s) captured (threshold=\(HangDetector.thresholdMs)ms) bufferedFlushes=\(self.streamBuffer.count)/\(self.streamFlushCount)")

        if let inv = self.lastInventory, !inv.top.isEmpty {
            let ageMs = (Date().timeIntervalSince1970 - inv.timestamp) * 1000
            mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang] === UITextView inventory (totalTVs=\(inv.totalTextViews) snapshotAge=\(String(format: "%.0f", ageMs))ms top=\(inv.top.count)) ===")
            for (i, sample) in inv.top.enumerated() {
                let dims = String(format: "%.0fx%.0f", sample.bounds.width, sample.bounds.height)
                let hidden = sample.isHidden ? " HIDDEN" : ""
                mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang]   tv#\(i) ptr=\(sample.ptr) attrLen=\(sample.attrLen) bounds=\(dims)\(hidden) attach=\(sample.attachTotal)(table=\(sample.attachTable),image=\(sample.attachImage),other=\(sample.attachOther)) head=\"\(sample.head)\"")
            }
            if !inv.visibleCells.isEmpty {
                mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang] === visible cells (\(inv.visibleCells.count)) ===")
                for (i, vc) in inv.visibleCells.enumerated() {
                    let dims = String(format: "%.0fx%.0f", vc.bounds.width, vc.bounds.height)
                    mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang]   cell#\(i) idx=\(vc.indexPath) class=\(vc.cellClass) bounds=\(dims) maxAttrLenInside=\(vc.maxAttrLenInside)")
                }
            }
        } else {
            mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang] === UITextView inventory: (no snapshot yet) ===")
        }

        if !streamBuffer.isEmpty {
            mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang] === streaming content snapshot (\(streamBuffer.count) flush(es), totalSeen=\(streamFlushCount)) ===")
            for (i, sample) in streamBuffer.enumerated() {
                let ts = String(format: "%.3f", sample.timestamp)
                let finalMark = sample.finalFlush ? "FINAL" : "incr"
                let escaped = Self.escapeForLog(sample.tail)
                mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang]   flush[\(i)] t=\(ts) msg=\(sample.messageIdShort) blk=\(sample.blockIdShort) len=\(sample.totalLen) \(finalMark) tail=\"\(escaped)\"")
            }
            streamBuffer.removeAll(keepingCapacity: true)
        } else {
            mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang] === streaming content snapshot: (empty) ===")
        }

        if !assignedBuffer.isEmpty {
            mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang] === assignedText snapshot (\(assignedBuffer.count) entries) ===")
            for (i, sample) in assignedBuffer.enumerated() {
                let ts = String(format: "%.3f", sample.timestamp)
                mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang]   assign[\(i)] t=\(ts) msg=\(sample.messageIdShort) attrLen=\(sample.attrLen) path=\(sample.path) mdLen=\(sample.markdown.count)")
                let escaped = sample.markdown
                    .replacingOccurrences(of: "\n", with: "⏎")
                    .replacingOccurrences(of: "\t", with: "⇥")
                var idx = escaped.startIndex
                var sliceIdx = 0
                while idx < escaped.endIndex {
                    let end = escaped.index(idx, offsetBy: 800, limitedBy: escaped.endIndex) ?? escaped.endIndex
                    let slice = String(escaped[idx..<end])
                    mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang]   assign[\(i)] slice=\(sliceIdx) │\(slice)│")
                    idx = end
                    sliceIdx += 1
                }
            }
            assignedBuffer.removeAll(keepingCapacity: true)
        } else {
            mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang] === assignedText snapshot: (empty) ===")
        }

        for (i, event) in events.enumerated() {
            let dur = String(format: "%.0f", event.durationMs)
            let ts = String(format: "%.3f", event.timestamp)
            let act = event.runLoopActivity
            mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang] event #\(i) duration=\(dur)ms timestamp=\(ts) runLoopActivity=\(act) frames=\(event.frames.count)")
            let limit = min(event.frames.count, maxFramesPerEvent)
            for j in 0..<limit {
                let frame = event.frames[j]
                let sym = frame.symbol ?? "??"
                let img = frame.imageName ?? "??"
                let off = String(format: "0x%lx", frame.imageOffset)
                mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang]   #\(i) [\(String(format: "%2d", j))] \(sym) + \(off)  (\(img))")
            }
            if event.frames.count > maxFramesPerEvent {
                mgr.writeRawLine(category: cat, level: lvl, message: "[StreamHang]   #\(i) … \(event.frames.count - maxFramesPerEvent) more frames elided")
            }
        }

        mgr.flush()

        persistHangSnapshotToDisk(events)
    }

    private func persistHangSnapshotToDisk(_ events: [HangEvent]) {
        var lines: [String] = []
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        for (i, event) in events.enumerated() {
            let dur = String(format: "%.0f", event.durationMs)
            let ts = Date(timeIntervalSince1970: event.timestamp)
            lines.append("Hang #\(i): \(dur)ms at \(df.string(from: ts)) repeat=\(event.repeatCount)")
            let limit = min(event.frames.count, 20)
            for j in 0..<limit {
                let frame = event.frames[j]
                let sym = frame.symbol ?? ""
                let img = frame.imageName ?? "?"
                let off = String(format: "0x%lx", frame.imageOffset)
                lines.append("  #\(j) \(img) +\(off) \(sym)")
            }
        }
        let text = lines.joined(separator: "\n")
        try? text.write(to: CrashReporter.hangSnapshotURL, atomically: true, encoding: .utf8)
    }

    /// Replace CR/LF and other control chars with visible escapes so a tail stays single-line in the log
    /// file.
    private static func escapeForLog(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count + 8)
        for c in s {
            switch c {
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\"": out += "\\\""
            default:   out.append(c)
            }
        }
        return out
    }
}
