# Keyboard Extension: Primary Insertion Surface

## Overview

The custom keyboard extension is the **most product-defining component** after the capture engine. It is the only sanctioned way to insert extracted text into another app without leaving that app. The keyboard lives above the standard key rows and presents recent clips for instant insertion.

---

## Architecture

### Process Model

The keyboard extension runs in its own process, separate from the main app. It has:
- **Memory ceiling:** ~30–70 MB (Jetsam, varies by iOS version and device memory pressure)
- **No network access** unless Open Access is enabled (it must be for our use case)
- **Read-only access** to the shared Core Data store
- **No access** to the shared memory frame buffer (it doesn't need frames)
- **Full access** to `textDocumentProxy` for inserting text into the host app

### Required Entitlements and Configuration

**Info.plist keys for the keyboard extension target:**

```
NSExtension:
  NSExtensionAttributes:
    IsASCIICapable: YES
    PrefersRightToLeft: NO
    PrimaryLanguage: en
    RequestsOpenAccess: YES       ← Critical: enables shared container access
  NSExtensionPointIdentifier: com.apple.keyboard-service
  NSExtensionPrincipalClass: KeyboardViewController
```

**App Group:** The keyboard must be in the same App Group as the main app and broadcast extension to access the shared Core Data store.

### Why Open Access is Required

Without Open Access, the keyboard extension runs in a restricted sandbox that blocks access to the App Group shared container. Since the keyboard's entire purpose is reading clips from the shared Core Data store, Open Access is non-negotiable.

For personal device distribution (no App Store review), this is a non-issue. The user enables "Allow Full Access" during onboarding (Settings → Keyboards → ClipCapture → Allow Full Access).

---

## Data Flow

```
Main App writes Clip to Core Data
    │
    ▼
Core Data fires NSPersistentStoreRemoteChangeNotification
    │
    ▼
Keyboard Extension receives notification
    │
    ▼
Keyboard Extension fetches new clips via persistent history
    │
    ▼
Keyboard Extension updates clips carousel UI
    │
    ▼
User taps a clip pill
    │
    ▼
Keyboard calls textDocumentProxy.insertText(clipText)
    │
    ▼
Text appears in the host app's text field
```

### Core Data Access Pattern

The keyboard opens the same Core Data store (via App Group container URL) as the main app, but treats it as **read-only**:

1. Set up `NSPersistentContainer` with the store at the shared App Group path
2. Enable `NSPersistentHistoryTrackingKey` and `NSPersistentStoreRemoteChangeNotificationPostOptionKey`
3. Register for `NSPersistentStoreRemoteChangeNotification`
4. On notification: fetch persistent history transactions since last processed token
5. Merge changes into the keyboard's `viewContext`
6. Update UI

The keyboard never writes to the Core Data store. This eliminates merge conflict concerns and simplifies the data model.

**Fetch request for carousel:** Fetch `Clip` entities, sorted by `timestamp` descending, with a fetch limit (default 50, but only display 10 in the carousel at any time). Use `NSFetchedResultsController` for efficient change tracking.

### Supplementary Darwin Notification

Core Data's Remote Change Notification is the primary update mechanism. As a backup/speedup, the main app also posts `com.clipcapture.store_updated` via Darwin when saving a new clip. The keyboard listens for this and triggers a Core Data fetch if the Remote Change Notification hasn't arrived yet.

This handles the edge case where Core Data's notification propagation is slightly delayed (rare, but possible under memory pressure).

---

## UI Design

### Layout Architecture

The keyboard has two zones:

```
┌──────────────────────────────────────────────────────────────┐
│                    CLIPS ZONE (custom UI)                     │
│ ┌──────────────────────────────────────────────────────────┐ │
│ │ [Clip 1] [Clip 2] [Clip 3] [Clip 4] [Clip 5] → scroll  │ │
│ └──────────────────────────────────────────────────────────┘ │
│ [🔍 Search]                              [⌨ Switch] [⚙]    │
├──────────────────────────────────────────────────────────────┤
│                   KEYS ZONE (standard layout)                │
│  Q  W  E  R  T  Y  U  I  O  P                               │
│   A  S  D  F  G  H  J  K  L                                 │
│  ⇧  Z  X  C  V  B  N  M  ⌫                                 │
│  123  🌐  ␣          return                                  │
└──────────────────────────────────────────────────────────────┘
```

### Clips Carousel

**Implementation:** `UICollectionView` with horizontal scroll, using `UICollectionViewFlowLayout`. Not SwiftUI — `UICollectionView` gives precise control over cell recycling and memory.

**Cell design (ClipPillCell):**

```
┌───────────────────┐
│ 你好世界            │  ← First line of extracted text
│ Hello World        │  ← Second line (if available)
│ ─────────────────  │
│ 2min ago    ZH▸EN  │  ← Relative timestamp + language preset indicator
└───────────────────┘

Width: 120–160pt (depends on content)
Height: 60pt
Corner radius: 12pt
Background: systemGray6 (light) / systemGray5 (dark)
```

**No thumbnails in v1.** Source frame thumbnails are the #1 memory driver in a keyboard extension. Each thumbnail at even 60×28pt @3x is 60×28×3×3×4 = ~60KB. With 50 clips, that's 3MB just in thumbnail bitmaps — a significant fraction of the memory ceiling. The main app shows thumbnails; the keyboard shows text only.

**Cell recycling:** `UICollectionView` handles this natively. Ensure cells `prepareForReuse()` clears all text labels and releases any attributed string caches.

### Loading State

When a snap was just taken but OCR hasn't completed:

```
┌───────────────────┐
│  ⟳ Processing...  │  ← Subtle spinner or pulsing indicator
│                   │
│                   │
│ just now          │
└───────────────────┘
```

This placeholder pill appears at position 0 of the carousel. When the clip store notification arrives with the completed clip, the placeholder is replaced with the real clip pill via a smooth crossfade transition.

**Detection:** The keyboard can detect "processing in progress" by reading a flag from shared UserDefaults (`com.clipcapture.shared/processing_in_progress: Bool`). The main app sets this flag to `true` when a snap begins and `false` when the clip is saved.

### Search

Tapping the search icon expands a search bar above the carousel:

```
┌──────────────────────────────────────────────────────────────┐
│ [✕] [🔍 Search clips...                                   ] │
│ ┌──────────────────────────────────────────────────────────┐ │
│ │ [Result 1] [Result 2] [Result 3]                    →   │ │
│ └──────────────────────────────────────────────────────────┘ │
├──────────────────────────────────────────────────────────────┤
│  Q  W  E  R  T  Y  U  I  O  P                               │
│  ...                                                         │
└──────────────────────────────────────────────────────────────┘
```

**Search implementation:** `NSPredicate` on the Core Data fetch request, matching against the `text` field of `ClipDerivate`. Use `CONTAINS[cd]` for case/diacritic-insensitive matching. For Chinese text, this searches by character — no word segmentation needed.

**Performance constraint:** Search queries should complete within 50ms. With a properly indexed Core Data store and a fetch limit of 50 results, this should be achievable. If not, add a `TEXT` index on the `text` column.

### Keyboard Switching

The `🌐` button (globe) is the system-standard keyboard switcher. It must be present and functional:

```swift
// In KeyboardViewController
let globeButton = UIButton()
globeButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
```

The `⌨ Switch` button in the clips zone is a custom toggle that switches between "clips mode" (carousel visible) and "keyboard only" (carousel hidden, more space for keys). This is a convenience, not required for v1.

---

## Interaction Model

### Tap to Insert

When the user taps a clip pill:

1. Get the clip's primary text (first available derivate, preferring `vlmRefined` > `documentStructured` > `visionAccurate` > `visionFast`)
2. Call `textDocumentProxy.insertText(clipText)`
3. Provide haptic feedback (`UIImpactFeedbackGenerator(style: .light).impactOccurred()`)
4. Briefly highlight the pill (background color flash)
5. Optionally scroll the carousel slightly to confirm the action

**Text formatting:** By default, insert as plain text with original line breaks preserved. `textDocumentProxy.insertText()` only accepts plain strings — no rich text, no attributed strings. Line breaks are `\n`.

### Long Press Options

Long-pressing a clip pill presents a context menu (using `UIContextMenuInteraction` on the cell):

| Option | Action |
|--------|--------|
| Insert as single line | Join all lines with spaces, insert |
| Insert with line breaks | Insert with original `\n` (same as tap) |
| Copy to clipboard | `UIPasteboard.general.string = clipText` |
| Open in app | Open ClipCapture app to the full clip detail (via URL scheme) |

### Swipe to Dismiss Clips

Swiping down on the clips carousel area collapses it, giving the full keyboard height to the keys zone. Swiping up (or tapping a small handle) brings it back. This is useful when the user needs to type normally without the clips taking up space.

---

## Memory Management

### Budget Breakdown

Target: stay under 40MB at all times (leaves headroom below the ~50-70MB kill threshold).

| Component | Budget | Notes |
|-----------|--------|-------|
| UIKit base + keyboard rendering | ~15MB | Unavoidable |
| Core Data stack | ~3MB | Lightweight with small fetch sizes |
| Clip text in memory | ~2MB | 50 clips × ~40KB text average |
| UICollectionView cells | ~3MB | Recycled, max ~8 visible at once |
| Search infrastructure | ~2MB | NSFetchedResultsController |
| Buffer / headroom | ~15MB | For spikes, system overhead |
| **Total** | **~40MB** | |

### Rules

1. **Use `List` (UITableView) or `UICollectionView` — never `LazyVStack`.** LazyVStack has known linear memory growth as items scroll off-screen because SwiftUI may not release views as aggressively as UIKit's cell recycling.

2. **No image data in the keyboard.** No thumbnails, no source frame previews. Text only.

3. **Fetch limit on Core Data queries.** Never fetch more than 50 clips at once. Use `fetchBatchSize = 20` for memory-efficient faulting.

4. **Watch for retain cycles.** Closures in `UIInputViewController` subclasses are a common source of retain cycles. Use `[weak self]` religiously in all closures and notification observers.

5. **Monitor memory in debug builds.** Log `os_proc_available_memory()` every 5 seconds during development. Set up an assertion that fires if available memory drops below 15MB.

6. **Purge on memory warning.** Implement `didReceiveMemoryWarning()` to:
   - Clear any cached search results
   - Release non-visible clip text from memory
   - Reset the fetched results controller to a minimal fetch

---

## Keyboard Appearance & Sizing

### Height

iOS allows custom keyboards to set their height. The clips zone adds ~70pt to the standard keyboard height. Use `heightConstraint` on the `inputView`:

```
Standard keyboard: ~216pt (portrait) / ~162pt (landscape)
With clips zone:   ~286pt (portrait) / ~232pt (landscape)
```

This is within the range Apple allows. If the clips zone is collapsed (user swiped down), revert to standard height.

### Dark/Light Mode

Read `traitCollection.userInterfaceStyle` and adjust colors accordingly. The keyboard should match the system appearance, not force its own theme.

### Safe Area

On iPhone 17 Pro with home indicator, respect `safeAreaInsets.bottom` for the bottom row of keys. The clips zone at the top doesn't need bottom safe area handling but should respect `safeAreaInsets.top` (which is minimal in keyboard context).

---

## Onboarding Requirements

### Detection

The main app can check if the keyboard is enabled:

```
// Conceptual
let isEnabled = UITextInputMode.activeInputModes.contains { mode in
    mode.primaryLanguage == "com.clipcapture.keyboard" // approximate
}
```

More reliably: check if the keyboard's bundle identifier appears in the system keyboard list. This requires checking `UserDefaults(suiteName: "com.apple.keyboard.preferences")` — which may not be accessible. Alternative: have the keyboard write a "I'm alive" timestamp to shared UserDefaults on `viewDidAppear`, and the main app checks for a recent timestamp.

### Open Access Detection

The keyboard can detect if Open Access is granted by attempting to access the App Group container:

```
// Conceptual
let hasOpenAccess = FileManager.default
    .containerURL(forSecurityApplicationGroupIdentifier: "group.com.clipcapture.shared") != nil
```

If this returns nil, Open Access is not enabled. The keyboard should show a banner: "Enable Full Access in Settings to view clips."

---

## Edge Cases

### Keyboard Cold Start

When the keyboard is first loaded after the extension was terminated, there's a ~200-500ms startup time. During this time, show a minimal UI (just the keys) and load clips asynchronously. Never block the keyboard's `viewDidLoad` on a Core Data fetch.

### Host App Restrictions

Some host apps restrict `textDocumentProxy` behavior:
- Password fields: `textDocumentProxy.isSecureTextEntry == true`. In this case, disable the clips carousel (or show it but warn that insertion may not work).
- Some apps don't accept `insertText()` from custom keyboards (rare, but possible with custom text views). There's no workaround — the user must use system clipboard paste instead.

### Multiple Keyboards

The user may have multiple custom keyboards installed. ClipCapture's keyboard should be identifiable by its unique clips carousel. The globe button cycles through all enabled keyboards normally.

### App Group Unavailable

If the App Group container is somehow unavailable (entitlement mismatch, provisioning error):
- Show a clear error message in the clips zone: "Shared data unavailable — check app configuration"
- The keys zone should still function as a basic keyboard
- Log the error for debugging
