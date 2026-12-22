//
//  UserAskCardView.swift
//  Psyche
//

import Combine
import SwiftUI
import UIKit

// MARK: - Model helpers

enum UserAskCardModel {
    static func request(_ block: AssistantBlock) -> UserAskRequest? {
        guard let json = block.toolInputArgs, let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if case .success(let r) = UserAskParser.parse(obj) { return r }
        return nil
    }

    struct Result {
        var status: UserAskResultStatus
        var answer: [String]
        var note: String?
    }

    static func results(_ content: String) -> [Result] {
        guard let data = content.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = obj["results"] as? [[String: Any]] else { return [] }
        return arr.compactMap { r in
            guard let s = (r["status"] as? String).flatMap(UserAskResultStatus.parse) else { return nil }
            let answer: [String] = (r["answer"] as? [String]) ?? ((r["answer"] as? String).map { [$0] } ?? [])
            return Result(status: s, answer: answer, note: r["note"] as? String)
        }
    }

    static func questionsSummary(_ block: AssistantBlock) -> String {
        request(block)?.questions.map(\.question).joined(separator: " / ") ?? ""
    }

    /// One-line summary for a resolved question.
    static func summary(_ r: Result, question: UserAskQuestion?) -> String {
        let a = r.answer.joined(separator: ", ")
        switch r.status {
        case .answered: return AppLocalized("Selected: \(a)")
        case .other: return AppLocalized("Answered: \(a)")
        case .delegated: return AppLocalized("Left to Psyche")
        case .approved: return AppLocalized("Allowed once")
        case .denied: return AppLocalized("Cancelled")
        case .timeout: return AppLocalized("Timed out")
        case .dismissed: return AppLocalized("Skipped")
        case .unavailable: return AppLocalized("Could not ask")
        }
    }

    static func isTimeout(_ s: UserAskResultStatus) -> Bool { s == .timeout }
}

// MARK: - Palette

enum UserAskTint {
    static func category(for q: UserAskQuestion?) -> PsycheCategoryTint {
        guard let q, q.type == .confirm else { return .blue }
        return q.risk == .high ? .red : .orange
    }

    static func thumbnailColor(for q: UserAskQuestion?) -> Color {
        Color(uiColor: category(for: q).uiColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)))
    }
}

private struct UserAskSurface: ViewModifier {
    var radius: CGFloat = PsycheRadius.surface
    var background: Color = PsycheColors.bgPrimary

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(background, in: shape)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheMetrics.AgentCard.borderWidth)
                    .allowsHitTesting(false)
            }
    }
}

// MARK: - Typography

// Kept byte-identical with PsycheTests/Standalone/UserAskTypographyTests.swift.
// BEGIN UserAskTypography
/// Every text size on the user_ask card, derived from the chat body size -
/// FontSettings.scaledMessage(bodyReference), the same "message" font the bubbles use (Settings ›
/// Appearance).
struct UserAskTypography: Equatable {
    /// Chat body size at the default scale (ChatMessageViews / markdown).
    static let bodyReference: CGFloat = 16.5
    /// Minimum height of every tappable button on the card.
    static let minTapHeight: CGFloat = 44

    /// The chat body size the card derives from (already scaled).
    let body: CGFloat

    /// Rounded to half points so a scale change cannot produce 16.005-style sizes that re-measure without
    /// visibly changing.
    private func size(_ ratio: CGFloat, floor: CGFloat) -> CGFloat {
        max(floor, (body * ratio * 2).rounded() / 2)
    }
    var question: CGFloat { size(1.0, floor: 13) }
    var optionTitle: CGFloat { size(0.97, floor: 13) }
    var optionDetail: CGFloat { size(0.82, floor: 12) }
    /// Note / cancel-reason rows, impact line, the confirm command.
    var secondary: CGFloat { size(0.88, floor: 12.5) }
    var title: CGFloat { size(0.91, floor: 13) }
    /// Countdown, progress, timeout hint, status lines.
    var meta: CGFloat { size(0.76, floor: 11) }
    /// Header tag and "Recommended" badges.
    var chip: CGFloat { size(0.66, floor: 10) }
    var button: CGFloat { size(0.97, floor: 14) }
    /// Radio / checkbox glyphs.
    var icon: CGFloat { size(1.03, floor: 15) }
    var resolvedTopic: CGFloat { size(0.88, floor: 13) }
    var resolvedDetail: CGFloat { size(0.79, floor: 12) }
    /// The mini preview tile above the composer is a fixed 100x65pt picture, so its text follows the
    /// setting only inside a narrow band that still fits the tile: 7 / 5.5 at the default step.
    var thumbTitle: CGFloat { min(8, size(0.42, floor: 6)) }
    var thumbLine: CGFloat { min(6.5, size(0.34, floor: 5)) }
}
// END UserAskTypography

extension UserAskTypography {
    /// The current chat body size (live: views observe FontSettings).
    @MainActor static var current: UserAskTypography {
        UserAskTypography(body: FontSettings.shared.scaledMessage(bodyReference))
    }
}

// MARK: - Card

// BEGIN UserAskCardPhase
/// Which face a user_ask block shows.
enum UserAskCardPhase: Equatable {
    case pending
    case resolvedLive
    case resolvedStored
    case notAsked
    case waiting

    static func resolve(livePending: Bool, liveTerminal: Bool, hasContent: Bool,
                        requestParses: Bool, callEnded: Bool) -> UserAskCardPhase {
        if livePending { return .pending }
        if liveTerminal { return .resolvedLive }
        if hasContent && requestParses { return .resolvedStored }
        if callEnded && !requestParses { return .notAsked }
        return .waiting
    }

    static func callEnded(_ status: ToolBlockStatus?) -> Bool {
        switch status {
        case .success?, .failed?, .cancelled?: return true
        case .streaming?, .running?, nil: return false
        }
    }
}
// END UserAskCardPhase

