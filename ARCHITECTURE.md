# ClipCapture: Armed Capture Session App for iPhone 17 Pro

## Architecture & Developer Reference

---

## 1. Product Identity

This is **not** a screenshot app. It is an **armed capture session** tool that:

1. Maintains a persistent system-wide screen capture session via ReplayKit
2. Grabs individual frames on demand (Action Button) without screenshot animation or camera roll writes
3. Extracts text via a multi-tier pipeline (Apple Vision fast → Vision structured → on-device VLM)
4. Stores extracted clips persistently with full source frame history
5. Surfaces clips through multiple insertion channels: system clipboard (always), custom keyboard (primary interactive), Dynamic Island/Live Activity (status), PiP overlay (optional on-demand)

**Target hardware:** iPhone 17 Pro (A19 Pro, 2622×1206 display, 12GB unified memory)
**Distribution:** Personal device only — no App Store review constraints
**Primary language content:** Mixed Chinese (simplified + traditional) / English / German

---

## 2. System Architecture Overview

```
┌─────────────────────────────────────────────────────────────────┐
│                        iOS System                                │
│                                                                  │
│  ┌──────────────┐    ┌──────────────────────────────────────┐   │
│  │ Action Button │───▶│ App Intent (Main App Process, BG)    │   │
│  └──────────────┘    └────────────┬─────────────────────────┘   │
│                                   │ Darwin Notification          │
│                                   ▼                              │
│  ┌────────────────────────────────────────────────────┐         │
│  │ ReplayKit Broadcast Upload Extension               │         │
│  │ ┌────────────────────────────────────────────────┐ │         │
│  │ │ Single-frame ring buffer (shared memory/mmap)  │ │         │
│  │ │ Change detection (pHash, Monitor mode only)    │ │         │
│  │ └──────────────────────┬─────────────────────────┘ │         │
│  └────────────────────────┼───────────────────────────┘         │
│                           │ Darwin Notification ("frame ready") │
│                           ▼                                      │
│  ┌────────────────────────────────────────────────────┐         │
│  │ Main App Process                                   │         │
│  │ ┌──────────────┐  ┌──────────────┐  ┌───────────┐ │         │
│  │ │ Vision OCR   │  │ VLM Engine   │  │ Clip Store│ │         │
│  │ │ (Fast Path)  │  │ (Rich Path)  │  │ (CoreData)│ │         │
│  │ └──────┬───────┘  └──────┬───────┘  └─────┬─────┘ │         │
│  │        │                 │                 │       │         │
│  │        └─────────────────┴─────────┬───────┘       │         │
│  │                                    │               │         │
│  │  ┌─────────┐  ┌───────────┐  ┌────┴────┐         │         │
│  │  │System   │  │Live       │  │PiP      │         │         │
│  │  │Clipboard│  │Activity   │  │Overlay  │         │         │
│  │  └─────────┘  └───────────┘  └─────────┘         │         │
│  └────────────────────────────────────────────────────┘         │
│                           │ Core Data Remote Change Notification │
│                           ▼                                      │
│  ┌────────────────────────────────────────────────────┐         │
│  │ Keyboard Extension                                 │         │
│  │ Recent clips carousel → textDocumentProxy insert   │         │
│  └────────────────────────────────────────────────────┘         │
└─────────────────────────────────────────────────────────────────┘
```

### Process Boundaries (Critical)

The app spans **three separate OS processes** with hard resource limits:

| Process | Memory Ceiling | Role | ML Allowed? |
|---------|---------------|------|-------------|
| Main App | ~1.5–3 GB | OCR, VLM, UI, Clip Store writes | Yes |
| Broadcast Extension | ~50 MB (Jetsam) | Frame buffer, change detection | **No** |
| Keyboard Extension | ~30–70 MB (Jetsam) | Clip display, text insertion | **No** |

**Iron rule:** The broadcast extension and keyboard extension must never run ML inference, hold frame queues, or allocate large image buffers. They exist to shuttle data and render lightweight UI.

