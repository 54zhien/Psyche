import SwiftUI
import SafariServices

/// Sheet-side logging, so the lifecycle event that used to silently kill the device flow leaves a trace
/// next to the manager's own `[Copilot]` lines.
private let copilotOAuthLog = AppLogger(category: "CopilotOAuth")

/// Device-code login for GitHub Copilot (RFC 8628).
@available(iOS 16.0, *)
struct CopilotDeviceLoginSheet: View {
    let instanceId: String
    var onFinish: (Bool) -> Void

    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable {
        /// The risk notice.
        case consent
        case starting
        case awaitingUser(userCode: String, url: String)
        case success
        case failed(String)
    }

    /// Start on the notice only if it has not been accepted before; otherwise go straight to requesting a
    /// device code.
    @State private var phase: Phase = .consent
    @State private var copied = false
    @State private var loginTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: PsycheSpacing.xxl) {
                switch phase {
                case .consent:
                    consentBody

                case .starting:
                    ProgressView()
                    Text(AppLocalized("Contacting GitHub…"))
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)

                case let .awaitingUser(userCode, url):
                    awaitingBody(userCode: userCode, url: url)

                case .success:
                    PsycheIconView(systemName: "checkmark.circle.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(PsycheColors.connectionReady)
                        .accessibilityHidden(true)
                    Text(AppLocalized("Signed in"))
                        .font(PsycheTypography.titleMedium)
                        .foregroundStyle(PsycheColors.textPrimary)

                case let .failed(message):
                    PsycheIconView(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(PsycheColors.statusWarningText)
                        .accessibilityHidden(true)
                    Text(message)
                        .font(PsycheTypography.bodyMedium)
                        .foregroundStyle(PsycheColors.textSecondary)
                        .multilineTextAlignment(.center)
                    Button(AppLocalized("Try Again")) { start() }
                        .buttonStyle(PsychePrimaryCapsuleButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(PsycheSpacing.lg)
            .background(PsycheColors.bgCanvas)
            .navigationTitle(AppLocalized("GitHub Copilot Login"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(AppLocalized("Cancel")) { finish(false) }
                }
            }
        }
        .interactiveDismissDisabled(phase == .starting)
        .task {
            if CopilotConstants.hasAcceptedSignInConsent, phase == .consent {
                start()
            }
        }
        .onDisappear {
            copilotOAuthLog.info("[Copilot] login sheet disappeared — poll continues (Safari may be covering it)")
        }
    }

    /// The gate.
    @ViewBuilder
    private var consentBody: some View {
        ScrollView {
            VStack(spacing: PsycheSpacing.lg) {
                PsycheIconView(.exclamationShieldFilled, size: 32)
                    .foregroundStyle(PsycheColors.statusWarningText)
                    .frame(width: PsycheSpacing.s64, height: PsycheSpacing.s64)
                    .background(PsycheColors.statusWarningBg, in: Circle())
                    .accessibilityHidden(true)

                Text(AppLocalized("Notice regarding unofficial access"))
                    .font(PsycheTypography.titleMedium)
                    .foregroundStyle(PsycheColors.textPrimary)

                let cardShape = RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
                VStack(alignment: .leading, spacing: PsycheSpacing.md) {
                    disclaimerPoint(AppLocalized(
                        "This sign-in method is not officially authorized. Psyche is not affiliated with, endorsed by, or supported by GitHub, and this integration has not been reviewed or approved by GitHub.",
                        comment: "Copilot disclaimer: unofficial status"))
                    disclaimerPoint(AppLocalized(
                        "Authorization is performed using a client identity issued to a third-party developer tool rather than to Psyche, and it relies on service interfaces that are not published for this purpose.",
                        comment: "Copilot disclaimer: borrowed client identity and unpublished interfaces"))
                    disclaimerPoint(AppLocalized(
                        "Access may be withdrawn without notice. The provider may change or discontinue these interfaces at any time, which can cause requests to fail or this feature to stop working entirely.",
                        comment: "Copilot disclaimer: requests may fail or stop working"))
                    disclaimerPoint(AppLocalized(
                        "Use may violate the provider's terms of service and may result in rate limiting, suspension, or permanent termination of your Copilot entitlement or your GitHub account. Any such consequence applies to your account and cannot be reversed by Psyche.",
                        comment: "Copilot disclaimer: account suspension or termination risk"))
                    disclaimerPoint(AppLocalized(
                        "Use of an organization, enterprise, or production account is strongly discouraged. Please sign in with a personal account whose loss you are prepared to accept.",
                        comment: "Copilot disclaimer: not for org/enterprise/production accounts"))
                    disclaimerPoint(AppLocalized(
                        "Your access token is held in the iOS Keychain on this device and is transmitted only to the provider. Psyche does not collect it and does not route it through any server operated by us. A backup you export yourself may contain it.",
                        comment: "Copilot disclaimer: where the token goes"))
                    disclaimerPoint(AppLocalized(
                        "This feature is provided on an “as is” basis, without warranty of any kind. By continuing you confirm that you have read this notice and accept these risks entirely at your own discretion.",
                        comment: "Copilot disclaimer: as-is, user accepts the risk"))
                }
                .font(PsycheTypography.bodyMedium)
                .foregroundStyle(PsycheColors.textSecondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(PsycheSpacing.lg)
                .background(cardShape.fill(PsycheColors.bgCanvas))
                .overlay {
                    cardShape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                        .allowsHitTesting(false)
                }
            }
            .padding(.bottom, PsycheSpacing.sm)
        }

        Button {
            start()
        } label: {
            Text(AppLocalized("I have read and accept these terms",
                              comment: "Copilot disclaimer: explicit consent button"))
                .font(PsycheTypography.titleSmall)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(PsychePrimaryCapsuleButtonStyle())
    }

    /// One bullet of the notice.
    @ViewBuilder
    private func disclaimerPoint(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: PsycheSpacing.sm) {
            Text(verbatim: "•")
                .foregroundStyle(PsycheColors.textTertiary)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func awaitingBody(userCode: String, url: String) -> some View {
        Text(AppLocalized("1. Open the verification page — this copies the code\n2. Paste it to authorize Psyche"))
            .font(PsycheTypography.bodyMedium)
            .foregroundStyle(PsycheColors.textSecondary)
            .multilineTextAlignment(.center)

        let codeShape = RoundedRectangle(cornerRadius: PsycheRadius.control, style: .continuous)
        Button {
            UIPasteboard.general.string = userCode
            copied = true
        } label: {
            HStack(spacing: PsycheSpacing.sm) {
                Text(userCode)
                    .font(.system(.title, design: .monospaced).weight(.semibold))
                    .foregroundStyle(PsycheColors.textPrimary)
                PsycheIconView(systemName: copied ? "checkmark" : "doc.on.doc", size: 17)
                    .font(PsycheTypography.bodyLarge)
                    .foregroundStyle(copied ? PsycheColors.connectionReady : PsycheColors.iconSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, PsycheSpacing.md)
            .padding(.horizontal, PsycheSpacing.xl)
            .background(codeShape.fill(PsycheColors.bgCodeBlock))
            .overlay {
                codeShape.strokeBorder(PsycheColors.borderLight, lineWidth: PsycheSpacing.px)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(PsychePressableButtonStyle())
        .accessibilityLabel(copied ? AppLocalized("Copied") : AppLocalized("Copy"))

        Button {
            UIPasteboard.general.string = userCode
            copied = true
            if let u = URL(string: url) { presentSafari(u) }
        } label: {
            PsycheLabel(AppLocalized("Open verification page"), icon: .navBrowser, iconSize: 16)
                .font(PsycheTypography.titleSmall)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(PsychePrimaryCapsuleButtonStyle())

        HStack(spacing: PsycheSpacing.xsPlus) {
            ProgressView().controlSize(.small)
            Text(AppLocalized("Waiting for authorization…"))
                .font(PsycheTypography.sectionHeader)
                .foregroundStyle(PsycheColors.textSecondary)
        }
        .padding(.top, PsycheSpacing.xs)
    }

    private func start() {
        CopilotConstants.recordSignInConsent()
        loginTask?.cancel()
        copied = false
        phase = .starting
        loginTask = Task { @MainActor in
            do {
                let auth = try await CopilotOAuthManager.shared.requestDeviceAuthorization()
                if Task.isCancelled { return }
                phase = .awaitingUser(userCode: auth.userCode, url: auth.openURL)
                _ = try await CopilotOAuthManager.shared.pollForAccessToken(
                    auth: auth, instanceId: instanceId)
                if Task.isCancelled { return }
                phase = .success
                try? await Task.sleep(nanoseconds: 900_000_000)
                finish(true)
            } catch is CancellationError {
            } catch {
                if Task.isCancelled { return }
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func finish(_ success: Bool) {
        loginTask?.cancel()
        dismissPresentedSafari()
        onFinish(success)
        dismiss()
    }

    /// Dismiss the `SFSafariViewController` this sheet presented, if present.
    private func dismissPresentedSafari() {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController
        else { return }
        var topVC = root
        while let presented = topVC.presentedViewController { topVC = presented }
        if topVC is SFSafariViewController {
            topVC.dismiss(animated: true)
        }
    }

    /// In-app Safari, matching the other OAuth providers rather than jumping out to system Safari.
    private func presentSafari(_ url: URL) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first,
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return }
        var topVC = root
        while let presented = topVC.presentedViewController { topVC = presented }
        topVC.present(SFSafariViewController(url: url), animated: true)
    }
}