// BEGIN UserAskNotSentGrouping
/// A model that sends user_ask with empty or invalid arguments tends to do it several times in a row,
/// each one rejected before it reaches the user.
enum UserAskNotSentRole: Equatable {
    case none
    case lead(count: Int)
    case member(count: Int)

    /// How many calls the run holds (1 for a lone not-sent call).
    var count: Int {
        switch self {
        case .none: return 0
        case .lead(let n), .member(let n): return n
        }
    }
}

enum UserAskNotSentGrouping {
    enum Input: Equatable {
        /// A user_ask call that ended without being asked.
        case notSent
        /// A user_ask that was asked, or is still on its way.
        case asked
        /// Thinking, or text with no content yet: does not break a run.
        case transparent
        /// Anything else: ends a run.
        case other
    }

    static func roles(_ inputs: [Input]) -> [UserAskNotSentRole] {
        var roles = [UserAskNotSentRole](repeating: .none, count: inputs.count)
        var i = 0
        while i < inputs.count {
            guard inputs[i] == .notSent else { i += 1; continue }
            var members = [i]
            var j = i + 1
            scan: while j < inputs.count {
                switch inputs[j] {
                case .notSent: members.append(j)
                case .transparent: break
                case .asked, .other: break scan
                }
                j += 1
            }
            for (k, idx) in members.enumerated() {
                roles[idx] = k == 0 ? .lead(count: members.count) : .member(count: members.count)
            }
            i = j
        }
        return roles
    }
}
// END UserAskNotSentGrouping

/// The run role of each not-sent user_ask block, by block id.
final class UserAskNotSentStore: ObservableObject {
    static let shared = UserAskNotSentStore()
    @Published private(set) var roles: [UUID: UserAskNotSentRole] = [:]

    func role(_ blockId: UUID) -> UserAskNotSentRole { roles[blockId] ?? .none }

    /// Apply new roles for a set of blocks; `.none` clears an entry.
    @discardableResult
    func update(_ updates: [(UUID, UserAskNotSentRole)]) -> Bool {
        var next = roles
        for (id, r) in updates {
            if r == .none { next.removeValue(forKey: id) } else { next[id] = r }
        }
        guard next != roles else { return false }
        roles = next
        return true
    }
}

// BEGIN UserAskRetryRule
/// When a "Question not sent" row offers Retry.
enum UserAskRetryRule {
    enum Item: Equatable {
        /// The first call of a not-sent run, by toolUseId.
        case notSentLead(String)
        /// A user_ask that was asked (or is on its way).
        case asked
        /// A visible user turn.
        case userTurn
    }

    static func retryableLead(_ items: [Item], isProcessing: Bool, retried: Set<String>) -> String? {
        guard !isProcessing else { return nil }
        for item in items.reversed() {
            switch item {
            case .asked, .userTurn: return nil
            case .notSentLead(let id): return retried.contains(id) || id.isEmpty ? nil : id
            }
        }
        return nil
    }
}

/// One tap, one retry: the first claim of an id wins, every later one - a double tap, a tap racing a
/// re-render - is refused.
struct UserAskRetryClaims: Equatable {
    private(set) var ids: [String] = []
    let cap: Int

    init(ids: [String] = [], cap: Int = 300) {
        self.ids = Array(ids.suffix(cap))
        self.cap = cap
    }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    /// True the first time `id` is claimed.
    mutating func claim(_ id: String) -> Bool {
        guard !id.isEmpty, !ids.contains(id) else { return false }
        ids.append(id)
        if ids.count > cap { ids.removeFirst(ids.count - cap) }
        return true
    }

    mutating func release(_ id: String) { ids.removeAll { $0 == id } }
}
// END UserAskRetryRule

/// Which not-sent run offers Retry (per session) and which runs were retried.
final class UserAskRetryStore: ObservableObject {
    static let shared = UserAskRetryStore()
    static let retriedKey = "agent.tools.userAsk.retriedNotSent"

    @Published private(set) var claims: UserAskRetryClaims
    /// sessionId → the lead toolUseId that offers Retry right now.
    @Published private(set) var retryable: [String: String] = [:]
    private var owners: [String: WeakChatVM] = [:]
    /// One `isProcessing` subscription per tracked vm (see track(_:)).
    private var tracking: [ObjectIdentifier: (owner: WeakChatVM, sub: AnyCancellable)] = [:]

    private struct WeakChatVM { weak var vm: AIChatViewModel? }

    /// Refresh `vm`'s Retry offer whenever one of its runs starts or ends.
    @MainActor
    func track(_ vm: AIChatViewModel) {
        let key = ObjectIdentifier(vm)
        if tracking[key]?.owner.vm === vm { return }
        let sub = vm.$isProcessing.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak vm] _ in
                Task { @MainActor in vm?.refreshUserAskRetryable() }
            }
        tracking[key] = (WeakChatVM(vm: vm), sub)
    }

    init(defaults: UserDefaults = .standard) {
        claims = UserAskRetryClaims(ids: defaults.stringArray(forKey: Self.retriedKey) ?? [])
    }

    func isRetried(_ toolUseId: String?) -> Bool { toolUseId.map(claims.contains) ?? false }
    func isRetryable(_ toolUseId: String?) -> Bool {
        guard let toolUseId else { return false }
        return retryable.values.contains(toolUseId)
    }

    func setRetryable(sessionId: String, leadToolUseId: String?, owner: AIChatViewModel) {
        if let id = leadToolUseId { owners[id] = WeakChatVM(vm: owner) }
        guard retryable[sessionId] != leadToolUseId else { return }
        retryable[sessionId] = leadToolUseId
    }

    /// The tap.
    func claim(_ toolUseId: String) -> AIChatViewModel? {
        guard isRetryable(toolUseId), let vm = owners[toolUseId]?.vm else { return nil }
        guard claims.claim(toolUseId) else { return nil }
        retryable = retryable.filter { $0.value != toolUseId }
        UserDefaults.standard.set(claims.ids, forKey: Self.retriedKey)
        return vm
    }

    /// The retry could not start after all (a run began in between).
    func release(_ toolUseId: String) {
        claims.release(toolUseId)
        UserDefaults.standard.set(claims.ids, forKey: Self.retriedKey)
    }
}