---

## 3. State Machine

```
         ┌─────┐
         │ OFF │ ◀──── App launch default
         └──┬──┘
            │ User taps "Start Capture" → System Broadcast Picker
            ▼
       ┌────────┐
       │ ARMED  │ ◀──── Extension running, receiving frames, doing nothing
       └──┬─┬───┘
          │ │
          │ └──── Mode: SNAP (default)
          │       Action Button → grab one frame → extract → clip → clipboard
          │
          └────── Mode: MONITOR
                  Timer samples frames → pHash change detection →
                  auto-extract on significant change

          (Future: GUIDED mode — Monitor + step sequencing + PiP prompts)
```

### Mode Transitions

- **OFF → ARMED:** User taps broadcast picker in Session Screen. System shows RPBroadcastActivityViewController. User selects the app's broadcast extension. Orange status bar pill appears.
- **ARMED/SNAP ↔ ARMED/MONITOR:** Toggle in main app UI or (future) via secondary App Intent.
- **ARMED → OFF:** User stops broadcast via main app UI, or iOS kills the extension (memory pressure, reboot). Live Activity should alert if the session dies unexpectedly.

---

## 4. Capture Engine (ReplayKit Broadcast Upload Extension)

See: `docs/01-capture-engine.md` for full specification.

**Summary of key decisions:**

- Extension subclasses `RPBroadcastSampleHandler`
- `processSampleBuffer(_:with:)` receives frames at display refresh rate (up to 120fps on Pro)
- Extension maintains a **single-slot or double-slot buffer** in shared memory — every new frame overwrites the previous
- Extension does **zero** processing beyond buffer writes and (in Monitor mode) cheap change detection
- Frame data format: raw BGRA pixel buffer, written directly from `CMSampleBuffer`'s `CVPixelBuffer`
- Synchronization: atomic flag (writing/ready) — one writer, one reader, no heavy locks

---

## 5. IPC Design

See: `docs/02-ipc-design.md` for full specification.

**Summary of the Snap data flow:**

```
Action Button pressed
    │
    ▼
App Intent fires (main app process, background)
    │
    ├─── prepare() on UIImpactFeedbackGenerator  ◀── pre-spin Taptic Engine
    │
    ▼
Darwin Notification → Extension: "snap_requested"
    │
    ▼
Extension: grab current CVPixelBuffer → write to shared memory → set atomic "ready"
    │
    ▼
Darwin Notification → Main App: "frame_ready"
    │
    ▼
Main App: read frame from shared memory → run Vision OCR → save clip → copy to clipboard
    │
    ▼
impactOccurred() ◀── haptic confirms capture
    │
    ▼
Update Live Activity / PiP (if active)
```

**Target latency budget:**

| Step | Target | Notes |
|------|--------|-------|
| Intent fire → Darwin notify | <10ms | System IPC |
| Extension frame grab + write | <5ms | memcpy from CVPixelBuffer |
| Darwin notify back | <10ms | System IPC |
| Shared memory read | <2ms | mmap, zero-copy if same pages |
| Vision OCR (.accurate) | 50–200ms | A19 Pro Neural Engine |
| Clipboard write + haptic | <5ms | UIKit main thread |
| **Total Snap-to-clipboard** | **~80–230ms** | Sub-thumb-lift |

---

## 6. Text Extraction Pipeline

See: `docs/04-extraction-pipeline.md` for full specification.

### Three-Tier Architecture

```
Tier 1: VNRecognizeTextRequest (.accurate for Snap, .fast for Monitor)
    │
    ├── Result: array of VNRecognizedTextObservation
    │   Each has: string, confidence, boundingBox (normalized, origin bottom-left)
    │
    ├── If confidence high + layout simple → DONE, save clip
    │
    └── If confidence low OR layout complex OR structured content detected:
        │
        ▼
Tier 2: RecognizeDocumentsRequest (iOS 26+)
    │
    ├── Result: DocumentObservation with paragraphs, tables, semantic strings
    │   (URLs, emails, phone numbers extracted automatically)
    │
    └── If still unsatisfactory OR user explicitly requests:
        │
        ▼
Tier 3: On-device VLM (user-selected model via CoreML or MLX)
    │
    └── Result: refined text extraction, handles stylized text,
        complex layouts, mixed-language edge cases
```

