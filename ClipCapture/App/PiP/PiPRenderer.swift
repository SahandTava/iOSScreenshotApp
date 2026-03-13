import CoreGraphics
import CoreMedia
import CoreVideo
import CoreText
import UIKit

/// Renders the PiP overlay content as CVPixelBuffers.
///
/// The PiP window is a "fake video" — this renderer draws UI content
/// (status, clip text, session info) into pixel buffers that get fed to
/// an AVSampleBufferDisplayLayer.
///
/// The renderer uses Core Graphics and Core Text for CJK-safe text rendering.
/// It does NOT use UIKit views — everything is drawn into a CGContext directly.
final class PiPRenderer {

    /// Content to display in the PiP overlay
    struct Content {
        var isArmed: Bool = false
        var mode: String = "SNAP"
        var lastClipText: String = ""
        var clipCount: Int = 0
        var isProcessing: Bool = false
        var relativeTime: String = ""
    }

    /// PiP rendering dimensions (at @1x — actual pixels depend on device scale)
    private let renderWidth: Int
    private let renderHeight: Int

    /// Monotonically increasing frame counter for CMTime generation
    private var frameCount: Int64 = 0

    init(width: Int = 640, height: Int = 360) {
        self.renderWidth = width
        self.renderHeight = height
    }

    /// Render the current content to a CMSampleBuffer suitable for PiP display.
    ///
    /// Called by the heartbeat timer (1-2fps) and whenever content changes.
    /// Uses monotonically increasing timestamps to keep AVSampleBufferDisplayLayer happy.
    ///
    /// - Parameter content: The current state to display
    /// - Returns: A CMSampleBuffer wrapping the rendered pixel buffer, or nil on failure
    func renderFrame(content: Content) -> CMSampleBuffer? {
        // Create pixel buffer
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]

        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            renderWidth,
            renderHeight,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )

        guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)

        // Create CGContext
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: baseAddress,
            width: renderWidth,
            height: renderHeight,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return nil }

        // Draw the PiP content
        drawContent(context: context, content: content)

        // Wrap in CMSampleBuffer with monotonic timestamp
        return createSampleBuffer(from: buffer)
    }

    // MARK: - Drawing

    private func drawContent(context: CGContext, content: Content) {
        let width = CGFloat(renderWidth)
        let height = CGFloat(renderHeight)

        // Background: semi-transparent dark with rounded corners
        context.setFillColor(UIColor.systemBackground.withAlphaComponent(0.92).cgColor)
        let backgroundRect = CGRect(x: 0, y: 0, width: width, height: height)
        let backgroundPath = CGPath(
            roundedRect: backgroundRect,
            cornerWidth: 24, cornerHeight: 24,
            transform: nil
        )
        context.addPath(backgroundPath)
        context.fillPath()

        // Border
        context.setStrokeColor(UIColor.separator.cgColor)
        context.setLineWidth(1)
        context.addPath(backgroundPath)
        context.strokePath()

        // Status bar
        let statusDotColor: UIColor
        if content.isProcessing {
            statusDotColor = .systemYellow
        } else if content.isArmed {
            statusDotColor = .systemGreen
        } else {
            statusDotColor = .systemGray
        }

        // Status dot
        context.setFillColor(statusDotColor.cgColor)
        context.fillEllipse(in: CGRect(x: 16, y: height - 36, width: 12, height: 12))

        // Status text
        drawText(
            context: context,
            text: content.isArmed ? "ARMED" : "OFF",
            rect: CGRect(x: 34, y: height - 40, width: 80, height: 20),
            fontSize: 14,
            color: .label,
            bold: true
        )

        // Mode
        drawText(
            context: context,
            text: content.mode,
            rect: CGRect(x: width / 2, y: height - 40, width: 100, height: 20),
            fontSize: 13,
            color: .secondaryLabel,
            bold: false
        )

        // Clip count
        drawText(
            context: context,
            text: "\(content.clipCount) clips",
            rect: CGRect(x: width - 100, y: height - 40, width: 84, height: 20),
            fontSize: 12,
            color: .secondaryLabel,
            bold: false
        )

        // Separator line
        context.setStrokeColor(UIColor.separator.cgColor)
        context.setLineWidth(0.5)
        context.move(to: CGPoint(x: 12, y: height - 50))
        context.addLine(to: CGPoint(x: width - 12, y: height - 50))
        context.strokePath()

        // Clip text (main content area)
        if !content.lastClipText.isEmpty {
            let textRect = CGRect(x: 16, y: 30, width: width - 32, height: height - 90)
            drawText(
                context: context,
                text: String(content.lastClipText.prefix(200)),
                rect: textRect,
                fontSize: 16,
                color: .label,
                bold: false
            )
        }

        // Relative time
        if !content.relativeTime.isEmpty {
            drawText(
                context: context,
                text: content.relativeTime,
                rect: CGRect(x: 16, y: 8, width: 200, height: 18),
                fontSize: 11,
                color: .tertiaryLabel,
                bold: false
            )
        }
    }

    /// Draw text using Core Text (supports CJK characters)
    private func drawText(
        context: CGContext,
        text: String,
        rect: CGRect,
        fontSize: CGFloat,
        color: UIColor,
        bold: Bool
    ) {
        let font: UIFont = bold
            ? .boldSystemFont(ofSize: fontSize)
            : .systemFont(ofSize: fontSize)

        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]

        let attributedString = NSAttributedString(string: text, attributes: attributes)

        // Flip coordinates for Core Text (Core Text uses bottom-left origin)
        context.saveGState()
        context.translateBy(x: rect.origin.x, y: rect.origin.y + rect.height)
        context.scaleBy(x: 1, y: -1)

        let frameSetter = CTFramesetterCreateWithAttributedString(attributedString)
        let path = CGPath(rect: CGRect(origin: .zero, size: rect.size), transform: nil)
        let frame = CTFramesetterCreateFrame(frameSetter, CFRange(), path, nil)

        CTFrameDraw(frame, context)

        context.restoreGState()
    }

    // MARK: - CMSampleBuffer Creation

    private func createSampleBuffer(from pixelBuffer: CVPixelBuffer) -> CMSampleBuffer? {
        var formatDescription: CMVideoFormatDescription?
        let fmtStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription
        )

        guard fmtStatus == noErr, let fmt = formatDescription else { return nil }

        frameCount += 1
        var timing = CMSampleTimingInfo(
            duration: CMTimeMake(value: 1, timescale: 30),
            presentationTimeStamp: CMTimeMake(value: frameCount, timescale: 30),
            decodeTimeStamp: .invalid
        )

        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: fmt,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )

        guard sbStatus == noErr else { return nil }
        return sampleBuffer
    }
}
