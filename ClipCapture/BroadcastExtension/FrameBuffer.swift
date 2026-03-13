import Foundation
import CoreMedia
import CoreVideo

/// Manages the double-buffered shared memory region for frame transfer.
///
/// The extension writes frames here; the main app reads from here.
/// Uses mmap'd file in the App Group container for cross-process shared memory.
///
/// Memory layout (see AppConstants.FrameBuffer for offsets):
///   [Header: 256 bytes] [Slot 0: ~12.7MB] [Slot 1: ~12.7MB]
///   Total: ~25.6MB
///
/// Double-buffer protocol:
///   - Extension writes to the inactive slot, then atomically swaps the active slot pointer
///   - Main app reads from the active slot (safe because extension is writing to the other one)
///   - No locks needed — one writer, one reader, never access the same slot simultaneously
final class FrameBuffer {

    private var mappedMemory: UnsafeMutableRawPointer?
    private var fileDescriptor: Int32 = -1
    private let bufferSize = AppConstants.FrameBuffer.totalBufferSize

    /// Initialize the shared memory region (create file, mmap it)
    /// - Returns: true if initialization succeeded
    func initialize() -> Bool {
        let url = AppConstants.frameBufferURL

        // Ensure parent directory exists
        let parentDir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        // Create or open the buffer file
        let path = url.path
        fileDescriptor = open(path, O_CREAT | O_RDWR, 0o644)
        guard fileDescriptor >= 0 else {
            return false
        }

        // Set file size
        guard ftruncate(fileDescriptor, off_t(bufferSize)) == 0 else {
            close(fileDescriptor)
            fileDescriptor = -1
            return false
        }

        // Memory-map the file
        mappedMemory = mmap(
            nil,
            bufferSize,
            PROT_READ | PROT_WRITE,
            MAP_SHARED,
            fileDescriptor,
            0
        )

        guard mappedMemory != MAP_FAILED else {
            close(fileDescriptor)
            fileDescriptor = -1
            mappedMemory = nil
            return false
        }

        // Initialize header
        writeHeader()

        return true
    }

    /// Write a video frame to the inactive buffer slot
    func writeFrame(_ sampleBuffer: CMSampleBuffer) {
        guard let memory = mappedMemory else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }

        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let dataSize = bytesPerRow * height

