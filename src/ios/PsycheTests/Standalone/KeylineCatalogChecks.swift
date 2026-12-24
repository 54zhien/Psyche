import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Run from the checkout root with the three DesignSystem icon sources.
@main
enum KeylineCatalogChecks {
    static func main() throws {
        let mapping = PsycheKeylineIcons.symbolToSlug
        for icon in PsycheIcon.allCases {
            precondition(mapping[icon.systemName] != nil, "Missing Keyline mapping for \(icon)")
        }
        let navigation: [PsycheIcon] = [.bot, .navSubAgents, .navSoul, .navCustomize, .sparkles,
                                        .navMcp, .navMemory, .thinking, .navTerminal, .navEnvironment]
        precondition(Set(navigation.map { mapping[$0.systemName] }).count == navigation.count)
        for (left, right) in [("doc.on.clipboard", "doc.on.doc"), ("key", "key.slash"),
                              ("waveform", "waveform.slash"), ("star", "star.fill"), ("bolt", "bolt.fill"), ("sun.max", "sun.max.fill")] {
            precondition(PsycheKeylineIcons.assetName(forSystemName: left) != PsycheKeylineIcons.assetName(forSystemName: right))
        }
        precondition(PsycheKeylineIcons.assetName(forSystemName: "future.icon") == "keyline_circle_question")
        precondition(PsycheFileTypeIcon.forFileName("report.PDF") == .pdf)
        precondition(PsycheFileTypeIcon.forFileName("data.zip", isDirectory: true) == .folder)
        let glyphs = Set(mapping.keys.map(PsycheKeylineIcons.assetName(forSystemName:)))
            .union(PsycheFileTypeIcon.allCases.map(\.rawValue))
            .union(["keyline_star_border"])
        let root = URL(fileURLWithPath: "src/ios/Assets.xcassets/KeylineIcons", isDirectory: true)
        for glyph in glyphs {
            let folder = root.appendingPathComponent("\(glyph).imageset")
            let data = try Data(contentsOf: folder.appendingPathComponent("Contents.json"))
            let metadata = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let flags = metadata["properties"] as! [String: Any]
            precondition(flags["template-rendering-intent"] as? String == "template", glyph)
            precondition(flags["preserves-vector-representation"] as? Bool == true, glyph)
            let images = metadata["images"] as! [[String: Any]]
            let svg = try Data(contentsOf: folder.appendingPathComponent(images[0]["filename"] as! String))
            precondition(!svg.isEmpty, glyph)
        }

        let samples: [CGFloat] = [8, 14, 16, 18, 20, 22, 24, 28, 32, 44]
        let mapped = (7...65).map { PsycheIconMetrics.side(CGFloat($0)) }
        precondition(mapped.sorted() == mapped && samples.map(PsycheIconMetrics.side) == samples)
        precondition(PsycheIconMetrics.defaultSide(for: "chevron.right") == PsycheIconMetrics.compact)
        precondition(PsycheIconMetrics.defaultSide(for: "gearshape") == PsycheIconMetrics.action)
        precondition(PsycheIconMetrics.side(12) == PsycheIconMetrics.badge)
        precondition(PsycheIconMetrics.side(25) == PsycheIconMetrics.prominent)
        print("Verified \(PsycheIcon.allCases.count) icons, \(mapping.count) lookup keys and \(glyphs.count) Keyline assets.")
    }
}
