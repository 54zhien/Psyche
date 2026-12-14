import SwiftUI

// MARK: - [T-home-list-lazy-rows] One concrete row per session id

// Why these are named structs and not inline row builders:
//
// A List only builds the rows on screen if it can count rows WITHOUT running
// their content - which it can when every ForEach element is statically one
// view. The home list's elements were `if let session = sessionForRow(id) { … }`
// (zero or one view) and, on iPhone, an `AnyView` (any number of views), so
// every ContentView body pass ran all ~4,700 row closures to count them. Field
// log 2026-10-03 22:08-22:23 (1.15, 4,722 sessions): "one pass resolved 4707 of
// 4707 rows" on every pass, and a 240-420 ms [MainStall] on 24 of 29 pushes into
// a chat and on returning home - the hitch the user saw on every back swipe.
//
// Each struct is exactly one view of a fixed type, so the ForEach row count is
// `ids.count` and only visible rows are built. The struct is also the type
// boundary that f8012dfa4 needed: the parent's type names only the struct, and
// the 8-modifier chain lives in the struct's own body type, so stackList's
// metadata stays shallow without the AnyView that made rows uncountable.
//
// All inputs are values (no closures capturing ContentView - see
// [T-ios-crash-contextmenu-uaf]); the menu goes through the same
// SessionMenuActionChannel as before.

/// iPhone (compact, `stackList`) row: a tap opens the session through
/// `SessionMenuActionChannel` (`.open`), which replaces the navigation path.
///
/// [T-nav-ghost-row-link] This used to be a hidden `NavigationLink(value:)` in
/// the row's background. After a session had been opened from its row and the
/// user swiped back, the next PROGRAMMATIC push (a new chat from the FAB or a
/// folder card) brought that session back underneath the new chat, so Back had
/// to be pressed twice. The mechanism - the List's value link being re-applied
/// to the path - is inferred from the log below (nothing in the app writes that
/// element; no deferred navigation was pending), not reproduced in isolation. Field log
/// 2026-10-04 12:31-12:33: FD704863 entered from its row (no openSession line),
/// swiped back (nav depth=0), then a new chat logged `nav depth=2` with
/// FD704863's view rebuilt under the draft; new chats whose previous entry was a
/// programmatic push stayed at depth 1. With no value links in the list, every
/// push from the home list goes through the app's own path writes.
struct SessionStackRow: View {
    let session: ChatSession
    let isActive: Bool
    let isSuspended: Bool
    let highlightQuery: String?
    let matchSnippet: String?
    let isRegeneratingTitle: Bool
    let inFolder: Bool
    let menuActions: SessionMenuActionChannel
    var isHighlighted: Bool = false
    var segmentKind: DrawerCardSegmentKind = .lone
    @EnvironmentObject private var sessionPreview: SessionPreviewController
    @State private var menuAnchor = SessionHistoryMenuAnchor()

    var body: some View {
        let _ = HomeListPerf.rowBuilt()
        menuRow
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(DrawerGlassRowBackground(kind: segmentKind, isHighlighted: isHighlighted))
    }

