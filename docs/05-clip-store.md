# Clip Store: Persistent Data Model

## Overview

The Clip Store is the central integration point for ClipCapture. Every captured frame and its extracted text flows through the store. Three processes access it: the main app (read-write), the keyboard extension (read-only), and the broadcast extension (indirect — it triggers writes in the main app but never touches Core Data itself).

---

## Technology Choice: Core Data

### Why Core Data Over SwiftData

SwiftData is a newer, cleaner API, but Core Data is chosen for ClipCapture because:

1. **Proven cross-process support:** Core Data's `NSPersistentStoreRemoteChangeNotification` and persistent history tracking are battle-tested for multi-process scenarios. SwiftData may support this, but the edge cases (extension processes, background contexts, merge policies) are less documented and less proven.

2. **Fine-grained control:** Core Data gives explicit control over fetch batch sizes, faulting behavior, merge policies, and migration strategies. In a memory-constrained keyboard extension, this control is essential.

3. **Stable API surface:** Core Data's API hasn't changed significantly in years. SwiftData is still evolving and may introduce breaking changes that affect extension compatibility.

**Recommendation:** If the team strongly prefers SwiftData, build a PoC that validates: (a) Remote Change Notifications fire correctly in the keyboard extension process, (b) persistent history tracking works across processes, (c) memory footprint is acceptable in the keyboard extension. If all three pass, SwiftData is viable. If any fails, fall back to Core Data.

---

## Data Model

### Entity: Clip

| Attribute | Type | Notes |
|-----------|------|-------|
| `id` | UUID | Primary key |
| `timestamp` | Date | When the snap was triggered |
| `sourceFramePath` | String (optional) | Relative path to JPEG in app container |
| `sourceFrameHash` | Int64 | pHash of the source frame (for dedup) |
| `captureMode` | String | "snap", "monitor", "guided" |
| `deviceOrientation` | Int16 | UIDeviceOrientation raw value |
| `isFavorited` | Bool | User-pinned clip |
| `isDeleted` | Bool | Soft delete (for undo) |

### Entity: ClipDerivate

| Attribute | Type | Notes |
|-----------|------|-------|
| `id` | UUID | Primary key |
| `clip` | Relationship → Clip | Many-to-one |
| `type` | String | "visionFast", "visionAccurate", "documentStructured", "vlmRefined" |
| `text` | String | The extracted text |
| `confidence` | Float | Weighted average confidence (0.0–1.0) |
| `boundingBoxesJSON` | String (optional) | JSON array of normalized rects |
| `structuredDataJSON` | String (optional) | Tables, semantic strings (Tier 2) |
| `languagePreset` | String | "zh_first", "en_first", "de_first", "auto" |
| `recognitionLevel` | String | "fast", "accurate" |
| `processingTimeMs` | Int32 | Wall-clock processing time |
| `modelVersion` | String | Vision version or VLM model ID |
| `createdAt` | Date | When this derivate was created |

### Relationship

```
Clip (1) ←——>> (many) ClipDerivate
```

A single Clip may have 1–4 derivates (one per tier that ran). The keyboard and clipboard always use the highest-quality available derivate.

### Indexes

| Index | Purpose |
|-------|---------|
| `Clip.timestamp` (descending) | Chronological list in UI |
| `Clip.sourceFrameHash` | Dedup check on new captures |
| `ClipDerivate.text` | Full-text search in keyboard and main app |
| `Clip.isFavorited` | Quick filter for favorites |

---

## Store Configuration

### Persistent Container Setup

```
Store URL: <App Group Container>/ClipCapture.sqlite
Options:
  NSPersistentHistoryTrackingKey: true
  NSPersistentStoreRemoteChangeNotificationPostOptionKey: true
  NSMigratePersistentStoresAutomaticallyOption: true
  NSInferMappingModelAutomaticallyOption: true
```

### Merge Policy

Main app (writer): `NSMergeByPropertyObjectTrumpMergePolicy` — the in-memory version wins on conflict. Since only the main app writes, conflicts should be rare (only possible during concurrent VLM refinement updates).

