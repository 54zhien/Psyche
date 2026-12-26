import SwiftUI
import UIKit

/// An inbox link identifies a live question, never a row number. Row IDs
/// can change when a session is reloaded or an assistant bubble is regrouped.
@MainActor
final class PsycheQuestionFocus: ObservableObject {
    static let shared = PsycheQuestionFocus()
    struct Target: Identifiable {
        let id = UUID()
        let requestID: String
        let sessionID: String
        let toolID: String
        let roomID: String?
        let created = Date()
    }
    @Published private(set) var target: Target?
    @Published private(set) var highlighted: Target?

    func open(_ ask: PendingAsk, roomID: String? = nil) {
        guard ask.state == .pending else { return }
        target = Target(requestID: ask.requestId, sessionID: ask.sessionId,
                        toolID: ask.toolCallId, roomID: roomID)
    }

    func finish(_ link: Target, highlight: Bool) {
        guard target?.id == link.id else { return }
        target = nil
        guard highlight else { return }
        highlighted = link
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if highlighted?.id == link.id { highlighted = nil }
        }
    }
}

extension CollectionViewMessageListV3.Coordinator {
    func revealInboxQuestion() {
        let focus = PsycheQuestionFocus.shared
        guard let link = focus.target, link.roomID == nil, let vm,
              link.sessionID == vm.sessionId, !vm.isLoadingSession,
              let cv = viewController?.collectionView, cv.window != nil,
              let ds = dataSource, !cv.isTracking, !cv.isDragging else { return }
        guard Date().timeIntervalSince(link.created) < 15,
              let ask = UserAskCenter.shared.asks[link.requestID],
              ask.state == .pending, ask.sessionId == link.sessionID, ask.toolCallId == link.toolID else {
            focus.finish(link, highlight: false)
            return
        }
        for message in snapshotMessages.reversed() {
            guard let block = message.blocks.first(where: {
                $0.kind == .userAskTool && $0.toolUseId == link.toolID
            }) else { continue }
            let row = MessageListItem.assistantBlock(message.id, block.id)
            guard let index = ds.snapshot().indexOfItem(row), index < cv.numberOfItems(inSection: 0) else { return }
            scrollMode = .userBrowsing
            clampAfterSessionLoad = false
            cancelBottomJump()
            cv.layoutIfNeeded()
            cv.scrollToItem(at: IndexPath(item: index, section: 0), at: .centeredVertically, animated: false)
            syncScrollFlags()
            focus.finish(link, highlight: true)
            // The card sizes itself after the initial layout. Re-anchor only
            // while the user has not begun to browse away.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self, weak cv] in
                guard let self, let cv, !cv.isTracking, !cv.isDecelerating, !cv.isDragging,
                      self.scrollMode == .userBrowsing, self.vm?.sessionId == link.sessionID,
                      focus.highlighted?.id == link.id, focus.target == nil,
                      let current = self.dataSource?.snapshot().indexOfItem(row),
                      current < cv.numberOfItems(inSection: 0) else { return }
                cv.layoutIfNeeded()
                cv.scrollToItem(at: IndexPath(item: current, section: 0), at: .centeredVertically, animated: false)
                self.syncScrollFlags()
            }
            return
        }
    }
}

/// Room execution rows are intentionally private. Present just the original
/// live card in that room. Also covers recovered asks outside a loaded page.
struct PsychePendingQuestions: View {
    let sessions: [String]
    var roomID: String? = nil
    var dismissKeyboard: () -> Void
    @ObservedObject private var center = UserAskCenter.shared
    @ObservedObject private var focus = PsycheQuestionFocus.shared
    @State private var cursor: String?
    @State private var sheet: PsycheQuestionFocus.Target?
    @State private var nextCandidate: String?

    private var pending: [PendingAsk] {
        center.asks.values.filter {
            $0.state == .pending && !$0.questions.isEmpty && sessions.contains($0.sessionId)
        }.sorted { lhs, rhs in
            lhs.createdAt == rhs.createdAt ? lhs.requestId < rhs.requestId : lhs.createdAt > rhs.createdAt
        }
    }

    var body: some View {
        let choices = pending
        let link = focus.target
        Group {
            if !choices.isEmpty {
                Button {
                    dismissKeyboard()
                    let selected = nextCandidate.flatMap { id in choices.first { $0.requestId == id } }
                    let index = cursor.flatMap { id in choices.firstIndex { $0.requestId == id } }
                    let next = selected ?? choices[index.map { ($0 + 1) % choices.count } ?? 0]
                    focus.open(next, roomID: roomID)
                } label: {
                    HStack(spacing: PsycheSpacing.xs) {
                        PsycheIconView(systemName: "bubble.left.and.bubble.right", size: 15)
                        Text("Waiting for your reply").font(.footnote.weight(.medium))
                        if choices.count > 1 { Text(verbatim: "\(choices.count)").font(.caption.bold()).monospacedDigit() }
                        PsycheIconView(systemName: "chevron.right", size: 11)
                    }
                    .foregroundStyle(PsycheColors.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 40)
                    .background(.regularMaterial, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Locate the next unanswered question"))
                .padding(.bottom, PsycheSpacing.xs)
            }
        }
        .task(id: link?.id) {
            guard let link, link.roomID == roomID, sessions.contains(link.sessionID),
                  Date().timeIntervalSince(link.created) < 15,
                  let index = choices.firstIndex(where: { $0.requestId == link.requestID }) else { return }
            cursor = link.requestID
            nextCandidate = choices.count > 1 ? choices[(index + 1) % choices.count].requestId : nil
            if roomID == nil {
                // A snapshot normally resolves this immediately. A restored
                // or paged-out question can still be answered from its live data.
                try? await Task.sleep(nanoseconds: 1_800_000_000)
            }
            guard !Task.isCancelled, focus.target?.id == link.id else { return }
            if center.asks[link.requestID]?.state == .pending { sheet = link }
            focus.finish(link, highlight: false)
        }
        .onChange(of: focus.highlighted?.id) { _ in
            guard let settled = focus.highlighted, sessions.contains(settled.sessionID) else { return }
            cursor = settled.requestID
            if let i = choices.firstIndex(where: { $0.requestId == settled.requestID }), choices.count > 1 {
                nextCandidate = choices[(i + 1) % choices.count].requestId
            }
        }
        .sheet(item: $sheet) { target in
            PsycheQuestionSheet(target: target)
        }
    }
}

private struct PsycheQuestionSheet: View {
    let target: PsycheQuestionFocus.Target
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var center = UserAskCenter.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                if let ask = center.asks[target.requestID], ask.state == .pending,
                   ask.sessionId == target.sessionID, !ask.questions.isEmpty {
                    UserAskPendingCard(ask: ask, blockId: target.id).padding()
                }
            }
            .navigationTitle("Waiting for your reply")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .onChange(of: center.asks[target.requestID]?.state) { state in
                if state != .pending { dismiss() }
            }
        }
    }
}