### Language Configuration

Three presets, switchable from main app settings or (future) keyboard/Dynamic Island:

| Preset | Primary Languages | Use Case |
|--------|-------------------|----------|
| ZH-first | zh-Hans, zh-Hant, en | Chinese apps, mixed content |
| EN-first | en, de, zh-Hans | English-primary content |
| DE-first | de, en | German content |

Vision's language priority order affects which recognition model is loaded. Switching presets may cause a brief model load on first use.

### CJK-Specific Constraint

Apple Vision does **not** provide word-level segmentation for Chinese text. Results arrive at line/paragraph granularity. This simplifies the clip model: clips store text blocks, not individual words. The keyboard and clip list UI should present line-level or paragraph-level chunks.

### Clip Derivates Model

Each capture produces a **Clip** with multiple derivates rather than a single overwriting result:

```
Clip {
    id: UUID
    timestamp: Date
    sourceFrame: Data (stored in app container, JPEG compressed for storage)
    sourceFrameHash: UInt64 (pHash for dedup/change detection)

    derivates: [ClipDerivate] {
        type: enum { visionFast, visionAccurate, documentStructured, vlmRefined }
        text: String
        confidence: Float (average across observations)
        boundingBoxes: [NormalizedRect] (for positional reference)
        languagePreset: String
        processingTimeMs: Int
        modelVersion: String
        createdAt: Date
    }

    metadata: {
        appBundleID: String? (if detectable from frame content)
        mode: enum { snap, monitor, guided }
        deviceOrientation: UIDeviceOrientation
    }
}
```

**Immediate flow:** Snap → Vision OCR → save clip with `visionAccurate` derivate → copy text to clipboard. VLM refinement runs asynchronously in background if enabled, adding a `vlmRefined` derivate to the same clip without blocking the user.

---

## 7. Clip Store

See: `docs/05-clip-store.md` for full specification.

**Technology:** Core Data with App Group shared container, Persistent History Tracking enabled, Remote Change Notifications enabled.

**Why Core Data over SwiftData:** The multi-process edge (main app writes, keyboard reads, extension signals) requires proven cross-process notification support. Core Data's `NSPersistentStoreRemoteChangeNotification` and persistent history tracking are battle-tested for this pattern. SwiftData may work but needs explicit PoC validation for extension processes before committing.

**Cross-process notification flow:**

1. Main app writes a new Clip to Core Data store in the shared App Group container
2. Core Data fires `NSPersistentStoreRemoteChangeNotification`
3. Keyboard extension (if active) observes this notification, fetches new transactions via persistent history, updates its clips carousel
4. No polling required — this is event-driven

**Storage policy:**
- Source frames: kept by default in app container (JPEG, ~200–500KB each at 2622×1206)
- Text-only retention mode: toggle in settings to stop storing frames (for storage-constrained periods)
- Clips persist indefinitely until manually deleted
- Future: automatic pruning policies (e.g., keep last 1000, archive older)

---

## 8. Keyboard Extension

See: `docs/03-keyboard-extension.md` for full specification.

### Why a Keyboard

The keyboard extension is the **primary insertion surface** — it's the only way to use extracted text directly inside another app without leaving that app. This makes it the most product-defining component after the capture engine itself.

### Requirements

- **Open Access required:** The keyboard must access the App Group shared container to read clips. This requires the `RequestsOpenAccess` flag in Info.plist. For personal use, this is a non-issue.
- **Memory discipline:** 30–70MB ceiling. Use `UITableView`-backed `List`, never `LazyVStack`. No large image thumbnails. No complex animations.
- **Core Data read-only access:** The keyboard reads clips but never writes. It observes `NSPersistentStoreRemoteChangeNotification` for real-time updates.

