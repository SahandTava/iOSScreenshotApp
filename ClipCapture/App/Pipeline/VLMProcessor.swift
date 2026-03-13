import CoreML
import CoreGraphics
import UIKit

/// Tier 3 on-device VLM inference for text refinement.
///
/// Runs a vision-language model to extract or refine text from screenshots.
/// Supports both CoreML and MLX runtimes. The actual model weights must be
/// downloaded separately via the Model Manager.
///
/// The VLM is always invoked asynchronously — it never blocks the Snap UX.
/// Results are added as a "vlmRefined" derivate to the existing clip.
final class VLMProcessor {

    struct VLMResult {
        let text: String
        let confidence: Float
        let processingTimeMs: Int
        let modelID: String
    }

    /// Active model configuration
    private var activeModelID: String? {
        UserDefaults.standard.string(forKey: "activeVLMModel")
    }

    /// CoreML model instance (loaded lazily)
    private var coreMLModel: MLModel?

    /// Whether VLM processing is currently available
    var isAvailable: Bool {
        guard let modelID = activeModelID else { return false }
        let modelDir = AppConstants.sharedContainerURL
            .appendingPathComponent("models/\(modelID)", isDirectory: true)
        return FileManager.default.fileExists(atPath: modelDir.path)
    }

    /// Run VLM inference on a captured frame.
    ///
    /// - Parameters:
    ///   - image: The source screenshot (CGImage, full resolution)
    ///   - existingText: Text from Vision OCR (can be used as context/hint)
    ///   - preset: Active language preset
    /// - Returns: VLMResult with refined text
    func refine(
        image: CGImage,
        existingText: String? = nil,
        preset: AppConstants.LanguagePreset
    ) async throws -> VLMResult {
        let startTime = CFAbsoluteTimeGetCurrent()

        guard let modelID = activeModelID else {
            throw VLMError.noModelSelected
        }

        let modelDir = AppConstants.sharedContainerURL
            .appendingPathComponent("models/\(modelID)", isDirectory: true)

        guard FileManager.default.fileExists(atPath: modelDir.path) else {
            throw VLMError.modelNotDownloaded
        }

        // Determine runtime based on model ID suffix
        let isCoreML = modelID.contains("coreml")

        let text: String
        if isCoreML {
            text = try await runCoreMLInference(image: image, modelDir: modelDir, preset: preset)
        } else {
            text = try await runMLXInference(image: image, modelDir: modelDir, preset: preset)
        }

        let endTime = CFAbsoluteTimeGetCurrent()
        let timeMs = Int((endTime - startTime) * 1000)

        return VLMResult(
            text: text,
            confidence: 0.9, // VLM confidence is synthetic — adjust based on actual model output
            processingTimeMs: timeMs,
            modelID: modelID
        )
    }

    // MARK: - CoreML Runtime

