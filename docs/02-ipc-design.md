# IPC Design: Cross-Process Communication

## Overview

ClipCapture spans three OS processes (main app, broadcast extension, keyboard extension) that must exchange data efficiently. This document specifies every IPC channel, its purpose, data format, and failure modes.

---

## Communication Channels

### Channel 1: Darwin Notification Center (Signaling)

**Purpose:** Lightweight, zero-payload notifications between processes. Used for state transitions and coordination signals, never for data transfer.

**Mechanism:** `CFNotificationCenterGetDarwinNotifyCenter()` — this is the Core Foundation wrapper around the low-level `notify(3)` system. Notifications are system-wide, identified by string names, and carry no payload.

**Registered notification names:**

| Name | Sender | Receiver | Meaning |
|------|--------|----------|---------|
| `com.clipcapture.snap_requested` | Main App | Extension | "Grab the current frame and confirm" |
| `com.clipcapture.frame_ready` | Extension | Main App | "Frame is written and safe to read" |
| `com.clipcapture.significant_change` | Extension | Main App | "Screen content changed (Monitor mode)" |
| `com.clipcapture.session_ended` | Extension | Main App | "Broadcast session stopped" |
| `com.clipcapture.mode_changed` | Main App | Extension | "User switched modes (read new mode from UserDefaults)" |
| `com.clipcapture.store_updated` | Main App | Keyboard | "New clip saved (supplement to Core Data notification)" |

**Latency:** Darwin notifications are delivered within ~1-5ms on iOS. They are interrupt-driven, not polled.

**Reliability:** Darwin notifications are best-effort — they can be dropped under extreme system pressure. For the critical `snap_requested → frame_ready` path, add a timeout in the main app (200ms). If no `frame_ready` is received, retry the notification once. If still no response, assume the extension is dead and alert the user.

**Registration pattern:**

```
// Conceptual — not code to copy directly
Register observer for "com.clipcapture.frame_ready"
  callback: { read frame from shared memory, run OCR pipeline }

Post "com.clipcapture.snap_requested"
  // Extension receives this and writes frame
```

**Threading:** Darwin notification callbacks fire on the thread that registered them (if run loop based) or an arbitrary thread (if using `dispatch`). The callback should be thread-safe and minimal — post to a known queue for actual work.

---

### Channel 2: Shared Memory (Frame Data)

**Purpose:** Transfer raw pixel data from the broadcast extension to the main app without disk I/O or serialization overhead.

**Mechanism:** Memory-mapped file in the App Group shared container.

#### Setup

1. **File path:** `<App Group Container>/capture/frame_buffer`
2. **File size:** Pre-allocated at extension startup. Calculate as:
   ```
   header_size = 256 bytes (aligned to page boundary)
   frame_size = bytesPerRow × height × 1 (for single-channel if grayscale) or × 4 (BGRA)
   total_size = header_size + (frame_size × 2)  // double buffer
   ```
   For 2622×1206 BGRA: header (256) + 2 × (2622 × 4 × 1206) = ~25.3 MB

3. **Creation:** Extension creates the file (if not exists) and sets size via `ftruncate`. Then `mmap` with `MAP_SHARED`.
4. **Opening:** Main app opens the existing file and `mmap` with `MAP_SHARED`.
5. **Cleanup:** Extension `munmap`s and deletes the file in `broadcastFinished()`. Main app `munmap`s when it detects session end.

#### Memory Layout

