import SwiftUI

extension View {
    /// Pushes `content(value)` whenever `item` is non-nil, binding the pushed
    /// screen to the value captured at push time.
    ///
    /// - Parameters:
    ///   - item: Drives the push. Set it to present, and it is cleared when the
    ///     user pops back. Must be `Equatable` so SwiftUI can tell an actual
    ///     change from a redundant write during the transition.
    ///   - content: Builds the destination from the captured value. It is never
    ///     asked to handle "no value", which is what makes the blank push
    ///     impossible.
    func swipeEditDestination<Item: Equatable, Destination: View>(
        item: Binding<Item?>,
        @ViewBuilder content: @escaping (Item) -> Destination
    ) -> some View {
        background {
            SwipeEditLink(item: item, content: content)
        }
    }
}

private struct SwipeEditLink<Item: Equatable, Destination: View>: View {
    @Binding var item: Item?
    @ViewBuilder var content: (Item) -> Destination

    /// The value the push is bound to, captured when the push begins and held
    /// until the screen is actually off the stack.
    ///
    /// This is the crux of the fix. `item` is owned by the list and can be
    /// cleared by anything that happens while the detail screen is open — the
    /// swipe retracting, the row being deleted, a sync merge rewriting the
    /// collection. `pushed` deliberately does NOT follow it back to nil: the
    /// screen that is already on the stack keeps rendering the value it was
    /// pushed with, so a vanished row leaves a stale (readable, dismissable)
    /// detail screen rather than a blank one.
    @State private var pushed: Item?

    var body: some View {
        NavigationLink(
            isActive: Binding(
                get: { pushed != nil },
                // Only the pop direction is handled here: when SwiftUI
                // deactivates the link, clear BOTH so the list's selection does
                // not keep a screen "open" that is no longer on the stack.
                set: { active in
                    guard !active else { return }
                    pushed = nil
                    if item != nil { item = nil }
                }
            ),
            destination: {
                // No `if let`: the destination exists only while `pushed` does,
                // and `Group` keeps the builder total. If `pushed` were somehow
                // nil here the link would already be inactive, so this branch
                // is unreachable rather than a blank-screen fallback.
                if let value = pushed {
                    content(value)
                }
            },
            label: { EmptyView() }
        )
        .opacity(0)
        // Hidden plumbing: never a stop on the VoiceOver / keyboard path, and
        // never a tappable target overlapping the list behind it.
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onAppear { pushed = item }
        .onChange(of: item) { new in
            // Capture on the rising edge only. A nil arriving while the screen
            // is open is ignored on purpose (see `pushed` above) — the pop path
            // is driven by the link's own `isActive` setter.
            guard let new else { return }
            pushed = new
        }
    }
}