### Baseline UX Design

```
┌──────────────────────────────────────────────┐
│ [Recent Clips - horizontal scrolling pills]  │
│ ┌──────┐ ┌──────┐ ┌──────┐ ┌──────┐        │
│ │ 你好  │ │ Hello│ │ Sett │ │ The  │  ...   │
│ │ 世界  │ │ World│ │ ings │ │ quic │        │
│ └──────┘ └──────┘ └──────┘ └──────┘        │
│                                              │
│  [🔍 Search clips...]          [⚙ Settings] │
│                                              │
│  [Standard keyboard rows below]              │
│  Q W E R T Y U I O P                        │
│  A S D F G H J K L                          │
│  Z X C V B N M                              │
└──────────────────────────────────────────────┘
```

**Interaction model:**

| Gesture | Action |
|---------|--------|
| Tap clip pill | Insert full text into host app via `textDocumentProxy.insertText()` |
| Long press clip pill | Show options: insert as plain text, insert with line breaks, copy to system clipboard |
| Swipe down on clips area | Dismiss clips carousel, show full keyboard |
| Tap search | Filter clips by text content (local Core Data query) |

**Clips display rules:**
- Show last 10 clips by default in the carousel
- Each pill shows first 2 lines of extracted text, truncated
- No thumbnails in v1 (memory cost too high for keyboard process)
- If a snap was just taken and OCR is still running: show a subtle loading indicator in the leftmost pill position ("Processing...")
- When the clip store updates (via Remote Change Notification), smoothly insert new pills at the left edge

### Latency Edge Case: Snap Then Immediate Keyboard Switch

When the user taps the Action Button and immediately switches to the keyboard:

1. The App Intent fires and begins the capture/OCR pipeline (~80–230ms)
2. The user switches apps and opens the keyboard (this takes ~300–500ms for the keyboard to load)
3. By the time the keyboard is visible, the OCR is very likely complete and the new clip is in the store
4. The keyboard picks up the new clip via Remote Change Notification

**If OCR is NOT done yet:** The keyboard shows a "Processing..." pill in position 0. When the notification arrives, it replaces with the actual clip. This should be rare given the timing math above.

---

## 9. PiP Overlay (Optional, On-Demand)

See: `docs/06-pip-liveactivity.md` for full specification.

### Implementation Strategy

- Use `AVSampleBufferDisplayLayer` as PiP content source (not AVPlayer)
- Render UI content (status, last clip text) into a `CVPixelBuffer` using Core Graphics
- Feed buffers to the display layer at a minimum 1–2fps "heartbeat" rate
- Use monotonically increasing `CMTime` values: `CMTimeMake(frameCount++, 30)` — never wall-clock time
- Enable via `UIBackgroundModes: audio` entitlement with silent audio track to keep process alive

### PiP Content Design

The PiP window is **informational only** — tapping it returns to the full app. No interactive controls within PiP.

```
┌─────────────────────────┐
│ ● ARMED  │  SNAP mode   │  ← Status bar (green dot = active)
│─────────────────────────│
│ Latest clip:            │
│ "你好世界 Hello World"   │  ← Last extracted text (truncated)
│                         │
│ 📋 3 clips this session │  ← Session counter
└─────────────────────────┘
```

**When to enable:** User toggles "Show PiP" in settings or via a UI control. Not always-on. The heartbeat timer and silent audio only run while PiP is active.

### Battery Mitigation

- PiP heartbeat: render same frame repeatedly at 1fps when nothing changes (nearly zero CPU)
- Only re-render when clip store updates or mode changes
- User can dismiss PiP at any time (standard iOS PiP controls)
- Audio session: `.playAndRecord` with `.videoChat` mode, `setAllowHapticsAndSystemSoundsDuringRecording(true)`

---

