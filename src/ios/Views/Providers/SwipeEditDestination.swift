import SwiftUI

/// Programmatic push whose destination CANNOT collapse to a blank screen.
extension View {
    /// Pushes `content(value)` whenever `item` is non-nil, binding the pushed screen to the value captured
    /// at push time.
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

    /// The value the push is bound to, captured when the push begins and held until the screen is actually
    /// off the stack.
    @State private var pushed: Item?

    var body: some View {
        NavigationLink(
            isActive: Binding(
                get: { pushed != nil },
                set: { active in
                    guard !active else { return }
                    pushed = nil
                    if item != nil { item = nil }
                }
            ),
            destination: {
                if let value = pushed {
                    content(value)
                }
            },
            label: { EmptyView() }
        )
        .opacity(0)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onAppear { pushed = item }
        .onChange(of: item) { new in
            guard let new else { return }
            pushed = new
        }
    }
}
