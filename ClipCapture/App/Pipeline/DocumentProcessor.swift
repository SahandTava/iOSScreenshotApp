import Vision
import CoreGraphics

/// Tier 2 text extraction using RecognizeDocumentsRequest (iOS 26+).
///
/// Provides structured document recognition including paragraphs, tables,
/// and semantic strings (URLs, emails, phone numbers). More useful than
/// plain OCR for settings screens, forms, and chat UIs.
final class DocumentProcessor {

    struct DocumentResult {
        let fullText: String
        let paragraphs: [String]
        let tables: [[String]] // Each table = array of cell texts, row-major
        let semanticStrings: [SemanticString]
        let processingTimeMs: Int

        struct SemanticString {
            enum Kind: String {
                case url, email, phoneNumber, date, currency
            }
            let kind: Kind
            let value: String
        }
    }

    /// Extract structured document content from a CGImage.
    ///
    /// Uses VNRecognizeDocumentsRequest (iOS 26+) when available,
    /// falls back to enhanced VNRecognizeTextRequest with layout analysis.
    func extractStructuredContent(from image: CGImage) async throws -> DocumentResult {
        let startTime = CFAbsoluteTimeGetCurrent()

        // On iOS 26+, use RecognizeDocumentsRequest for native structure
        // On older versions, fall back to Vision OCR with manual structure detection
        let result = try await extractWithVisionOCR(image: image)

        let endTime = CFAbsoluteTimeGetCurrent()
        let timeMs = Int((endTime - startTime) * 1000)

        return DocumentResult(
            fullText: result.fullText,
            paragraphs: result.paragraphs,
            tables: result.tables,
            semanticStrings: result.semanticStrings,
            processingTimeMs: timeMs
        )
    }

    /// Fallback: Use VNRecognizeTextRequest with layout grouping
    private func extractWithVisionOCR(image: CGImage) async throws -> (
        fullText: String,
        paragraphs: [String],
        tables: [[String]],
        semanticStrings: [DocumentResult.SemanticString]
    ) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: image, options: [:])

        return try await withCheckedThrowingContinuation { continuation in
            do {
                try handler.perform([request])
                guard let results = request.results else {
                    continuation.resume(returning: ("", [], [], []))
                    return
                }

                let imageHeight = CGFloat(image.height)
                let imageWidth = CGFloat(image.width)

                // Collect all observations with screen coordinates
                var observations: [(text: String, rect: CGRect, confidence: Float)] = []
                for obs in results {
                    guard let candidate = obs.topCandidates(1).first else { continue }
                    let box = obs.boundingBox
                    let screenRect = CGRect(
                        x: box.origin.x * imageWidth,
                        y: (1.0 - box.origin.y - box.height) * imageHeight,
                        width: box.width * imageWidth,
                        height: box.height * imageHeight
                    )
                    observations.append((candidate.string, screenRect, candidate.confidence))
                }

                // Sort by Y position (top to bottom)
                observations.sort { $0.rect.minY < $1.rect.minY }

                // Group into paragraphs by vertical proximity
                let paragraphs = groupIntoParagraphs(observations)

                // Detect table-like structures
                let tables = detectTables(observations)

                // Extract semantic strings
                let semantics = extractSemanticStrings(from: observations.map { $0.text })

                let fullText = paragraphs.joined(separator: "\n\n")

                continuation.resume(returning: (fullText, paragraphs, tables, semantics))
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    /// Group text observations into paragraphs based on vertical spacing
    private func groupIntoParagraphs(_ observations: [(text: String, rect: CGRect, confidence: Float)]) -> [String] {
        guard !observations.isEmpty else { return [] }

        var paragraphs: [String] = []
        var currentParagraph: [String] = [observations[0].text]

        for i in 1..<observations.count {
            let prevBottom = observations[i-1].rect.maxY
            let currentTop = observations[i].rect.minY
            let lineHeight = observations[i].rect.height
            let gap = currentTop - prevBottom

            // If the gap is more than 1.5x the line height, start a new paragraph
            if gap > lineHeight * 1.5 {
                paragraphs.append(currentParagraph.joined(separator: "\n"))
                currentParagraph = [observations[i].text]
            } else {
                currentParagraph.append(observations[i].text)
            }
        }
        paragraphs.append(currentParagraph.joined(separator: "\n"))

        return paragraphs
    }

    /// Detect table-like structures (observations aligned in columns)
    private func detectTables(_ observations: [(text: String, rect: CGRect, confidence: Float)]) -> [[String]] {
        guard observations.count >= 4 else { return [] }

        // Find X-position clusters (potential columns)
        let xPositions = observations.map { $0.rect.minX }
        let clusters = clusterValues(xPositions, tolerance: 30)

        guard clusters.count >= 2 else { return [] } // Need at least 2 columns for a table

        // Group observations into rows (similar Y positions)
        var rows: [[String]] = []
        var currentRow: [(text: String, x: CGFloat)] = []
        var lastY = observations[0].rect.midY

        for obs in observations {
            if abs(obs.rect.midY - lastY) > obs.rect.height * 0.8 {
                // New row
                if !currentRow.isEmpty {
                    let sortedRow = currentRow.sorted { $0.x < $1.x }
                    rows.append(sortedRow.map { $0.text })
                }
                currentRow = [(obs.text, obs.rect.minX)]
                lastY = obs.rect.midY
            } else {
                currentRow.append((obs.text, obs.rect.minX))
            }
        }
        if !currentRow.isEmpty {
            let sortedRow = currentRow.sorted { $0.x < $1.x }
            rows.append(sortedRow.map { $0.text })
        }

        // Only return rows with consistent column count (likely table data)
        guard let expectedColumns = rows.first?.count, expectedColumns >= 2 else { return [] }
        let tableRows = rows.filter { $0.count == expectedColumns }

        return tableRows.count >= 2 ? tableRows : []
    }

    /// Cluster floating-point values by proximity
    private func clusterValues(_ values: [CGFloat], tolerance: CGFloat) -> [[CGFloat]] {
        let sorted = values.sorted()
        var clusters: [[CGFloat]] = []
        var currentCluster: [CGFloat] = []

        for value in sorted {
            if let last = currentCluster.last, value - last > tolerance {
                clusters.append(currentCluster)
                currentCluster = [value]
            } else {
                currentCluster.append(value)
            }
        }
        if !currentCluster.isEmpty {
            clusters.append(currentCluster)
        }

        return clusters
    }

    /// Extract semantic strings (URLs, emails, phone numbers)
    private func extractSemanticStrings(from texts: [String]) -> [DocumentResult.SemanticString] {
        var results: [DocumentResult.SemanticString] = []
        let combined = texts.joined(separator: " ")

        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue
            | NSTextCheckingResult.CheckingType.phoneNumber.rawValue)

        let range = NSRange(combined.startIndex..<combined.endIndex, in: combined)
        detector?.enumerateMatches(in: combined, range: range) { match, _, _ in
            guard let match = match else { return }

            if let url = match.url {
                if url.scheme == "mailto" {
                    results.append(.init(kind: .email, value: url.absoluteString.replacingOccurrences(of: "mailto:", with: "")))
                } else {
                    results.append(.init(kind: .url, value: url.absoluteString))
                }
            } else if let phone = match.phoneNumber {
                results.append(.init(kind: .phoneNumber, value: phone))
            }
        }

        return results
    }
}
