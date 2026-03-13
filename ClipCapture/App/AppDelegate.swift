import UIKit
import AVFoundation

@main
class AppDelegate: UIResponder, UIApplicationDelegate {

    // MARK: - Services (shared across the app)

    let hapticService = HapticService()
    var clipStore: ClipStore!
    var sharedMemoryReader: SharedMemoryManager!
    var pipelineCoordinator: PipelineCoordinator!
    let liveActivityManager = LiveActivityManager()
    let pipController = PiPController()
    var monitorModeManager: MonitorModeManager!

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

        // 6. Initialize monitor mode manager
        monitorModeManager = MonitorModeManager(pipelineCoordinator: pipelineCoordinator)

        // 7. Ensure frames directory exists
        try? FileManager.default.createDirectory(
            at: AppConstants.framesDirectoryURL,
            withIntermediateDirectories: true
        )

        // 8. Register for internal snap processing notification
        //    (fired by SnapFrameIntent when a frame is ready)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleProcessFrame),
            name: .init("com.clipcapture.internal.processFrame"),
            object: nil
        )

        // 9. Register for session-ended Darwin notification
        DarwinNotificationCenter.shared.addObserver(
            name: AppConstants.Notifications.sessionEnded
        ) { [weak self] in
            self?.handleSessionEnded()
        }

        // 10. Register for mode changes to start/stop monitor manager
        DarwinNotificationCenter.shared.addObserver(
            name: AppConstants.Notifications.modeChanged
        ) { [weak self] in
            self?.handleModeChanged()
        }

        // 11. Register for thermal shutdown notification
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleThermalShutdown),
            name: .init("com.clipcapture.internal.thermalShutdown"),
            object: nil
        )

        // 12. Check if a session was running before app was killed
        checkSessionState()

        // 13. Prepare PiP infrastructure (but don't start it)
        pipController.prepare()

        // 14. Set default settings if not already set
        setDefaultSettings()

        return true
    }

    // MARK: - Frame Processing

    @objc private func handleProcessFrame() {
        hapticService.prepareForSnap()
        liveActivityManager.snapStarted()

        Task {
            let mode = currentCaptureMode()
            await pipelineCoordinator.processCurrentFrame(mode: mode)

            // Get the latest clip for preview
            let clips = clipStore.fetchRecentClips(limit: 1)
            if let latestClip = clips.first {
                let text = bestTextFromClip(latestClip)
                liveActivityManager.snapCompleted(textPreview: text)

                // Update PiP
                pipController.content.lastClipText = text
                pipController.content.clipCount += 1
                pipController.content.isProcessing = false
            }

            hapticService.snapConfirmed()
        }
    }

    private func handleSessionEnded() {
        DispatchQueue.main.async { [weak self] in
            let defaults = UserDefaults(suiteName: AppConstants.appGroupID)
            defaults?.set(false, forKey: AppConstants.UserDefaultsKeys.sessionActive)

            self?.liveActivityManager.sessionError(message: "Capture session ended unexpectedly. Tap to re-arm.")
            self?.monitorModeManager.stop()

            self?.pipController.content.isArmed = false
        }
    }

    private func handleModeChanged() {
        let mode = currentCaptureMode()
        liveActivityManager.modeChanged()

        switch mode {
        case .snap:
            monitorModeManager.stop()
        case .monitor:
            monitorModeManager.start()
        }

        pipController.content.mode = mode.rawValue.uppercased()
    }

    @objc private func handleThermalShutdown() {
        liveActivityManager.sessionError(message: "Monitor paused due to device temperature.")
    }

    // MARK: - Session State Recovery

    private func checkSessionState() {
        let defaults = UserDefaults(suiteName: AppConstants.appGroupID)
        let isActive = defaults?.bool(forKey: AppConstants.UserDefaultsKeys.sessionActive) ?? false

        if isActive {
            // Session was running — check if extension is still alive
            let lastHeartbeat = defaults?.double(forKey: AppConstants.UserDefaultsKeys.extensionHeartbeat) ?? 0
            let age = Date().timeIntervalSince1970 - lastHeartbeat

            if age < 15 {
                // Extension is alive — resume session
                liveActivityManager.startSession()
                pipController.content.isArmed = true

                // Start monitor if that was the active mode
                if currentCaptureMode() == .monitor {
                    monitorModeManager.start()
                }
            } else {
                // Extension is dead — mark session as ended
                defaults?.set(false, forKey: AppConstants.UserDefaultsKeys.sessionActive)
            }
        }
    }

    // MARK: - Default Settings

    private func setDefaultSettings() {
        let defaults = UserDefaults(suiteName: AppConstants.appGroupID)

        if defaults?.string(forKey: AppConstants.UserDefaultsKeys.captureMode) == nil {
            defaults?.set("snap", forKey: AppConstants.UserDefaultsKeys.captureMode)
        }
        if defaults?.string(forKey: AppConstants.UserDefaultsKeys.languagePreset) == nil {
            defaults?.set("zh_first", forKey: AppConstants.UserDefaultsKeys.languagePreset)
        }
        if defaults?.double(forKey: AppConstants.UserDefaultsKeys.monitorInterval) == 0 {
            defaults?.set(2.0, forKey: AppConstants.UserDefaultsKeys.monitorInterval)
        }
        if defaults?.integer(forKey: AppConstants.UserDefaultsKeys.changeThreshold) == 0 {
            defaults?.set(8, forKey: AppConstants.UserDefaultsKeys.changeThreshold)
        }

        // Standard defaults
        let standard = UserDefaults.standard
        if !standard.bool(forKey: "defaultsInitialized") {
            standard.set(true, forKey: "useAccurateForSnap")
            standard.set(true, forKey: "autoTier2")
            standard.set(false, forKey: "autoVLMRefine")
            standard.set(false, forKey: "textOnlyMode")
            standard.set(true, forKey: "defaultsInitialized")
        }
    }

    // MARK: - Helpers

    private func currentCaptureMode() -> AppConstants.CaptureMode {
        let defaults = UserDefaults(suiteName: AppConstants.appGroupID)
        let modeString = defaults?.string(forKey: AppConstants.UserDefaultsKeys.captureMode) ?? "snap"
        return AppConstants.CaptureMode(rawValue: modeString) ?? .snap
    }

    private func bestTextFromClip(_ clip: NSManagedObject) -> String {
        guard let derivates = clip.value(forKey: "derivates") as? Set<NSManagedObject> else {
            return ""
        }
        let priority = ["vlmRefined", "documentStructured", "visionAccurate", "visionFast"]
        for type in priority {
            if let d = derivates.first(where: { ($0.value(forKey: "type") as? String) == type }),
               let text = d.value(forKey: "text") as? String, !text.isEmpty {
                return text
            }
        }
        return ""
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
