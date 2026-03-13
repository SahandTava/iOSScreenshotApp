import ReplayKit
import CoreVideo

/// ReplayKit Broadcast Upload Extension sample handler.
///
/// This is the core capture component. It receives every screen frame from iOS
/// and maintains a double-buffered shared memory region for the main app to read.
///
/// CRITICAL RULES:
///   1. processSampleBuffer must return in <1ms — never block
///   2. Never run OCR, VLM, or any ML inference in this extension
///   3. Never queue frames — always overwrite the latest
///   4. Memory budget: ~50MB total (Jetsam kill threshold)
///   5. The extension's only job: hold the latest frame and signal readiness
class SampleHandler: RPBroadcastSampleHandler {

    private var frameBuffer: FrameBuffer?
    private var changeDetector: ChangeDetector?
    private let sharedDefaults = UserDefaults(suiteName: AppConstants.appGroupID)

    // MARK: - Broadcast Lifecycle

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        // Initialize shared memory buffer
        frameBuffer = FrameBuffer()
        guard frameBuffer?.initialize() == true else {
            finishBroadcastWithError(NSError(
                domain: "com.clipcapture.broadcast",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to initialize shared frame buffer"]
            ))
            return
        }

        // Initialize change detector for Monitor mode
        changeDetector = ChangeDetector()

        // Register for snap requests from the main app
        DarwinNotificationCenter.shared.addObserver(
            name: AppConstants.Notifications.snapRequested
        ) { [weak self] in
            self?.handleSnapRequest()
        }

        // Register for mode changes
        DarwinNotificationCenter.shared.addObserver(
            name: AppConstants.Notifications.modeChanged
        ) { [weak self] in
            self?.handleModeChange()
        }

        // Mark session as active
        sharedDefaults?.set(true, forKey: AppConstants.UserDefaultsKeys.sessionActive)
        updateHeartbeat()

        // Start heartbeat timer (every 5 seconds)
        startHeartbeatTimer()
    }

    override func broadcastPaused() {
        // System paused the broadcast (e.g., phone call)
        // Keep buffer alive but stop processing
    }

    override func broadcastResumed() {
        // System resumed the broadcast
        updateHeartbeat()
    }

    override func broadcastFinished() {
        // Clean up
        DarwinNotificationCenter.shared.removeAllObservers()
        frameBuffer?.cleanup()
        frameBuffer = nil
        changeDetector = nil

        sharedDefaults?.set(false, forKey: AppConstants.UserDefaultsKeys.sessionActive)

        // Notify main app that session ended
        DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.sessionEnded)
    }

    // MARK: - Frame Processing

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        // Only process video frames
        guard sampleBufferType == .video else { return }

        // Write frame to shared memory buffer (double-buffered, non-blocking)
        frameBuffer?.writeFrame(sampleBuffer)

        // In Monitor mode, periodically check for significant screen changes
        if currentMode == .monitor {
            changeDetector?.checkForChange(sampleBuffer: sampleBuffer) { [weak self] in
                // Screen changed significantly — notify main app
                DarwinNotificationCenter.shared.post(
                    name: AppConstants.Notifications.significantChange
                )
                self?.updateHeartbeat()
            }
        }

        // Update heartbeat periodically (not every frame — every ~120 frames ≈ 1 second)
        frameCounter += 1
        if frameCounter % 120 == 0 {
            updateHeartbeat()
        }
    }

    // MARK: - Snap Handling

    private func handleSnapRequest() {
        // The main app wants the current frame.
        // The frame is already in shared memory (written by processSampleBuffer).
        // We just need to confirm it's safe to read.

        guard let buffer = frameBuffer, buffer.isReady else {
            // No frame available yet — this shouldn't happen in practice
            // because processSampleBuffer is called continuously
            return
        }

        // Signal that the frame is ready and safe to read
        DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.frameReady)
    }

    // MARK: - Mode Management

    private var currentMode: AppConstants.CaptureMode {
        guard let modeString = sharedDefaults?.string(forKey: AppConstants.UserDefaultsKeys.captureMode),
              let mode = AppConstants.CaptureMode(rawValue: modeString) else {
            return .snap // Default
        }
        return mode
    }

    private func handleModeChange() {
        let newMode = currentMode
        changeDetector?.reset() // Clear previous change detection state on mode switch

        if newMode == .monitor {
            let interval = sharedDefaults?.double(forKey: AppConstants.UserDefaultsKeys.monitorInterval) ?? 2.0
            let threshold = sharedDefaults?.integer(forKey: AppConstants.UserDefaultsKeys.changeThreshold)
            changeDetector?.configure(
                samplingInterval: interval,
                changeThreshold: threshold != 0 ? threshold : 8
            )
        }
    }

    // MARK: - Heartbeat

    private var frameCounter: UInt64 = 0
    private var heartbeatTimer: DispatchSourceTimer?

    private func updateHeartbeat() {
        sharedDefaults?.set(
            Date().timeIntervalSince1970,
            forKey: AppConstants.UserDefaultsKeys.extensionHeartbeat
        )
    }

    private func startHeartbeatTimer() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            self?.updateHeartbeat()
        }
        timer.resume()
        heartbeatTimer = timer
    }
}
