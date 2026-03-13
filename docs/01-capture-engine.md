# Capture Engine: ReplayKit Broadcast Upload Extension

## Overview

The capture engine is a ReplayKit Broadcast Upload Extension (`RPBroadcastSampleHandler`) that receives a continuous stream of screen frames from iOS while a broadcast session is active. It serves as the foundational layer of ClipCapture — without it, nothing else works.

The extension's job is deliberately minimal: **hold the latest frame, signal when asked, and stay alive.** All heavy processing happens in the main app process.

---

## Extension Lifecycle

### Starting a Broadcast Session

The user initiates a broadcast through the system-provided `RPSystemBroadcastPickerView` embedded in the app's Session Screen. This presents a system UI sheet where the user selects "ClipCapture" as the broadcast destination. There is no way to bypass this system UI — it is Apple's security guarantee that the user explicitly consents to screen capture.

Once selected:
1. iOS launches the Broadcast Upload Extension in a separate process
2. `broadcastStarted(withSetupInfo:)` is called
3. The extension begins receiving `CMSampleBuffer` frames via `processSampleBuffer(_:with:)`
4. The orange recording indicator appears in the status bar

### Frame Delivery

`processSampleBuffer(_:with:)` is called for every frame the system captures. On iPhone 17 Pro with ProMotion, this can be up to 120fps. The `RPSampleBufferType` parameter distinguishes video frames (`.video`) from audio (`.audioApp`, `.audioMic`). ClipCapture only processes `.video` buffers.

**Critical constraint:** This callback is called on a serial dispatch queue. If you block in `processSampleBuffer`, frames queue up, memory spikes, and iOS kills the extension. The implementation must be non-blocking:

```
processSampleBuffer called
  │
  ├── Is it .video? No → return immediately
  │
  └── Yes:
      ├── Lock the buffer slot (atomic flag: .writing)
      ├── Extract CVPixelBuffer from CMSampleBuffer
      ├── Copy pixel data to shared memory region
      ├── Update metadata (timestamp, dimensions, orientation)
      ├── Unlock buffer slot (atomic flag: .ready)
      │
      ├── (Monitor mode only) Compute pHash of downsampled frame
      │   Compare to previous pHash
      │   If hamming distance > threshold:
      │     Send Darwin notification "significant_change"
      │
      └── Return (must be fast — target <1ms total)
```

### Receiving a Snap Request

When the Action Button triggers the App Intent in the main app, the main app sends a Darwin notification `com.clipcapture.snap_requested`. The extension listens for this notification.

On receiving the snap request, the extension does **not** need to do anything special — the latest frame is already in the shared memory buffer. The extension simply sends back a Darwin notification `com.clipcapture.frame_ready` to confirm the buffer is valid and not mid-write.

If the buffer is currently being written to (atomic flag = `.writing`), the extension waits for the current write to complete (microseconds) before sending the confirmation.

### Stopping a Broadcast

The broadcast stops when:
- The user taps "Stop" in the app's Session Screen
- The user taps the orange status bar indicator and confirms stop
- iOS kills the extension due to memory pressure
- The device reboots

On stop, `broadcastFinished()` is called. The extension should:
1. Clean up the shared memory region
2. Send a Darwin notification `com.clipcapture.session_ended`
3. The main app receives this and updates its state machine to OFF

If the extension is killed by Jetsam without `broadcastFinished()` being called, the main app should detect this via a periodic heartbeat check (extension writes a timestamp to shared UserDefaults every 5 seconds; if the timestamp is stale by >10 seconds, the session is dead).

---

## Frame Buffer Design

### Single-Slot vs Double-Slot

**Single-slot buffer:** One memory region that both the extension writes to and the main app reads from. Simpler, but requires synchronization to prevent tearing (reading while writing).

**Double-slot buffer (recommended):** Two memory regions. The extension alternates between them. The main app always reads the one that was most recently completed. No locking needed because the reader never accesses the slot being written to.

```
Slot A: [frame N]     ← main app reads this
Slot B: [writing N+1] ← extension writes here

After write completes:
Slot A: [stale]        ← will be overwritten next
Slot B: [frame N+1]    ← main app now reads this

Atomic pointer indicates which slot is "current"
```

### Memory Layout

For a 2622×1206 BGRA frame:
- Bytes per pixel: 4
- Bytes per row: 2622 × 4 = 10,488 bytes (may be padded to alignment boundary)
- Total frame size: ~12.7 MB unpadded