extension UserAskNotSentGrouping {
    /// The same "never asked" test as UserAskCardPhase.notAsked: the call has ended and its arguments do
    /// not parse into a request.
    static func input(_ block: AssistantBlock) -> Input {
        switch block.kind {
        case .userAskTool:
            return UserAskCardPhase.callEnded(block.toolStatus) && UserAskCardModel.request(block) == nil
                ? .notSent : .asked
        case .thinking: return .transparent
        case .text: return block.content.isEmpty ? .transparent : .other
        default: return .other
        }
    }

    /// Recompute and store the roles of one message's blocks.
    @discardableResult
    static func annotate(_ blocks: [AssistantBlock]) -> Bool {
        guard blocks.contains(where: { if case .userAskTool = $0.kind { return true }; return false }) else { return false }
        let roles = roles(blocks.map(input))
        return UserAskNotSentStore.shared.update(Array(zip(blocks.map(\.id), roles)))
    }
}

struct UserAskCardView: View {
    @ObservedObject var block: AssistantBlock
    @ObservedObject private var center = UserAskCenter.shared
    @ObservedObject private var notSent = UserAskNotSentStore.shared
    @ObservedObject private var retry = UserAskRetryStore.shared
    @ObservedObject private var fonts = FontSettings.shared
    private var t: UserAskTypography { .current }

    var body: some View {
        let live = center.ask(forToolUseId: block.toolUseId)
        let request = UserAskCardModel.request(block)
        let phase = UserAskCardPhase.resolve(
            livePending: live?.state == .pending,
            liveTerminal: live?.state.isTerminal == true,
            hasContent: !block.content.isEmpty,
            requestParses: request != nil,
            callEnded: UserAskCardPhase.callEnded(block.toolStatus)
        )
        Group {
            switch phase {
            case .pending:
                if let live { UserAskPendingCard(ask: live, blockId: block.id) }
            case .resolvedLive:
                if let live {
                    UserAskResolvedCard(block: block, questions: live.questions,
                                        results: UserAskCardModel.results(live.resultJSON ?? ""),
                                        source: live.source, dismissReason: live.dismissReason)
                }
            case .resolvedStored:
                if let request {
                    UserAskResolvedCard(block: block, questions: request.questions,
                                        results: UserAskCardModel.results(block.content),
                                        source: nil, dismissReason: nil)
                }
            case .notAsked:
                notAskedRow
            case .waiting:
                waitingPlaceholder
            }
        }
        .accessibilityIdentifier("userAskCard")
    }