Keyboard extension (reader): `NSMergeByPropertyStoreTrumpMergePolicy` — the store version wins. The keyboard never writes, so any "conflict" is just the keyboard seeing a newer version from the main app.

---

## Cross-Process Notification Flow

### How Remote Change Notifications Work

When the main app saves a new Clip to Core Data:

1. Core Data writes the transaction to the SQLite store
2. Because `NSPersistentStoreRemoteChangeNotificationPostOptionKey` is enabled, Core Data posts `NSPersistentStoreRemoteChangeNotification` via `NSNotificationCenter.default`
3. **All processes** with the same store open receive this notification — including the keyboard extension
4. The notification contains the `NSPersistentHistoryToken` for the new transaction

### Consuming Notifications in the Keyboard Extension

The keyboard extension registers for `NSPersistentStoreRemoteChangeNotification` on its managed object context. When received:

1. Read the persistent history since the keyboard's last known token
2. Merge the new transactions into the keyboard's view context
3. The `NSFetchedResultsController` (monitoring the Clip entity) fires its delegate methods
4. The UI updates (new clip pill appears in the carousel)
5. Save the new history token (to shared UserDefaults, keyed by process identifier)

### History Token Management

Each process maintains its own "last processed" history token:

```
Key: "historyToken_<processIdentifier>"
Store: App Group UserDefaults
```

On startup, each process reads its last token and fetches all transactions since then. This ensures no clips are missed even if the process was terminated and restarted.

### History Purging

Persistent history accumulates indefinitely. Periodically (e.g., once per app launch), the main app should purge history older than 7 days:

```
Fetch all history tokens from all processes (stored in UserDefaults)
Find the oldest token across all processes
Delete history before that token
```

This prevents the SQLite store from growing unbounded with history metadata.

---

## Source Frame Storage

### Why Keep Frames

Source frames are valuable for:
- **Re-extraction:** If a better VLM becomes available, re-run extraction on stored frames
- **Debugging:** Compare Vision vs. VLM results visually
- **Guided mode:** Reference what was on screen at each step
- **Thumbnails:** The main app's clip history shows thumbnails (generated on demand from stored frames)

### Storage Format

- **Format:** JPEG at quality 0.8
- **Dimensions:** Original 2622×1206 (no downscale — preserving full resolution enables re-extraction)
- **File size:** ~200–500KB per frame (varies with content complexity)
- **Location:** `<App Group Container>/frames/<clip-id>.jpg`
- **Path stored in Clip entity:** relative path (`frames/<clip-id>.jpg`) — never absolute

### Storage Budget

At ~400KB per frame:
- 100 clips: ~40 MB
- 1,000 clips: ~400 MB
- 10,000 clips: ~4 GB

For personal use on a 256GB+ device, this is fine. The settings screen should show current storage usage and offer:
- "Delete all source frames" (keeps text clips, removes images)
- "Text-only mode" (stop saving new frames)
- "Delete clips older than X days"

### Thumbnail Generation

For the main app's clip history list, generate thumbnails on demand:
- Target size: 120×55pt @3x = 360×165px
- Generate from stored JPEG using `CGImageSourceCreateThumbnailAtIndex` with `kCGImageSourceThumbnailMaxPixelSize`
- Cache in memory (NSCache, auto-evicting) — do NOT store thumbnail files
- Never generate thumbnails in the keyboard extension (memory constraint)

---

## Query Patterns

### Main App: Clip History List

```
Entity: Clip
Predicate: isDeleted == false
Sort: timestamp descending
Fetch batch size: 20
Relationship prefetch: derivates (to avoid faulting on display)
```

### Main App: Search

```
Entity: ClipDerivate
Predicate: text CONTAINS[cd] "search term"
Sort: clip.timestamp descending
Fetch limit: 50
```

Join back to Clip for display. The `[cd]` modifier makes the search case-insensitive and diacritic-insensitive, which works well for Latin scripts. For Chinese, it matches character-by-character.

