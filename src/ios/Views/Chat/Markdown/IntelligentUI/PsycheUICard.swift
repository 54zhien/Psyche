import Foundation

/// A data-only protocol. Provider APIs, stored messages and tool definitions remain unchanged.
enum PsycheUIOptions {
    static let key = "psyche.intelligentUI.enabled.v1"

    /// The first send can reach the agent loop before SwiftUI publishes the
    /// new active session. Prefer the origin of this turn when it is known.
    static func attended(composer: Bool?, room: Bool, active: Bool, silent: Bool) -> Bool {
        if room { return true }
        return composer ?? (active && !silent)
    }

    static func instruction(enabled: Bool, helper: Bool, source: String?, automated: Bool) -> String {
        guard enabled, !helper, !automated, source != "scheduled" else { return "" }
        return #"""

        Interactive replies (optional). Answer in ordinary Markdown first, with enough detail for a text-only client. When a visual aid is useful, append one fenced code block tagged psyche-ui, containing one JSON object. Omit the block for casual conversation, tool calls, exact-output tasks, or if unsure. Never call a tool to render a card. Use the reader's language and only grounded data.
        ```psyche-ui
        {"v":1,"kind":"chart","title":"Hours","unit":"h","items":[{"label":"Mon","value":2},{"label":"Tue","value":3}]}
        ```
        Kinds: chart (numeric value per item), comparison (2+ options with label, detail, optional numeric value and shared unit), checklist (action labels), knowledge (step labels and detail, optional quiz {"question":"...","choices":["A","B"],"answer":0,"explanation":"..."} with zero-based answer). For calculator replace items with "operation":"product","parameters":[{"label":"Days","min":1,"max":30,"step":1,"initial":3},{"label":"Daily","min":0,"max":500,"step":5,"initial":50}]. Operations: sum, product, difference (a-b), ratio (a/b). Up to 12 items or 6 parameters. Plain text fields only, no code or actions. Do not include secrets.
        """#
    }
}

enum PsycheUIOperation: String, Codable, Sendable {
    case sum, product, difference, ratio
}

struct PsycheUIItem: Codable, Equatable, Sendable {
    let label: String
    let detail: String
    let value: Double?

    init(label: String, detail: String = "", value: Double? = nil) {
        self.label = label
        self.detail = detail
        self.value = value
    }

    enum CodingKeys: String, CodingKey { case label, detail, value }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        label = try fields.decode(String.self, forKey: .label)
        detail = try fields.decodeIfPresent(String.self, forKey: .detail) ?? ""
        value = try fields.decodeIfPresent(Double.self, forKey: .value)
    }
}

struct PsycheUIParameter: Codable, Equatable, Sendable {
    let label: String
    let min: Double
    let max: Double
    let step: Double
    let initial: Double
    let unit: String

    enum CodingKeys: String, CodingKey { case label, min, max, step, initial, unit }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        label = try fields.decode(String.self, forKey: .label)
        min = try fields.decode(Double.self, forKey: .min)
        max = try fields.decode(Double.self, forKey: .max)
        step = try fields.decode(Double.self, forKey: .step)
        initial = try fields.decode(Double.self, forKey: .initial)
        unit = try fields.decodeIfPresent(String.self, forKey: .unit) ?? ""
    }

    var valid: Bool {
        guard PsycheUICard.validLabel(label), unit.count <= 18,
              min.isFinite, max.isFinite, initial.isFinite, step.isFinite,
              min >= -1e12, max <= 1e12, min < max, (min...max).contains(initial),
              step >= 1e-8, step <= max - min, min + step > min, max - step < max
        else { return false }
        let ticks = (max - min) / step
        return ticks <= 10_000 && abs(ticks - ticks.rounded()) < 0.000001
    }
}

struct PsycheUIQuiz: Codable, Equatable, Sendable {
    let question: String
    let choices: [String]
    let answer: Int
    let explanation: String
}

struct PsycheUICard: Equatable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case comparison, chart, checklist, calculator, knowledge
    }

    let kind: Kind
    let title: String
    let unit: String
    let items: [PsycheUIItem]
    let parameters: [PsycheUIParameter]
    let operation: PsycheUIOperation
    let quiz: PsycheUIQuiz?

    fileprivate static func validLabel(_ value: String, limit: Int = 96) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.count <= limit
    }

    private struct WireCard: Decodable {
        let v: Int
        let kind: Kind
        let title: String
        let unit: String?
        let items: [PsycheUIItem]?
        let operation: PsycheUIOperation?
        let parameters: [PsycheUIParameter]?
        struct WireQuiz: Decodable {
            let question: String
            let choices: [String]
            let answer: Int
            let explanation: String?
        }
        let quiz: WireQuiz?
    }

    static func parse(_ json: String) -> Self? {
        guard json.utf8.count <= 16_384,
              let wire = try? JSONDecoder().decode(WireCard.self, from: Data(json.utf8)),
              wire.v == 1, validLabel(wire.title), (wire.unit ?? "").count <= 18 else { return nil }
        let items = wire.items ?? []
        let parameters = wire.parameters ?? []
        let operation = wire.operation ?? .sum
        guard items.count <= 12, items.allSatisfy({ item in
            validLabel(item.label) && item.detail.count <= 1_500
                && (item.value.map { $0.isFinite && abs($0) <= 1e12 } ?? true)
        }) else { return nil }

        if wire.kind == .calculator {
            guard items.isEmpty, wire.operation != nil, (1...6).contains(parameters.count),
                  parameters.allSatisfy(\.valid) else { return nil }
            if (operation == .difference || operation == .ratio) && parameters.count != 2 { return nil }
        } else {
            guard parameters.isEmpty, wire.operation == nil, !items.isEmpty else { return nil }
            if wire.kind == .chart && !items.allSatisfy({ $0.value != nil }) { return nil }
            if wire.kind == .comparison && items.count < 2 { return nil }
        }
        var quiz: PsycheUIQuiz?
        if let q = wire.quiz {
            guard wire.kind == .knowledge, validLabel(q.question, limit: 360),
                  (2...6).contains(q.choices.count), q.choices.indices.contains(q.answer),
                  q.choices.allSatisfy({ validLabel($0, limit: 240) }),
                  (q.explanation ?? "").count <= 1_000 else { return nil }
            quiz = PsycheUIQuiz(question: q.question, choices: q.choices, answer: q.answer,
                               explanation: q.explanation ?? "")
        }
        return Self(kind: wire.kind, title: wire.title, unit: wire.unit ?? "", items: items,
                    parameters: parameters, operation: operation, quiz: quiz)
    }

    func result(for values: [Double]) -> Double? {
        let numbers = values.isEmpty ? parameters.map(\.initial) : values
        guard kind == .calculator, !numbers.isEmpty, numbers.count == parameters.count,
              zip(parameters, numbers).allSatisfy({ ($0.min...$0.max).contains($1) }) else { return nil }
        let result: Double
        switch operation {
        case .sum: result = numbers.reduce(0, +)
        case .product: result = numbers.reduce(1, *)
        case .difference:
            guard numbers.count == 2 else { return nil }
            result = numbers[0] - numbers[1]
        case .ratio:
            guard numbers.count == 2, numbers[1] != 0 else { return nil }
            result = numbers[0] / numbers[1]
        }
        return result.isFinite ? result : nil
    }
}
