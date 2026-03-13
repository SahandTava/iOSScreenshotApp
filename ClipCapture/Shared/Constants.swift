import Foundation

/// Centralized constants shared across all targets (Main App, Broadcast Extension, Keyboard Extension)
enum AppConstants {
    /// App Group identifier — must match the entitlement in all targets
    static let appGroupID = "group.com.clipcapture.shared"

    /// Shared container URL for the App Group
    static var sharedContainerURL: URL {
        guard let url = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: appGroupID
        ) else {
            fatalError("App Group container not available. Check entitlements.")
        }
        return url
    }

    /// Core Data store filename within the shared container
    static let coreDataStoreName = "ClipCapture.sqlite"

    /// Core Data store URL
    static var coreDataStoreURL: URL {
        sharedContainerURL.appendingPathComponent(coreDataStoreName)
    }

    /// Directory for stored source frame JPEGs
    static var framesDirectoryURL: URL {
        sharedContainerURL.appendingPathComponent("frames", isDirectory: true)
    }

    /// Shared memory buffer file for frame transfer
    static var frameBufferURL: URL {
        sharedContainerURL.appendingPathComponent("capture/frame_buffer")
    }

    // MARK: - Darwin Notification Names

    enum Notifications {
        /// Main App → Extension: "grab the current frame"
        static let snapRequested = "com.clipcapture.snap_requested"

        /// Extension → Main App: "frame is written and safe to read"
        static let frameReady = "com.clipcapture.frame_ready"

        /// Extension → Main App: "screen content changed significantly (Monitor mode)"
        static let significantChange = "com.clipcapture.significant_change"

        /// Extension → Main App: "broadcast session stopped"
        static let sessionEnded = "com.clipcapture.session_ended"

        /// Main App → Extension: "user switched modes (read new mode from UserDefaults)"
        static let modeChanged = "com.clipcapture.mode_changed"

        /// Main App → Keyboard: "new clip saved (supplement to Core Data notification)"
        static let storeUpdated = "com.clipcapture.store_updated"
    }

    // MARK: - UserDefaults Keys (shared via App Group)

    enum UserDefaultsKeys {
        static let captureMode = "capture_mode"
        static let monitorInterval = "monitor_interval"
        static let changeThreshold = "change_threshold"
        static let languagePreset = "language_preset"
        static let extensionHeartbeat = "extension_heartbeat"
        static let sessionActive = "session_active"
        static let processingInProgress = "processing_in_progress"
        static let lastHistoryToken = "last_history_token"
    }

    // MARK: - Frame Buffer Layout

    enum FrameBuffer {
        /// Magic number to validate buffer integrity
        static let magic: UInt32 = 0xCC_F4_A3_E1

        /// Current buffer format version
        static let version: UInt32 = 1

        /// Header size (page-aligned)
        static let headerSize = 256

        /// iPhone 17 Pro display dimensions
        static let frameWidth = 2622
        static let frameHeight = 1206
        static let bytesPerPixel = 4 // BGRA
        static let bytesPerRow = frameWidth * bytesPerPixel // May need alignment padding

        /// Size of a single frame slot
        static var frameSlotSize: Int {
            bytesPerRow * frameHeight
        }

        /// Total buffer size (header + 2 frame slots for double buffering)
        static var totalBufferSize: Int {
            headerSize + (frameSlotSize * 2)
        }

        // Header field offsets
        static let offsetMagic = 0
        static let offsetVersion = 4
        static let offsetActiveSlot = 8
        static let offsetSlotState0 = 12
        static let offsetSlotState1 = 16
        static let offsetWidth = 20
        static let offsetHeight = 24
        static let offsetBytesPerRow = 28
        static let offsetPixelFormat = 32
        static let offsetTimestamp = 36
        static let offsetOrientation = 44
        static let offsetFrameCounter = 48
        static let offsetPHashCurrent = 56
        static let offsetPHashPrevious = 64

        /// Slot states
        static let slotEmpty: UInt32 = 0
        static let slotWriting: UInt32 = 1
        static let slotReady: UInt32 = 2
    }

    // MARK: - Capture Modes

    enum CaptureMode: String {
        case snap = "snap"
        case monitor = "monitor"
        // Future: case guided = "guided"
    }

    // MARK: - Language Presets

    enum LanguagePreset: String, CaseIterable {
        case zhFirst = "zh_first"
        case enFirst = "en_first"
        case deFirst = "de_first"
        case auto = "auto"

        var recognitionLanguages: [String] {
            switch self {
            case .zhFirst: return ["zh-Hans", "zh-Hant", "en", "de"]
            case .enFirst: return ["en", "de", "zh-Hans", "zh-Hant"]
            case .deFirst: return ["de", "en", "zh-Hans"]
            case .auto: return [] // Use automaticallyDetectsLanguage
            }
        }

        var displayName: String {
            switch self {
            case .zhFirst: return "Chinese First"
            case .enFirst: return "English First"
            case .deFirst: return "German First"
            case .auto: return "Auto-detect"
            }
        }
    }

    // MARK: - Extraction Derivate Types

    enum DerivateType: String {
        case visionFast = "visionFast"
        case visionAccurate = "visionAccurate"
        case documentStructured = "documentStructured"
        case vlmRefined = "vlmRefined"

        /// Priority for display — higher number = preferred when available
        var displayPriority: Int {
            switch self {
            case .visionFast: return 1
            case .visionAccurate: return 2
            case .documentStructured: return 3
            case .vlmRefined: return 4
            }
        }
    }
}
