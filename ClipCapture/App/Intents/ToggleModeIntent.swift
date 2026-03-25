import AppIntents
import UIKit

/// App Intent for cycling capture modes via the Action Button (double-press shortcut).
///
/// Cycles: snap → monitor → snap
/// Reads/writes the mode in shared UserDefaults so the broadcast extension picks it up.
struct ToggleModeIntent: AppIntent {

    static let title: LocalizedStringResource = "Toggle Capture Mode"
    static let description = IntentDescription("Switch between Snap and Monitor capture modes")

    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let defaults = UserDefaults(suiteName: AppConstants.appGroupID)
        let currentRaw = defaults?.string(forKey: AppConstants.UserDefaultsKeys.captureMode) ?? AppConstants.CaptureMode.snap.rawValue

        let newMode: AppConstants.CaptureMode
        switch currentRaw {
        case AppConstants.CaptureMode.snap.rawValue:
            newMode = .monitor
        default:
            newMode = .snap
        }

        // Persist the new mode
        defaults?.set(newMode.rawValue, forKey: AppConstants.UserDefaultsKeys.captureMode)

        // Notify the broadcast extension
        DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.modeChanged)

        // Haptic feedback for mode switch
        let generator = await UIImpactFeedbackGenerator(style: .rigid)
        await generator.prepare()
        await generator.impactOccurred()

        return .result(value: newMode.rawValue)
    }
}
