import Foundation
import UIKit

/// Manages the Monitor mode lifecycle from the main app side.
///
/// When Monitor mode is active, the broadcast extension runs change detection.
/// On significant change, it sends a Darwin notification. This manager receives
/// those notifications and triggers the extraction pipeline.
///
/// Also handles thermal throttling — degrades gracefully under thermal pressure.
final class MonitorModeManager {

    private let pipelineCoordinator: PipelineCoordinator
    private let sharedDefaults = UserDefaults(suiteName: AppConstants.appGroupID)

    private var isActive = false
    private var thermalObserver: NSObjectProtocol?

    /// Stats for the current monitor session
    private(set) var extractionCount = 0
    private(set) var lastExtractionTime: Date?
    private(set) var averageProcessingMs: Double = 0

    init(pipelineCoordinator: PipelineCoordinator) {
        self.pipelineCoordinator = pipelineCoordinator
    }

    /// Start monitoring for screen changes
    func start() {
        guard !isActive else { return }
        isActive = true
        extractionCount = 0

        // Listen for significant screen changes from the extension
        DarwinNotificationCenter.shared.addObserver(
            name: AppConstants.Notifications.significantChange
        ) { [weak self] in
            self?.handleScreenChange()
        }

        // Monitor thermal state
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleThermalChange()
        }

        // Set initial monitor config in shared defaults
        if sharedDefaults?.double(forKey: AppConstants.UserDefaultsKeys.monitorInterval) == 0 {
            sharedDefaults?.set(2.0, forKey: AppConstants.UserDefaultsKeys.monitorInterval)
        }
        if sharedDefaults?.integer(forKey: AppConstants.UserDefaultsKeys.changeThreshold) == 0 {
            sharedDefaults?.set(8, forKey: AppConstants.UserDefaultsKeys.changeThreshold)
        }
    }

    /// Stop monitoring
    func stop() {
        guard isActive else { return }
        isActive = false

        DarwinNotificationCenter.shared.removeObserver(name: AppConstants.Notifications.significantChange)

        if let observer = thermalObserver {
            NotificationCenter.default.removeObserver(observer)
            thermalObserver = nil
        }
    }

    // MARK: - Screen Change Handling

    private func handleScreenChange() {
        guard isActive else { return }

        Task {
            await pipelineCoordinator.processCurrentFrame(mode: .monitor)
            extractionCount += 1
            lastExtractionTime = Date()
        }
    }

    // MARK: - Thermal Throttling

    private func handleThermalChange() {
        let state = ProcessInfo.processInfo.thermalState

        switch state {
        case .nominal:
            // Full performance
            restoreDefaultMonitorSettings()

        case .fair:
            // Disable automatic VLM refinement
            UserDefaults.standard.set(false, forKey: "autoVLMRefine")

        case .serious:
            // Switch to .fast recognition, increase interval
            sharedDefaults?.set(5.0, forKey: AppConstants.UserDefaultsKeys.monitorInterval)
            DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.modeChanged)

        case .critical:
            // Pause monitoring entirely
            stop()
            // Notify user via Live Activity
            NotificationCenter.default.post(
                name: .init("com.clipcapture.internal.thermalShutdown"),
                object: nil
            )

        @unknown default:
            break
        }
    }

    private func restoreDefaultMonitorSettings() {
        let savedInterval = UserDefaults.standard.double(forKey: "userMonitorInterval")
        if savedInterval > 0 {
            sharedDefaults?.set(savedInterval, forKey: AppConstants.UserDefaultsKeys.monitorInterval)
        }
        DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.modeChanged)
    }

    deinit {
        stop()
    }
}
