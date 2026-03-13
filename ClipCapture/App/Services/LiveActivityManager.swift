import ActivityKit
import Foundation

/// Manages the capture session Live Activity and Dynamic Island display.
///
/// Creates the Live Activity when a broadcast session starts, updates it
/// on each snap/mode change, and ends it when the session stops.
final class LiveActivityManager {

    private var currentActivity: Activity<CaptureActivityAttributes>?
    private var clipCount = 0

    /// Start a new Live Activity for the capture session
    func startSession() {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        let attributes = CaptureActivityAttributes(sessionStartTime: Date())
        let initialState = CaptureActivityAttributes.ContentState(
            mode: "snap",
            lastClipPreview: "",
            clipCount: 0,
            isProcessing: false,
            isError: false,
            errorMessage: nil
        )

        let content = ActivityContent(state: initialState, staleDate: nil)

        do {
            currentActivity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil // No push updates for local-only activity
            )
            clipCount = 0
        } catch {
            // Live Activity creation failed — non-fatal, app works without it
        }
    }

    /// Update the Live Activity when a snap begins (processing state)
    func snapStarted() {
        guard let activity = currentActivity else { return }

        let state = CaptureActivityAttributes.ContentState(
            mode: currentMode(),
            lastClipPreview: activity.content.state.lastClipPreview,
            clipCount: clipCount,
            isProcessing: true,
            isError: false,
            errorMessage: nil
        )

        Task {
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    /// Update the Live Activity when a snap completes
    func snapCompleted(textPreview: String) {
        guard let activity = currentActivity else { return }
        clipCount += 1

        let preview = String(textPreview.prefix(40))
        let state = CaptureActivityAttributes.ContentState(
            mode: currentMode(),
            lastClipPreview: preview,
            clipCount: clipCount,
            isProcessing: false,
            isError: false,
            errorMessage: nil
        )

        Task {
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    /// Update the Live Activity when the mode changes
    func modeChanged() {
        guard let activity = currentActivity else { return }

        let state = CaptureActivityAttributes.ContentState(
            mode: currentMode(),
            lastClipPreview: activity.content.state.lastClipPreview,
            clipCount: clipCount,
            isProcessing: false,
            isError: false,
            errorMessage: nil
        )

        Task {
            await activity.update(ActivityContent(state: state, staleDate: nil))
        }
    }

    /// Update the Live Activity to show an error (session died)
    func sessionError(message: String) {
        guard let activity = currentActivity else { return }

        let state = CaptureActivityAttributes.ContentState(
            mode: currentMode(),
            lastClipPreview: "",
            clipCount: clipCount,
            isProcessing: false,
            isError: true,
            errorMessage: message
        )

        Task {
            await activity.update(
                ActivityContent(state: state, staleDate: Date().addingTimeInterval(300)),
                alertConfiguration: AlertConfiguration(
                    title: "Capture Stopped",
                    body: message,
                    sound: .default
                )
            )
        }
    }

    /// End the Live Activity (session stopped normally)
    func endSession() {
        guard let activity = currentActivity else { return }

        let finalState = CaptureActivityAttributes.ContentState(
            mode: currentMode(),
            lastClipPreview: "",
            clipCount: clipCount,
            isProcessing: false,
            isError: false,
            errorMessage: nil
        )

        Task {
            await activity.end(
                ActivityContent(state: finalState, staleDate: nil),
                dismissalPolicy: .immediate
            )
        }
        currentActivity = nil
    }

    // MARK: - Helpers

    private func currentMode() -> String {
        let defaults = UserDefaults(suiteName: AppConstants.appGroupID)
        return defaults?.string(forKey: AppConstants.UserDefaultsKeys.captureMode) ?? "snap"
    }
}
