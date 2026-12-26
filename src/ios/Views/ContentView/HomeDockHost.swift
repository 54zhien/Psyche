import SwiftUI
import UIKit
import Combine

/// Shared across the two SwiftUI view trees on either side of HomeDockController.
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
        ConversationEdgeFade(edge: .top, canvas: HomeGold.header)
            // End the fade at the bar. At rest even the first avatar is clear.
            .frame(height: height)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct HomeDockHost<Dock: View>: UIViewControllerRepresentable {
    let height: CGFloat
    let restingInset: CGFloat
    let isHome: Bool
    let focused: Bool
    @Binding var clearance: CGFloat
    let dock: Dock

    func makeUIViewController(context: Context) -> HomeDockController<Dock> {
        HomeDockController(root: dock, height: height)
    }

    func updateUIViewController(_ controller: HomeDockController<Dock>, context: Context) {
        controller.update(root: dock, restingInset: restingInset, isHome: isHome,
                          focused: focused, clearance: $clearance)
    }
}

private final class DockOverlayView: UIView {
    weak var controls: UIView?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0.01, let controls else { return nil }
        // The hosting controller occupies the bottom row only. The rest of
        // this transparent overlay belongs to the roster and temple gesture.
        let local = convert(point, to: controls)
        guard controls.bounds.contains(local) else { return nil }
        return controls.hitTest(local, with: event)
    }
}

private final class DockFadeView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let gradient = layer as? CAGradientLayer else { return }
        let color = HomeGold.canvasUI.resolvedColor(with: traitCollection)
        gradient.colors = [0, 0.45, 0.97, 1].map { color.withAlphaComponent($0).cgColor }
        gradient.locations = [0, 0.29, 0.56, 1]
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsLayout()
    }
}

/// The keyboard guide and dock share the same, full-height coordinate system.
/// Only the list clearance crosses back into SwiftUI, never the animated dock position.
final class HomeDockController<Dock: View>: UIViewController {
    private let host: UIHostingController<Dock>
    private let height: CGFloat
    private var resting: NSLayoutConstraint!
    private var raised: NSLayoutConstraint!
    private var clearance: Binding<CGFloat>?
    private var lastClearance: CGFloat = -1
    private var focused = false

    init(root: Dock, height: CGFloat) {
        self.host = UIHostingController(rootView: root)
        self.height = height
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let overlay = DockOverlayView()
        view = overlay
        overlay.backgroundColor = .clear
        let fade = DockFadeView()
        fade.isUserInteractionEnabled = false
        fade.translatesAutoresizingMaskIntoConstraints = false
        let blur = PsycheVariableBlurView(radius: 6, ramp: .composer)
        blur.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(blur)
        overlay.addSubview(fade)
        addChild(host)
        if #available(iOS 16.4, *) { host.safeAreaRegions = [] }
        let dock = host.view!
        dock.backgroundColor = .clear
        dock.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(dock)
        overlay.controls = dock
        host.didMove(toParent: self)
        let guide = overlay.keyboardLayoutGuide
        if #available(iOS 17.0, *) { guide.usesBottomSafeArea = false }
        resting = dock.bottomAnchor.constraint(equalTo: overlay.bottomAnchor)
        resting.priority = .defaultHigh
        raised = dock.bottomAnchor.constraint(lessThanOrEqualTo: guide.topAnchor, constant: -12)
        NSLayoutConstraint.activate([
            dock.heightAnchor.constraint(equalToConstant: height),
            dock.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            dock.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            resting,
            blur.leadingAnchor.constraint(equalTo: fade.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: fade.trailingAnchor),
            blur.topAnchor.constraint(equalTo: fade.topAnchor),
            blur.bottomAnchor.constraint(equalTo: fade.bottomAnchor),
            fade.leadingAnchor.constraint(equalTo: overlay.leadingAnchor),
            fade.trailingAnchor.constraint(equalTo: overlay.trailingAnchor),
            fade.topAnchor.constraint(equalTo: dock.topAnchor, constant: -60),
            fade.bottomAnchor.constraint(equalTo: dock.bottomAnchor, constant: 44)
        ])
    }

    func update(root: Dock, restingInset: CGFloat, isHome: Bool, focused: Bool, clearance: Binding<CGFloat>) {
        loadViewIfNeeded()
        self.clearance = clearance
        self.focused = focused && isHome
        host.rootView = root
        resting.constant = -restingInset
        raised.constant = -min(12, restingInset)
        if #available(iOS 17.0, *) {
            raised.isActive = isHome
        } else if !isHome {
            raised.isActive = false
        } else if focused {
            raised.isActive = true
        }
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if #unavailable(iOS 17.0), !focused, raised.isActive,
           view.keyboardLayoutGuide.layoutFrame.height <= view.safeAreaInsets.bottom + 1 {
            raised.isActive = false
        }
        let value = view.bounds.maxY - host.view.frame.minY
        guard value >= height, abs(value - lastClearance) > 0.5 else { return }
        lastClearance = value
        // The guide owns every animation frame. Publish list padding only once it settles.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, self.lastClearance == value else { return }
            self.clearance?.wrappedValue = value
        }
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