## 10. Live Activity / Dynamic Island

### Role

Glanceable status channel — secondary to the keyboard, primary for at-a-glance confirmation.

**Compact view (Dynamic Island collapsed):**
- Left: colored dot (green = armed, yellow = processing, gray = off)
- Right: clip count for current session

**Expanded view (Dynamic Island long-press or tap):**
- Mode indicator (SNAP / MONITOR)
- Last clip text preview (first line)
- "Session active for X minutes"

**Live Activity (lock screen):**
- Same content as expanded Dynamic Island
- Alert if broadcast session dies unexpectedly ("Capture stopped — tap to re-arm")

---

## 11. Action Button & App Intents

### Primary Intent: SnapFrame

- **Trigger:** Action Button (configured via Settings → Action Button → Shortcut → ClipCapture Snap)
- **Behavior:** Runs entirely in background. No app UI launch. No `ForegroundContinuableIntent`. No `LiveActivityIntent`.
- **Implementation:** Conforms to `AppIntent`. On perform: sends Darwin notification, waits for frame-ready notification, runs OCR, saves clip, copies to clipboard, fires haptic.

### Secondary Intent (Future): ToggleMode

- Cycles SNAP → MONITOR → SNAP
- Could be mapped to double-press or a Shortcuts automation

### Haptic Sequence (Critical UX Detail)

```
Intent fires
  → UIImpactFeedbackGenerator(style: .medium).prepare()   // pre-spin Taptic Engine

Frame ready notification received
  → generator.impactOccurred()                              // user feels buzz = "captured"
```

**Audio session prerequisite:** At app boot, call `AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)`. Without this, haptics are silently suppressed when the audio session is in `.playAndRecord` mode (needed for PiP background survival).

---

## 12. Battery & Thermal Strategy

### Snap Mode (Default)

- **Extension:** Idle between snaps. Overwrites single buffer slot on each incoming frame. No computation.
- **Main app:** Idle between snaps. Wakes only on App Intent trigger.
- **Cost:** Negligible. The ReplayKit extension receives frames but the cost of overwriting a pointer is near-zero.

### Monitor Mode

- **Sampling rate:** Configurable, default 2 seconds, range 1–5 seconds
- **Change detection:** Downsample frame to 128×128 → compute perceptual hash (pHash, 64-bit integer) → compare hamming distance to previous hash → if distance > threshold, trigger OCR
- **pHash cost:** Microseconds on CPU. Does not wake Neural Engine or GPU.
- **OCR cost:** Only on confirmed changes. Use `.fast` recognition level by default in Monitor mode.
- **Adaptive throttling:** If thermal state reaches `.serious` or `.critical`, automatically increase sampling interval to 5 seconds and pause VLM refinement.

### VLM Inference

- Runs on Neural Engine (via CoreML) or GPU (via MLX)
- **Never** runs continuously — only triggered by explicit snap or confirmed screen change
- If using CoreML: set compute units to `.cpuAndNeuralEngine` (exclude GPU to leave it free for display)
- If using MLX: leverage prefix caching for consecutive similar frames in Monitor mode
- Abort VLM inference if a new snap is triggered before completion (stale result is useless)

---

## 13. Onboarding Flow

Three setup steps, each somewhat friction-laden. The app must guide the user through all three and detect completion status.

### Step 1: Enable Keyboard Extension

- Settings → General → Keyboard → Keyboards → Add New → ClipCapture
- Must also enable "Allow Full Access" (Open Access) for shared container access
- The app can detect whether its keyboard is enabled via `UITextInputMode.activeInputModes`

### Step 2: Assign Action Button

- Settings → Action Button → Shortcut → select "ClipCapture Snap"
- The app cannot detect this programmatically — show a "Did you complete this?" confirmation

### Step 3: Start First Capture Session

- Tap "Start Capture" in the app → System Broadcast Picker appears → user selects ClipCapture
- App can detect this: the `broadcastStarted(withSetupInfo:)` callback fires in the extension

