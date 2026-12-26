import SwiftUI
import UIKit
import Combine

/// Only the dock and roster observe text changes.
@MainActor
final class HomeListControls: ObservableObject {
    @Published var searchText = ""
    @Published var filter: HomeFilterKind?
    var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// Neither fade depends on scroll velocity or a particular UIKit scroll view hierarchy.
struct HomeTopFade: View {
    let height: CGFloat
    var body: some View {
        ConversationEdgeFade(edge: .top, overlap: 0)
            // End the fade at the bar. At rest even the first avatar is clear.
            .frame(height: height)
    }
}

/// Shared by the settings page and the lightweight simulator host.
struct HomeSettingsChrome: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden()
            .toolbar(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        let icon = PsycheIconView(.chevronLeft, size: PsycheIconMetrics.action)
                            .flipsForRightToLeftLayoutDirection(true)
                            .foregroundStyle(PsycheColors.iconPrimary)
                        if #available(iOS 26.0, *), !MacOS27GlassWorkaround.isActive {
                            icon
                        } else {
                            icon.frame(width: 44, height: 44)
                                .modifier(PsycheFloatingGlassSurface(shape: Circle(), interactive: true))
                        }
                    }
                    .accessibilityLabel(Text("Back"))
                    .accessibilityIdentifier("settings.close")
                }
            }
    }
}

/// Read the window's native, docked keyboard layout guide. The one-point
/// marker never hosts controls, accepts touches, or changes keyboard focus.
/// The presentation layer supplies UIKit's actual position during animation
/// and interactive dismissal. No second curve or keyboard duration is used.
struct PsycheKeyboardLift: UIViewRepresentable {
    @Binding var fraction: CGFloat

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_ view: AnchorView, context: Context) {
        view.marker.onChange = { [binding = $fraction] value in
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { binding.wrappedValue = value }
        }
    }

    static func dismantleUIView(_ view: AnchorView, coordinator: ()) {
        view.marker.onChange = nil
        view.marker.detach()
    }

    final class AnchorView: UIView {
        let marker = KeyboardMarker()

        override func didMoveToWindow() {
            super.didMoveToWindow()
            marker.detach()
            guard let window else { return }
            marker.translatesAutoresizingMaskIntoConstraints = false
            marker.isUserInteractionEnabled = false
            marker.accessibilityElementsHidden = true
            marker.backgroundColor = .clear
            window.addSubview(marker)
            marker.observeKeyboard()
            NSLayoutConstraint.activate([
                marker.topAnchor.constraint(equalTo: window.keyboardLayoutGuide.topAnchor),
                marker.bottomAnchor.constraint(equalTo: window.bottomAnchor),
                marker.leadingAnchor.constraint(equalTo: window.leadingAnchor),
                marker.trailingAnchor.constraint(equalTo: window.leadingAnchor, constant: 1)
            ])
        }
    }

    final class KeyboardMarker: UIView {
        var onChange: ((CGFloat) -> Void)?
        private var link: CADisplayLink?
        private var raisedHeight: CGFloat = 0
        private var previous: CGFloat = -1

        func observeKeyboard() {
            NotificationCenter.default.addObserver(self, selector: #selector(didShowKeyboard(_:)),
                name: UIResponder.keyboardDidShowNotification, object: nil)
        }

        @objc private func didShowKeyboard(_ notification: Notification) {
            guard let window else { return }
            // Switching keyboards can change the resting height without a hide.
            let height = bounds.height - window.safeAreaInsets.bottom
            guard height > 1 else { return }
            raisedHeight = height
            startSampling()
        }

        func detach() {
            NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardDidShowNotification, object: nil)
            link?.invalidate()
            link = nil
            removeFromSuperview()
            previous = -1
            raisedHeight = 0
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let window, link == nil else { return }
            let target = max(0, bounds.height - window.safeAreaInsets.bottom)
            raisedHeight = max(raisedHeight, target)
            startSampling()
        }

        private func startSampling() {
            guard link == nil else { return }
            let displayLink = CADisplayLink(target: self, selector: #selector(sample(_:)))
            displayLink.add(to: .main, forMode: .common)
            link = displayLink
        }

        @objc private func sample(_ displayLink: CADisplayLink) {
            guard let window, let onChange else { detach(); return }
            let floor = window.safeAreaInsets.bottom
            let model = max(0, bounds.height - floor)
            let actual = max(0, (layer.presentation()?.bounds.height ?? bounds.height) - floor)
            raisedHeight = max(raisedHeight, model, actual)
            let settled = abs(actual - model) < 0.5
            let position = settled ? model : actual
            let lift = raisedHeight > 1 && position >= 1 ? min(1, position / raisedHeight) : 0
            if abs(previous - lift) > 0.001 || (previous != lift && (lift == 0 || lift == 1)) {
                previous = lift
                onChange(lift)
            }
            guard settled else { return }
            if model < 1 { raisedHeight = 0 }
            link?.invalidate()
            link = nil
        }
    }
}
