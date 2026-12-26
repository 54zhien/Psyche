// Local document extraction for attachments and the gated apple-vision command.
import Foundation
import CoreGraphics
import ImageIO
import PDFKit
import Vision

enum PsycheDocumentRecognition {
    struct Options: Sendable {
        var pages: String? = nil
        var languages: [String] = []
        var maxPages: Int = 32
        var maxPixelEdge: Int = 2300
    }

    struct Result: Codable, Sendable {
        var sourceType: String
        var pageCount: Int
        var pages: [Page]
        var remainingPages: String?
    }

    struct Page: Codable, Sendable {
        var number: Int
        var source: String
        var text: String
        var textLayer: String?
        var paragraphs: [Paragraph]
        var tables: [Table]
        var error: String?
        var truncated: Bool
    }

    struct Paragraph: Codable, Sendable {
        var text: String
        // Normalized [x, y, width, height], with the origin at the bottom left.
        var bounds: [Double]?
    }

    struct Table: Codable, Sendable {
        var rows: Int
        var columns: Int
        var bounds: [Double]?
        var cells: [Cell]
        var inferred: Bool = false
    }

    struct Cell: Codable, Sendable {
        // Row and column are zero-based. A merged cell may span multiple slots.
        var row: Int
        var column: Int
        var rowSpan: Int
        var columnSpan: Int
        var text: String
        var bounds: [Double]?
    }

    enum Failure: LocalizedError {
        case invalid(String)
        case render(String)

        var errorDescription: String? {
            switch self {
            case .invalid(let message), .render(let message): return message
            }
        }
    }

    private enum Source {
        case pdf(PDFDocument)
        case image(CGImageSource)

        var count: Int {
            switch self {
            case .pdf(let document): return document.pageCount
            case .image(let image): return CGImageSourceGetCount(image)
            }
        }

        var type: String {
            switch self {
            case .pdf: return "pdf"
            case .image: return "image"
            }
        }
    }

    /// Reads a local, already-authorized file URL. Pages are processed one at a time.
    /// Use remainingPages as the next request's pages value to continue a large document.
    static func recognize(url: URL, options: Options = .init(),
                          progress: (@MainActor (Int, Int) -> Void)? = nil) async throws -> Result {
        guard url.isFileURL, FileManager.default.isReadableFile(atPath: url.path) else {
            throw Failure.invalid(AppLocalized("The local file is not readable."))
        }
        let source: Source
        if url.pathExtension.lowercased() == "pdf" || hasPDFHeader(url) {
            guard let document = PDFDocument(url: url) else {
                throw Failure.invalid(AppLocalized("The PDF could not be opened."))
            }
            guard !document.isLocked else {
                throw Failure.invalid(AppLocalized("The PDF is password-protected."))
            }
            source = .pdf(document)
        } else {
            let settings: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let image = CGImageSourceCreateWithURL(url as CFURL, settings as CFDictionary), CGImageSourceGetCount(image) > 0 else {
                throw Failure.invalid(AppLocalized("The file is not a supported PDF or image."))
            }
            source = .image(image)
        }
        guard source.count > 0 else { throw Failure.invalid(AppLocalized("The document has no pages.")) }
        let selection = try selectPages(options.pages, count: source.count, limit: min(max(options.maxPages, 1), 64))
        let edge = min(max(options.maxPixelEdge, 512), 3200)
        var pages: [Page] = []
        for number in selection.pages {
            try Task.checkCancellation()
            await progress?(pages.count + 1, selection.pages.count)
            let layer = autoreleasepool { () -> String? in
                guard case .pdf(let document) = source else { return nil }
                let text = document.page(at: number - 1)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return text.isEmpty ? nil : String(text.prefix(120_001))
            }
            do {
                let page = try await recognizePage(source, number: number, layer: layer, edge: edge, languages: options.languages)
                pages.append(page)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // A damaged page must not prevent later pages from being read.
                let text = String((layer ?? "").prefix(120_000))
                pages.append(Page(number: number, source: layer == nil ? "unrecognized" : "pdf_text", text: text,
                                  textLayer: layer.map { String($0.prefix(120_000)) }, paragraphs: textParagraphs(text),
                                  tables: [], error: error.localizedDescription, truncated: (layer?.count ?? 0) > 120_000))
            }
        }
        return Result(sourceType: source.type, pageCount: source.count, pages: pages, remainingPages: selection.remaining)
    }

