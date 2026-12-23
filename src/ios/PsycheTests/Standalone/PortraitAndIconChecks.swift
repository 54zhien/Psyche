import JavaScriptCore
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main
enum PortraitAndIconChecks {
    static func main() {
        let context = JSContext()!
        context.evaluateScript(BloubFlatCore.script)
        let flat = context.objectForKeyedSubscript("PsycheFlat")!
        let catalog = flat.objectForKeyedSubscript("catalog")!
        precondition(catalog.objectForKeyedSubscript("shapes").toArray() as? [String] == BotAvatarShape.allCases.map(\.rawValue))
        precondition(catalog.objectForKeyedSubscript("expressions").toArray() as? [String] == BotAvatarExpression.allCases.map(\.rawValue))
        let create = flat.objectForKeyedSubscript("create")!
        let avatar = create.call(withArguments: ["capsule", "curious", "idle"])!
        let states = catalog.objectForKeyedSubscript("states").toArray() as! [String]
        precondition(states.count == 15)
        for (i, state) in states.enumerated() {
            for time in [0.0, 0.18, 1.0] {
                let args: [Any] = [3 * Double(i) + time, "capsule", "curious", state]
                let value = avatar.call(withArguments: args)!.toString()!
                let frame = try! JSONSerialization.jsonObject(with: Data(value.utf8)) as! [String: Any]
                precondition((frame["body"] as! [Double]).count == 386)
                if i == 0 { precondition((frame["eyes"] as! [Any]).count == 2) }
            }
        }
        precondition(context.exception == nil)
        let sizes: [CGFloat] = [8, 12, 16, 20, 24, 32, 40, 48, 56, 64]
        let mapped = (7...65).map { PsycheIconMetrics.side(CGFloat($0)) }
        precondition(mapped.sorted() == mapped && Set(mapped) == Set(sizes))
        precondition(sizes.map(PsycheIconMetrics.side) == sizes)
        print("Bloub Flat playback, catalog and icon sizing passed.")
    }
}