### Keyboard: Recent Clips

```
Entity: Clip
Predicate: isDeleted == false
Sort: timestamp descending
Fetch limit: 50
Fetch batch size: 10
Relationship prefetch: derivates
```

The keyboard only needs the text from the best derivate. Use a helper method:

```
extension Clip {
    var bestText: String? {
        let priority = ["vlmRefined", "documentStructured", "visionAccurate", "visionFast"]
        for type in priority {
            if let derivate = derivates.first(where: { $0.type == type }) {
                return derivate.text
            }
        }
        return nil
    }
}
```

### Dedup Check

Before saving a new clip, check if a clip with the same `sourceFrameHash` exists within the last 5 seconds:

```
Entity: Clip
Predicate: sourceFrameHash == newHash AND timestamp > (now - 5 seconds)
Fetch limit: 1
```

If a match exists, skip saving (the user double-tapped or the Monitor mode triggered on the same static frame). If no match, proceed with saving.

---

## Migration Strategy

### Lightweight Migration

Enable automatic lightweight migration (`NSMigratePersistentStoresAutomaticallyOption` + `NSInferMappingModelAutomaticallyOption`). This handles:
- Adding new attributes with default values
- Adding new entities
- Adding new relationships (optional)
- Removing attributes or entities

### Heavy Migration

If a future version requires non-trivial schema changes (e.g., changing attribute types, complex relationship restructuring), create a mapping model and use `NSMigrationManager`. This should be rare — design the initial schema to be extensible.

### Schema Extensibility

The initial schema is designed to accommodate future features without migration:

- `structuredDataJSON` (String) on ClipDerivate: flexible JSON blob for any structured data
- `Clip.captureMode` (String, not enum): new modes can be added without migration
- `ClipDerivate.type` (String, not enum): new extraction types can be added without migration
- All optional attributes default to nil: new attributes can be added as optional without migration

---

## Concurrency Safety

### Main App

Use `NSPersistentContainer.newBackgroundContext()` for writes (clip saving, VLM refinement updates). Use `viewContext` for UI reads. Never write on the view context.

The write flow:

```
1. Create background context
2. Create Clip and ClipDerivate objects on background context
3. Save background context
4. Core Data automatically merges to view context (via automaticallyMergesChangesFromParent)
5. UI updates via NSFetchedResultsController
6. Remote Change Notification fires to other processes
```

### Keyboard Extension

Single context (`viewContext`) for reads only. No background contexts needed. Merge policy: store wins.

### Thread Safety Rules

1. Never pass managed objects across threads. Pass `NSManagedObjectID` and re-fetch on the target context.
2. Never access a managed object's properties outside its context's queue (use `perform` or `performAndWait`).
3. The keyboard's `UIInputViewController` runs on the main thread — Core Data reads on `viewContext` are fine here without `perform` blocks, since `viewContext` is main-queue-bound.

---

## Backup & Export

### Manual Export

The settings screen should offer:
- **Export all clips as JSON:** Serializes all Clip + ClipDerivate data to a JSON file. Source frames are referenced by filename but not included in the JSON.
- **Export with frames:** Creates a zip file containing the JSON plus all source frame JPEGs.
- **Import from JSON:** Reads a previously exported JSON and creates new Clip entities. Handles dedup via `sourceFrameHash`.

### iCloud Backup

The App Group container is included in iCloud backups by default. The Core Data store and source frames will be backed up automatically. For users concerned about backup size, the "text-only mode" setting reduces the footprint significantly.

### Future: CloudKit Sync

Core Data supports CloudKit integration via `NSPersistentCloudKitContainer`. This would enable syncing clips across devices. Not in scope for v1, but the Core Data choice makes this a relatively clean upgrade path. The main consideration is conflict resolution when two devices capture simultaneously — `NSMergeByPropertyObjectTrumpMergePolicy` should handle this correctly since clips are append-only (no two devices will create a clip with the same UUID).
