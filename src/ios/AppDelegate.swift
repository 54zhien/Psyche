//
//  AppDelegate.swift
//  Psyche
//

import CoreLocation
import UIKit

private let logger = AppLogger(category: "AppDelegate")

final class AppDelegate: NSObject, UIApplicationDelegate {

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        if #available(iOS 17.0, *), !BackgroundKeepAliveManager.debugAutoRetractDisabled {
            CLBackgroundActivitySession().invalidate()
        }

        do {
            let osv = ProcessInfo.processInfo.operatingSystemVersion
            #if targetEnvironment(macCatalyst)
            let built = "catalyst"
            #else
            let built = "ios"
            #endif
            let onMac = ProcessInfo.processInfo.isiOSAppOnMac
            let mode = onMac ? "iOSAppOnMac" : (built == "catalyst" ? "catalyst" : "device")
            logger.info("[Env] mode=\(mode) idiom=\(UIDevice.current.userInterfaceIdiom.rawValue) "
                + "os=\(osv.majorVersion).\(osv.minorVersion).\(osv.patchVersion) "
                + "built=\(built) model=\(UIDevice.current.model)")
        }

        ShortcutNotificationDelegate.shared.register()
        Task { @MainActor in
            _ = UserAskCenter.shared
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            await UserAskCenter.shared.recoverAll()
        }

        Task { @MainActor in
            QuickActionRouter.registerShortcutItems()
        }
        logger.info("didFinishLaunching (scene-based; shortcut routing happens in SceneDelegate)")
        return true
    }

    /// Tell UIKit to instantiate our `SceneDelegate` for every window scene.
    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }

    /// UIKit delivers `applicationWillTerminate` only to the UIApplicationDelegate - never to a
    /// UIWindowSceneDelegate.
    func applicationWillTerminate(_ application: UIApplication) {
        Self.performTerminationCleanup()
    }

    /// The one clean-exit cleanup sequence, kept separate from the delegate method so a test can pin both
    /// calls without a live UIApplication.
    @MainActor
    static func performTerminationCleanup() {
        CrashReporter.shared.onWillTerminate()
        BackgroundKeepAliveManager.shared.prepareForTermination()
    }
}

/// Receives Home Screen Quick Action events in a scene-based SwiftUI app.
final class SceneDelegate: NSObject, UIWindowSceneDelegate {

    /// Required by UIWindowSceneDelegate.
    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let item = connectionOptions.shortcutItem {
            logger.info("scene willConnectTo: cold-launch shortcut type=\(item.type)")
            Task { @MainActor in
                _ = QuickActionRouter.shared.handle(item)
            }
        } else {
            logger.info("scene willConnectTo (no shortcut)")
        }
        if !connectionOptions.urlContexts.isEmpty {
            Self.handleURLContexts(connectionOptions.urlContexts, phase: "willConnectTo")
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        logger.info("windowScene performActionFor type=\(shortcutItem.type)")
        Task { @MainActor in
            let handled = QuickActionRouter.shared.handle(shortcutItem)
            completionHandler(handled)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        Self.handleURLContexts(URLContexts, phase: "openURLContexts")
    }

    /// Route each opened URL through the shared import pipeline, mirroring PsycheApp's `.onOpenURL`.
    private static func handleURLContexts(_ contexts: Set<UIOpenURLContext>, phase: String) {
        for context in contexts {
            let url = context.url
            logger.info("[Share] scene \(phase) URL: \(url.absoluteString)")
            Task { @MainActor in
                let coordinator = ShareCoordinator.shared
                if BackupOpenRouter.handle(url) {
                } else if ExternalFileImporter.canIngest(url) {
                    ExternalFileImporter.ingest(url, into: coordinator)
                } else {
                    DeepLinkRouter.handle(url: url, shareCoordinator: coordinator)
                }
            }
        }
    }
}
