import ActivityKit
import Foundation

/// ActivityKit attributes for the capture session Live Activity.
///
/// Shared between the main app (which updates the activity) and the
/// widget extension (which renders it on the lock screen / Dynamic Island).
struct CaptureActivityAttributes: ActivityAttributes {

    /// Static data set when the activity is created
    struct ContentState: Codable, Hashable {
        var mode: String           // "snap" or "monitor"
        var lastClipPreview: String // First 40 chars of last extracted text
        var clipCount: Int          // Total clips this session
        var isProcessing: Bool      // Currently running OCR
        var isError: Bool           // Session died unexpectedly
        var errorMessage: String?   // Description of the error
    }

    /// Set once when the Live Activity starts
    let sessionStartTime: Date
}
