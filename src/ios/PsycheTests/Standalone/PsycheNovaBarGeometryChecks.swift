import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
enum PsycheNovaBarGeometryChecks {
    static func main() {
        let bar = PsycheNovaBarGeometry(
            bounds: CGRect(x: 8, y: 800, width: 374, height: 44), rightToLeft: false
        )
        let rtl = PsycheNovaBarGeometry(bounds: bar.bounds, rightToLeft: true)

        assert(bar.drop(at: CGPoint(x: 10, y: 822), pinnedCount: 1, sourceIndex: nil, capacity: 4) == .outside)
        assert(bar.drop(at: CGPoint(x: 195, y: 822), pinnedCount: 4, sourceIndex: nil, capacity: 4) == .full)
        let expandedEdge = CGPoint(x: 100, y: 822)
        assert(bar.drop(at: expandedEdge, pinnedCount: 0, sourceIndex: nil, capacity: 4) == .outside)
        assert(bar.drop(at: expandedEdge, pinnedCount: 0, sourceIndex: nil, capacity: 4, previewing: true)
            == .insertion(0, bar.slot(at: 1, count: 3)))

        for geometry in [bar, rtl] {
            let replace = geometry.slot(at: 2, count: 6)
            let replacementPoint = CGPoint(x: replace.midX, y: replace.midY)
            assert(geometry.drop(at: replacementPoint, pinnedCount: 4, sourceIndex: nil, capacity: 4,
                                 allowsReplacement: true) == .replacement(1, replace))
            let home = geometry.slot(at: 0, count: 6)
            assert(geometry.drop(at: CGPoint(x: home.midX, y: home.midY), pinnedCount: 4,
                                 sourceIndex: nil, capacity: 4, allowsReplacement: true) == .full)
            let firstPocket = geometry.slot(at: 1, count: 5)
            let secondPocket = geometry.slot(at: 2, count: 5)
            let first = CGPoint(x: firstPocket.midX, y: firstPocket.midY)
            let second = CGPoint(x: secondPocket.midX, y: secondPocket.midY)
            assert(geometry.drop(at: first, pinnedCount: 2, sourceIndex: nil, capacity: 4) == .insertion(0, firstPocket))
            assert(geometry.drop(at: second, pinnedCount: 2, sourceIndex: nil, capacity: 4) == .insertion(1, secondPocket))

            let trailing = geometry.slot(at: 4, count: 6)
            let release = CGPoint(x: trailing.midX, y: trailing.midY)
            assert(geometry.drop(at: release, pinnedCount: 4, sourceIndex: 0, capacity: 4)
                == .insertion(3, trailing))
            assert(geometry.nearestSlot(to: release.x, count: 6) == 4)
        }
        assert(rtl.slot(at: 0, count: 6).midX == bar.slot(at: 5, count: 6).midX)
        assert(bar.slot(at: 0, count: 6).minX >= bar.bounds.minX)
        print("Psyche Nova geometry checks passed.")
    }
}
