import Charts
import SwiftUI
import UIKit

/// Native, local interactions for validated cards. Model-provided strings are
/// always displayed as text. A card never sends a message or executes code.
struct PsycheUICardView: View {
    let card: PsycheUICard
    @Binding var state: PsycheUIState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var copiedItem: Int?

    private var prefix: String { "psyche-ui-\(card.kind.rawValue)" }

    private var symbol: String {
        switch card.kind {
        case .comparison: "rectangle.split.3x1"
        case .chart: "chart.bar.xaxis"
        case .checklist: "checklist"
        case .calculator: "slider.horizontal.3"
        case .knowledge: "book"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            switch card.kind {
            case .comparison: comparison
            case .chart: chart
            case .checklist: checklist
            case .calculator: calculator
            case .knowledge: knowledge
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(Color(uiColor: .separator).opacity(0.25), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .task(id: copiedItem) {
            guard copiedItem != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copiedItem = nil
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(Color.accentColor)
                .frame(width: 30, height: 30)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            Text(verbatim: card.title)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Button {
                state = .init()
                copiedItem = nil
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.subheadline.weight(.semibold))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text("Reset card"))
            .accessibilityIdentifier("\(prefix)-reset")
        }
    }

    private func number(_ value: Double) -> String {
        if value != 0 && (abs(value) < 0.0001 || abs(value) > 1e12) {
            return value.formatted(.number.notation(.scientific).precision(.significantDigits(1...6)))
        }
        return value.formatted(.number.precision(.fractionLength(0...8)))
    }

    private func quantity(_ value: Double, unit: String) -> String {
        unit.isEmpty ? number(value) : number(value) + " " + unit
    }

    private func separator() -> some View {
        Rectangle()
            .fill(Color(uiColor: .separator).opacity(0.42))
            .frame(height: 1 / UIScreen.main.scale)
            .accessibilityHidden(true)
    }

    // Comparison mode 0, 1, 2 sorts by original order, ascending, descending.
    // Modes 3, 4, 5 apply the same ordering to rows that have a value.
    private var comparisonSort: Int {
        switch state.mode {
        case 1, 4: 1
        case 2, 5: 2
        default: 0
        }
    }

    private var comparisonFiltered: Bool { (3...5).contains(state.mode) }

    private func changeComparison(sort: Int, filtered: Bool) {
        state.mode = sort + (filtered ? 3 : 0)
    }

    private var comparisonIndices: [Int] {
        let indices = card.items.indices.filter { !comparisonFiltered || card.items[$0].value != nil }
        guard comparisonSort != 0 else { return Array(indices) }
        return indices.sorted { a, b in
            switch (card.items[a].value, card.items[b].value) {
            case let (x?, y?) where x != y:
                return comparisonSort == 1 ? x < y : x > y
            case (_?, nil): return true
            case (nil, _?): return false
            default: return a < b
            }
        }
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    comparisonSortMenu
                    Spacer(minLength: 8)
                    comparisonFilter
                }
                VStack(alignment: .leading, spacing: 8) {
                    comparisonSortMenu
                    comparisonFilter
                }
            }
            separator()
            ForEach(comparisonIndices, id: \.self) { index in
                let item = card.items[index]
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        toggleExpanded(index)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: item.label)
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let value = item.value {
                                Text(verbatim: quantity(value, unit: card.unit))
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Image(systemName: state.expanded.contains(index) ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("\(prefix)-item-\(index)")
                    .accessibilityValue(state.expanded.contains(index) ? Text("Expanded") : Text("Collapsed"))
                    if state.expanded.contains(index) {
                        if !item.detail.isEmpty {
                            Text(verbatim: item.detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button {
                            let prompt = String(localized: "Please expand on the answer from %@.")
                            UIPasteboard.general.string = String(format: prompt, item.label)
                            copiedItem = index
                        } label: {
                            Label {
                                if copiedItem == index { Text("Copied") }
                                else { Text("Copy follow-up") }
                            } icon: {
                                Image(systemName: copiedItem == index ? "checkmark" : "doc.on.doc")
                            }
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("\(prefix)-copy-\(index)")
                    }
                }
                if index != comparisonIndices.last { separator() }
            }
            if comparisonIndices.isEmpty {
                Text("No items with values")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var comparisonSortMenu: some View {
        Menu {
            Button("Original order") { changeComparison(sort: 0, filtered: comparisonFiltered) }
            Button("Lowest first") { changeComparison(sort: 1, filtered: comparisonFiltered) }
            Button("Highest first") { changeComparison(sort: 2, filtered: comparisonFiltered) }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
                .font(.subheadline.weight(.medium))
        }
        .accessibilityIdentifier("\(prefix)-sort")
    }

    private var comparisonFilter: some View {
        Toggle("Values only", isOn: Binding(
            get: { comparisonFiltered },
            set: { changeComparison(sort: comparisonSort, filtered: $0) }
        ))
        .font(.subheadline)
        .toggleStyle(.switch)
        .fixedSize()
        .accessibilityIdentifier("\(prefix)-filter")
    }

    private func toggleExpanded(_ index: Int) {
        if state.expanded.contains(index) { state.expanded.remove(index) }
        else { state.expanded.insert(index) }
    }

    private var chartSelection: Binding<Int?> {
        Binding(get: { state.selection }, set: { index in
            if let index, card.items.indices.contains(index) { state.selection = index }
        })
    }

    private var chart: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Chart style", selection: Binding(
                get: { state.mode == 1 ? 1 : 0 },
                set: { state.mode = $0 }
            )) {
                Text("Bars").tag(0)
                Text("Line").tag(1)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("\(prefix)-style")
            Chart {
                RuleMark(y: .value("Zero", 0.0))
                    .foregroundStyle(Color.secondary.opacity(0.45))
                ForEach(Array(card.items.enumerated()), id: \.offset) { index, item in
                    if let value = item.value {
                        if state.mode == 1 {
                            LineMark(x: .value("Item", index), y: .value("Value", value))
                                .foregroundStyle(Color.accentColor)
                            PointMark(x: .value("Item", index), y: .value("Value", value))
                                .foregroundStyle(Color.accentColor)
                                .symbolSize(state.selection == index ? 85 : 38)
                        } else {
                            BarMark(x: .value("Item", index), y: .value("Value", value))
                                .foregroundStyle(Color.accentColor.opacity(state.selection == nil || state.selection == index ? 1 : 0.48))
                                .cornerRadius(3)
                        }
                    }
                }
                if let selected = state.selection, card.items.indices.contains(selected) {
                    RuleMark(x: .value("Selected item", selected))
                        .foregroundStyle(Color.secondary.opacity(0.5))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            .chartXAxis {
                AxisMarks(values: Array(stride(from: 0, to: card.items.count, by: max(1, (card.items.count + 4) / 5)))) { mark in
                    AxisValueLabel {
                        if let i = mark.as(Int.self), card.items.indices.contains(i) {
                            Text(verbatim: String(card.items[i].label.prefix(9))).lineLimit(1)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let y = value.as(Double.self) { Text(verbatim: number(y)) }
                    }
                }
            }
            .modifier(PsycheUIChartSelection(selection: chartSelection))
            .frame(height: 180)
            // The controls below provide the same values and selection to VoiceOver.
            .accessibilityHidden(true)
            if let selected = state.selection, card.items.indices.contains(selected),
               let value = card.items[selected].value {
                Text(verbatim: card.items[selected].label + " · " + quantity(value, unit: card.unit))
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("\(prefix)-selected")
            }
            ForEach(card.items.indices, id: \.self) { index in
                let item = card.items[index]
                Button {
                    state.selection = index
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: item.label).frame(maxWidth: .infinity, alignment: .leading)
                        if let value = item.value {
                            Text(verbatim: quantity(value, unit: card.unit)).monospacedDigit()
                        }
                        if state.selection == index {
                            Image(systemName: "checkmark").font(.caption).accessibilityHidden(true)
                        }
                    }
                    .font(.subheadline)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(state.selection == index ? .isSelected : [])
                .accessibilityIdentifier("\(prefix)-item-\(index)")
            }
        }
    }

    private var checklist: some View {
        VStack(alignment: .leading, spacing: 12) {
            let count = card.items.indices.filter { state.checked.contains($0) }.count
            ProgressView(value: Double(count), total: Double(max(1, card.items.count)))
                .accessibilityLabel(Text("Checklist progress"))
            Text("\(count) of \(card.items.count) completed")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(card.items.indices, id: \.self) { index in
                let item = card.items[index]
                Button {
                    if state.checked.contains(index) { state.checked.remove(index) }
                    else { state.checked.insert(index) }
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: state.checked.contains(index) ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(state.checked.contains(index) ? Color.accentColor : Color.secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: item.label).font(.subheadline.weight(.medium))
                            if !item.detail.isEmpty {
                                Text(verbatim: item.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(state.checked.contains(index) ? .isSelected : [])
                .accessibilityValue(state.checked.contains(index) ? Text("Completed") : Text("Not completed"))
                .accessibilityIdentifier("\(prefix)-item-\(index)")
            }
        }
    }

    private var parameterValues: [Double] {
        state.values.count == card.parameters.count ? state.values : card.parameters.map(\.initial)
    }

    private func setParameter(_ index: Int, to value: Double) {
        guard card.parameters.indices.contains(index), value.isFinite else { return }
        let parameter = card.parameters[index]
        let clamped = min(parameter.max, max(parameter.min, value))
        var values = parameterValues
        values[index] = clamped
        state.values = values
    }

    private func parameterBinding(_ index: Int) -> Binding<Double> {
        Binding(get: {
            let values = parameterValues
            return values.indices.contains(index) ? values[index] : card.parameters[index].initial
        }, set: { setParameter(index, to: $0) })
    }

    private var expression: String {
        let symbol: String
        switch card.operation {
        case .sum: symbol = " + "
        case .product: symbol = " × "
        case .difference: symbol = " − "
        case .ratio: symbol = " ÷ "
        }
        return parameterValues.map { $0 < 0 ? "(" + number($0) + ")" : number($0) }.joined(separator: symbol)
    }

    private var calculator: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(card.parameters.indices, id: \.self) { index in
                let parameter = card.parameters[index]
                let value = parameterValues[index]
                VStack(alignment: .leading, spacing: 8) {
                    if dynamicTypeSize.isAccessibilitySize {
                        Text(verbatim: parameter.label).font(.subheadline.weight(.medium))
                        Text(verbatim: quantity(value, unit: parameter.unit)).font(.subheadline.monospacedDigit())
                    } else {
                        HStack(alignment: .firstTextBaseline) {
                            Text(verbatim: parameter.label).font(.subheadline.weight(.medium))
                            Spacer(minLength: 8)
                            Text(verbatim: quantity(value, unit: parameter.unit))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    if parameter.max > parameter.min && parameter.step > 0 {
                        HStack(spacing: 8) {
                            stepButton(index, amount: -parameter.step, symbol: "minus", enabled: value > parameter.min)
                            Slider(value: parameterBinding(index), in: parameter.min...parameter.max, step: parameter.step)
                                .accessibilityLabel(Text(verbatim: parameter.label))
                                .accessibilityValue(Text(verbatim: quantity(value, unit: parameter.unit)))
                                .accessibilityIdentifier("\(prefix)-slider-\(index)")
                            stepButton(index, amount: parameter.step, symbol: "plus", enabled: value < parameter.max)
                        }
                    }
                }
            }
            separator()
            VStack(alignment: .leading, spacing: 4) {
                Text("Result").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: expression).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let result = card.result(for: parameterValues), result.isFinite {
                    Text(verbatim: quantity(result, unit: card.unit))
                        .font(.title2.weight(.semibold).monospacedDigit())
                        .accessibilityIdentifier("\(prefix)-result")
                } else {
                    Text("Result unavailable").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func stepButton(_ index: Int, amount: Double, symbol: String, enabled: Bool) -> some View {
        Button {
            setParameter(index, to: parameterValues[index] + amount)
        } label: {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .frame(width: 34, height: 34)
                .background(Color.accentColor.opacity(0.1), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(amount > 0 ? Text("Increase") : Text("Decrease"))
        .accessibilityHint(Text(verbatim: card.parameters[index].label))
        .accessibilityIdentifier("\(prefix)-\(symbol)-\(index)")
    }

    private var knowledge: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(card.items.indices, id: \.self) { index in
                let item = card.items[index]
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        toggleExpanded(index)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: String(index + 1))
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Color.accentColor)
                            Text(verbatim: item.label)
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: state.expanded.contains(index) ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(state.expanded.contains(index) ? Text("Expanded") : Text("Collapsed"))
                    .accessibilityIdentifier("\(prefix)-step-\(index)")
                    if state.expanded.contains(index), !item.detail.isEmpty {
                        Text(verbatim: item.detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if index != card.items.indices.last { separator() }
            }
            if let quiz = card.quiz {
                separator()
                Text("Quick quiz").font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: quiz.question).font(.subheadline)
                ForEach(quiz.choices.indices, id: \.self) { index in
                    Button {
                        state.answer = index
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: state.answer == index ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(state.answer == index ? Color.accentColor : Color.secondary)
                                .accessibilityHidden(true)
                            Text(verbatim: quiz.choices[index])
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.subheadline)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(state.answer == index ? .isSelected : [])
                    .accessibilityIdentifier("\(prefix)-answer-\(index)")
                }
                if let answer = state.answer, quiz.choices.indices.contains(answer) {
                    Label {
                        if answer == quiz.answer { Text("Correct") }
                        else { Text("Try again") }
                    } icon: {
                        Image(systemName: answer == quiz.answer ? "checkmark.circle" : "arrow.counterclockwise")
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(answer == quiz.answer ? Color.accentColor : Color.secondary)
                    if answer == quiz.answer, !quiz.explanation.isEmpty {
                        Text(verbatim: quiz.explanation)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}


/// The app supports iOS 16. Keep tap-to-inspect there and use native chart
/// selection on later releases. The labeled rows work with VoiceOver on both.
private struct PsycheUIChartSelection: ViewModifier {
    @Binding var selection: Int?

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.chartXSelection(value: $selection)
        } else {
            content.chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle()
                        .fill(.clear)
                        .contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { event in
                            let frame = geometry[proxy.plotAreaFrame]
                            guard frame.contains(event.location) else { return }
                            selection = proxy.value(atX: event.location.x - frame.minX, as: Int.self)
                        })
                }
            }
        }
    }
}
