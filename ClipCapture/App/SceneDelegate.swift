import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }

        let window = UIWindow(windowScene: windowScene)

        let appDelegate = UIApplication.shared.delegate as! AppDelegate

        // Check if onboarding is needed
        let hasCompletedOnboarding = UserDefaults.standard.bool(forKey: "hasCompletedOnboarding")

        if hasCompletedOnboarding {
            window.rootViewController = MainTabBarController(clipStore: appDelegate.clipStore)
        } else {
            let onboarding = OnboardingViewController()
            onboarding.onComplete = { [weak self] in
                UserDefaults.standard.set(true, forKey: "hasCompletedOnboarding")
                self?.window?.rootViewController = MainTabBarController(clipStore: appDelegate.clipStore)
            }
            window.rootViewController = onboarding
        }

        self.window = window
        window.makeKeyAndVisible()
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        // Handle clipcapture:// URL scheme
        for context in URLContexts {
            handleURL(context.url)
        }
    }

    private func handleURL(_ url: URL) {
        guard url.scheme == "clipcapture" else { return }

        switch url.host {
        case "clip":
            // clipcapture://clip/<uuid> — open clip detail
            if let uuidString = url.pathComponents.last,
               let _ = UUID(uuidString: uuidString) {
                // Navigate to clip detail
                if let tabBar = window?.rootViewController as? MainTabBarController {
                    tabBar.selectedIndex = 1 // Clip history tab
                }
            }
        case "broadcast":
            // clipcapture://broadcast — open session screen
            if let tabBar = window?.rootViewController as? MainTabBarController {
                tabBar.selectedIndex = 0
            }
        default:
            break
        }
    }
}