    private static func hasPDFHeader(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 1024) else { return false }
        return header.range(of: Data("%PDF".utf8)) != nil
    }

    private static func recognizePage(_ source: Source, number: Int, layer: String?, edge: Int,
                                      languages: [String]) async throws -> Page {
        // Keep the rendered bitmap scoped to this page, including during the Vision request.
        let image = try autoreleasepool { try render(source, number: number, edge: edge) }
        let structure: (String, [Paragraph], [Table], String)
        if #available(iOS 26.0, *) {
            do {
                let mapped = try await structuredVision(image, languages: languages)
                structure = (mapped.0, mapped.1, mapped.2, "vision_document")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Older Vision recognition remains useful if the document model is unavailable.
                try Task.checkCancellation()
                let mapped = try legacyVision(image, languages: languages)
                structure = (mapped.0, mapped.1, mapped.2, "vision_text")
            }
        } else {
            let mapped = try legacyVision(image, languages: languages)
            structure = (mapped.0, mapped.1, mapped.2, "vision_text")
        }
        let native = layer ?? ""
        // A scanned page can contain only a page number or a small text overlay.
        let visionHasMoreText = structure.0.count > 80 && structure.0.count > native.count + native.count / 2
        let useNative = !native.isEmpty && !visionHasMoreText
        let chosen = useNative ? native : structure.0
        let truncated = chosen.count > 120_000 || native.count > 120_000 || structure.1.count > 1024
            || structure.2.count > 128 || structure.2.contains { $0.cells.count > 4096 }
        let text = String(chosen.prefix(120_000))
        let paragraphs = structure.1.isEmpty ? textParagraphs(text) : Array(structure.1.prefix(1024)).map {
            Paragraph(text: String($0.text.prefix(16_000)), bounds: $0.bounds)
        }
        let tables = Array(structure.2.prefix(128)).map { table in
            Table(rows: table.rows, columns: table.columns, bounds: table.bounds,
                  cells: Array(table.cells.prefix(4096)).map {
                      Cell(row: $0.row, column: $0.column, rowSpan: $0.rowSpan, columnSpan: $0.columnSpan,
                           text: String($0.text.prefix(4096)), bounds: $0.bounds)
                  }, inferred: table.inferred)
        }
        return Page(number: number, source: useNative ? "pdf_text+\(structure.3)" : structure.3, text: text,
                    textLayer: layer.map { String($0.prefix(120_000)) }, paragraphs: paragraphs,
                    tables: tables, error: nil, truncated: truncated)
    }

    private static func textParagraphs(_ text: String) -> [Paragraph] {
        Array(text.components(separatedBy: .newlines).lazy
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.prefix(1024).map { Paragraph(text: String($0.prefix(16_000)), bounds: nil) })
    }

    private static func bounds(_ rect: CGRect) -> [Double] {
        [rect.origin.x, rect.origin.y, rect.width, rect.height].map { Double($0) }
    }

    @available(iOS 26.0, *)
    private static func structuredVision(_ image: CGImage, languages: [String]) async throws -> (String, [Paragraph], [Table]) {
        var request = RecognizeDocumentsRequest()
        if !languages.isEmpty {
            let supported = request.supportedRecognitionLanguages
            let selected = languages.compactMap { id in
                let language = Locale.Language(identifier: id)
                return supported.first { $0.isEquivalent(to: language) || $0.minimalIdentifier == language.minimalIdentifier }
            }
            if !selected.isEmpty {
                request.textRecognitionOptions.recognitionLanguages = selected
                request.textRecognitionOptions.automaticallyDetectLanguage = false
            }
        }
        guard let document = try await request.perform(on: image).first?.document else {
            throw Failure.render(AppLocalized("No text detected"))
        }
        let excluded = document.tables.map { $0.boundingRegion.normalizedPath.boundingBoxOfPath }
            + document.lists.map { $0.boundingRegion.normalizedPath.boundingBoxOfPath }
        var paragraphs = document.paragraphs.filter { paragraph in
            let rect = paragraph.boundingRegion.normalizedPath.boundingBoxOfPath
            return !excluded.contains { $0.insetBy(dx: -0.002, dy: -0.002).contains(CGPoint(x: rect.midX, y: rect.midY)) }
        }.map { Paragraph(text: $0.transcript, bounds: bounds($0.boundingRegion.normalizedPath.boundingBoxOfPath)) }
        for list in document.lists {
            for item in list.items {
                let marker = item.markerString
                let content = item.itemString
                paragraphs.append(Paragraph(text: marker.isEmpty ? content : "\(marker) \(content)",
                                            bounds: bounds(item.content.boundingRegion.normalizedPath.boundingBoxOfPath)))
            }
        }
        let tables = document.tables.map { table -> Table in
            var cells: [Cell] = []
            var seen = Set<String>()
            for row in table.rows {
                for cell in row {
                    let r = cell.rowRange.lowerBound, c = cell.columnRange.lowerBound
                    guard seen.insert("\(r):\(c)").inserted else { continue }
                    cells.append(Cell(row: r, column: c, rowSpan: cell.rowRange.count, columnSpan: cell.columnRange.count,
                                      text: cell.content.text.transcript,
                                      bounds: bounds(cell.content.boundingRegion.normalizedPath.boundingBoxOfPath)))
                }
            }
            return Table(rows: cells.map { $0.row + $0.rowSpan }.max() ?? 0,
                         columns: cells.map { $0.column + $0.columnSpan }.max() ?? 0,
                         bounds: bounds(table.boundingRegion.normalizedPath.boundingBoxOfPath), cells: cells)
        }
        return (document.text.transcript, paragraphs, tables)
    }

    private static func legacyVision(_ image: CGImage, languages: [String]) throws -> (String, [Paragraph], [Table]) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if !languages.isEmpty {
            let supported = try request.supportedRecognitionLanguages()
            let selected = languages.filter { supported.contains($0) }
            if !selected.isEmpty { request.recognitionLanguages = selected }
        }
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let lines = (request.results ?? []).compactMap { observation -> Paragraph? in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            return Paragraph(text: text, bounds: bounds(observation.boundingBox))
        }
        return (lines.map(\.text).joined(separator: "\n"), lines, inferTables(lines))
    }

    /// Older Vision returns text rectangles. Mark a table as inferred only when
    /// at least three neighboring rows share aligned column starts.
    private static func inferTables(_ lines: [Paragraph]) -> [Table] {
        struct Item {
            var text: String
            var rect: CGRect
        }
        let items = lines.compactMap { line -> Item? in
            guard let b = line.bounds, b.count == 4 else { return nil }
            return Item(text: line.text, rect: CGRect(x: b[0], y: b[1], width: b[2], height: b[3]))
        }.sorted { $0.rect.midY > $1.rect.midY }
        var rows: [[Item]] = []
        for item in items {
            if let first = rows.last?.first,
               abs(first.rect.midY - item.rect.midY) <= max(0.006, min(first.rect.height, item.rect.height) * 0.55) {
                rows[rows.count - 1].append(item)
            } else { rows.append([item]) }
        }
        rows = rows.map { $0.sorted { $0.rect.minX < $1.rect.minX } }
        var tables: [Table] = []
        var index = 0
        while index < rows.count {
            let first = rows[index]
            guard first.count >= 2, first.count <= 16 else { index += 1; continue }
            let starts = first.map { $0.rect.minX }
            var end = index + 1
            while end < rows.count, rows[end].count == starts.count {
                let previous = rows[end - 1][0].rect
                let current = rows[end][0].rect
                let close = abs(previous.midY - current.midY) <= max(0.035, max(previous.height, current.height) * 3)
                let aligned = zip(starts, rows[end]).allSatisfy { abs($0.0 - $0.1.rect.minX) <= 0.045 }
                if !close || !aligned { break }
                end += 1
            }
            if end - index >= 3 {
                var cells: [Cell] = []
                var area = CGRect.null
                for row in index..<end {
                    for (column, item) in rows[row].enumerated() {
                        area = area.union(item.rect)
                        cells.append(Cell(row: row - index, column: column, rowSpan: 1, columnSpan: 1,
                                          text: item.text, bounds: bounds(item.rect)))
                    }
                }
                tables.append(Table(rows: end - index, columns: starts.count, bounds: bounds(area), cells: cells, inferred: true))
                index = end
            } else { index += 1 }
        }
        return tables
    }

    private static func render(_ source: Source, number: Int, edge: Int) throws -> CGImage {
        switch source {
        case .image(let image):
            let settings: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                             kCGImageSourceCreateThumbnailWithTransform: true,
                                             kCGImageSourceThumbnailMaxPixelSize: edge,
                                             kCGImageSourceShouldCacheImmediately: true]
            guard let result = CGImageSourceCreateThumbnailAtIndex(image, number - 1, settings as CFDictionary) else {
                throw Failure.render(AppLocalized("Image frame could not be decoded."))
            }
            return result
        case .pdf(let document):
            guard let page = document.page(at: number - 1)?.pageRef else { throw Failure.render(AppLocalized("PDF page could not be opened.")) }
            let box = page.getBoxRect(.cropBox)
            let rotated = abs(Int(page.rotationAngle)) % 180 == 90
            let width = rotated ? box.height : box.width, height = rotated ? box.width : box.height
            guard width.isFinite, height.isFinite, width > 0, height > 0 else { throw Failure.render(AppLocalized("PDF page has invalid dimensions.")) }
            let scale = min(CGFloat(edge) / max(width, height), 300.0 / 72.0)
            let w = max(1, Int((width * scale).rounded())), h = max(1, Int((height * scale).rounded()))
            guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                throw Failure.render(AppLocalized("Not enough memory to render the PDF page."))
            }
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(rect)
            context.interpolationQuality = .high
            context.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
            guard let result = context.makeImage() else { throw Failure.render(AppLocalized("PDF page rendering failed.")) }
            return result
        }
    }

    // Merge ranges before enumerating, so even very large documents have bounded selection memory.
    private static func selectPages(_ spec: String?, count: Int, limit: Int) throws -> (pages: [Int], remaining: String?) {
        let raw = (spec ?? "all").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var ranges: [ClosedRange<Int>] = []
        if raw.isEmpty || raw == "all" {
            ranges = [1...count]
        } else {
            for part in raw.split(separator: ",", omittingEmptySubsequences: false) {
                let pieces = part.trimmingCharacters(in: .whitespaces).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                guard let first = pieces.first, let start = Int(first), start >= 1 else {
                    throw Failure.invalid(AppLocalized("Invalid page range. Use 1-3,5 or 4-."))
                }
                let end: Int
                if pieces.count == 1 { end = start }
                else if pieces[1].isEmpty { end = count }
                else if let value = Int(pieces[1]) { end = value }
                else { throw Failure.invalid(AppLocalized("Invalid page range. Use 1-3,5 or 4-.")) }
                guard start <= end, end <= count else { throw Failure.invalid(AppLocalized("The page range is outside this document.")) }
                ranges.append(start...end)
            }
        }
        var merged: [ClosedRange<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound <= last.upperBound || range.lowerBound - last.upperBound == 1 {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else { merged.append(range) }
        }
        var pages: [Int] = [], rest: [String] = []
        for range in merged {
            var cursor = range.lowerBound
            while pages.count < limit {
                pages.append(cursor)
                if cursor == range.upperBound { break }
                cursor += 1
            }
            if pages.last == range.upperBound { continue }
            if pages.count >= limit {
                let start = pages.last.map { $0 >= cursor ? $0 + 1 : cursor } ?? cursor
                if start <= range.upperBound { rest.append(start == range.upperBound ? "\(start)" : "\(start)-\(range.upperBound)") }
            }
        }
        return (pages, rest.isEmpty ? nil : rest.joined(separator: ","))
    }
}

@objc final class PsycheDocumentRecognitionJob: NSObject {
    fileprivate var task: Task<Void, Never>?
    @objc func cancel() { task?.cancel() }
}

@objc final class PsycheDocumentRecognitionBridge: NSObject {
    @objc(recognizePath:pages:languages:completion:)
    static func recognizePath(_ path: String, pages: String?, languages: [String]?,
                              completion: @escaping (NSDictionary?, String?) -> Void) -> PsycheDocumentRecognitionJob {
        let job = PsycheDocumentRecognitionJob()
        job.task = Task.detached(priority: .userInitiated) {
            do {
                let options = PsycheDocumentRecognition.Options(pages: pages, languages: languages ?? [])
                let result = try await PsycheDocumentRecognition.recognize(url: URL(fileURLWithPath: path), options: options)
                let encoder = JSONEncoder()
                encoder.keyEncodingStrategy = .convertToSnakeCase
                let data = try encoder.encode(result)
                let json = try JSONSerialization.jsonObject(with: data) as? NSDictionary
                completion(json, nil)
            } catch {
                completion(nil, error.localizedDescription)
            }
        }
        return job
    }
}
