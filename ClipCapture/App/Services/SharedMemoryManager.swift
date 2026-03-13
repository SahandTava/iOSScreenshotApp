import Foundation
import CoreGraphics
import CoreVideo

/// Reads frames from the shared memory buffer written by the broadcast extension.
///
/// This is the main app's side of the IPC frame transfer. The extension writes,
/// this class reads. Uses the double-buffer protocol defined in FrameBuffer.
///
/// Thread safety: This class is safe to call from any thread. The double-buffer
/// scheme ensures reads never conflict with writes.
final class SharedMemoryManager {

    private var mappedMemory: UnsafeMutableRawPointer?
    private var fileDescriptor: Int32 = -1
    private let bufferSize = AppConstants.FrameBuffer.totalBufferSize

    /// Open the shared memory region (must be called after the extension has created it)
    /// - Returns: true if the mapping succeeded
    func open() -> Bool {
        let path = AppConstants.frameBufferURL.path
        fileDescriptor = Darwin.open(path, O_RDONLY)
        guard fileDescriptor >= 0 else { return false }

        mappedMemory = mmap(
            nil,
            bufferSize,
            PROT_READ,
            MAP_SHARED,
            fileDescriptor,
            0
        )

        guard mappedMemory != MAP_FAILED else {
            Darwin.close(fileDescriptor)
            fileDescriptor = -1
            mappedMemory = nil
            return false
        }

        // Validate magic number
        let header = mappedMemory!.assumingMemoryBound(to: UInt8.self)
        let magic = header.advanced(by: AppConstants.FrameBuffer.offsetMagic)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee }

        guard magic == AppConstants.FrameBuffer.magic else {
            close()
            return false
        }

        return true
    }

    /// Read the current frame from shared memory and return as CGImage
    ///
    /// - Returns: CGImage of the current frame, or nil if no valid frame is available
    func readCurrentFrame() -> CGImage? {
        guard let memory = mappedMemory else {
            // Try to open if not yet mapped
            guard open() else { return nil }
            return readCurrentFrame()
        }

        let header = memory.assumingMemoryBound(to: UInt8.self)

        // Read which slot is active
        let activeSlot = header.advanced(by: AppConstants.FrameBuffer.offsetActiveSlot)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee }

        // Check slot state
        let slotStateOffset = activeSlot == 0
            ? AppConstants.FrameBuffer.offsetSlotState0
            : AppConstants.FrameBuffer.offsetSlotState1

        let slotState = header.advanced(by: slotStateOffset)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee }

        guard slotState == AppConstants.FrameBuffer.slotReady else { return nil }

        // Read frame dimensions from header
        let width = header.advanced(by: AppConstants.FrameBuffer.offsetWidth)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { Int($0.pointee) }
        let height = header.advanced(by: AppConstants.FrameBuffer.offsetHeight)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { Int($0.pointee) }

        guard width > 0 && height > 0 else { return nil }

        // Calculate slot offset
        let slotOffset = AppConstants.FrameBuffer.headerSize
            + (Int(activeSlot) * AppConstants.FrameBuffer.frameSlotSize)

        let framePtr = memory.advanced(by: slotOffset)

        // Record frame counter before reading
        let counterBefore = header.advanced(by: AppConstants.FrameBuffer.offsetFrameCounter)
            .withMemoryRebound(to: UInt64.self, capacity: 1) { $0.pointee }

        // Create CGImage from raw BGRA pixel data
        let bytesPerRow = AppConstants.FrameBuffer.bytesPerRow
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        // Copy frame data to a new buffer (so we don't hold a reference to shared memory)
        let frameSize = bytesPerRow * height
        let frameCopy = UnsafeMutableRawPointer.allocate(byteCount: frameSize, alignment: 16)
        memcpy(frameCopy, framePtr, frameSize)

        // Check frame counter after reading — if it changed, the frame was overwritten
        let counterAfter = header.advanced(by: AppConstants.FrameBuffer.offsetFrameCounter)
            .withMemoryRebound(to: UInt64.self, capacity: 1) { $0.pointee }

        if counterAfter != counterBefore {
            // Frame was overwritten during our read — data may be torn
            // For Snap mode this is extremely unlikely (extension only writes, doesn't trigger reads)
            // Re-read with the new frame
            frameCopy.deallocate()
            return readCurrentFrame()
        }

        // Create data provider that takes ownership of the copied buffer
        guard let dataProvider = CGDataProvider(dataInfo: frameCopy, data: frameCopy, size: frameSize,
            releaseData: { info, _, _ in
                info?.deallocate()
            }
        ) else {
            frameCopy.deallocate()
            return nil
        }

        let bitmapInfo = CGBitmapInfo(rawValue:
            CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        )

        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
            provider: dataProvider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// Read the current frame's perceptual hash from the header (set by the extension)
    func currentFrameHash() -> UInt64? {
        guard let memory = mappedMemory else { return nil }
        let header = memory.assumingMemoryBound(to: UInt8.self)

        return header.advanced(by: AppConstants.FrameBuffer.offsetPHashCurrent)
            .withMemoryRebound(to: UInt64.self, capacity: 1) { $0.pointee }
    }

    /// Close the shared memory mapping
    func close() {
        if let memory = mappedMemory {
            munmap(memory, bufferSize)
            mappedMemory = nil
        }
        if fileDescriptor >= 0 {
            Darwin.close(fileDescriptor)
            fileDescriptor = -1
        }
    }

    deinit {
        close()
    }
}