```
Offset 0x000: Header (256 bytes, page-aligned)
  [0-3]   magic: UInt32 = 0xCC_FRAME (validity check)
  [4-7]   version: UInt32 = 1
  [8-11]  active_slot: UInt32 (0 or 1 — which slot has the latest complete frame)
  [12-15] slot_state[0]: UInt32 (0=empty, 1=writing, 2=ready)
  [16-19] slot_state[1]: UInt32
  [20-23] width: UInt32
  [24-27] height: UInt32
  [28-31] bytes_per_row: UInt32
  [32-35] pixel_format: UInt32 (kCVPixelFormatType_32BGRA)
  [36-43] timestamp: UInt64 (mach_absolute_time of frame capture)
  [44-47] orientation: UInt32
  [48-55] frame_counter: UInt64 (monotonically increasing, for dedup)
  [56-63] phash_current: UInt64 (current frame's perceptual hash)
  [64-71] phash_previous: UInt64 (previous frame's perceptual hash)
  [72-255] reserved (zero-filled)

Offset 0x100: Slot 0 (frame_size bytes)
  Raw BGRA pixel data, row-major, top-left origin
  (Note: CVPixelBuffer origin is top-left, unlike Vision's bottom-left)

Offset 0x100 + frame_size: Slot 1 (frame_size bytes)
  Raw BGRA pixel data
```

#### Synchronization Protocol

The double-buffer scheme eliminates the need for locks:

**Extension (writer):**
```
1. Determine write_slot = (active_slot + 1) % 2  // the non-active slot
2. Set slot_state[write_slot] = WRITING
3. Copy CVPixelBuffer data to slot's memory region
4. Update header metadata (timestamp, dimensions, orientation, etc.)
5. Set slot_state[write_slot] = READY
6. Set active_slot = write_slot  // atomic store with release semantics
7. Increment frame_counter
```

**Main App (reader):**
```
1. Read active_slot  // atomic load with acquire semantics
2. Check slot_state[active_slot] == READY
3. Read frame data from the active slot
4. (The extension may be writing to the OTHER slot simultaneously — no conflict)
```

**Edge case:** If the reader is slow and the writer wraps around to the same slot, the reader might get a partially new frame. This is acceptable — at 120fps, the visual difference between frame N and frame N+2 is imperceptible. For correctness, the reader can check `frame_counter` before and after reading; if it changed, the frame was overwritten during read, and the reader should re-read.

#### Memory Ordering

Use `OSAtomicCompareAndSwap32` or Swift's `Atomic` types (from the Synchronization module in Swift 6) for the `active_slot` and `slot_state` fields. The critical requirement is:
- Writer: all pixel data writes must be visible before `active_slot` is updated (store-release)
- Reader: `active_slot` read must happen before pixel data reads (load-acquire)

On ARM64 (all modern iPhones), `dmb ish` barriers ensure this. Swift `Atomic` with `.releasing` store and `.acquiring` load handles it correctly.

---

### Channel 3: App Group UserDefaults (Configuration)

**Purpose:** Share configuration state that changes infrequently (mode, language preset, thresholds).

**Mechanism:** `UserDefaults(suiteName: "group.com.clipcapture.shared")`

**Keys:**

| Key | Type | Writer | Reader | Purpose |
|-----|------|--------|--------|---------|
| `capture_mode` | String | Main App | Extension | "snap" or "monitor" |
| `monitor_interval` | Double | Main App | Extension | Seconds between samples |
| `change_threshold` | Int | Main App | Extension | pHash hamming distance threshold |
| `language_preset` | String | Main App | Main App (Pipeline) | "zh_first", "en_first", "de_first" |
| `extension_heartbeat` | Double | Extension | Main App | TimeInterval of last extension activity |
| `session_active` | Bool | Extension | Main App, Keyboard | Is broadcast session running? |

**Update propagation:** When the main app writes a config change, it also posts a Darwin notification `com.clipcapture.mode_changed` so the extension picks it up immediately rather than waiting for its next UserDefaults read cycle.

---

### Channel 4: Core Data Shared Store (Clip Data)

**Purpose:** Persistent storage for clips, accessible by main app (read-write) and keyboard extension (read-only).

**Mechanism:** Core Data with `NSPersistentContainer` using a store URL in the App Group container. Persistent History Tracking and Remote Change Notifications enabled.

See `docs/05-clip-store.md` for full specification.

**Cross-process notification:** When the main app writes a new clip, Core Data automatically fires `NSPersistentStoreRemoteChangeNotification` to all processes that have the same store open. The keyboard extension observes this notification to refresh its clips carousel.

---

## Full Snap Data Flow (Detailed)

