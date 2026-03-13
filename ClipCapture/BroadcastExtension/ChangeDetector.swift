import Foundation
import CoreMedia
import CoreGraphics
import CoreVideo

/// Lightweight change detection for Monitor mode.
///
/// Samples frames at a configurable interval and computes perceptual hashes
/// to detect significant screen content changes. Only triggers the callback
/// when the screen has actually changed — preventing unnecessary OCR runs.
///
/// Cost: <100 microseconds per check. Negligible battery impact at 2-second intervals.
final class ChangeDetector {

    /// Sampling interval in seconds (default 2.0)
    private var samplingInterval: TimeInterval = 2.0

    /// Hamming distance threshold for "significant change" (default 8 out of 64 bits)
    private var changeThreshold: Int = 8

    /// Previous frame's perceptual hash (nil = no previous frame)
    private var previousHash: UInt64?

    /// Timestamp of the last check (to enforce sampling interval)
    private var lastCheckTime: CFAbsoluteTime = 0

    /// Configure the change detector
    /// - Parameters:
    ///   - samplingInterval: Seconds between checks (1.0–5.0)
    ///   - changeThreshold: Hamming distance threshold (4–16)
    func configure(samplingInterval: TimeInterval, changeThreshold: Int) {
        self.samplingInterval = max(1.0, min(5.0, samplingInterval))
        self.changeThreshold = max(2, min(32, changeThreshold))
    }

    /// Reset state (call when mode changes or session restarts)
    func reset() {
        previousHash = nil
        lastCheckTime = 0
    }

    /// Check a frame for significant changes.
    ///
    /// This method enforces the sampling interval internally — safe to call on every frame.
    /// It will only actually compute a hash when the interval has elapsed.
    ///
    /// - Parameters:
    ///   - sampleBuffer: The current video frame
    ///   - onChange: Called when a significant screen change is detected
    func checkForChange(sampleBuffer: CMSampleBuffer, onChange: () -> Void) {
        let now = CFAbsoluteTimeGetCurrent()

        // Enforce sampling interval
        guard now - lastCheckTime >= samplingInterval else { return }
        lastCheckTime = now

        // Extract CGImage from the sample buffer for hashing
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        guard let cgImage = createCGImage(from: pixelBuffer) else { return }

        // Compute perceptual hash
        guard let currentHash = PerceptualHash.compute(from: cgImage) else { return }

        // Compare with previous hash
        if let previous = previousHash {
            let distance = PerceptualHash.hammingDistance(previous, currentHash)
            if distance > changeThreshold {
                // Significant change detected
                onChange()
            }
        } else {
            // First frame — always report as "changed" so the first Monitor capture triggers
            onChange()
        }

        previousHash = currentHash
    }

    // MARK: - Private

    /// Create a CGImage from a CVPixelBuffer (lightweight, for hashing only)
    private func createCGImage(from pixelBuffer: CVPixelBuffer) -> CGImage? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)

        let colorSpace = CGColorSpaceCreateDeviceRGB()

        guard let context = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return nil }

        return context.makeImage()
    }
}