    /// The call never reached the user (see UserAskCardPhase.notAsked): one grey line, no accent, nothing
    /// that reads as still waiting.
    private var notAskedRow: some View {
        HStack(alignment: .top, spacing: 10) {
            PsycheListIconBadge(systemImage: "exclamationmark.bubble", tint: .neutral)
            VStack(alignment: .leading, spacing: 2) {
                Text(UserAskSummary.notSentTitle(count: notSent.role(block.id).count))
                    .font(.system(size: t.secondary, weight: .medium))
                    .foregroundStyle(PsycheColors.textSecondary)
                    .lineLimit(1)
                if case .failed? = block.toolStatus {
                    Text(AppLocalized("Details missing; the assistant will retry or ask in text"))
                        .font(.system(size: t.meta))
                        .foregroundStyle(PsycheColors.textSecondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            retryAccessory
        }
        .padding(.horizontal, PsycheSpacing.mdPlus)
        .padding(.vertical, PsycheSpacing.md)
        .modifier(UserAskSurface(background: PsycheColors.bgSecondary))
    }

    /// Retry on the session's last not-sent run (UserAskRetryRule), "Retried" once tapped.
    @ViewBuilder
    private var retryAccessory: some View {
        let id = block.toolUseId
        if retry.isRetried(id) {
            Text(AppLocalized("Retried"))
                .font(.system(size: t.meta))
                .foregroundStyle(PsycheColors.textSecondary)
                .lineLimit(1)
        } else if retry.isRetryable(id), let id {
            Button {
                guard let vm = UserAskRetryStore.shared.claim(id) else { return }
                Task { @MainActor in
                    if !(await vm.retryNotSentUserAsk(leadToolUseId: id)) {
                        UserAskRetryStore.shared.release(id)
                    }
                }
            } label: {
                Text(AppLocalized("Retry"))
                    .font(.system(size: t.meta, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .foregroundStyle(PsycheColors.textSecondary)
                    .background(PsycheColors.interactiveSecondaryBg, in: Capsule())
                    .contentShape(Rectangle().inset(by: -10))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityIdentifier("userAskRetry")
        }
    }

    /// No live state yet (e.g. just relaunched, recovery still scanning).
    private var waitingPlaceholder: some View {
        HStack(spacing: 10) {
            PsycheListIconBadge(systemImage: "questionmark.bubble", tint: .blue)
            Text(AppLocalized("Waiting for your answer…"))
                .font(.system(size: t.secondary))
                .foregroundStyle(PsycheColors.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PsycheSpacing.mdPlus)
        .padding(.vertical, PsycheSpacing.md)
        .modifier(UserAskSurface())
    }
}

// MARK: - Pending

// BEGIN UserAskPendingLayoutCache
/// The pending card's measured body height and its "Show more" state, per ask and question, kept
/// OUTSIDE the view.
enum UserAskPendingLayoutCache {
    private static var bodyHeights: [String: CGFloat] = [:]
    private static var expanded: Set<String> = []
    /// A pending ask has a handful of questions; this only bounds a long session's leftovers.
    private static let limit = 256

    static func key(_ requestId: String, _ index: Int) -> String { "\(requestId)#\(index)" }

    static func bodyHeight(_ key: String) -> CGFloat { bodyHeights[key] ?? 0 }
    static func setBodyHeight(_ height: CGFloat, _ key: String) {
        if bodyHeights.count >= limit { bodyHeights.removeAll() }
        bodyHeights[key] = height
    }

    static func isExpanded(_ key: String) -> Bool { expanded.contains(key) }
    static func setExpanded(_ value: Bool, _ key: String) {
        if expanded.count >= limit { expanded.removeAll() }
        if value { expanded.insert(key) } else { expanded.remove(key) }
    }
}
// END UserAskPendingLayoutCache

private struct UserAskPendingCard: View {
    let ask: PendingAsk
    let blockId: UUID
    @ObservedObject private var fonts = FontSettings.shared
    private var t: UserAskTypography { .current }
    @State private var bodyHeight: CGFloat
    @State private var questionExpanded: Bool
    /// Heights of the question laid out with the 3-line limit and without it (hidden probes, see
    /// `questionText`).
    @State private var questionClampedHeight: CGFloat = 0
    @State private var questionFullHeight: CGFloat = 0

    init(ask: PendingAsk, blockId: UUID) {
        self.ask = ask
        self.blockId = blockId
        let key = UserAskPendingLayoutCache.key(ask.requestId, min(ask.currentIndex, ask.questions.count - 1))
        _bodyHeight = State(initialValue: UserAskPendingLayoutCache.bodyHeight(key))
        _questionExpanded = State(initialValue: UserAskPendingLayoutCache.isExpanded(key))
    }

    private var layoutKey: String { UserAskPendingLayoutCache.key(ask.requestId, index) }

    private var index: Int { min(ask.currentIndex, ask.questions.count - 1) }
    private var q: UserAskQuestion { ask.questions[index] }
    private var answer: UserAskAnswer { ask.answers[index] }
    private var tint: Color { UserAskTint.category(for: q).color }
    /// ~50% of the screen for the whole card; header and action bar are outside the scroll area, so the
    /// body gets that minus ~120pt.
    private var bodyCap: CGFloat { max(160, UIScreen.main.bounds.height * 0.5 - 120) }

    var body: some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.smPlus) {
            header
            if ask.questions.count > 1 {
                PsycheProgressBar(progress: Double(index + 1) / Double(ask.questions.count))
                    .accessibilityHidden(true)
            }
            ScrollView(.vertical, showsIndicators: bodyHeight > bodyCap) {
                content
                    .background(GeometryReader { g in
                        Color.clear.preference(key: UserAskBodyHeightKey.self, value: g.size.height)
                    })
            }
            .frame(height: min(max(bodyHeight, 1), bodyCap))
            .onPreferenceChange(UserAskBodyHeightKey.self) { h in
                guard abs(h - bodyHeight) > 0.5 else { return }
                bodyHeight = h
                UserAskPendingLayoutCache.setBodyHeight(h, layoutKey)
                NotificationCenter.default.post(name: .thinkingBlockToggled, object: blockId)
            }
            actionBar
        }
        .padding(PsycheMetrics.AgentCard.padding)
        .modifier(UserAskSurface(radius: PsycheRadius.card))
        .onChange(of: ask.currentIndex) { _ in
            questionExpanded = UserAskPendingLayoutCache.isExpanded(layoutKey)
            NotificationCenter.default.post(name: .thinkingBlockToggled, object: blockId)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                    .fill(PsycheColors.bgListIcon)
                    .frame(width: PsycheMetrics.Sidebar.iconSize, height: PsycheMetrics.Sidebar.iconSize)
                PsycheIconView(systemName: q.type == .confirm ? "exclamationmark.shield.fill" : "questionmark.bubble.fill", size: 13, fallbackWeight: .semibold)
                    .foregroundStyle(tint)
            }
            .accessibilityHidden(true)
            Text(title)
                .font(.system(size: t.title, weight: .semibold))
                .foregroundStyle(PsycheColors.textPrimary)
                .lineLimit(1)
            if let h = q.header, !h.isEmpty {
                Text(h)
                    .font(.system(size: t.chip, weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(PsycheColors.bgSecondary, in: RoundedRectangle(cornerRadius: PsycheRadius.xs))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if ask.questions.count > 1 {
                Text("\(index + 1)/\(ask.questions.count)")
                    .font(.system(size: t.meta, weight: .medium).monospacedDigit())
                    .foregroundStyle(PsycheColors.textSecondary)
            }
            if let expires = ask.expiresAt {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let left = max(0, Int(expires.timeIntervalSince(ctx.date)))
                    PsycheLabel(String(format: "%d:%02d", left / 60, left % 60), systemName: "timer", iconSize: t.meta)
                        .font(.system(size: t.meta, weight: .medium).monospacedDigit())
                        .foregroundStyle(left <= 30 ? Color.orange : PsycheColors.textSecondary)
                        .accessibilityLabel(left <= 30 ? AppLocalized("\(left) seconds left") : AppLocalized("Time left"))
                }
            }
        }
    }

    private var title: String {
        switch q.type {
        case .options: return AppLocalized("Needs your answer")
        case .confirm: return q.risk == .high ? AppLocalized("High-risk action") : AppLocalized("Needs your approval")
        }
    }

    // MARK: Body

    /// The question with its type's font - one definition for the visible text and both measuring probes,
    /// so they always wrap identically.
    private var questionText: Text {
        Text(q.question)
            .font(q.type == .confirm ? .system(size: t.secondary, design: .monospaced) : .system(size: t.question, weight: .medium))
    }

    /// True when the 3-line layout cuts the question off.
    private var questionOverflows: Bool {
        questionFullHeight > questionClampedHeight + 1
    }

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            questionText
                .foregroundStyle(PsycheColors.textPrimary)
                .lineLimit(questionExpanded ? nil : 3)
                .fixedSize(horizontal: false, vertical: true)
                .background(alignment: .topLeading) {
                    ZStack(alignment: .topLeading) {
                        questionText
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .background(GeometryReader { g in
                                Color.clear.preference(key: UserAskQuestionClampedHeightKey.self, value: g.size.height)
                            })
                        questionText
                            .fixedSize(horizontal: false, vertical: true)
                            .background(GeometryReader { g in
                                Color.clear.preference(key: UserAskQuestionFullHeightKey.self, value: g.size.height)
                            })
                    }
                    .hidden()
                    .accessibilityHidden(true)
                }
                .onPreferenceChange(UserAskQuestionClampedHeightKey.self) { h in
                    if abs(h - questionClampedHeight) > 0.5 { questionClampedHeight = h }
                }
                .onPreferenceChange(UserAskQuestionFullHeightKey.self) { h in
                    if abs(h - questionFullHeight) > 0.5 { questionFullHeight = h }
                }
                .padding(q.type == .confirm ? 8 : 0)
                .background(q.type == .confirm ? AnyShapeStyle(Color(UIColor.tertiarySystemFill)) : AnyShapeStyle(Color.clear),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .textSelection(.enabled)
                .padding(.bottom, 6)
            if questionOverflows {
                Button {
                    questionExpanded.toggle()
                    UserAskPendingLayoutCache.setExpanded(questionExpanded, layoutKey)
                    UserAskCenter.shared.noteInteraction(requestId: ask.requestId)
                } label: {
                    Text(questionExpanded ? AppLocalized("Show less") : AppLocalized("Show more"))
                        .font(.system(size: t.secondary, weight: .medium))
                        .foregroundStyle(tint)
                        .padding(.trailing, 16)
                        .frame(minHeight: UserAskTypography.minTapHeight, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            switch q.type {
            case .options: optionsBody
            case .confirm: confirmBody
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var optionsBody: some View {
        if let options = q.options, !options.isEmpty {
            ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                optionRow(i, o)
            }
        }
        otherRow
        if !q.isOpenEnded {
            choiceRow(icon: answer.delegated ? "checkmark.circle.fill" : "circle",
                      label: AppLocalized("You decide"), selected: answer.delegated) {
                var a = UserAskAnswer(); a.delegated = true; a.note = answer.note
                UserAskCenter.shared.updateAnswer(requestId: ask.requestId, index: index, a)
                haptic()
            }
        }
        noteRow
    }

    private func optionRow(_ i: Int, _ o: UserAskOption) -> some View {
        let selected = answer.selected.contains(i) && !answer.delegated
        let icon = q.multiSelect ? (selected ? "checkmark.square.fill" : "square") : (selected ? "largecircle.fill.circle" : "circle")
        return Button {
            var a = answer
            a.delegated = false
            if q.multiSelect {
                if let pos = a.selected.firstIndex(of: i) { a.selected.remove(at: pos) } else { a.selected.append(i) }
            } else {
                a.selected = [i]
                a.otherText = nil
            }
            UserAskCenter.shared.updateAnswer(requestId: ask.requestId, index: index, a)
            haptic()
        } label: {
            HStack(alignment: .top, spacing: 10) {
                PsycheIconView(systemName: icon, size: t.icon)
                    .foregroundStyle(selected ? tint : PsycheColors.textSecondary)
                    .frame(width: t.icon + 4)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(o.label)
                            .font(.system(size: t.optionTitle, weight: selected ? .semibold : .regular))
                            .foregroundStyle(PsycheColors.textPrimary)
                        if i == 0 {
                            Text(AppLocalized("Recommended"))
                                .font(.system(size: t.chip, weight: .semibold))
                                .foregroundStyle(tint)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(tint.opacity(0.14), in: Capsule())
                        }
                    }
                    if let d = o.description, !d.isEmpty {
                        Text(d)
                            .font(.system(size: t.optionDetail))
                            .foregroundStyle(PsycheColors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 7)
            .frame(minHeight: UserAskTypography.minTapHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(o.label), \(AppLocalized("option")) \(i + 1)/\(q.options?.count ?? 0)\(i == 0 ? ", " + AppLocalized("Recommended") : "")"))
    }

    private var otherRow: some View {
        let text = answer.otherText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let selected = !text.isEmpty && !answer.delegated
        return choiceRow(icon: q.isOpenEnded ? "text.cursor" : (selected ? "largecircle.fill.circle" : "circle"),
                         label: selected ? text : (q.isOpenEnded ? AppLocalized("Type your answer…") : AppLocalized("Other…")),
                         selected: selected, trailingIcon: "mic") {
            UserAskInputPresenter.present(kind: .other, ask: ask, index: index)
        }
    }

    private var noteRow: some View {
        let note = answer.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Button {
            UserAskInputPresenter.present(kind: .note, ask: ask, index: index)
        } label: {
            HStack(spacing: 6) {
                PsycheInlineIcon(note.isEmpty ? "plus" : "note.text")
                Text(note.isEmpty ? AppLocalized("Add a note") : note)
                    .lineLimit(1)
            }
            .font(.system(size: t.secondary))
            .foregroundStyle(note.isEmpty ? PsycheColors.textSecondary : PsycheColors.textPrimary)
            .padding(.vertical, 7)
            .frame(minHeight: UserAskTypography.minTapHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func choiceRow(icon: String, label: String, selected: Bool, trailingIcon: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                PsycheIconView(systemName: icon, size: t.icon)
                    .foregroundStyle(selected ? tint : PsycheColors.textSecondary)
                    .frame(width: t.icon + 4)
                Text(label)
                    .font(.system(size: t.optionTitle, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? PsycheColors.textPrimary : PsycheColors.textSecondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                if let trailingIcon {
                    PsycheIconView(systemName: trailingIcon, size: t.secondary)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
            }
            .padding(.vertical, 7)
            .frame(minHeight: UserAskTypography.minTapHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var confirmBody: some View {
        if let impact = q.impact, !impact.isEmpty {
            HStack(alignment: .top, spacing: 6) {
                PsycheIconView(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: t.meta))
                    .foregroundStyle(tint)
                Text(impact)
                    .font(.system(size: t.secondary))
                    .foregroundStyle(PsycheColors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
        }
        let reason = answer.note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        Button {
            UserAskInputPresenter.present(kind: .denyReason, ask: ask, index: index)
        } label: {
            HStack(spacing: 6) {
                PsycheInlineIcon(reason.isEmpty ? "plus" : "arrow.uturn.backward")
                Text(reason.isEmpty ? AppLocalized("Cancel with a reason / do this instead") : reason)
                    .lineLimit(2)
            }
            .font(.system(size: t.secondary))
            .foregroundStyle(PsycheColors.textSecondary)
            .padding(.vertical, 7)
            .frame(minHeight: UserAskTypography.minTapHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Action bar

    @ViewBuilder
    private var actionBar: some View {
        switch q.type {
        case .options:
            HStack(spacing: 10) {
                if PendingAsk.showsPrevious(at: index) {
                    previousButton(fill: true)
                }
                let last = !(0..<ask.questions.count).contains { $0 != index && !ask.submitted.contains($0) }
                Button(last ? AppLocalized("Submit") : AppLocalized("Next")) {
                    UserAskCenter.shared.submitQuestion(requestId: ask.requestId, index: index)
                    haptic()
                }
                .buttonStyle(UserAskButtonStyle(kind: .primary, tint: tint, fill: true, fontSize: t.button))
                .disabled(!answer.isComplete(for: q))
            }
        case .confirm:
            let showsPrevious = PendingAsk.showsPrevious(at: index)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    if showsPrevious {
                        previousButton(fill: false)
                    }
                    Spacer(minLength: 12)
                    cancelButton
                    allowOnceButton
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        cancelButton
                        allowOnceButton
                    }
                    if showsPrevious {
                        previousButton(fill: false)
                    }
                }
                VStack(alignment: .trailing, spacing: 8) {
                    cancelButton
                    allowOnceButton
                    if showsPrevious {
                        previousButton(fill: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }

    /// Back to the previous question - the same string and secondary style as on an options card.
    private func previousButton(fill: Bool) -> some View {
        Button(AppLocalized("Previous")) {
            UserAskCenter.shared.goTo(requestId: ask.requestId, index: index - 1)
        }
        .buttonStyle(UserAskButtonStyle(kind: .secondary, tint: tint, fill: fill, fontSize: t.button))
    }

    private var cancelButton: some View {
        Button(AppLocalized("Cancel")) {
            UserAskCenter.shared.confirm(requestId: ask.requestId, index: index, choice: .deny, note: answer.note)
            haptic()
        }
        .buttonStyle(UserAskButtonStyle(kind: .primary, tint: .gray, fontSize: t.button))
        .accessibilitySortPriority(2)
    }

    private var allowOnceButton: some View {
        Button(AppLocalized("Allow")) {
            UserAskCenter.shared.confirm(requestId: ask.requestId, index: index, choice: .approve)
            haptic(heavy: q.risk == .high)
        }
        .buttonStyle(UserAskButtonStyle(kind: .secondary, tint: tint, fontSize: t.button))
    }

    // MARK: Helpers

    private func haptic(heavy: Bool = false) {
        UIImpactFeedbackGenerator(style: heavy ? .medium : .light).impactOccurred()
    }
}

/// Hidden question probes (3-line and full).
private struct UserAskQuestionClampedHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct UserAskQuestionFullHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct UserAskBodyHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct UserAskButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }
    let kind: Kind
    let tint: Color
    /// Stretch to the width the row offers (shared equally with siblings).
    var fill: Bool = false
    /// UserAskTypography.button of the view using the style.
    var fontSize: CGFloat = UserAskTypography(body: UserAskTypography.bodyReference).button
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: fontSize, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 16)
            .frame(minWidth: 72, maxWidth: fill ? .infinity : nil, minHeight: UserAskTypography.minTapHeight)
            .foregroundStyle(kind == .primary ? PsycheColors.interactivePrimaryLabel : tint)
            .background(
                Capsule(style: .continuous)
                    .fill(kind == .primary ? PsycheColors.interactivePrimaryBg : PsycheColors.interactiveSecondaryBg)
            )
            .contentShape(Capsule(style: .continuous))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

// MARK: - Resolved

private struct UserAskResolvedCard: View {
    @ObservedObject var block: AssistantBlock
    let questions: [UserAskQuestion]
    let results: [UserAskCardModel.Result]
    let source: UserAskAnswerSource?
    let dismissReason: UserAskDismissReason?
    @ObservedObject private var fonts = FontSettings.shared
    private var t: UserAskTypography { .current }
    /// Set by the list cell; lets the topic, answer and questions carry search highlights.
    @Environment(\.chatSearchMessageId) private var searchMessageId

    private var tint: Color {
        if dismissReason != nil || results.allSatisfy({ $0.status == .dismissed }) { return PsycheColors.iconSecondary }
        return UserAskTint.category(for: questions.first).color
    }

    private var isConfirm: Bool { questions.first?.type == .confirm }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                let request = ToggleRequest { [block] in block.isThinkingExpanded.toggle() }
                NotificationCenter.default.post(name: .thinkingBlockToggled, object: block.id,
                                                userInfo: [ToggleAnchorMath.anchorTopKey: true,
                                                           ToggleAnchorMath.toggleRequestKey: request])
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { request.run() }
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: PsycheRadius.md, style: .continuous)
                            .fill(PsycheColors.bgListIcon)
                            .frame(width: 34, height: 34)
                        PsycheIconView(systemName: glyph, size: 13, fallbackWeight: .bold)
                            .foregroundStyle(tint)
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            if let badge {
                                Text(badge)
                                    .font(.system(size: t.chip, weight: .semibold))
                                    .foregroundStyle(tint)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(PsycheColors.bgSecondary, in: RoundedRectangle(cornerRadius: PsycheRadius.xs))
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            SearchHighlightText(topic, blockId: block.id, field: .title, messageId: searchMessageId)
                                .font(isConfirm ? .system(size: t.resolvedTopic - 1, weight: .medium, design: .monospaced)
                                                : .system(size: t.resolvedTopic, weight: .medium))
                                .foregroundStyle(PsycheColors.textPrimary)
                                .lineLimit(1)
                        }
                        HStack(spacing: 6) {
                            Text(status)
                                .font(.system(size: t.meta, weight: .semibold))
                                .foregroundStyle(statusColor)
                                .lineLimit(1)
                                .layoutPriority(1)
                            if !digest.isEmpty {
                                SearchHighlightText(digest, blockId: block.id, field: .activity, messageId: searchMessageId)
                                    .font(.system(size: t.meta))
                                    .foregroundStyle(PsycheColors.textSecondary)
                                    .lineLimit(1)
                                    .frame(minWidth: 60, alignment: .leading)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                    PsycheIconView(systemName: block.isThinkingExpanded ? "chevron.up" : "chevron.down", size: 11, fallbackWeight: .semibold)
                        .foregroundStyle(PsycheColors.textSecondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if block.isThinkingExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(questions.enumerated()), id: \.offset) { i, q in
                        VStack(alignment: .leading, spacing: 2) {
                            SearchHighlightText(q.question, blockId: block.id, field: .question(i), messageId: searchMessageId)
                                .font(.system(size: t.resolvedDetail))
                                .foregroundStyle(PsycheColors.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if i < results.count {
                                Text(UserAskCardModel.summary(results[i], question: q)
                                     + (results[i].note.map { $0.isEmpty ? "" : " · " + $0 } ?? ""))
                                    .font(.system(size: t.secondary, weight: .medium))
                                    .foregroundStyle(PsycheColors.textPrimary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(.leading, 46)
                .textSelection(.enabled)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, PsycheSpacing.mdPlus)
        .padding(.vertical, PsycheSpacing.md)
        .modifier(UserAskSurface(radius: block.isThinkingExpanded ? PsycheRadius.card : PsycheRadius.surface))
        .opacity(dismissReason == .supersededByUserMessage ? 0.6 : 1)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var glyph: String {
        if dismissReason != nil || results.allSatisfy({ $0.status == .dismissed }) { return "xmark" }
        if results.contains(where: { UserAskCardModel.isTimeout($0.status) }) { return "timer" }
        if results.contains(where: { $0.status == .denied }) { return "xmark" }
        return "checkmark"
    }

    private var statusColor: Color {
        if dismissReason != nil { return PsycheColors.textSecondary }
        if results.contains(where: { UserAskCardModel.isTimeout($0.status) }) { return PsycheColors.textSecondary }
        if results.contains(where: { $0.status == .denied }) { return PsycheColors.textSecondary }
        return tint
    }

    /// The model's header tag for a single question; for several, the tags are the topic line instead.
    private var badge: String? {
        guard questions.count == 1, let h = questions.first?.header, !h.isEmpty else { return nil }
        return h
    }

    /// What was asked: the question (the command, for a confirm), or the questions' header tags when there
    /// are several.
    private var topic: String { ChatSearchDisplayText.userAskTopic(questions) }

    private var status: String {
        var s: String
        switch dismissReason {
        case .supersededByUserMessage?: s = AppLocalized("Replaced by your new message")
        case .stopped?: s = AppLocalized("Stopped")
        case .userClosedCard?: s = AppLocalized("Skipped")
        case .replacedByNewAsk?: s = AppLocalized("Replaced by a newer question")
        case nil:
            if results.count > 1 {
                let answered = results.filter { !UserAskCardModel.isTimeout($0.status) && $0.status != .dismissed }.count
                s = AppLocalized("\(answered) of \(results.count) answered")
            } else {
                s = results.first.map { Self.shortStatus($0.status) } ?? AppLocalized("Skipped")
            }
        }
        if source == .notification { s += " " + AppLocalized("(from notification)") }
        return s
    }

    /// Status without the answer (the answer goes in `digest`).
    private static func shortStatus(_ s: UserAskResultStatus) -> String {
        switch s {
        case .answered, .other: return AppLocalized("Answered")
        case .delegated: return AppLocalized("Left to Psyche")
        case .approved: return AppLocalized("Allowed once")
        case .denied: return AppLocalized("Cancelled")
        case .timeout: return AppLocalized("Timed out")
        case .dismissed: return AppLocalized("Skipped")
        case .unavailable: return AppLocalized("Could not ask")
        }
    }

    /// One line of what the user actually said, question by question: the chosen labels or typed text;
    /// "Left to Psyche" when delegated; a cancel reason for a confirm.
    private var digest: String {
        return ChatSearchDisplayText.userAskDigest(results, dismissed: dismissReason != nil)
    }
}

// MARK: - Input sheet (Other… / note / cancel reason)

enum UserAskInputKind: Equatable { case other, note, denyReason }

@MainActor
enum UserAskInputPresenter {
    static func present(kind: UserAskInputKind, ask: PendingAsk, index: Int) {
        UserAskCenter.shared.noteInteraction(requestId: ask.requestId)
        guard let top = topViewController() else { return }
        let a = ask.answers[index]
        let initial: String
        switch kind {
        case .other: initial = a.otherText ?? ""
        case .note, .denyReason: initial = a.note ?? ""
        }
        weak var hostRef: UIViewController?
        let close = {
            guard let host = hostRef, host.presentingViewController != nil, !host.isBeingDismissed else { return }
            host.presentingViewController?.dismiss(animated: true)
        }
        let host = UIHostingController(rootView: UserAskInputSheet(
            kind: kind, requestId: ask.requestId, index: index,
            question: ask.questions[index].question, initial: initial,
            onChange: { text in save(kind: kind, requestId: ask.requestId, index: index, text: text, commit: false) },
            onDone: { text in
                save(kind: kind, requestId: ask.requestId, index: index, text: text, commit: true)
                close()
            },
            onCancel: { close() }))
        hostRef = host
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        top.present(host, animated: true)
    }

    private static func save(kind: UserAskInputKind, requestId: String, index: Int, text: String, commit: Bool) {
        guard var a = UserAskCenter.shared.asks[requestId]?.answers[index] else { return }
        let t = String(text.prefix(UserAskParser.maxInputLength))
        switch kind {
        case .other:
            a.otherText = t
            if commit, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if UserAskCenter.shared.asks[requestId]?.questions[index].multiSelect != true { a.selected = [] }
                a.delegated = false
            }
        case .note, .denyReason:
            a.note = t
        }
        UserAskCenter.shared.updateAnswer(requestId: requestId, index: index, a)
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive } ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var vc = scene?.windows.first(where: \.isKeyWindow)?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc
    }
}

private struct UserAskInputSheet: View {
    let kind: UserAskInputKind
    let requestId: String
    let index: Int
    let question: String
    let initial: String
    let onChange: (String) -> Void
    let onDone: (String) -> Void
    let onCancel: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @ObservedObject private var center = UserAskCenter.shared
    @ObservedObject private var fonts = FontSettings.shared
    private var t: UserAskTypography { .current }
    /// Voice input is the chat composer's own inline voice panel and view model (configured ASR provider,
    /// VAD, system fallback) - not a second dictation stack.
    @StateObject private var voiceVM = VoiceInputViewModel()
    @State private var voiceActive = false
    @State private var closing = false
    /// The composer's remembered expanded/compact choice, put back when dictation here ends (this sheet
    /// shows the panel compact).
    @State private var savedVoiceExpanded: Bool?

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Text(question)
                    .font(.system(size: t.resolvedDetail))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                TextField("", text: $text, axis: .vertical)
                    .lineLimit(3...8)
                    .font(.system(size: t.question))
                    .focused($focused)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color(UIColor.separator), lineWidth: 0.5)
                    )
                    .allowsHitTesting(!voiceActive)
                    .overlay {
                        if voiceActive {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) { editFromVoice() }
                                .accessibilityElement()
                                .accessibilityLabel(Text(text.isEmpty ? title : text))
                                .accessibilityAddTraits(.isButton)
                                .accessibilityAction(named: Text(AppLocalized("Edit"))) { editFromVoice() }
                        }
                    }
                HStack {
                    Button {
                        voiceActive ? leaveVoice() : enterVoice()
                    } label: {
                        PsycheLabel(voiceActive ? AppLocalized("Stop dictation") : AppLocalized("Dictate"),
                                    systemName: voiceActive ? "keyboard" : "mic.fill",
                                    iconSize: 15)
                    }
                    .buttonStyle(.bordered)
                    Spacer()
                    Text("\(text.count)/\(UserAskParser.maxInputLength)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if voiceActive {
                    InlineVoiceInputView(viewModel: voiceVM, inputText: $text)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color(UIColor.separator), lineWidth: 0.5)
                        )
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .animation(.easeOut(duration: 0.2), value: voiceActive)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(UIColor.systemBackground).ignoresSafeArea())
            .onChange(of: text) { t in onChange(t) }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(AppLocalized("Cancel")) { leaveVoice(); onCancel() } }
                ToolbarItem(placement: .confirmationAction) { Button(AppLocalized("Done")) { leaveVoice(); onDone(text) } }
            }
        }
        .onAppear {
            text = initial
            focused = true
        }
        .onReceive(center.$asks) { asks in
            guard !closing, UserAskInputSheet.shouldClose(ask: asks[requestId], index: index) else { return }
            closing = true
            leaveVoice()
            onCancel()
        }
    }

    // BEGIN UserAskInputSheetClose
    /// The sheet only makes sense while its question is still open.
    static func shouldClose(ask: PendingAsk?, index: Int) -> Bool {
        guard let ask else { return true }
        return ask.state != .pending || ask.currentIndex != index
    }
    // END UserAskInputSheetClose

    private var title: String {
        switch kind {
        case .other: return AppLocalized("Your answer")
        case .note: return AppLocalized("Add a note")
        case .denyReason: return AppLocalized("Reason / do this instead")
        }
    }

    /// Composer order (MicButton): drop the keyboard first, then voice mode - never both.
    private func enterVoice() {
        focused = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let mode = VoiceModePreference.shared
        if savedVoiceExpanded == nil { savedVoiceExpanded = mode.expanded }
        mode.enteredFromText = false
        mode.expanded = false
        voiceActive = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard voiceActive, voiceVM.state == .waiting else { return }
            voiceVM.handleMainButtonTap()
        }
    }

    /// Back to typing.
    private func leaveVoice() {
        guard voiceActive else { return }
        voiceVM.stopListening()
        voiceActive = false
        if let saved = savedVoiceExpanded {
            VoiceModePreference.shared.expanded = saved
            savedVoiceExpanded = nil
        }
    }

    /// Double tap on the text box while dictating: stop dictation, then focus the box so the keyboard comes
    /// up and editing starts where the transcript left it.
    private func editFromVoice() {
        leaveVoice()
        DispatchQueue.main.async { focused = true }
    }
}

// MARK: - Summary (mini preview tile + tool sheet)

// BEGIN UserAskSummary
/// A readable digest of one user_ask for the mini preview tile and the tool sheet.
