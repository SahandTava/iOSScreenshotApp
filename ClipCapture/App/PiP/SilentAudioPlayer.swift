import AVFoundation

/// Plays inaudible audio to keep the app process alive while backgrounded.
///
/// iOS suspends apps shortly after backgrounding unless they have an active
/// audio session. This class creates a silent audio stream via AVAudioEngine,
/// which keeps the app alive and enables PiP to persist.
///
/// This is also the foundation for future TTS features — the same audio engine
/// can mix speech synthesis output with the silent track.
///
/// Requirements:
///   - UIBackgroundModes: audio in Info.plist
///   - AVAudioSession configured as .playAndRecord with .mixWithOthers
///   - setAllowHapticsAndSystemSoundsDuringRecording(true) called at boot
final class SilentAudioPlayer {

    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var isPlaying = false

    /// Start playing silent audio
    func start() {
        guard !isPlaying else { return }

        do {
            // Configure audio session
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .videoChat, options: [.mixWithOthers, .allowBluetooth])
            try session.setActive(true)
            try session.setAllowHapticsAndSystemSoundsDuringRecording(true)

            // Create audio engine
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            engine.attach(player)

            // Connect player to output
            let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
            engine.connect(player, to: engine.mainMixerNode, format: format)

            // Create a silent buffer (1 second of zeros)
            let frameCount = AVAudioFrameCount(44100)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
                return
            }
            buffer.frameLength = frameCount
            // Buffer data is already zeroed (silent)

            // Start engine
            try engine.start()

            // Schedule the silent buffer to loop indefinitely
            player.play()
            scheduleLoop(player: player, buffer: buffer)

            self.audioEngine = engine
            self.playerNode = player
            isPlaying = true

        } catch {
            // Audio setup failed — PiP will still work while app is foregrounded
            // but won't survive backgrounding
        }
    }

    /// Stop silent audio playback
    func stop() {
        playerNode?.stop()
        audioEngine?.stop()
        audioEngine = nil
        playerNode = nil
        isPlaying = false

        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    // MARK: - Private

    private func scheduleLoop(player: AVAudioPlayerNode, buffer: AVAudioPCMBuffer) {
        player.scheduleBuffer(buffer, at: nil, options: []) { [weak self, weak player] in
            guard let player = player, player.isPlaying else { return }
            // Re-schedule when the buffer finishes playing
            self?.scheduleLoop(player: player, buffer: buffer)
        }
    }

    deinit {
        stop()
    }
}
