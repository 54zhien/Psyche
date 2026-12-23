import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
enum PortraitAndIconChecks {
    static func main() {
        let profiles = (0..<512).map { BloubProfile.identity("stable-bot-\($0)") }
        let kinds = Set(profiles.map { $0.kind.rawValue })
        guard kinds.count == 14 else {
            print("Expected all 14 upstream contours, got \(kinds.count)")
            exit(1)
        }
        for identity in profiles.prefix(64) {
            precondition(BloubPortrait(identity).shapes.count == 1)
            let contour = BloubProfile.curves(identity.kind)
            precondition(contour.last?.end == contour.first?.start)
            for state in BloubActivity.allCases {
                precondition(state.duration > state.morph && state.morph > 0)
                let eyes = BloubProfile.eyes(identity, state)
                precondition(eyes.count == 2 && eyes[0].maxX < eyes[1].minX)
                precondition(eyes.allSatisfy { $0.minX > 20 && $0.maxX < 80 && $0.minY > 40 && $0.maxY < 63 })
                precondition((eyes[0].height < 3) == (state == .sleep))
                precondition((eyes[1].height < 3) == (state == .sleep || state == .wink))
            }
        }
        let sizes: [CGFloat] = [8, 12, 16, 20, 24, 32, 40, 48, 56, 64]
        let mapped = (7...65).map { PsycheIconMetrics.side(CGFloat($0)) }
        precondition(mapped.sorted() == mapped && Set(mapped) == Set(sizes))
        precondition(sizes.map(PsycheIconMetrics.side) == sizes)
        print("Portrait identities, expression geometry and icon sizing passed.")
    }
}
