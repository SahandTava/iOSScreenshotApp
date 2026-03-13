import Foundation
import CoreGraphics
import UIKit
import Vision

/// Orchestrates the multi-tier text extraction pipeline.
///
/// Responsibilities:
///   - Receives raw frames from the shared memory reader
///   - Runs Tier 1 (Vision OCR) on the critical path
///   - Evaluates escalation conditions for Tier 2 and Tier 3
///   - Manages async VLM refinement (Tier 3) without blocking
///   - Creates Clip + ClipDerivate entities in the Clip Store
///   - Copies best text to system clipboard
///   - Posts notifications for UI updates
final class PipelineCoordinator {

    private let visionProcessor = VisionOCRProcessor()
    private let documentProcessor = DocumentProcessor()
    private let vlmProcessor = VLMProcessor()

    private let clipStore: ClipStore
    private let sharedMemoryReader: SharedMemoryManager

    /// Currently running VLM task (for cancellation if a new snap arrives)
    private var activeVLMTask: Task<Void, Error>?

    /// Current language preset (read from shared UserDefaults)
    private var currentPreset: AppConstants.LanguagePreset {
        let defaults = UserDefaults(suiteName: AppConstants.appGroupID)
        let presetString = defaults?.string(forKey: AppConstants.UserDefaultsKeys.languagePreset) ?? "zh_first"
        return AppConstants.LanguagePreset(rawValue: presetString) ?? .zhFirst
    }

    init(clipStore: ClipStore, sharedMemoryReader: SharedMemoryManager) {
        self.clipStore = clipStore
        self.sharedMemoryReader = sharedMemoryReader
    }

    // MARK: - Public API

    /// Process a captured frame through the extraction pipeline.
    func processCurrentFrame(mode: AppConstants.CaptureMode) async {
        let defaults = UserDefaults(suiteName: AppConstants.appGroupID)
        defaults?.set(true, forKey: AppConstants.UserDefaultsKeys.processingInProgress)

        defer {
            defaults?.set(false, forKey: AppConstants.UserDefaultsKeys.processingInProgress)
        }

        // 1. Read frame from shared memory
        guard let frameImage = sharedMemoryReader.readCurrentFrame() else {
            return
        }

        // 2. Dedup check
        let frameHash = PerceptualHash.compute(from: frameImage) ?? 0
        if frameHash != 0 && clipStore.clipExistsWithHash(frameHash, withinSeconds: 5) {
            return
        }

        // 3. Check text-only mode
        let textOnlyMode = UserDefaults.standard.bool(forKey: "textOnlyMode")

        // 4. Compress frame for storage (parallel with OCR, skip if text-only)
        let storageTask: Task<URL?, Never>?
        if !textOnlyMode {
            storageTask = Task.detached(priority: .utility) { [weak self] () -> URL? in
                return self?.saveFrameToStorage(frameImage)
            }
        } else {
            storageTask = nil
        }

        // 5. Determine recognition level
        let useAccurate = UserDefaults.standard.bool(forKey: "useAccurateForSnap")
        let recognitionLevel: VNRequestTextRecognitionLevel
        if mode == .monitor {
            recognitionLevel = .fast
        } else {
            recognitionLevel = useAccurate ? .accurate : .fast
        }

        let preset = currentPreset

        do {
            let ocrResult = try await visionProcessor.extractText(
                from: frameImage,
                level: recognitionLevel,
                preset: preset
            )

            // 6. Create Clip and save with Vision derivate
            let framePath = await storageTask?.value
            let clipID = clipStore.createClip(
                sourceFramePath: framePath?.lastPathComponent,
                sourceFrameHash: Int64(bitPattern: frameHash),
                captureMode: mode.rawValue,
                visionResult: ocrResult
            )

            // 7. Copy text to system clipboard immediately
            if !ocrResult.fullText.isEmpty {
                await MainActor.run {
                    UIPasteboard.general.string = ocrResult.fullText
                }
            }

            // 8. Notify other processes
            DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.storeUpdated)

            // 9. Evaluate Tier 2 escalation
            let autoTier2 = UserDefaults.standard.bool(forKey: "autoTier2")
            if autoTier2 && VisionOCRProcessor.shouldEscalateToDocumentTier(ocrResult) {
                await runDocumentExtraction(clipID: clipID, frameImage: frameImage)
            }

            // 10. Evaluate Tier 3 escalation (VLM, async)
            let autoVLM = UserDefaults.standard.bool(forKey: "autoVLMRefine")
            if autoVLM && vlmProcessor.isAvailable && VisionOCRProcessor.shouldEscalateToVLM(ocrResult) {
                scheduleVLMRefinement(clipID: clipID, frameImage: frameImage, preset: preset)
            }

        } catch {
            // OCR failed — non-fatal
        }
    }

    // MARK: - Tier 2: Document Structure

    private func runDocumentExtraction(clipID: UUID, frameImage: CGImage) async {
        do {
            let docResult = try await documentProcessor.extractStructuredContent(from: frameImage)

            // Serialize structured data
            var structuredJSON: String?
            let structuredData: [String: Any] = [
                "paragraphs": docResult.paragraphs,
                "tables": docResult.tables,
                "semanticStrings": docResult.semanticStrings.map {
                    ["kind": $0.kind.rawValue, "value": $0.value]
                }
            ]
            if let data = try? JSONSerialization.data(withJSONObject: structuredData) {
                structuredJSON = String(data: data, encoding: .utf8)
            }

            clipStore.addDerivate(
                clipID: clipID,
                type: .documentStructured,
                text: docResult.fullText,
                confidence: 0.85, // Synthetic confidence for document extraction
                processingTimeMs: docResult.processingTimeMs,
                modelVersion: "VisionDocuments-1.0"
            )

            DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.storeUpdated)
        } catch {
            // Document extraction failed — non-fatal, Tier 1 result still available
        }
    }

    // MARK: - Tier 3: VLM Refinement (Async, Cancellable)

    private func scheduleVLMRefinement(
        clipID: UUID,
        frameImage: CGImage,
        preset: AppConstants.LanguagePreset
    ) {
        // Cancel any in-progress VLM task (newest snap is more important)
        activeVLMTask?.cancel()

        activeVLMTask = Task.detached(priority: .background) { [weak self] in
            guard let self = self else { return }
            try Task.checkCancellation()

            do {
                let vlmResult = try await self.vlmProcessor.refine(
                    image: frameImage,
                    preset: preset
                )

                try Task.checkCancellation()

                self.clipStore.addDerivate(
                    clipID: clipID,
                    type: .vlmRefined,
                    text: vlmResult.text,
                    confidence: vlmResult.confidence,
                    processingTimeMs: vlmResult.processingTimeMs,
                    modelVersion: vlmResult.modelID
                )

                DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.storeUpdated)
            } catch is CancellationError {
                // Cancelled by a newer snap — expected behavior
            } catch {
                // VLM inference failed — non-fatal, Tier 1/2 results still available
            }
        }
    }

    // MARK: - Frame Storage

    private func saveFrameToStorage(_ image: CGImage) -> URL? {
        let framesDir = AppConstants.framesDirectoryURL
        try? FileManager.default.createDirectory(at: framesDir, withIntermediateDirectories: true)

        let filename = UUID().uuidString + ".jpg"
        let fileURL = framesDir.appendingPathComponent(filename)

        let uiImage = UIImage(cgImage: image)
        guard let jpegData = uiImage.jpegData(compressionQuality: 0.8) else { return nil }

        do {
            try jpegData.write(to: fileURL)
            return fileURL
        } catch {
            return nil
        }
    }
}
