import AVKit
import UIKit

/// Manages the Picture-in-Picture overlay lifecycle.
///
/// Uses AVSampleBufferDisplayLayer as a PiP content source to display
/// custom UI content as a "fake video" in a floating window.
///
/// Requirements:
///   - UIBackgroundModes: audio (in Info.plist)
///   - Silent audio must be playing for PiP to survive backgrounding
///   - Heartbeat timer feeds frames at 1-2fps to keep PiP alive
final class PiPController: NSObject {

    private var pipController: AVPictureInPictureController?
    private var displayLayer: AVSampleBufferDisplayLayer?
    private var heartbeatTimer: DispatchSourceTimer?
    private let renderer = PiPRenderer()
    private let silentAudioPlayer = SilentAudioPlayer()

    /// Current content to render in the PiP window
    var content = PiPRenderer.Content() {
        didSet {
            renderCurrentContent()
        }
    }

    /// Whether PiP is currently active
    var isActive: Bool {
        pipController?.isPictureInPictureActive ?? false
    }

    // MARK: - Setup

    /// Prepare the PiP infrastructure (call once during app setup)
    func prepare() {
        // Create display layer
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        displayLayer = layer

        // Create PiP controller
        let contentSource = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer,
            playbackDelegate: self
        )

        let controller = AVPictureInPictureController(contentSource: contentSource)
        controller.delegate = self
        pipController = controller
    }

    // MARK: - Start/Stop

    /// Start PiP display
    func start() {
        guard let controller = pipController else {
            prepare()
            start()
            return
        }

        // Start silent audio to keep app alive in background
        silentAudioPlayer.start()

        // Start PiP
        controller.startPictureInPicture()

        // Start heartbeat timer (1fps)
        startHeartbeat()
    }

    /// Stop PiP display
    func stop() {
        pipController?.stopPictureInPicture()
        stopHeartbeat()
        silentAudioPlayer.stop()
    }

    // MARK: - Heartbeat

    /// Feed frames to the display layer at a steady rate to prevent iOS from killing PiP
    private func startHeartbeat() {
        stopHeartbeat()

        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: .milliseconds(500)) // 2fps
        timer.setEventHandler { [weak self] in
            self?.renderCurrentContent()
        }
        timer.resume()
        heartbeatTimer = timer
    }

    private func stopHeartbeat() {
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
    }

    /// Render the current content and feed to the display layer
    private func renderCurrentContent() {
        guard let layer = displayLayer else { return }
        guard let sampleBuffer = renderer.renderFrame(content: content) else { return }

        // Must enqueue on the display layer's queue
        layer.enqueue(sampleBuffer)
    }

    deinit {
        stop()
    }
}

// MARK: - AVPictureInPictureControllerDelegate

extension PiPController: AVPictureInPictureControllerDelegate {

    func pictureInPictureControllerWillStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        // PiP is about to start — ensure heartbeat is running
    }

    func pictureInPictureControllerDidStartPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        // PiP started successfully
    }

    func pictureInPictureControllerDidStopPictureInPicture(
        _ pictureInPictureController: AVPictureInPictureController
    ) {
        // PiP stopped — clean up
        stopHeartbeat()
        silentAudioPlayer.stop()
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        // User tapped PiP to return to the app
        // The app should bring its main UI to the foreground
        completionHandler(true)
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        // PiP failed to start — log error
        // Common causes: another PiP is active, audio session misconfigured
        stopHeartbeat()
    }
}

// MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

extension PiPController: AVPictureInPictureSampleBufferPlaybackDelegate {

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        setPlaying playing: Bool
    ) {
        // PiP play/pause toggle — we always "play" (continuous render)
    }

    func pictureInPictureControllerTimeRangeForPlayback(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> CMTimeRange {
        // Return an infinite range (live content, not a finite video)
        return CMTimeRange(start: .zero, duration: .positiveInfinity)
    }

    func pictureInPictureControllerIsPlaybackPaused(
        _ pictureInPictureController: AVPictureInPictureController
    ) -> Bool {
        return false // Never paused
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        // PiP window resized — could adjust rendering if needed
    }

    func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        completionHandler() // No-op for live content
    }
}