### Detection & Reminder Logic

On app launch, check completion status of each step. If any step is incomplete, show a setup banner (not blocking — the app should be usable even without all three configured). The Session Screen should surface which capabilities are active and which are missing.

---

## 14. Development Order

Ordered by risk and dependency. Each phase produces a testable artifact.

### Phase 1: Capture Engine PoC
- Create broadcast upload extension target
- Implement `RPBroadcastSampleHandler` with single-buffer frame storage
- Set up App Group entitlement and shared container
- Validate frame capture works across different apps
- Measure memory usage in extension (must stay under 50MB)
- Deliverable: can capture frames silently with no animation

### Phase 2: IPC + Action Button
- Implement shared memory (mmap'd file in App Group container)
- Implement Darwin notification ping-pong (snap_requested → frame_ready)
- Create App Intent for Action Button trigger
- Wire haptic feedback sequence
- Deliverable: Action Button press → frame lands in main app process

### Phase 3: Vision OCR Pipeline
- Implement VNRecognizeTextRequest with language presets
- Implement coordinate normalization (bottom-left origin → top-left)
- Wire OCR result → system clipboard copy
- Test with Chinese, English, German, and mixed content screenshots
- Deliverable: Action Button → text on clipboard, sub-300ms

### Phase 4: Clip Store + Main App UI
- Set up Core Data model with App Group container
- Enable persistent history tracking and remote change notifications
- Build Session Screen (arm/disarm, mode toggle, status)
- Build Clipboard History Screen (chronological list, search, copy, delete)
- Build Settings Screen (language preset, processing tier, storage policy)
- Deliverable: functional main app with persistent clip history

### Phase 5: Keyboard Extension
- Create keyboard extension target with Open Access
- Set up shared Core Data read access
- Build clips carousel with horizontal scrolling pills
- Implement text insertion via textDocumentProxy
- Handle Remote Change Notification for real-time updates
- Test memory stability under extended use
- Deliverable: can insert captured text into any app via keyboard

### Phase 6: Live Activity / Dynamic Island
- Implement ActivityKit Live Activity
- Design compact and expanded Dynamic Island views
- Wire status updates from capture engine state changes
- Implement "session died" alert
- Deliverable: glanceable capture status on lock screen and Dynamic Island

### Phase 7: VLM Integration
- Integrate chosen VLM runtime (CoreML or MLX, depending on model)
- Implement async refinement pipeline (Vision result first, VLM refines in background)
- Add `vlmRefined` derivate to clip model
- Build Model Manager UI (download, storage, benchmark)
- Deliverable: VLM-enhanced text extraction running on-device

### Phase 8: Monitor Mode
- Implement pHash-based change detection in extension
- Implement sampling timer with configurable interval
- Wire auto-extraction on significant screen change
- Implement thermal throttling
- Deliverable: continuous passive text extraction while browsing

### Phase 9: PiP Overlay
- Implement AVSampleBufferDisplayLayer PiP content source
- Build Core Graphics rendering pipeline for UI-as-video
- Implement heartbeat timer (1fps)
- Set up silent audio track for background survival
- Deliverable: floating overlay showing capture status and latest clip

### Phase 10: Polish & Advanced Features
- Guided mode (step sequencing, workflow tracking)
- Clip combining (select multiple → merge for email/prompt)
- Cloud sync (optional)
- Audio channel (TTS for extracted text)
- Siri / Apple Intelligence integration via AppEntity
- Liquid Glass UI refinement

---

## 15. Xcode Project Structure

```
ClipCapture/
├── ClipCapture.xcodeproj
├── App/                              # Main app target
│   ├── AppDelegate.swift             # Audio session setup, haptics config
│   ├── SceneDelegate.swift
│   ├── Screens/
│   │   ├── SessionScreen/            # Arm/disarm, mode toggle, status
│   │   ├── ClipHistoryScreen/        # Chronological clip list, search
│   │   ├── SettingsScreen/           # Language, pipeline, storage, models
│   │   └── ModelManagerScreen/       # Download, manage, benchmark VLMs
│   ├── Intents/
│   │   ├── SnapFrameIntent.swift     # Action Button primary intent
│   │   └── ToggleModeIntent.swift    # Future: mode cycling
│   ├── Pipeline/
│   │   ├── VisionOCRProcessor.swift  # Tier 1: VNRecognizeTextRequest
│   │   ├── DocumentProcessor.swift   # Tier 2: RecognizeDocumentsRequest
│   │   ├── VLMProcessor.swift        # Tier 3: on-device VLM inference
│   │   └── PipelineCoordinator.swift # Orchestrates tiers, manages derivates
│   ├── Services/
│   │   ├── ClipStore.swift           # Core Data stack, shared container
│   │   ├── SharedMemoryManager.swift # mmap read from extension buffer
│   │   ├── DarwinNotificationCenter.swift # Send/receive cross-process signals
│   │   ├── HapticService.swift       # prepare() / impactOccurred() lifecycle
│   │   └── LiveActivityManager.swift # ActivityKit lifecycle
│   └── PiP/
│       ├── PiPRenderer.swift         # Core Graphics → CVPixelBuffer
│       ├── PiPController.swift       # AVPictureInPictureController lifecycle
│       └── SilentAudioPlayer.swift   # Background survival audio track
│
├── BroadcastExtension/               # ReplayKit Broadcast Upload Extension target
│   ├── SampleHandler.swift           # RPBroadcastSampleHandler subclass
│   ├── FrameBuffer.swift             # Single-slot shared memory writer
│   ├── ChangeDetector.swift          # pHash computation, hamming distance
│   └── Info.plist
│
├── BroadcastSetupUI/                 # Broadcast Setup UI Extension target (required by ReplayKit)
│   ├── BroadcastSetupViewController.swift
│   └── Info.plist
│
├── KeyboardExtension/                # Custom Keyboard Extension target
│   ├── KeyboardViewController.swift  # UIInputViewController subclass
│   ├── ClipsCarouselView.swift       # Horizontal scrolling pills (UICollectionView)
│   ├── ClipPillCell.swift            # Individual clip preview cell
│   ├── KeyboardClipStore.swift       # Read-only Core Data access
│   └── Info.plist                    # RequestsOpenAccess = YES
│
├── Shared/                           # Shared framework or sources across all targets
│   ├── Models/
│   │   ├── Clip.swift                # Core Data managed object
│   │   ├── ClipDerivate.swift        # Extraction result model
│   │   └── ClipCapture.xcdatamodeld  # Core Data model
│   ├── Constants.swift               # App Group ID, Darwin notification names, shared memory names
│   ├── DarwinNotificationCenter.swift # Shared IPC primitive
│   └── PerceptualHash.swift          # pHash computation (used by extension + main app)
│
├── Widgets/                          # Live Activity widget target
│   ├── CaptureStatusActivity.swift   # ActivityKit definition
│   ├── CaptureStatusLiveActivity.swift
│   └── Info.plist
│
└── docs/                             # Detailed architecture documents
    ├── 01-capture-engine.md
    ├── 02-ipc-design.md
    ├── 03-keyboard-extension.md
    ├── 04-extraction-pipeline.md
    ├── 05-clip-store.md
    └── 06-pip-liveactivity.md
```

### Entitlements Required

| Entitlement | Target | Purpose |
|-------------|--------|---------|
| App Groups (`group.com.clipcapture.shared`) | All targets | Shared container for Core Data + mmap |
| Background Modes: audio | Main App | PiP background survival |
| Background Modes: processing | Main App | VLM inference completion |

### Info.plist Keys

| Key | Target | Value |
|-----|--------|-------|
| `NSExtension.NSExtensionPointIdentifier` | BroadcastExtension | `com.apple.broadcast-services-upload` |
| `RequestsOpenAccess` | KeyboardExtension | `YES` |
| `NSMicrophoneUsageDescription` | Main App | Required for `.playAndRecord` audio session (even though mic is unused) |

---

## 16. Constraints, Risks, and Research Items

### Confirmed Constraints

1. **No silent screenshot API exists.** ReplayKit broadcast is the only viable path for cross-app frame capture without animation.
2. **Broadcast must be user-initiated** via system UI (RPBroadcastActivityViewController). No programmatic auto-start.
3. **Orange status bar pill** is mandatory and cannot be hidden during an active broadcast.
4. **Extension memory limits** (~50MB broadcast, ~30-70MB keyboard) are hard walls enforced by Jetsam. Exceeding them causes instant termination with no warning.
5. **PiP tapping returns to the app** — no interactive controls within the PiP window.
6. **Chinese text arrives at line granularity** from Vision OCR — no word-level segmentation.
7. **Action Button is press-and-hold**, not tap. UX must account for this gesture.

### Items Requiring Prototyping

1. **Shared memory naming:** POSIX shared memory names within App Groups may have a ~30-character limit. Test early with `shm_open` and the full App Group prefix. If it fails with `ENOENT` despite `O_CREAT`, the name is too long. Fallback: use an mmap'd file in the shared container instead.
2. **PiP minimum framerate:** Determine the minimum fps before iOS auto-dismisses the PiP window. Reports suggest 1fps is sufficient, but this needs device testing.
3. **PiP background survival duration:** Validate that the silent audio track keeps the PiP alive indefinitely, not just for a few minutes. Test across app switches, lock/unlock cycles, and extended idle periods.
4. **Keyboard memory profile:** Load 50+ clips into the keyboard's Core Data fetch and verify memory stays under the ceiling. Monitor for retain cycles in closures referencing `UIInputViewController`.
5. **Darwin notification latency:** Measure round-trip time (snap_requested → frame_ready) on device. Target: <20ms combined.
6. **CoreML vs MLX for VLM inference:** Benchmark both runtimes for the chosen models on A19 Pro. CoreML gives Neural Engine access with potential for better efficiency; MLX gives flexibility and prefix caching. The right choice depends on model-specific performance.
7. **RecognizeDocumentsRequest CJK support:** Test whether the document structure API provides meaningful paragraph/table grouping for Chinese-language UI screenshots, or if it's optimized primarily for Latin-script documents.
8. **Thermal throttling behavior:** Monitor `ProcessInfo.thermalState` during sustained Monitor mode usage. Define automatic degradation policies (increase interval, drop to Vision-fast only, pause VLM).

---

## 17. Key Architectural Decisions Log

| Decision | Choice | Rationale |
|----------|--------|-----------|
| Screen capture mechanism | ReplayKit Broadcast, not screenshot API | No animation, no camera roll, continuous access |
| Frame processing location | Main app process, never extension | Extension memory limits preclude ML inference |
| IPC mechanism | Darwin notifications (signal) + mmap (data) | Lowest latency, no disk I/O for frame transfer |
| Primary insertion surface | Custom keyboard extension | Only sanctioned way to insert text in other apps without leaving them |
| Clip persistence | Core Data with App Group + persistent history | Proven cross-process notification support |
| Vision OCR level | `.accurate` for Snap, `.fast` for Monitor | Balance quality vs. battery in continuous mode |
| VLM execution | Async background refinement, never blocking | User gets Vision result instantly, VLM improves it later |
| PiP implementation | AVSampleBufferDisplayLayer + silent audio | Floating overlay via sanctioned PiP APIs |
| Overlay interaction | Informational only (PiP) + interactive (keyboard) | PiP can't have buttons; keyboard handles insertion |
| Source frame storage | Keep by default, JPEG compressed in app container | Enables re-extraction, debugging, future features |
| UIKit vs SwiftUI | UIKit primary (extensions need control), SwiftUI for main app screens | Extensions need tight memory control; main app benefits from SwiftUI productivity |
