import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
enum PortraitAndIconChecks {
    static func main() {
        let primary = BloubProfile.identity("Psyche")
        precondition(primary == BloubProfile.identity("  ψυχή ") && primary == BloubProfile.identity("普绪克"))
        precondition(BloubProfile.identity("Bot") == BloubProfile.identity(" BOT "))
        let names = ["Psyche", "Apollo", "Artemis", "Athena", "Poseidon"]
        for (i, name) in names.enumerated() {
            let identity = BloubProfile.identity(name)
            precondition(identity.kind.rawValue == i && !BloubPortrait(identity).shapes.isEmpty)
            let contour = BloubProfile.curves(identity.kind)
            precondition(contour.last?.end == contour.first?.start)
            for state in BloubActivity.allCases {
                precondition(state.duration > state.morph && state.morph > 0)
                let eyes = BloubProfile.eyes(identity, state)
                precondition(eyes.count == 2 && eyes[0].maxX < eyes[1].minX)
                precondition(eyes.allSatisfy { $0.minX > 20 && $0.maxX < 80 && $0.minY > 45 && $0.maxY < 62 })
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