        // Determine which slot to write to (the one NOT currently active)
        let header = memory.assumingMemoryBound(to: UInt8.self)
        let currentActiveSlot = header
            .advanced(by: AppConstants.FrameBuffer.offsetActiveSlot)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee }
        let writeSlot = (currentActiveSlot + 1) % 2

        // Mark the write slot as "writing"
        let slotStateOffset = writeSlot == 0
            ? AppConstants.FrameBuffer.offsetSlotState0
            : AppConstants.FrameBuffer.offsetSlotState1

        header.advanced(by: slotStateOffset)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { ptr in
                OSAtomicCompareAndSwap32(
                    Int32(ptr.pointee),
                    Int32(AppConstants.FrameBuffer.slotWriting),
                    UnsafeMutablePointer<Int32>(OpaquePointer(ptr))
                )
            }

        // Copy pixel data to the write slot
        let slotOffset = AppConstants.FrameBuffer.headerSize
            + (Int(writeSlot) * AppConstants.FrameBuffer.frameSlotSize)

        let destPtr = memory.advanced(by: slotOffset)

        // Handle row-by-row copy if bytesPerRow differs from expected
        let expectedBytesPerRow = AppConstants.FrameBuffer.bytesPerRow
        if bytesPerRow == expectedBytesPerRow && dataSize <= AppConstants.FrameBuffer.frameSlotSize {
            // Fast path: single memcpy
            memcpy(destPtr, baseAddress, min(dataSize, AppConstants.FrameBuffer.frameSlotSize))
        } else {
            // Row-by-row copy (handles padding differences)
            let copyWidth = min(bytesPerRow, expectedBytesPerRow)
            let copyHeight = min(height, AppConstants.FrameBuffer.frameHeight)
            for row in 0..<copyHeight {
                let srcRow = baseAddress.advanced(by: row * bytesPerRow)
                let dstRow = destPtr.advanced(by: row * expectedBytesPerRow)
                memcpy(dstRow, srcRow, copyWidth)
            }
        }

        // Update metadata in header
        header.advanced(by: AppConstants.FrameBuffer.offsetWidth)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee = UInt32(width) }
        header.advanced(by: AppConstants.FrameBuffer.offsetHeight)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee = UInt32(height) }
        header.advanced(by: AppConstants.FrameBuffer.offsetBytesPerRow)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee = UInt32(bytesPerRow) }
        header.advanced(by: AppConstants.FrameBuffer.offsetTimestamp)
            .withMemoryRebound(to: UInt64.self, capacity: 1) { $0.pointee = mach_absolute_time() }

        // Increment frame counter
        header.advanced(by: AppConstants.FrameBuffer.offsetFrameCounter)
            .withMemoryRebound(to: UInt64.self, capacity: 1) { $0.pointee += 1 }

        // Mark the write slot as "ready"
        header.advanced(by: slotStateOffset)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { ptr in
                OSAtomicCompareAndSwap32(
                    Int32(AppConstants.FrameBuffer.slotWriting),
                    Int32(AppConstants.FrameBuffer.slotReady),
                    UnsafeMutablePointer<Int32>(OpaquePointer(ptr))
                )
            }

        // Atomically swap the active slot pointer
        header.advanced(by: AppConstants.FrameBuffer.offsetActiveSlot)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { ptr in
                OSAtomicCompareAndSwap32(
                    Int32(currentActiveSlot),
                    Int32(writeSlot),
                    UnsafeMutablePointer<Int32>(OpaquePointer(ptr))
                )
            }
    }

    /// Check if the buffer has a valid frame ready for reading
    var isReady: Bool {
        guard let memory = mappedMemory else { return false }
        let header = memory.assumingMemoryBound(to: UInt8.self)

        let magic = header.advanced(by: AppConstants.FrameBuffer.offsetMagic)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee }

        guard magic == AppConstants.FrameBuffer.magic else { return false }

        let activeSlot = header.advanced(by: AppConstants.FrameBuffer.offsetActiveSlot)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee }

        let slotStateOffset = activeSlot == 0
            ? AppConstants.FrameBuffer.offsetSlotState0
            : AppConstants.FrameBuffer.offsetSlotState1

        let state = header.advanced(by: slotStateOffset)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee }

        return state == AppConstants.FrameBuffer.slotReady
    }

    /// Clean up shared memory and file
    func cleanup() {
        if let memory = mappedMemory {
            munmap(memory, bufferSize)
            mappedMemory = nil
        }
        if fileDescriptor >= 0 {
            close(fileDescriptor)
            fileDescriptor = -1
        }
        // Optionally delete the file
        try? FileManager.default.removeItem(at: AppConstants.frameBufferURL)
    }

    // MARK: - Private

    private func writeHeader() {
        guard let memory = mappedMemory else { return }
        let header = memory.assumingMemoryBound(to: UInt8.self)

        // Zero out header
        memset(header, 0, AppConstants.FrameBuffer.headerSize)

        // Write magic and version
        header.advanced(by: AppConstants.FrameBuffer.offsetMagic)
            .withMemoryRebound(to: UInt32.self, capacity: 1) {
                $0.pointee = AppConstants.FrameBuffer.magic
            }
        header.advanced(by: AppConstants.FrameBuffer.offsetVersion)
            .withMemoryRebound(to: UInt32.self, capacity: 1) {
                $0.pointee = AppConstants.FrameBuffer.version
            }

        // Active slot = 0 initially, both slots empty
        header.advanced(by: AppConstants.FrameBuffer.offsetActiveSlot)
            .withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee = 0 }
        header.advanced(by: AppConstants.FrameBuffer.offsetSlotState0)
            .withMemoryRebound(to: UInt32.self, capacity: 1) {
                $0.pointee = AppConstants.FrameBuffer.slotEmpty
            }
        header.advanced(by: AppConstants.FrameBuffer.offsetSlotState1)
            .withMemoryRebound(to: UInt32.self, capacity: 1) {
                $0.pointee = AppConstants.FrameBuffer.slotEmpty
            }
    }

    deinit {
        cleanup()
    }
}
