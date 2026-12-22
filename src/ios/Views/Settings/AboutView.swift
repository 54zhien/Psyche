import SwiftUI
import UIKit

struct AboutView: View {
    private let appVersion: String = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }()

    /// When this binary was built, from the executable's modification date.
    private let environmentLine: String = {
        let osv = ProcessInfo.processInfo.operatingSystemVersion
        let os = "\(osv.majorVersion).\(osv.minorVersion).\(osv.patchVersion)"
        let idiom: String = switch UIDevice.current.userInterfaceIdiom {
        case .phone: "phone"
        case .pad: "pad"
        case .mac: "mac"
        case .tv: "tv"
        case .carPlay: "carPlay"
        case .vision: "vision"
        default: "unspecified"
        }
        #if targetEnvironment(macCatalyst)
        let built = "catalyst"
        #else
        let built = "ios"
        #endif
        let onMac = ProcessInfo.processInfo.isiOSAppOnMac
        let mode = onMac ? "iOSAppOnMac" : (built == "catalyst" ? "catalyst" : "device")
        return "\(mode) · \(idiom) · OS \(os) · built:\(built)"
    }()

    private let buildDate: String = {
        guard let url = Bundle.main.executableURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let mod = attrs[.modificationDate] as? Date
        else { return "unknown" }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return fmt.string(from: mod)
    }()

    var body: some View {
        PsycheSettingsScrollPage {
            brandingHeader
            PsycheSettingsNovaSection {
                detailsRow("Version", value: appVersion)
                PsycheSettingsNovaDivider()
                detailsRow("Built", value: buildDate)
                PsycheSettingsNovaDivider()
                detailsRow("Environment", value: environmentLine)
            }
            PsycheSettingsNovaSection("Licenses") {
                externalLink("Psyche License", url: "https://github.com/54zhien/Psyche/blob/main/LICENSE")
                PsycheSettingsNovaDivider()
                externalLink("Third-Party Licenses", url: "https://github.com/54zhien/Psyche/blob/main/THIRD_PARTY_LICENSES.md")
            }
            PsycheSettingsNovaSection("Links") {
                externalLink("GitHub Repository", url: "https://github.com/54zhien/Psyche")
                PsycheSettingsNovaDivider()
                externalLink("Report an Issue", url: "https://github.com/54zhien/Psyche/issues")
                PsycheSettingsNovaDivider()
                externalLink("Privacy Policy", url: "https://54zhien.github.io/Psyche/privacy-policy.html")
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var brandingHeader: some View {
        VStack(spacing: PsycheSpacing.sm) {
            let shape = RoundedRectangle(cornerRadius: PsycheRadius.surface, style: .continuous)
            PsycheAppIconPreview()
                .frame(width: 80, height: 80)
                .clipShape(shape)
                .overlay { shape.strokeBorder(PsycheSettingsHairline.strokeColor, lineWidth: PsycheSpacing.px) }
                .accessibilityHidden(true)
            Text("Psyche")
                .font(PsycheTypography.headlineSmall)
                .foregroundStyle(PsycheColors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text("Psyche is Your Fully Local, Fully Private On-Device Agent.")
                .font(PsycheTypography.bodyMedium)
                .foregroundStyle(PsycheColors.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, PsycheSpacing.lg)
        .multilineTextAlignment(.center)
    }

    private func detailsRow(_ title: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: PsycheSpacing.xxs) {
            Text(title)
                .font(PsycheTypography.bodyLarge)
                .foregroundStyle(PsycheColors.textPrimary)
            Text(verbatim: value)
                .font(PsycheTypography.bodySmall)
                .foregroundStyle(PsycheColors.textSecondary)
                .textSelection(.enabled)
        }
        .settingsNovaControlRow(minHeight: PsycheMetrics.Settings.navRowMinHeight)
    }

    private func externalLink(_ title: LocalizedStringKey, url: String) -> some View {
        Link(destination: URL(string: url)!) {
            PsycheSettingsNovaRowContent(title: title, subtitle: nil, systemImage: nil, tint: nil, showsDisclosure: false) {
                PsycheIconView(.externalLink, size: 17)
                    .foregroundStyle(PsycheColors.iconDisclosure)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(PsychePressableButtonStyle())
    }
}
