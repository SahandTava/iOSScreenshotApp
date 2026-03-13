import Vision
import CoreGraphics
import UIKit

/// Tier 1 text extraction using Apple Vision framework.
///
/// Provides fast, on-device OCR with support for Chinese (simplified + traditional),
/// English, and German text recognition. Results include text content, confidence scores,
/// and normalized bounding boxes.
///
/// Performance targets:
///   - .fast recognition level: 30-80ms on A19 Pro
///   - .accurate recognition level: 50-200ms on A19 Pro
final class VisionOCRProcessor {

    /// Result of a Vision OCR pass
    struct OCRResult {
        /// Individual text observations with position data
        let observations: [TextObservation]

        /// Full extracted text (observations joined with newlines in reading order)
        let fullText: String

        /// Weighted average confidence (weighted by text length)
        let averageConfidence: Float

        /// Total processing time in milliseconds
        let processingTimeMs: Int

        /// Recognition level used
        let recognitionLevel: VNRequestTextRecognitionLevel

        /// Language preset used
        let languagePreset: AppConstants.LanguagePreset
    }

    /// A single recognized text observation with position
    struct TextObservation {
        let text: String
        let confidence: Float

        /// Bounding box in screen coordinates (origin top-left, pixels)
        /// Converted from Vision's normalized bottom-left origin
        let boundingBox: CGRect

        /// Original Vision bounding box (normalized, origin bottom-left)
        let normalizedBoundingBox: CGRect
    }

    // MARK: - Public API

    /// Extract text from a CGImage using Vision OCR
    ///
    /// - Parameters:
    ///   - image: Source image (typically 2622x1206 from the frame buffer)
    ///   - level: Recognition level (.fast for Monitor, .accurate for Snap)
    ///   - preset: Language preset determining recognition priority
    /// - Returns: OCRResult with extracted text and metadata
    func extractText(
        from image: CGImage,
        level: VNRequestTextRecognitionLevel = .accurate,
        preset: AppConstants.LanguagePreset = .zhFirst
    ) async throws -> OCRResult {
        let startTime = CFAbsoluteTimeGetCurrent()

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = true

        // Configure languages based on preset
        let languages = preset.recognitionLanguages
        if !languages.isEmpty {
            request.recognitionLanguages = languages
        }
        // If languages is empty (auto preset), Vision uses its default auto-detection

        // Set minimum text height for detecting small on-screen text
        request.minimumTextHeight = 0.008 // ~10px on a 1206-height display

        // Execute the request
        let handler = VNImageRequestHandler(cgImage: image, options: [:])

        return try await withCheckedThrowingContinuation { continuation in
            do {
                try handler.perform([request])

                guard let results = request.results else {
                    let endTime = CFAbsoluteTimeGetCurrent()
                    continuation.resume(returning: OCRResult(
                        observations: [],
                        fullText: "",
                        averageConfidence: 0,
                        processingTimeMs: Int((endTime - startTime) * 1000),
                        recognitionLevel: level,
                        languagePreset: preset
                    ))
                    return
                }

                let imageWidth = CGFloat(image.width)
                let imageHeight = CGFloat(image.height)

                var observations = [TextObservation]()

                for observation in results {
                    guard let candidate = observation.topCandidates(1).first else { continue }

                    // Convert bounding box from Vision coordinates (bottom-left origin, normalized)
                    // to screen coordinates (top-left origin, pixels)
                    let visionBox = observation.boundingBox
                    let screenBox = CGRect(
                        x: visionBox.origin.x * imageWidth,
                        y: (1.0 - visionBox.origin.y - visionBox.height) * imageHeight,
                        width: visionBox.width * imageWidth,
                        height: visionBox.height * imageHeight
                    )

                    observations.append(TextObservation(
                        text: candidate.string,
                        confidence: candidate.confidence,
                        boundingBox: screenBox,
                        normalizedBoundingBox: visionBox
                    ))
                }

                // Sort by vertical position (top to bottom), then horizontal (left to right)
                // Vision usually returns in reading order, but this ensures consistency
                observations.sort { a, b in
                    if abs(a.boundingBox.midY - b.boundingBox.midY) < 20 {
                        // Same line — sort by X
                        return a.boundingBox.minX < b.boundingBox.minX
                    }
                    return a.boundingBox.minY < b.boundingBox.minY
                }

                // Assemble full text
                let fullText = observations.map { $0.text }.joined(separator: "\n")

                // Compute weighted average confidence
                let totalWeight = observations.reduce(Float(0)) { $0 + Float($1.text.count) }
                let weightedSum = observations.reduce(Float(0)) {
                    $0 + $1.confidence * Float($1.text.count)
                }
                let avgConfidence = totalWeight > 0 ? weightedSum / totalWeight : 0

                let endTime = CFAbsoluteTimeGetCurrent()

                continuation.resume(returning: OCRResult(
                    observations: observations,
                    fullText: fullText,
                    averageConfidence: avgConfidence,
                    processingTimeMs: Int((endTime - startTime) * 1000),
                    recognitionLevel: level,
                    languagePreset: preset
                ))

            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    // MARK: - Tier Escalation Heuristics

    /// Determine if this OCR result should trigger Tier 2 (document structure extraction)
    static func shouldEscalateToDocumentTier(_ result: OCRResult) -> Bool {
        // Dense UI: many text observations suggest a form/settings/table
        if result.observations.count > 15 {
            return true
        }

        // Low confidence suggests recognition struggles
        if result.averageConfidence < 0.85 {
            return true
        }

        // Check for columnar layout (text X-positions cluster into 2+ bands)
        let xPositions = result.observations.map { $0.boundingBox.minX }
        if detectColumnLayout(xPositions: xPositions) {
            return true
        }

        return false
    }

    /// Determine if this OCR result should trigger Tier 3 (VLM refinement)
    static func shouldEscalateToVLM(_ result: OCRResult) -> Bool {
        // Very low confidence
        if result.averageConfidence < 0.80 {
            return true
        }

        // Many short fragments suggest misrecognition
        let shortFragments = result.observations.filter { $0.text.count < 3 }
        if shortFragments.count > result.observations.count / 3 {
            return true
        }

        return false
    }

    // MARK: - Private Helpers

    /// Detect if text observations form a columnar layout (2+ vertical bands)
    private static func detectColumnLayout(xPositions: [CGFloat]) -> Bool {
        guard xPositions.count >= 6 else { return false }

        // Simple clustering: sort X positions and look for gaps
        let sorted = xPositions.sorted()
        let range = (sorted.last ?? 0) - (sorted.first ?? 0)
        guard range > 100 else { return false } // Too narrow to be columns

        // Count significant gaps (>20% of total range)
        let gapThreshold = range * 0.2
        var gapCount = 0
        for i in 1..<sorted.count {
            if sorted[i] - sorted[i-1] > gapThreshold {
                gapCount += 1
            }
        }

        return gapCount >= 1 // At least one major gap = at least 2 columns
    }
}