```
T+0ms:    User presses Action Button
T+1ms:    iOS delivers press to configured App Shortcut
T+2ms:    SnapFrameIntent.perform() begins in main app process (backgrounded)
T+3ms:    Intent calls hapticGenerator.prepare() (pre-spins Taptic Engine)
T+5ms:    Intent posts Darwin notification "snap_requested"
T+7ms:    Extension receives notification
T+7ms:    Extension reads active_slot, confirms slot_state == READY
T+8ms:    Extension posts Darwin notification "frame_ready"
T+10ms:   Main app receives "frame_ready"
T+11ms:   Main app reads frame from shared memory (mmap — just pointer arithmetic)
T+12ms:   Main app creates CGImage from raw pixel data
T+15ms:   Main app submits VNRecognizeTextRequest to Vision
T+15ms:   (Parallel) Main app compresses frame to JPEG for storage
T+80ms:   Vision OCR completes (fast case, clean text)
T+200ms:  Vision OCR completes (complex case, mixed languages)
T+81ms:   Main app extracts text observations, creates Clip + ClipDerivate
T+82ms:   Main app saves to Core Data
T+83ms:   Main app copies text to UIPasteboard
T+84ms:   Main app calls hapticGenerator.impactOccurred()
T+85ms:   Main app updates Live Activity (if active)
T+86ms:   Main app re-renders PiP frame (if active)
T+87ms:   Core Data fires Remote Change Notification → Keyboard refreshes

Total: ~85-205ms from button press to clipboard
```

---

## Failure Modes and Recovery

### Extension Dies Mid-Session

**Detection:** Main app checks `extension_heartbeat` in shared UserDefaults every 10 seconds. If the timestamp is >15 seconds stale, the extension is dead.

**Recovery:**
1. Update state machine to OFF
2. Update Live Activity: "Capture stopped — tap to re-arm"
3. Clean up shared memory mapping
4. When user re-opens app, show Session Screen with prompt to restart broadcast

### Darwin Notification Dropped

**Detection:** Main app sets a 200ms timeout after posting `snap_requested`. If no `frame_ready` arrives, the notification was dropped.

**Recovery:**
1. Retry `snap_requested` once
2. If still no response after 200ms, check extension heartbeat
3. If extension is alive (heartbeat fresh), try one more time
4. If extension is dead, alert user

### Shared Memory Corruption

**Detection:** Check `magic` field (0xCC_FRAME) on every read. If it doesn't match, the memory region is corrupted or unmapped.

**Recovery:**
1. `munmap` the region
2. Re-open and re-map the file
3. If the file doesn't exist, the extension has cleaned up — session is over

### Main App Killed While Extension Runs

The extension continues running independently (it's a separate process). It keeps writing frames to shared memory. When the main app is relaunched:
1. Re-map the shared memory region
2. Re-register Darwin notification observers
3. Resume as if nothing happened (the extension never knew the app was gone)

---

## Performance Characteristics

| Operation | Expected Latency | Measured On |
|-----------|-----------------|-------------|
| Darwin notification post → receive | 1–5ms | iOS 17, A16 Pro |
| mmap'd file frame read (12MB) | <1ms | Page-cached, no I/O |
| CVPixelBuffer → shared memory copy | 2–5ms | memcpy of ~12.7MB |
| Atomic flag read/write | <1μs | ARM64 atomics |
| UserDefaults cross-process read | 5–20ms | Can be cached |

### Why Not Other IPC Mechanisms?

| Mechanism | Why Not |
|-----------|---------|
| XPC Services | Not available between app and app extension in the same way as macOS. iOS extensions use limited IPC. |
| NSDistributedNotificationCenter | Not available on iOS |
| URLSession / local HTTP | Massive overkill, latency 10-50ms+ |
| Pipe / Unix socket | Possible but more complex setup than mmap, no advantage for large buffer transfer |
| Pasteboard (shared) | Too slow, iOS throttles writes, triggers paste prompts |
| CloudKit / Network | Not for local real-time IPC |
