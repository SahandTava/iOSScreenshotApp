import UIKit

/// Root tab bar controller for the main app.
///
/// Tabs:
///   0. Session — arm/disarm capture, mode toggle, status
///   1. Clips — chronological history, search, copy
///   2. Settings — language, pipeline, storage, models
final class MainTabBarController: UITabBarController {

    private let clipStore: ClipStore

    init(clipStore: ClipStore) {
        self.clipStore = clipStore
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let sessionVC = UINavigationController(
            rootViewController: SessionViewController(clipStore: clipStore)
        )
        sessionVC.tabBarItem = UITabBarItem(
            title: "Capture",
            image: UIImage(systemName: "record.circle"),
            selectedImage: UIImage(systemName: "record.circle.fill")
        )

        let clipsVC = UINavigationController(
            rootViewController: ClipHistoryViewController(clipStore: clipStore)
        )
        clipsVC.tabBarItem = UITabBarItem(
            title: "Clips",
            image: UIImage(systemName: "doc.on.clipboard"),
            selectedImage: UIImage(systemName: "doc.on.clipboard.fill")
        )

        let settingsVC = UINavigationController(
            rootViewController: SettingsViewController(clipStore: clipStore)
        )
        settingsVC.tabBarItem = UITabBarItem(
            title: "Settings",
            image: UIImage(systemName: "gear"),
            selectedImage: UIImage(systemName: "gear")
        )

        viewControllers = [sessionVC, clipsVC, settingsVC]
    }
}
