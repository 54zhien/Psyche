// xcrun swiftc src/ios/Views/Chat/Markdown/IntelligentUI/PsycheUICard.swift \
//   src/ios/Views/Chat/Markdown/IntelligentUI/PsycheUIParser.swift \
//   src/ios/Views/Chat/Markdown/IntelligentUI/PsycheUIState.swift \
//   src/ios/PsycheTests/Standalone/IntelligentUIChecks.swift -o /tmp/intelligent-ui-checks
// /tmp/intelligent-ui-checks
import Foundation

@main
struct IntelligentUIChecks {
    @MainActor
    static func main() throws {
        func json(_ object: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
        }
        func card(_ kind: String, items: [[String: Any]] = [["label": "One"]],
                  extra: [String: Any] = [:]) throws -> String {
            var object: [String: Any] = ["v": 1, "kind": kind, "title": "Example", "items": items]
            for (key, value) in extra { object[key] = value }
            return try json(object)
        }
        let fence = String(repeating: "\u{60}", count: 3)
        func block(_ content: String) -> String { fence + "psyche-ui\n" + content + "\n" + fence }
        func cardCount(_ parts: [PsycheUIParser.Part]) -> Int {
            parts.filter { if case .card = $0 { return true }; return false }.count
        }
        let chart = try card("chart", items: [["label": "A", "value": 2], ["label": "B", "value": -3]])
        let comparison = try card("comparison", items: [["label": "A", "detail": "First"], ["label": "B"]])
        let checklist = try card("checklist", items: [["label": "Read"], ["label": "Write"]])
        let knowledge = try card("knowledge", items: [["label": "Step", "detail": "Explanation"]],
                                 extra: ["quiz": ["question": "Which?", "choices": ["A", "B"],
                                                  "answer": 1, "explanation": "Because"]])
        func calculator(_ operation: String, count: Int = 2) throws -> String {
            let parameters: [[String: Any]] = (0..<count).map { index in
                ["label": "P\(index)", "min": 0, "max": 10, "step": 1, "initial": 2]
            }
            return try json(["v": 1, "kind": "calculator", "title": "Calculate",
                             "operation": operation, "parameters": parameters])
        }
        let calculatorJSON = try calculator("product")
        for (source, kind) in [(chart, PsycheUICard.Kind.chart), (comparison, .comparison),
                               (checklist, .checklist), (knowledge, .knowledge), (calculatorJSON, .calculator)] {
            let parsed = PsycheUICard.parse(source)
            precondition(parsed?.kind == kind)
            precondition(cardCount(PsycheUIParser.parts(block(source))) == 1)
        }
        precondition(PsycheUICard.parse(knowledge)?.quiz?.answer == 1)

        let mixed = "Before\n\n" + block(chart) + "\n\nBetween\n\n" + block(checklist) + "\n\nAfter"
        let parts = PsycheUIParser.parts(mixed)
        precondition(cardCount(parts) == 2 && parts.count == 5)
        precondition(PsycheUIParser.cardCount(parts.prefix(1)) == 0)
        precondition(PsycheUIParser.cardCount(parts.prefix(3)) == 1)
        let firstSegment = PsycheUIParser.parts("Before\n\n" + block(chart))
        precondition(PsycheUIParser.cardCount(firstSegment) == PsycheUIParser.cardCount(parts.prefix(3)))
        if case .markdown(let before) = parts[0] { precondition(before.contains("Before")) }
        else { preconditionFailure("Missing leading Markdown") }
        if case .markdown(let after) = parts[4] { precondition(after.contains("After")) }
        else { preconditionFailure("Missing trailing Markdown") }
        precondition(!PsycheUIParser.needsInteractiveLayout(block(chart), enabled: false))
        precondition(!PsycheUIParser.needsInteractiveLayout("- [ ] A\n- [ ] B", enabled: false))
        precondition(!PsycheUIParser.needsInteractiveLayout(block("bad json"), enabled: true))
        precondition(PsycheUIParser.needsInteractiveLayout(block(chart), enabled: true))
        precondition(PsycheUIParser.needsInteractiveLayout("- [ ] A\n- [ ] B", enabled: true))
        let unfinished = "Before\n" + fence + "psyche-ui\n" + String(chart.prefix(15))
        let streaming = PsycheUIParser.parts(unfinished, streaming: true)
        precondition(streaming.count == 2 && streaming.last == .pending)
        precondition(PsycheUIParser.parts(unfinished) == [.markdown(unfinished)])
        precondition(cardCount(PsycheUIParser.parts(block(chart), streaming: true)) == 1)
        let ordinary = fence + "json\n" + chart + "\n" + fence
        let nested = fence + fence + "markdown\n" + block(chart) + "\n" + fence + fence
        let indented = "    " + fence + "psyche-ui\n    " + chart + "\n    " + fence
        for text in [ordinary, nested, indented, "Inline psyche-ui text"] {
            precondition(PsycheUIParser.parts(text) == [.markdown(text)])
        }
        let invalid = block(#"{"v":9,"kind":"checklist","title":"X","items":[{"label":"A"}]}"#)
        precondition(PsycheUIParser.parts(invalid) == [.markdown(invalid)])
        precondition(cardCount(PsycheUIParser.parts(invalid + "\n" + block(chart))) == 1)
        let many = Array(repeating: block(chart), count: 4).joined(separator: "\n")
        precondition(cardCount(PsycheUIParser.parts(many)) == 3)
        let huge = String(repeating: "x", count: 128 * 1024 + 1) + block(chart)
        precondition(PsycheUIParser.parts(huge) == [.markdown(huge)])

        let badCards = [
            try card("unknown"),
            try card("chart"),
            try card("comparison"),
            try card("checklist", items: []),
            try card("checklist", items: Array(repeating: ["label": "X"], count: 13)),
            try card("checklist", items: [["label": String(repeating: "x", count: 97)]]),
            try card("checklist", items: [["label": "A", "detail": String(repeating: "x", count: 1501)]]),
            try card("checklist", extra: ["title": String(repeating: "x", count: 97)]),
            try card("checklist", extra: ["unit": String(repeating: "x", count: 19)]),
            try card("chart", items: [["label": "A", "value": 1_000_000_000_001.0]]),
            try card("checklist", extra: ["quiz": ["question": "Q", "choices": ["A", "B"], "answer": 0]]),
            try card("knowledge", extra: ["quiz": ["question": "Q", "choices": ["A", "B"], "answer": 2]]),
            try card("checklist", extra: ["operation": "sum"]),
            try calculator("difference", count: 1),
            try calculator("sum", count: 7),
            try json(["v": 1, "kind": "calculator", "title": "X", "operation": "sum",
                      "parameters": [["label": "X", "min": 0, "max": 10, "step": 0, "initial": 2]]]),
            try json(["v": 1, "kind": "calculator", "title": "X", "operation": "sum",
                      "parameters": [["label": "X", "min": 0, "max": 10, "step": 1, "initial": 11]]]),
            try json(["v": 1, "kind": "calculator", "title": "X", "operation": "sum",
                      "parameters": [["label": "X", "min": 0, "max": 10, "step": 3, "initial": 2]]]),
            String(repeating: " ", count: 16_385) + chart
        ]
        for source in badCards { precondition(PsycheUICard.parse(source) == nil) }
        let sum = PsycheUICard.parse(try calculator("sum"))!
        let product = PsycheUICard.parse(calculatorJSON)!
        let difference = PsycheUICard.parse(try calculator("difference"))!
        let ratio = PsycheUICard.parse(try calculator("ratio"))!
        precondition(sum.result(for: []) == 4 && sum.result(for: [3, 4]) == 7)
        precondition(product.result(for: [3, 4]) == 12)
        precondition(difference.result(for: [3, 4]) == -1)
        precondition(ratio.result(for: [8, 2]) == 4 && ratio.result(for: [8, 0]) == nil)
        precondition(sum.result(for: [11, 2]) == nil && sum.result(for: [1]) == nil)
        precondition(sum.result(for: [.nan, 2]) == nil && PsycheUICard.parse(chart)!.result(for: []) == nil)

        let plainList = "Plan\n- [ ] Read\n- [ ] Write"
        precondition(PsycheUIParser.parts(plainList) == [.markdown(plainList)])
        precondition(PsycheUIParser.checklist(plainList, title: "Plan")?.items.map(\.label) == ["Read", "Write"])
        precondition(PsycheUIParser.checklist("- [ ] One", title: "Plan") == nil)
        precondition(PsycheUIParser.checklist("- [ ] A\n- [x] B", title: "Plan") == nil)
        precondition(PsycheUIParser.checklist("- [ ] A\n\n- [ ] B", title: "Plan") == nil)
        precondition(PsycheUIParser.checklist(ordinary + "\n" + plainList, title: "Plan") == nil)

        precondition(PsycheUIOptions.attended(composer: true, room: false, active: false, silent: false))
        precondition(PsycheUIOptions.attended(composer: false, room: true, active: false, silent: true))
        precondition(!PsycheUIOptions.attended(composer: false, room: false, active: true, silent: false))
        precondition(!PsycheUIOptions.attended(composer: nil, room: false, active: true, silent: true))
        precondition(PsycheUIOptions.attended(composer: nil, room: false, active: true, silent: false))
        let instruction = PsycheUIOptions.instruction(enabled: true, helper: false, source: nil, automated: false)
        precondition(instruction.contains("psyche-ui") && instruction.contains("calculator"))
        precondition(PsycheUIOptions.instruction(enabled: false, helper: false, source: nil, automated: false).isEmpty)
        precondition(PsycheUIOptions.instruction(enabled: true, helper: true, source: nil, automated: false).isEmpty)
        precondition(PsycheUIOptions.instruction(enabled: true, helper: false, source: "scheduled", automated: false).isEmpty)
        precondition(PsycheUIOptions.instruction(enabled: true, helper: false, source: nil, automated: true).isEmpty)

        let suite = "Psyche.IntelligentUIChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = PsycheUIStateStore.identity(scope: "session:1", index: 0, payload: checklist)
        let otherScope = PsycheUIStateStore.identity(scope: "session:2", index: 0, payload: checklist)
        let otherPayload = PsycheUIStateStore.identity(scope: "session:1", index: 0, payload: chart)
        let otherIndex = PsycheUIStateStore.identity(scope: "session:1", index: 1, payload: checklist)
        precondition(Set([key, otherScope, otherPayload, otherIndex]).count == 4)
        let parsedList = PsycheUICard.parse(checklist)!
        var state = PsycheUIState()
        state.checked = [0, 99]
        state.expanded = [1, -1]
        state.selection = 88
        state.answer = 9
        state.mode = 99
        state.values = [123]
        let safe = state.validated(for: parsedList)
        precondition(safe.checked == [0] && safe.expanded == [1] && safe.selection == nil && safe.answer == nil)
        precondition(safe.mode == 0 && safe.values.isEmpty)
        let store = PsycheUIStateStore(defaults: defaults, limit: 2)
        store.update(state, for: key)
        store.flush()
        let reopened = PsycheUIStateStore(defaults: defaults, limit: 2)
        precondition(reopened.value(for: key, card: parsedList) == safe)
        precondition(reopened.value(for: otherScope, card: parsedList) == PsycheUIState())
        var marked = PsycheUIState()
        marked.checked = [1]
        reopened.update(marked, for: otherScope)
        reopened.update(marked, for: otherIndex)
        reopened.flush()
        let evicted = PsycheUIStateStore(defaults: defaults, limit: 2)
        precondition(evicted.value(for: key, card: parsedList) == PsycheUIState())
        precondition(evicted.value(for: otherIndex, card: parsedList).checked == [1])
        evicted.update(PsycheUIState(), for: otherScope)
        evicted.update(PsycheUIState(), for: otherIndex)
        evicted.flush()
        let cleared = PsycheUIStateStore(defaults: defaults, limit: 2)
        precondition(cleared.value(for: otherIndex, card: parsedList) == PsycheUIState())
        print("Intelligent UI checks passed.")
    }
}
