import Foundation
import CoreGraphics
import UIKit

/// Orchestrates the multi-tier text extraction pipeline.
///
/// Responsibilities:
///   - Receives raw frames from the shared memory reader
///   - Runs Tier 1 (Vision OCR) synchronously on the critical path
///   - Evaluates escalation conditions for Tier 2 and Tier 3
///   - Manages async VLM refinement (Tier 3) without blocking
///   - Creates Clip + ClipDerivate entities in the Clip Store
///   - Copies best text to system clipboard
///   - Posts notifications for UI updates
///
/// Concurrency model:
///   - Snap trigger → high-priority background queue (Vision OCR)
///   - VLM refinement → default-priority background queue (async, cancellable)
///   - Clipboard write → main thread
///   - Core Data save → background context
final class PipelineCoordinator {

    private let visionProcessor = VisionOCRProcessor()
    // private let documentProcessor = DocumentProcessor() // Tier 2 — implement when RecognizeDocumentsRequest is available
    // private let vlmProcessor = VLMProcessor()           // Tier 3 — implement during VLM integration phase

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
    ///
    /// This is the main entry point called when the Action Button triggers a snap
    /// or when Monitor mode detects a significant screen change.
    ///
    /// - Parameter mode: The capture mode that triggered this extraction
    func processCurrentFrame(mode: AppConstants.CaptureMode) async {
        // Mark processing as in progress (for keyboard loading indicator)
        let defaults = UserDefaults(suiteName: AppConstants.appGroupID)
        defaults?.set(true, forKey: AppConstants.UserDefaultsKeys.processingInProgress)

        defer {
            defaults?.set(false, forKey: AppConstants.UserDefaultsKeys.processingInProgress)
        }

        // 1. Read frame from shared memory
        guard let frameImage = sharedMemoryReader.readCurrentFrame() else {
            return
        }

        // 2. Dedup check — skip if identical to last processed frame
        if let frameHash = PerceptualHash.compute(from: frameImage) {
            if clipStore.clipExistsWithHash(frameHash, withinSeconds: 5) {
                return // Duplicate frame, skip
            }
        }

        // 3. Compress frame for storage (parallel with OCR)
        let storageTask = Task.detached(priority: .utility) { [weak self] () -> URL? in
            return self?.saveFrameToStorage(frameImage)
        }

        // 4. Run Tier 1: Vision OCR
        let recognitionLevel: VNRequestTextRecognitionLevel = (mode == .monitor) ? .fast : .accurate
        let preset = currentPreset

        do {
            let ocrResult = try await visionProcessor.extractText(
                from: frameImage,
                level: recognitionLevel,
                preset: preset
            )

            // 5. Create Clip and save with Vision derivate
            let framePath = await storageTask.value
            let frameHash = PerceptualHash.compute(from: frameImage) ?? 0

            let clipID = clipStore.createClip(
                sourceFramePath: framePath?.lastPathComponent,
                sourceFrameHash: Int64(bitPattern: frameHash),
                captureMode: mode.rawValue,
                visionResult: ocrResult
            )

            // 6. Copy text to system clipboard immediately
            if !ocrResult.fullText.isEmpty {
                await MainActor.run {
                    UIPasteboard.general.string = ocrResult.fullText
                }
            }

            // 7. Notify other processes
            DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.storeUpdated)

            // 8. Evaluate Tier 2 escalation
            if VisionOCRProcessor.shouldEscalateToDocumentTier(ocrResult) {
                // TODO: Run RecognizeDocumentsRequest and add documentStructured derivate
                // For now, skip to Tier 3 evaluation
            }

            // 9. Evaluate Tier 3 escalation (VLM, async)
            if VisionOCRProcessor.shouldEscalateToVLM(ocrResult) {
                scheduleVLMRefinement(clipID: clipID, frameImage: frameImage, preset: preset)
            }

        } catch {
            // OCR failed — log error but don't crash
            // The user gets no clip for this snap, which is acceptable
            // A future improvement could show an error state in the Dynamic Island
        }
    }

    // MARK: - VLM Refinement (Async, Cancellable)

    private func scheduleVLMRefinement(
        clipID: UUID,
        frameImage: CGImage,
        preset: AppConstants.LanguagePreset
    ) {
        // Cancel any in-progress VLM task (the newest snap is always more important)
        activeVLMTask?.cancel()

        activeVLMTask = Task.detached(priority: .background) { [weak self] in
            guard let self = self else { return }

            // Check for cancellation before starting expensive inference
            try Task.checkCancellation()

            // TODO: Implement VLM inference when VLMProcessor is built
            // let vlmResult = try await self.vlmProcessor.refine(image: frameImage, preset: preset)
            //
            // try Task.checkCancellation() // Check again after inference
            //
            // self.clipStore.addDerivate(
            //     clipID: clipID,
            //     type: .vlmRefined,
            //     text: vlmResult.text,
            //     confidence: vlmResult.confidence,
            //     processingTimeMs: vlmResult.processingTimeMs,
            //     modelVersion: vlmResult.modelID
            // )
            //
            // DarwinNotificationCenter.shared.post(name: AppConstants.Notifications.storeUpdated)
        }
    }

    // MARK: - Frame Storage

    /// Compress and save a frame as JPEG to the frames directory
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
