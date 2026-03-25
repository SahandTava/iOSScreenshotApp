import AppIntents
import UIKit

/// App Intent triggered by the Action Button to capture a single frame.
///
/// This intent runs entirely in the background without launching the app's UI.
/// Flow: Action Button → this intent → Darwin notification to extension →
///       extension confirms frame → main app reads frame → OCR → clipboard
///
/// Configuration: Settings → Action Button → Shortcut → "ClipCapture Snap"
struct SnapFrameIntent: AppIntent {

    static let title: LocalizedStringResource = "Snap Screen"
    static let description = IntentDescription("Capture the current screen and extract text")

    /// Do not open the app's UI when this intent fires
    static let openAppWhenRun = false

    /// The intent should complete quickly — it just triggers the pipeline
    func perform() async throws -> some IntentResult {
        // 1. Pre-spin the haptic engine for lowest-latency feedback
        let hapticGenerator = await UIImpactFeedbackGenerator(style: .medium)
        await hapticGenerator.prepare()

        // 2. Send snap request to the broadcast extension
        DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.snapRequested)

        // 3. Wait for frame-ready confirmation (with timeout)
        let frameReceived = await waitForFrameReady(timeout: 0.5)

        if frameReceived {
            // 4. Trigger the extraction pipeline
            //    The PipelineCoordinator handles: read frame → OCR → save clip → clipboard
            //    This is done via a notification/callback to the running app process
            await hapticGenerator.impactOccurred()

            // Post internal notification for PipelineCoordinator to pick up
            // (In practice, this would be wired to the app's pipeline coordinator)
            NotificationCenter.default.post(
                name: .init("com.clipcapture.internal.processFrame"),
                object: nil
            )
        } else {
            // Extension didn't respond — session may be dead
            // Fire a different haptic to indicate failure
            let errorGenerator = await UINotificationFeedbackGenerator()
            await errorGenerator.notificationOccurred(.error)
        }

        return .result()
    }

    // MARK: - Private

    /// Wait for the frame-ready Darwin notification with a timeout
    private func waitForFrameReady(timeout: TimeInterval) async -> Bool {
        return await withCheckedContinuation { continuation in
            var resumed = false

            // Register for frame-ready notification
            DarwinNotificationCenter.shared.addObserver(
                name: AppConstants.Notifications.frameReady
            ) {
                guard !resumed else { return }
                resumed = true
                DarwinNotificationCenter.shared.removeObserver(
                    name: AppConstants.Notifications.frameReady
                )
                continuation.resume(returning: true)
            }

            // Timeout
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard !resumed else { return }
                resumed = true
                DarwinNotificationCenter.shared.removeObserver(
                    name: AppConstants.Notifications.frameReady
                )
                continuation.resume(returning: false)
            }
        }
    }
}

// MARK: - App Shortcut Provider

/// Makes ClipCapture intents available as App Shortcuts for the Action Button
struct ClipCaptureShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SnapFrameIntent(),
            phrases: [
                "Snap screen with \(.applicationName)",
                "Capture text with \(.applicationName)",
                "Extract text with \(.applicationName)"
            ],
            shortTitle: "Snap Screen",
            systemImageName: "text.viewfinder"
        )
        AppShortcut(
            intent: ToggleModeIntent(),
            phrases: [
                "Toggle mode with \(.applicationName)",
                "Switch capture mode with \(.applicationName)"
            ],
            shortTitle: "Toggle Mode",
            systemImageName: "arrow.triangle.2.circlepath"
        )
    }
}
