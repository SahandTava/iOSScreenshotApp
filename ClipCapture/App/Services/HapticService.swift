import UIKit
import AVFoundation

/// Manages haptic feedback for capture events.
///
/// Critical UX detail: The haptic feedback is what makes the Action Button snap
/// feel "magical" vs. "janky." Two setup steps are essential:
///
///   1. Call prepare() BEFORE the frame capture completes (pre-spins the Taptic Engine)
///   2. Call setAllowHapticsAndSystemSoundsDuringRecording(true) at app boot
///      (otherwise haptics are silently suppressed during .playAndRecord audio sessions)
final class HapticService {

    private let snapGenerator = UIImpactFeedbackGenerator(style: .medium)
    private let errorGenerator = UINotificationFeedbackGenerator()

    /// Call once at app launch to enable haptics during audio recording sessions
    func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        } catch {
            // Non-fatal — haptics will still work when no audio session is active
        }
    }

    /// Pre-spin the Taptic Engine. Call this as early as possible in the snap flow
    /// (immediately when the App Intent fires, before waiting for the frame).
    ///
    /// Without this, the first haptic has a ~500ms cold-start delay.
    func prepareForSnap() {
        snapGenerator.prepare()
    }

    /// Fire the snap confirmation haptic. Call when the frame is captured and OCR begins.
    func snapConfirmed() {
        snapGenerator.impactOccurred()
    }

    /// Fire an error haptic. Call when the snap fails (extension dead, frame unavailable).
    func snapFailed() {
        errorGenerator.notificationOccurred(.error)
    }

    /// Fire a light haptic for clipboard copy confirmation
    func clipCopied() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }
}