    private var menuRow: some View {
        Button { [menuActions, sid = session.id] in
            guard !sessionPreview.isPresented else { return }
            menuActions.send(.open(sid))
        } label: {
            SessionRow(
                session: session,
                isHighlighted: isHighlighted,
                // [T-ios-ipad-sidebar-running-indicator-stale] Running / suspended as
                // VALUES so a flip re-evaluates this row in place.
                isActive: isActive,
                isSuspended: isSuspended,
                highlightQuery: highlightQuery,
                matchSnippet: matchSnippet,
                isFrameless: true
            )
            // [T-ios-session-list-equatable-jank] Gate parent-driven re-eval on
            // SessionRow's cheap custom ==.
            .equatable()
            .padding(.leading, inFolder ? 12 : 0)
        }
        .buttonStyle(SessionRowPressStyle(horizontalInset: PsycheMetrics.Sidebar.drawerCardMarginH))
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
        .overlay {
            if isRegeneratingTitle {
                ProgressView()
                    .padding(.trailing, PsycheSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .allowsHitTesting(false)
            }
        }
        .background { SessionHistoryMenuAnchorView(anchor: menuAnchor) }
        .onLongPressGesture(minimumDuration: 0.35) {
            showMenu(haptic: true)
        }
        .accessibilityAction(named: Text("More")) {
            showMenu(haptic: false)
        }
    }

    private func showMenu(haptic: Bool) {
        guard !sessionPreview.isPresented, let frame = menuAnchor.frameInWindow, !frame.isEmpty else { return }
        if haptic { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        sessionPreview.present(session: session, anchor: frame, actions: menuActions)
    }
}

/// Read the row's position only when opening its menu, without publishing
/// frame changes for every visible row as the List scrolls.
@MainActor
private final class SessionHistoryMenuAnchor {
    weak var view: UIView?

    var frameInWindow: CGRect? {
        guard let view, let window = view.window else { return nil }
        return view.convert(view.bounds, to: window)
    }
}

private struct SessionHistoryMenuAnchorView: UIViewRepresentable {
    let anchor: SessionHistoryMenuAnchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        anchor.view = view
    }
}

/// iPad / Mac (`splitList`) row: selected through `List(selection:)` + `.tag`.
struct SessionSplitRow: View {
    let session: ChatSession
    let isHighlighted: Bool
    let isActive: Bool
    let isSuspended: Bool
    let highlightQuery: String?
    let matchSnippet: String?
    let isRegeneratingTitle: Bool
    /// The id the context menu acts on: the real id for a persisted draft row,
    /// nil for a never-sent draft (no menu). See [T-ios-ipad-new-session-contextmenu-broken].
    let menuSid: String?
    let inFolder: Bool
    let isLastInFolder: Bool
    let menuActions: SessionMenuActionChannel

    private static let highlightFill = PsycheColors.bgSecondary

    var body: some View {
        let _ = HomeListPerf.rowBuilt()
        menuRow
        .tag(session.id)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(
            ZStack {
                if inFolder {
                    FolderMemberRowBackground(isLast: isLastInFolder)
                    // Flush selection band inside the group; the last member's
                    // band takes the container's bottom radii.
                    if isHighlighted {
                        UnevenRoundedRectangle(
                            topLeadingRadius: 0,
                            bottomLeadingRadius: isLastInFolder ? PsycheRadius.surface : 0,
                            bottomTrailingRadius: isLastInFolder ? PsycheRadius.surface : 0,
                            topTrailingRadius: 0,
                            style: .circular
                        )
                        .fill(Self.highlightFill)
                        .padding(.horizontal, PsycheSpacing.xsPlus + PsycheSpacing.px / 2)
                        .padding(.bottom, isLastInFolder ? PsycheSpacing.xs + PsycheSpacing.px / 2 : 0)
                    }
                } else {
                    RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
                        .fill(isHighlighted ? Self.highlightFill : Color.clear)
                        .padding(.horizontal, PsycheSpacing.xsPlus)
                        .padding(.vertical, PsycheSpacing.xxs)
                }
            }
        )
    }

    private var menuRow: some View {
        SessionRow(
            session: session,
            isHighlighted: isHighlighted,
            isActive: isActive,
            isSuspended: isSuspended,
            highlightQuery: highlightQuery,
            matchSnippet: matchSnippet
        )
        .equatable()
        .overlay {
            if isRegeneratingTitle {
                ZStack {
                    PsycheColors.bgCanvas.opacity(0.7)
                    ProgressView()
                }
            }
        }
        // [T-ios-selected-session-contextmenu] On the row CONTENT, below the
        // selection layer, so it fires on the selected row too (GH#30).
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: PsycheRadius.control))
        .contextMenu {
            if let menuSid {
                SessionContextMenu(
                    key: MenuKey(sid: menuSid, pinned: session.isPinned, title: session.title, filed: session.isFiled),
                    actions: menuActions
                )
                .equatable()
            }
        } preview: {
            if menuSid != nil {
                SessionMenuPreview(session: session, persistedID: menuSid)
            }
        }
    }
}

