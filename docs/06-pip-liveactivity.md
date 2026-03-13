# PiP Overlay & Live Activity / Dynamic Island

## Overview

These are the secondary output surfaces — not where most text insertion happens (that's the keyboard), but where status and glanceable information lives. Live Activity / Dynamic Island is the recommended status channel. PiP is an optional on-demand floating display.

---

## Part 1: Live Activity & Dynamic Island

### Purpose

- Show that the capture session is armed (and alert when it dies)
- Confirm snaps and show brief result previews
- Display current mode (Snap / Monitor)
- Provide a session heartbeat so the user knows the system is working

### ActivityKit Setup

Define a `CaptureStatusAttributes` struct conforming to `ActivityAttributes`:

```
CaptureStatusAttributes:
  Static (set once):
    sessionStartTime: Date

  ContentState (updated):
    mode: String ("snap" / "monitor")
    lastClipPreview: String (first 30 chars of last extracted text)
    clipCount: Int (total clips this session)
    isProcessing: Bool (currently running OCR)
    lastCaptureTime: Date?
```

### Dynamic Island Layouts

**Compact (always visible when armed):**

```
┌─────────────────────────────────────────┐
│ Leading: ● (green dot)  Trailing: "3📋" │
└─────────────────────────────────────────┘
```

- Green dot = armed and ready
- Yellow dot = processing a snap
- Red dot = session error / extension died
- Clip count updates after each snap

**Expanded (user taps/long-presses Dynamic Island):**

```
┌────────────────────────────────────────────────┐
│ ● ClipCapture                     SNAP mode    │
│                                                │
│ Last: "你好世界 Hello World..."                  │
│                                                │
│ 3 clips · Armed 45 min                         │
└────────────────────────────────────────────────┘
```

**Minimal (system shrinks the Dynamic Island for space):**

```
┌──┐
│● │  ← Just the status dot
└──┘
```

### Lock Screen Live Activity

```
┌────────────────────────────────────────────────┐
│ 📷 ClipCapture                    Armed ● 45m  │
│                                                │
│ SNAP mode · 3 clips captured                   │
│ Last: "你好世界 Hello World..."                  │
│                                                │
│              [Open App]                        │
└────────────────────────────────────────────────┘
```

### Updating the Live Activity

Updates are triggered by the main app process at these events:

| Event | Update |
|-------|--------|
| Session starts | Create Live Activity with initial state |
| Snap begins | Set `isProcessing = true`, dot turns yellow |
| Snap completes | Set `isProcessing = false`, update `lastClipPreview`, increment `clipCount`, dot turns green |
| Mode changes | Update `mode` |
| Session ends (normal) | End Live Activity with final state |
| Session dies (unexpected) | Push alert state: "Capture stopped — tap to re-arm" |

**Update mechanism:** `Activity<CaptureStatusAttributes>.update(using: newContentState)`

For the "session died unexpectedly" case: if the extension dies and the main app detects it (via stale heartbeat), the main app updates the Live Activity with an alert. If the main app is also killed, the Live Activity will persist on the lock screen with stale data until iOS removes it (typically after 8-12 hours). This is acceptable — the user will notice the orange status bar pill is gone.

### Live Activity Lifecycle

1. **Start:** When the broadcast session begins, create the Live Activity
2. **During session:** Update on each snap and mode change
3. **End (normal):** When user stops broadcast, end the Live Activity with dismissal policy `.immediate`
4. **End (unexpected):** If extension dies, update Live Activity to alert state, then end after user acknowledges

---

## Part 2: PiP Overlay (Optional, On-Demand)

### Purpose

A floating panel that persists over other apps, showing capture status and the latest extracted text. Unlike the keyboard (which only appears when a text field is active), PiP is always visible. Unlike Dynamic Island (which is small and terse), PiP can show multiple lines of text.

### When to Use PiP vs. Other Surfaces

| Scenario | Best Surface |
|----------|-------------|
| Confirming a snap happened | Dynamic Island (brief flash) |
| Inserting text into an email | Keyboard extension |
| Reading extracted text while browsing another app | **PiP** |
| Checking if the session is still armed | Dynamic Island (status dot) |
| Following a guided workflow | **PiP** (persistent instructions) |

PiP's unique value is **persistent text display** — the user can see extracted text while their hands are busy with another app, without needing to switch keyboards or open the app.

### Implementation Architecture

```
┌─────────────────────────────────────────┐
│ PiPRenderer                             │
│ ├── Renders UI content to CGContext     │
│ ├── Produces CVPixelBuffer              │
│ └── Feeds to AVSampleBufferDisplayLayer │
│                                         │
│ PiPController                           │
│ ├── Manages AVPictureInPictureController│
│ ├── Maintains heartbeat timer (1fps)    │
│ └── Handles PiP lifecycle callbacks     │
│                                         │
│ SilentAudioPlayer                       │
│ ├── Plays inaudible audio track         │
│ └── Keeps app process alive in BG       │
└─────────────────────────────────────────┘
```

### PiP Content Source: AVSampleBufferDisplayLayer

iOS allows PiP from two sources: `AVPlayerLayer` (for video files/streams) and `AVSampleBufferDisplayLayer` (for custom sample buffers). The second is what enables the "render arbitrary UI as a fake video" trick.

The flow:

1. Create an `AVSampleBufferDisplayLayer`
2. Create an `AVPictureInPictureController` with a content source pointing to this layer
3. Call `startPictureInPicture()`
4. On a timer, render your UI into a `CVPixelBuffer`, wrap it as a `CMSampleBuffer`, and enqueue it on the display layer

### Rendering UI to CVPixelBuffer

The renderer creates a bitmap graphics context, draws UI elements using Core Graphics / Core Text, and produces a `CVPixelBuffer`:

```
1. Create CVPixelBuffer (dimensions matching PiP window size)
   - PiP window: ~320×180pt (approximately, iOS controls exact size)
   - At @3x: ~960×540px
   - Pixel format: kCVPixelFormatType_32BGRA

2. Lock pixel buffer base address
3. Create CGContext from pixel buffer
4. Draw background (rounded rect, semi-transparent material)
5. Draw status line ("● ARMED  SNAP mode")
6. Draw last clip text (Core Text for proper CJK rendering)
7. Draw clip count
8. Unlock pixel buffer

9. Create CMSampleBuffer:
   - CMSampleTimingInfo with monotonic timestamp:
     presentationTimeStamp = CMTimeMake(frameCount, 30)
     duration = CMTimeMake(1, 30)
   - CMVideoFormatDescription from pixel buffer dimensions

10. Enqueue on AVSampleBufferDisplayLayer:
    displayLayer.enqueue(sampleBuffer)

11. Increment frameCount
```

### Heartbeat Timer

**Critical:** If the display layer stops receiving new sample buffers, iOS assumes the "video" has ended or errored, and will dismiss the PiP window. You must keep feeding frames even when nothing has changed.

**Implementation:**
- `DispatchSourceTimer` firing every 500ms–1000ms (1-2fps)
- On each fire: render the current state (even if unchanged) and enqueue
- Use monotonically increasing `CMTime` values — never wall-clock time, never repeated timestamps

**Cost:** Rendering a 960×540 frame with Core Graphics at 1fps costs essentially nothing on A19 Pro. The GPU compositing cost of the PiP window existing is non-zero but minimal.

### Timestamp Monotonicity (Important Detail)

The `AVSampleBufferDisplayLayer` expects strictly increasing presentation timestamps. If you use wall-clock time and two frames happen to have the same timestamp (due to timer jitter), the second frame is dropped and the layer may error.

Instead, use a simple counter:

```
var frameCount: Int64 = 0

func nextTimestamp() -> CMTime {
    frameCount += 1
    return CMTimeMake(value: frameCount, timescale: 30)
}
```

The timescale (30) doesn't affect actual display rate — it just determines the timestamp precision. The actual frame rate is determined by how often you enqueue.

### PiP Content Layout

```
PiP Window (~320×180pt)
┌─────────────────────────────────┐
│ ● ARMED      SNAP    ▏ 3 clips │  12pt, system font, green/yellow/red dot
│─────────────────────────────────│
│                                 │
│ 你好世界                         │  16pt, system font, primary label color
│ Hello World                     │  Up to 4 lines of text
│ This is the extracted...        │
│                                 │
│─────────────────────────────────│
│ 2 min ago                       │  10pt, secondary label color
└─────────────────────────────────┘

Background: UIColor.systemBackground.withAlphaComponent(0.9)
Corner radius: 16pt
Border: 0.5pt, UIColor.separator
```

### PiP Lifecycle

**Starting PiP:**
1. User taps "Show PiP" toggle in the app
2. App configures `AVAudioSession` (`.playAndRecord`, `.videoChat`, allow haptics)
3. App starts silent audio playback
4. App creates display layer, PiP controller, starts rendering
5. App calls `startPictureInPicture()`
6. System shows PiP window
7. App can now go to background — PiP and audio keep it alive

**Updating PiP:**
- On new clip: re-render with updated text and count
- On mode change: re-render with new mode indicator
- On session state change: update status dot color

**Stopping PiP:**
- User taps the PiP close button (system UI)
- User taps "Hide PiP" in the app
- App stops silent audio, stops heartbeat timer, deallocates PiP controller

**PiP restore (tap PiP window):**
- iOS calls the `restoreUserInterfaceForPictureInPictureStop` delegate method
- App should transition to the full app UI (open clip history or session screen)

### Background Survival: Silent Audio

For PiP to survive while the app is fully backgrounded:

1. Add `UIBackgroundModes: audio` to Info.plist
2. Configure `AVAudioSession`:
   ```
   Category: .playAndRecord
   Mode: .videoChat
   Options: [.mixWithOthers, .allowBluetooth]
   ```
3. Call `setAllowHapticsAndSystemSoundsDuringRecording(true)` — **essential for haptic feedback**
4. Play an inaudible audio track:
   - Generate a silent `AVAudioPCMBuffer` (all zero samples)
   - Play via `AVAudioPlayerNode` attached to an `AVAudioEngine`
   - The audio engine keeps the app's process alive

**Microphone note:** The `.playAndRecord` category normally activates the microphone. To avoid this (and the associated permission prompt), use `.overrideMutedMicrophoneInterruption` option if available, or simply don't request microphone permission — the audio session will work without it for playback-only use.

### Battery Considerations

PiP's continuous cost when idle:
- Heartbeat render (1fps): ~0.1% CPU
- Silent audio playback: ~0.2% CPU
- System compositing of PiP window: GPU-dependent, but minimal for a static-ish window

Total continuous cost: roughly equivalent to having a timer or music player running. Negligible compared to screen-on power draw.

PiP should be **opt-in** — the user enables it when they want the floating display and disables it when they don't. The main app should show estimated battery impact in settings based on actual measured usage.

---

## Part 3: Audio Channel (Future)

### Purpose

The silent audio track for PiP background survival is infrastructure for a future feature: **reading extracted text aloud**. This would enable:

- Snap a Chinese text → hear it spoken in Mandarin (via system TTS)
- Snap an address → hear it spoken while navigating
- Guided mode → spoken instructions ("Tap the next button")

### Architecture Preview

The `AVAudioEngine` used for silent playback can be extended:
1. Add an `AVSpeechSynthesizer` node for TTS output
2. Mix TTS audio with the silent track
3. When no TTS is active, only the silent track plays (keeping the process alive)
4. When TTS is triggered, the speech plays through the same audio session

This means the PiP infrastructure directly enables the audio channel with minimal additional work. The silent audio player isn't wasted code — it's the foundation for a richer output surface.

### TTS Considerations for CJK

- `AVSpeechSynthesisVoice(language: "zh-CN")` for Mandarin
- `AVSpeechSynthesisVoice(language: "zh-TW")` for Cantonese/Traditional reading
- System TTS handles mixed-language text reasonably well but may need language tagging hints
- VLM-detected language could be used to select the TTS voice automatically

---

## Integration Points

### What Triggers UI Updates

| Event | Live Activity | PiP | Keyboard |
|-------|--------------|-----|----------|
| Session starts | Create activity | (if enabled) Start PiP | No change |
| Snap begins | Yellow dot, "Processing" | Yellow dot | "Processing..." pill |
| Snap completes | Green dot, preview text, count++ | Update text + count | New clip pill |
| VLM refines | No change (too subtle) | Update text if visible | "Refined" badge on pill |
| Mode changes | Update mode label | Update mode label | No change |
| Session dies | Alert: "Capture stopped" | Red dot (if still alive) | No change |
| Session ends | End activity | Stop PiP | No change |

### Configuration in Settings

| Setting | Default | Options |
|---------|---------|---------|
| Show Live Activity | ON | ON / OFF |
| Show PiP | OFF | ON / OFF |
| PiP size | Standard | Standard / Compact |
| PiP opacity | 90% | 70% / 80% / 90% / 100% |
| PiP text lines | 4 | 2 / 4 / 6 |