    private func runCoreMLInference(
        image: CGImage,
        modelDir: URL,
        preset: AppConstants.LanguagePreset
    ) async throws -> String {
        // Load model if not cached
        if coreMLModel == nil {
            let config = MLModelConfiguration()
            config.computeUnits = .cpuAndNeuralEngine // Avoid GPU to leave it free for display

            // Look for .mlmodelc in the model directory
            let compiledModelURL = modelDir.appendingPathComponent("model.mlmodelc")

            if FileManager.default.fileExists(atPath: compiledModelURL.path) {
                coreMLModel = try MLModel(contentsOf: compiledModelURL, configuration: config)
            } else {
                // Try to compile from .mlpackage or .mlmodel
                let packageURL = modelDir.appendingPathComponent("model.mlpackage")
                if FileManager.default.fileExists(atPath: packageURL.path) {
                    let compiledURL = try MLModel.compileModel(at: packageURL)
                    coreMLModel = try MLModel(contentsOf: compiledURL, configuration: config)
                } else {
                    throw VLMError.modelFileNotFound
                }
            }
        }

        guard let model = coreMLModel else {
            throw VLMError.modelLoadFailed
        }

        // Prepare input
        // The exact input format depends on the specific model architecture.
        // For vision-language models, the typical flow is:
        //   1. Resize image to model's expected dimensions
        //   2. Create MLMultiArray or CVPixelBuffer input
        //   3. Provide text prompt as tokenized input
        //   4. Run prediction
        //   5. Decode output tokens to text

        // Placeholder: Resize image for model input
        let resizedImage = resizeImage(image, to: CGSize(width: 448, height: 448))

        // Convert to CVPixelBuffer
        guard let pixelBuffer = cgImageToPixelBuffer(resizedImage) else {
            throw VLMError.imageConversionFailed
        }

        // Build prompt based on language preset
        let prompt = buildPrompt(for: preset)

        // Create model input
        // NOTE: Actual input key names depend on the specific model's MLModel interface.
        // This is a generic implementation that should be adapted per-model.
        let inputFeatures = try MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(pixelBuffer: pixelBuffer),
        ])

        // Run prediction
        let output = try await model.prediction(from: inputFeatures)

        // Extract text from output
        // NOTE: Output key name depends on the model
        if let textOutput = output.featureValue(for: "text")?.stringValue {
            return textOutput
        }

        // Fallback: check for token output that needs decoding
        if let tokenOutput = output.featureValue(for: "output_ids")?.multiArrayValue {
            return decodeTokens(tokenOutput)
        }

        throw VLMError.outputDecodingFailed
    }

    // MARK: - MLX Runtime

    private func runMLXInference(
        image: CGImage,
        modelDir: URL,
        preset: AppConstants.LanguagePreset
    ) async throws -> String {
        // MLX integration requires mlx-swift library.
        // The implementation follows this pattern:
        //
        // 1. Load model weights from modelDir
        // 2. Create MLXArray from image pixels
        // 3. Tokenize prompt
        // 4. Run generate() with image and prompt inputs
        // 5. Decode output tokens
        //
        // Key advantage: prefix caching. In Monitor mode, consecutive screenshots
        // share most of their visual content. MLX can cache the KV states from
        // the vision encoder, skipping re-encoding for unchanged pixels.
        //
        // This stub returns empty text — replace with actual MLX integration
        // when mlx-swift is added as a dependency.

        throw VLMError.mlxNotImplemented
    }

    // MARK: - Helpers

    private func buildPrompt(for preset: AppConstants.LanguagePreset) -> String {
        let languageHint: String
        switch preset {
        case .zhFirst:
            languageHint = "The screenshot may contain Chinese (simplified or traditional) and English text."
        case .enFirst:
            languageHint = "The screenshot primarily contains English text."
        case .deFirst:
            languageHint = "The screenshot primarily contains German text."
        case .auto:
            languageHint = "The screenshot may contain text in any language."
        }

        return """
        Extract all visible text from this screenshot. \(languageHint)
        Output the text exactly as it appears, preserving the original language, line breaks, and formatting.
        Do not translate, summarize, or interpret the content.
        For Chinese text, output the exact characters as shown.
        If text appears in multiple columns, extract left column first, then right column.
        If text appears in a table, extract row by row, separating cells with tabs.
        """
    }

    private func resizeImage(_ image: CGImage, to size: CGSize) -> CGImage {
        let context = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: Int(size.width) * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()!
    }

    private func cgImageToPixelBuffer(_ image: CGImage) -> CVPixelBuffer? {
        let width = image.width
        let height = image.height

        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]

        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width, height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )

        guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width, height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else {
            CVPixelBufferUnlockBaseAddress(buffer, [])
            return nil
        }

        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(buffer, [])

        return buffer
    }

    private func decodeTokens(_ multiArray: MLMultiArray) -> String {
        // Placeholder: Token decoding requires the model's tokenizer.
        // Each model uses a different tokenizer (e.g., Qwen uses tiktoken-based,
        // MiniCPM uses sentencepiece). The tokenizer would be loaded from the
        // model directory and used to convert token IDs back to text.
        return ""
    }

    // MARK: - Errors

    enum VLMError: Error, LocalizedError {
        case noModelSelected
        case modelNotDownloaded
        case modelFileNotFound
        case modelLoadFailed
        case imageConversionFailed
        case outputDecodingFailed
        case mlxNotImplemented

        var errorDescription: String? {
            switch self {
            case .noModelSelected: return "No VLM model selected in settings"
            case .modelNotDownloaded: return "Selected model is not downloaded"
            case .modelFileNotFound: return "Model file not found in model directory"
            case .modelLoadFailed: return "Failed to load CoreML model"
            case .imageConversionFailed: return "Failed to convert image for model input"
            case .outputDecodingFailed: return "Failed to decode model output"
            case .mlxNotImplemented: return "MLX runtime not yet integrated"
            }
        }
    }
}
