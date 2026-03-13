import UIKit
import AVFoundation

@main
class AppDelegate: UIResponder, UIApplicationDelegate {

    let hapticService = HapticService()
    var clipStore: ClipStore!
    var sharedMemoryReader: SharedMemoryManager!
    var pipelineCoordinator: PipelineCoordinator!

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {

        // 1. Configure audio session for haptic compatibility
        //    MUST be done before any PiP/audio setup
        hapticService.configureAudioSession()

        // 2. Initialize Core Data clip store
        clipStore = ClipStore()

        // 3. Purge old persistent history (housekeeping)
        clipStore.purgeOldHistory(olderThan: 7)

        // 4. Initialize shared memory reader
        sharedMemoryReader = SharedMemoryManager()

        // 5. Initialize pipeline coordinator
        pipelineCoordinator = PipelineCoordinator(
            clipStore: clipStore,
            sharedMemoryReader: sharedMemoryReader
        )

        // 6. Ensure frames directory exists
        try? FileManager.default.createDirectory(
            at: AppConstants.framesDirectoryURL,
            withIntermediateDirectories: true
        )

        // 7. Register for internal snap processing notification
        //    (fired by SnapFrameIntent when a frame is ready)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleProcessFrame),
            name: .init("com.clipcapture.internal.processFrame"),
            object: nil
        )

        // 8. Register for session-ended Darwin notification
        DarwinNotificationCenter.shared.addObserver(
            name: AppConstants.Notifications.sessionEnded
        ) { [weak self] in
            self?.handleSessionEnded()
        }

        // 9. Register for significant-change Darwin notification (Monitor mode)
        DarwinNotificationCenter.shared.addObserver(
            name: AppConstants.Notifications.significantChange
        ) { [weak self] in
            self?.handleSignificantChange()
        }

        return true
    }

    // MARK: - Frame Processing

    @objc private func handleProcessFrame() {
        Task {
            let mode = currentCaptureMode()
            await pipelineCoordinator.processCurrentFrame(mode: mode)
        }
    }

    private func handleSignificantChange() {
        // Monitor mode detected a screen change — process the frame
        Task {
            await pipelineCoordinator.processCurrentFrame(mode: .monitor)
        }
    }

    private func handleSessionEnded() {
        // Broadcast session ended — update UI state
        let defaults = UserDefaults(suiteName: AppConstants.appGroupID)
        defaults?.set(false, forKey: AppConstants.UserDefaultsKeys.sessionActive)

        // TODO: Update Live Activity to alert state
        // TODO: Update Session Screen UI
    }

    // MARK: - Helpers

    private func currentCaptureMode() -> AppConstants.CaptureMode {
        let defaults = UserDefaults(suiteName: AppConstants.appGroupID)
        let modeString = defaults?.string(forKey: AppConstants.UserDefaultsKeys.captureMode) ?? "snap"
        return AppConstants.CaptureMode(rawValue: modeString) ?? .snap
    }

    // MARK: - UISceneSession

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }
}
