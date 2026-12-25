import SwiftUI
import UIKit

/// Let the same scroll view own row measurement, the keyboard-adjusted viewport
/// and the bottom offset. Only a user gesture can disengage bottom following.
struct RoomTranscript<Row: Identifiable & Equatable, Style: Equatable, Content: View>: UIViewRepresentable {
    let rows: [Row]
    let style: Style
    let top: CGFloat
    let bottom: CGFloat
    let jump: Int
    let indicator: ChatScrollIndicator.Source
    @Binding var away: Bool
    var historyTarget: String? = nil
    var onReachEdge: (Bool) -> Void = { _ in }
    @ViewBuilder let row: (Row) -> Content

    func makeUIView(context: Context) -> Table {
        let view = Table(frame: .zero, style: .plain)
        view.dataSource = view
        view.delegate = view
        view.backgroundColor = .clear
        view.separatorStyle = .none
        view.allowsSelection = false
        view.keyboardDismissMode = .interactive
        view.contentInsetAdjustmentBehavior = .never
        if #available(iOS 26.0, *) {
            view.topEdgeEffect.isHidden = true
            view.bottomEdgeEffect.isHidden = true
        }
        view.rowHeight = UITableView.automaticDimension
        view.estimatedRowHeight = 96
        view.register(UITableViewCell.self, forCellReuseIdentifier: "message")
        indicator.onScrub = { [weak view] in view?.userScrolled() }
        indicator.scrollView = view
        return view
    }

    func updateUIView(_ table: Table, context: Context) {
        table.apply(self)
    }

    final class Table: UITableView, UITableViewDataSource, UITableViewDelegate {
        private var model: RoomTranscript?
        private var position = RoomScrollPosition()
        private var heights: [Row.ID: CGFloat] = [:]
        private var layoutWidth: CGFloat = 0
        private var adjusting = false
        private var lastAway = false
        private var followingBeforeDrag = true
        private var changedByPan = false
        private var displayedTarget: String?
        private let jumpAnimator = ConversationScrollAnimator()

        func apply(_ next: RoomTranscript) {
            let previous = model
            model = next
            let wantsJump = previous != nil && previous?.jump != next.jump
            // On send, the jump and insertion arrive in the same update.
            // Measure the new rows before computing the travel distance.
            if wantsJump { position.showHistoryTarget() }
            defer {
                if wantsJump {
                    layoutIfNeeded()
                    startJump()
                }
            }
            let insets = UIEdgeInsets(top: next.top, left: 0, bottom: next.bottom, right: 0)
            if contentInset != insets { contentInset = insets }
            let old = previous?.rows ?? []
            let styleChanged = previous?.style != next.style
            let rowsChanged = old != next.rows
            guard rowsChanged || styleChanged || previous?.historyTarget != next.historyTarget else { return }

            // New replies usually extend the tail. Avoid building two whole ID lists,
            // a diff and a dictionary on the main thread for an append or a style change.
            let prefixStable = !rowsChanged || (old.count <= next.rows.count &&
                old.indices.allSatisfy { old[$0].id == next.rows[$0].id })
            var changed = Set<Int>()
            var anchor: (id: Row.ID, row: Int, offset: CGFloat)?
            if !prefixStable, !position.followsBottom, let path = indexPathsForVisibleRows?.min(),
               old.indices.contains(path.row) {
                anchor = (old[path.row].id, path.row, rectForRow(at: path).minY - contentOffset.y)
            }
            if styleChanged { heights.removeAll(keepingCapacity: true) }
            UIView.performWithoutAnimation {
                if old.isEmpty {
                    if !next.rows.isEmpty { reloadData() }
                } else if rowsChanged && prefixStable {
                    // The last previous bubble can change shape when its new neighbor arrives.
                    for i in old.indices where old[i] != next.rows[i] {
                        heights[old[i].id] = nil
                        changed.insert(i)
                    }
                    if old.count < next.rows.count {
                        insertRows(at: (old.count..<next.rows.count).map { IndexPath(row: $0, section: 0) },
                                   with: .none)
                    }
                } else if rowsChanged {
                    let changes = next.rows.map(\.id).difference(from: old.map(\.id))
                    let oldRows = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
                    for (index, item) in next.rows.enumerated() {
                        if let prior = oldRows[item.id], prior != item {
                            heights[item.id] = nil
                            changed.insert(index)
                        }
                    }
                    performBatchUpdates {
                        for change in changes {
                            switch change {
                            case .remove(let index, let id, _):
                                heights[id] = nil
                                deleteRows(at: [IndexPath(row: index, section: 0)], with: .none)
                            case .insert(let index, _, _):
                                insertRows(at: [IndexPath(row: index, section: 0)], with: .none)
                            }
                        }
                    }
                }
                if !old.isEmpty && (styleChanged || !changed.isEmpty) {
                    let visible = (indexPathsForVisibleRows ?? []).filter {
                        next.rows.indices.contains($0.row) && (styleChanged || changed.contains($0.row))
                    }
                    if !visible.isEmpty { reconfigureRows(at: visible) }
                }
            }

            if let anchor, !isDragging, !isDecelerating,
               let index = next.rows.firstIndex(where: { $0.id == anchor.id }), index > anchor.row {
                layoutIfNeeded()
                let y = rectForRow(at: IndexPath(row: index, section: 0)).minY - anchor.offset
                setContentOffset(CGPoint(x: contentOffset.x, y: y), animated: false)
            }
            if let target = next.historyTarget, displayedTarget != target,
               let index = next.rows.firstIndex(where: { String(describing: $0.id) == target }) {
                jumpAnimator.cancel()
                displayedTarget = target
                position.showHistoryTarget()
                layoutIfNeeded()
                scrollToRow(at: IndexPath(row: index, section: 0), at: .middle, animated: false)
                updateJumpButton()
            }
            if next.historyTarget == nil { displayedTarget = nil }
            setNeedsLayout()
        }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            model?.rows.count ?? 0
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let cell = dequeueReusableCell(withIdentifier: "message", for: indexPath)
            cell.backgroundColor = .clear
            if let model {
                let content = model.row(model.rows[indexPath.row])
                cell.contentConfiguration = UIHostingConfiguration { content }
                    .margins(.all, 0).minSize(width: 0, height: 0)
            }
            return cell
        }

        func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
            guard let model, model.rows.indices.contains(indexPath.row) else { return 96 }
            return heights[model.rows[indexPath.row].id] ?? 96
        }

        func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt path: IndexPath) {
            guard let model, model.rows.indices.contains(path.row) else { return }
            heights[model.rows[path.row].id] = cell.bounds.height
            if path.row == 0 || path.row == model.rows.count - 1 {
                let older = path.row == 0
                DispatchQueue.main.async { model.onReachEdge(older) }
            }
        }

        override func layoutSubviews() {
            if layoutWidth != bounds.width {
                heights.removeAll()
                layoutWidth = bounds.width
            }
            super.layoutSubviews()
            guard !adjusting, !jumpAnimator.isRunning, !isTracking, !isDragging, !isDecelerating, bounds.height > 0,
                  let y = position.destination(height: bounds.height, content: contentSize.height,
                                               top: contentInset.top, bottom: contentInset.bottom),
                  abs(y - contentOffset.y) > 0.5 else { return }
            adjusting = true
            setContentOffset(CGPoint(x: contentOffset.x, y: y), animated: false)
            adjusting = false
        }

        private func resumeFollowing() {
            position = RoomScrollPosition()
            updateJumpButton()
            setNeedsLayout()
        }

        private func startJump() {
            jumpAnimator.cancel()
            ConversationScrollAnimator.stopUserScrolling(in: self)
            position.showHistoryTarget()
            jumpAnimator.start(in: self, destination: { [weak self] in
                guard let self else { return 0 }
                return max(-self.contentInset.top, self.contentSize.height + self.contentInset.bottom - self.bounds.height)
            }, completion: { [weak self] in
                self?.resumeFollowing()
            })
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            jumpAnimator.cancel()
            followingBeforeDrag = position.followsBottom
            changedByPan = false
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !adjusting, !jumpAnimator.isRunning, isDragging || isDecelerating || isTracking else { return }
            if abs(panGestureRecognizer.translation(in: self).y) > 3 { changedByPan = true }
            userScrolled()
        }

        func userScrolled() {
            jumpAnimator.cancel()
            let distance = contentSize.height + contentInset.bottom - bounds.height - contentOffset.y
            position.userMoved(distanceFromBottom: distance)
            updateJumpButton()
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !changedByPan && followingBeforeDrag { resumeFollowing() }
            if !decelerate { setNeedsLayout() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { setNeedsLayout() }

        func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
            position.userMoved(distanceFromBottom: contentSize.height - bounds.height + contentInset.bottom + contentInset.top)
            updateJumpButton()
            return true
        }

        private func updateJumpButton() {
            let away = !position.followsBottom
            guard away != lastAway else { return }
            lastAway = away
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastAway == away else { return }
                self.model?.away = away
            }
        }
    }
}