The shared memory region must hold:
- Double buffer: 2 × ~13 MB = ~26 MB
- Metadata header: 64 bytes (slot indicator, timestamp, dimensions, orientation, flags)
- Total: ~26 MB

This fits within the extension's ~50 MB limit, leaving ~24 MB for the extension's own code, stack, and runtime overhead.

### Memory Region Setup

The shared memory region is created by whichever process starts first (typically the extension, since it launches when the broadcast starts). The other process opens the existing region.

**Using mmap'd file in App Group container (recommended approach):**

```
Path: <App Group Container>/frame_buffer
Size: pre-allocated to exact buffer size
Flags: MAP_SHARED for cross-process visibility
```

**Alternative: POSIX shared memory (shm_open):**

```
Name: must be short (≤30 chars with App Group prefix)
Example: "group.clipcapture/fb" (if supported)
Flags: O_CREAT | O_RDWR, then mmap with MAP_SHARED
```

The mmap'd file approach is more reliable on iOS because it doesn't have the naming constraints of `shm_open` and survives extension restarts (the file persists). The POSIX approach has lower overhead but the naming limitation is a real prototyping risk.

**Recommendation:** Start with mmap'd file. If performance testing shows it's sufficient (it should be — the file is page-backed in memory, not actually written to flash on every frame), stay with it. Only move to `shm_open` if you measure meaningful latency from the file-backed approach.

---

## Change Detection (Monitor Mode Only)

### Perceptual Hash (pHash)

In Monitor mode, the extension needs to determine if the screen content has changed significantly since the last sample. Full-resolution pixel comparison is too expensive. Instead, use a perceptual hash:

1. Downsample the current frame to 32×32 grayscale (one `vImage` scale operation)
2. Apply DCT (Discrete Cosine Transform) to the 32×32 block
3. Take the top-left 8×8 DCT coefficients (low frequencies = structure)
4. Compute median of these 64 values
5. Generate 64-bit hash: each bit = 1 if coefficient > median, 0 otherwise

Comparing two frames = XOR the two 64-bit hashes and count set bits (hamming distance). This is a single CPU instruction (`popcount`).

**Cost:** The downsample + DCT + hash computation takes <100 microseconds on A19 Pro. This is noise compared to a 2-second sampling interval.

### Sampling Strategy

In Monitor mode, the extension does NOT process every frame. Instead:

1. A timer fires every N seconds (configurable, default 2)
2. On timer fire, the extension takes the current frame (already in the buffer) and computes its pHash
3. Compare hamming distance to the previous pHash
4. If distance > threshold (configurable, default 8 out of 64 bits = ~12.5% change):
   - Send Darwin notification `com.clipcapture.significant_change`
   - Main app receives notification and reads the frame for OCR
5. Store current pHash as "previous" for next comparison

**Threshold tuning guidance:**
- Threshold 4–6: very sensitive, triggers on scroll, cursor blink, animation
- Threshold 8–12: moderate, triggers on new page/dialog, significant content change
- Threshold 16+: conservative, only triggers on major screen changes (app switch, new screen)

Start with 8 and let the user tune via settings. The extension reads the threshold from App Group UserDefaults.

---

## Error Handling

### Extension Crash Recovery

If the extension crashes:
- iOS may automatically restart it if the broadcast session is still considered active (behavior varies by iOS version)
- The main app should detect stale heartbeats (see Lifecycle section) and alert the user via Live Activity
- The shared memory file persists in the App Group container, so re-opening it after restart is safe

### Memory Pressure

Monitor `os_proc_available_memory()` in the extension. If available memory drops below 15 MB:
1. Log a warning
2. Reduce buffer to single-slot (free one slot)
3. If still under pressure, stop change detection (Monitor mode degrades to "manual snap only")
4. If still under pressure, gracefully end the broadcast and notify the main app

### Frame Drop Handling

If `processSampleBuffer` is called faster than the extension can write to shared memory:
- Skip the frame. The next frame will overwrite. Dropping frames is always acceptable — the user wants the latest frame, not every frame.
- Never queue frames. Queuing is how you die by Jetsam.

---

## Debug & Instrumentation

The extension should write periodic diagnostics to a log file in the App Group container:
- Frames received per second (sampled, not counted per-frame — use a 5-second rolling average)
- Current memory usage (`os_proc_available_memory()`)
- Buffer write latency (time from `processSampleBuffer` entry to buffer write completion)
- Change detection results (Monitor mode: pHash values, hamming distances, trigger/no-trigger decisions)
- Heartbeat timestamp (for main app to detect extension death)

The main app's Session Screen should display these diagnostics in a debug panel, toggled via Settings.