extension ChatSession {
    /// Stand-in for a row id that resolves to no session. Group ids come from
    /// `sessions` (plus the iPad draft, which sessionForRow resolves), so this
    /// should never render; it exists so a row is always exactly one view.
    /// HomeListPerf counts these as `nil` lookups.
    static func missingRowPlaceholder(_ id: String) -> ChatSession {
        ChatSession(id: id, title: nil, category: nil, modelId: "",
                    createdAt: .distantPast, updatedAt: .distantPast, lastMessage: nil)
    }
}

/// [T-nav-ghost-row-link] Press feedback for SessionStackRow's Button: the whole
/// row is the hit area and dims while pressed, standing in for the cell
/// highlight the hidden NavigationLink used to get. A custom style also keeps
/// List from tinting the row's text with the accent colour.
struct SessionRowPressStyle: ButtonStyle {
    var horizontalInset: CGFloat = PsycheSpacing.xsPlus

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: PsycheRadius.control)
                        .fill(PsycheColors.bgSecondary.opacity(0.55))
                        .padding(.horizontal, horizontalInset)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// Read-only preview used by the system's context-menu lift. The menu remains
/// a separate native surface below the transcript on iPhone.
struct SessionMenuPreview: View {
    let session: ChatSession
    var persistedID: String? = nil
    var remoteDeviceID: String? = nil

    @ObservedObject private var locks = SessionLockStore.shared
    @State private var excerpts: [SessionMenuExcerpt] = []

    private var isLocked: Bool {
        locks.isVisuallyLocked(session.id) || persistedID.map { locks.isVisuallyLocked($0) } == true
    }

    var body: some View {
        let width = min(328, UIScreen.main.bounds.width - 44)

        VStack(alignment: .leading, spacing: PsycheSpacing.md) {
            if isLocked {
                PsycheLabel("Locked", icon: .lock, iconSize: 16)
                    .font(PsycheTypography.titleSmall)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text(verbatim: session.title ?? AppLocalized("New Chat"))
                    .font(PsycheTypography.titleSmall)
                    .lineLimit(1)

                if !excerpts.isEmpty {
                    ForEach(excerpts.indices, id: \.self) { index in
                        let excerpt = excerpts[index]
                        excerptText(excerpt.text, isUser: excerpt.isUser, lineLimit: index == excerpts.endIndex - 1 ? 8 : 2)
                    }
                } else if let fallback = session.lastMessage, !fallback.isEmpty {
                    excerptText(String(fallback.prefix(1400)), isUser: false, lineLimit: 10)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(18)
        .frame(width: width, height: isLocked ? 130 : 286)
        .foregroundStyle(PsycheColors.textPrimary)
        .background(PsycheColors.bgCanvas)
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .task(id: isLocked) {
            excerpts = []
            guard !isLocked else { return }
            let loaded = await ChatStore.shared.loadSessionMenuExcerpt(sessionId: persistedID ?? session.id,
                                                                       deviceId: remoteDeviceID)
            guard !Task.isCancelled, !isLocked else { return }
            excerpts = loaded
        }
    }

    private func excerptText(_ text: String, isUser: Bool, lineLimit: Int) -> some View {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let content = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        return Text(content)
            .font(PsycheTypography.bodyMedium)
            .foregroundStyle(isUser ? PsycheColors.textSecondary : PsycheColors.textPrimary)
            .lineLimit(lineLimit)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, isUser ? 10 : 0)
            .padding(.vertical, isUser ? 8 : 0)
            .background(isUser ? PsycheColors.bgSecondary : .clear, in: RoundedRectangle(cornerRadius: 12))
    }
}
