# Text Extraction Pipeline

## Overview

The extraction pipeline transforms raw screen frames into structured text clips. It operates in the main app process only (never in the broadcast extension or keyboard extension) and uses a tiered architecture: fast Apple Vision OCR first, optionally followed by structured document recognition, and optionally refined by an on-device VLM.

---

## Pipeline Architecture

```
Raw Frame (CGImage, 2622×1206 BGRA)
    │
    ▼
┌─────────────────────────────────────────┐
│ Tier 1: VNRecognizeTextRequest          │
│ ├── Recognition Level: .accurate (Snap) │
│ │                       .fast (Monitor)  │
│ ├── Languages: from active preset       │
│ ├── Output: [VNRecognizedTextObservation]│
│ │   Each: string, confidence, boundingBox│
│ └── Latency: 50-200ms on A19 Pro        │
└────────────────┬────────────────────────┘
                 │
                 ├── Confidence high + layout simple?
                 │   YES → Save clip with "visionAccurate" derivate → DONE
                 │
                 │   NO (low confidence / complex layout / structured content):
                 ▼
┌─────────────────────────────────────────┐
│ Tier 2: RecognizeDocumentsRequest       │
│ ├── Output: DocumentObservation         │
│ │   Paragraphs, tables, semantic strings│
│ │   (URLs, emails, phone numbers)       │
│ ├── Latency: 100-400ms                  │
│ └── Adds "documentStructured" derivate  │
└────────────────┬────────────────────────┘
                 │
                 ├── User has VLM enabled?
                 │   NO → DONE
                 │
                 │   YES:
                 ▼
┌─────────────────────────────────────────┐
│ Tier 3: On-device VLM                   │
│ ├── Runtime: CoreML or MLX              │
│ ├── Input: original frame + Vision text │
│ ├── Output: refined/corrected text      │
│ ├── Latency: 1-4 seconds               │
│ └── Adds "vlmRefined" derivate          │
│     (runs async, never blocks Snap UX)  │
└─────────────────────────────────────────┘
```

### Decision Logic: When to Escalate Tiers

**Tier 1 → Tier 2 (structured document extraction):**

Trigger conditions (any of):
- More than 15 text observations in the frame (suggests dense UI / form / table)
- Text observations form a columnar layout (X coordinates cluster into 2+ vertical bands)
- Average confidence across observations is below 0.85
- Mixed language detected with low per-observation confidence variance (suggests systematic recognition issues)

**Tier 1/2 → Tier 3 (VLM refinement):**

Trigger conditions:
- User has VLM enabled in settings (global toggle)
- AND either: automatic refinement is enabled, OR user explicitly requests refinement
- Automatic refinement triggers: average confidence < 0.80, or observations contain many short fragments (suggests the text was split/misread), or the frame contains significant non-text visual elements (heuristic: large bounding box gaps)

**VLM refinement is always async.** The clip is saved immediately with the Vision result. The VLM runs in the background and adds its derivate to the clip when done. The clipboard always gets the fastest available result (Vision). If the user is still in the keyboard when the VLM completes, the clip pill can update with a small "refined" indicator.

---

## Tier 1: Apple Vision OCR

### Request Configuration

```
VNRecognizeTextRequest:
  recognitionLevel: .accurate (Snap) / .fast (Monitor)
  recognitionLanguages: [from active preset]
  usesLanguageCorrection: true
  automaticallyDetectsLanguage: true (if iOS version supports)
  revision: VNRecognizeTextRequestRevision3 (or latest available)
  minimumTextHeight: 0.01 (detect small text on high-res screens)
```

### Language Presets

The order of `recognitionLanguages` affects which recognition model Vision loads. This is not just a filter — it changes the neural network used for recognition.

| Preset | recognitionLanguages | Primary Use |
|--------|---------------------|-------------|
| ZH-first | `["zh-Hans", "zh-Hant", "en", "de"]` | Chinese apps, WeChat, Taobao, etc. |
| EN-first | `["en", "de", "zh-Hans", "zh-Hant"]` | English-primary content |
| DE-first | `["de", "en", "zh-Hans"]` | German content |
| Auto | `automaticallyDetectsLanguage = true` | Let Vision decide |

**Switching cost:** Changing the language preset may cause Vision to load a different recognition model on the Neural Engine. The first request after a switch may take 100-200ms longer. Subsequent requests with the same preset are faster. This is worth noting in the UI ("First recognition after language switch may be slightly slower").

### Processing the Result

`VNRecognizeTextRequest` returns an array of `VNRecognizedTextObservation`, each containing:

- `topCandidates(1)` → `VNRecognizedText` with `.string` (the recognized text) and `.confidence` (0.0–1.0)
- `boundingBox` → `CGRect` in normalized coordinates (0,0 = bottom-left, 1,1 = top-right)

**Coordinate normalization (critical):**

Vision uses bottom-left origin. UIKit/screen coordinates use top-left origin. The conversion:

```
screenX = boundingBox.origin.x * frameWidth
screenY = (1.0 - boundingBox.origin.y - boundingBox.height) * frameHeight
screenWidth = boundingBox.width * frameWidth
screenHeight = boundingBox.height * frameHeight
```

For the 2622×1206 display:
- A boundingBox of (0.1, 0.8, 0.3, 0.05) means:
  - Screen X: 262.2
  - Screen Y: (1.0 - 0.8 - 0.05) × 1206 = 181.0
  - Width: 786.6
  - Height: 60.3

**Text assembly:** Observations are returned in reading order (top-to-bottom, left-to-right for LTR languages). For the clip's text output, join observations with newlines. Do not attempt word-level segmentation for CJK text — Vision returns line-level chunks for Chinese, which is the correct granularity.

### Confidence Aggregation

For the clip's overall confidence score:
- Compute weighted average of observation confidences, weighted by text length
- This gives more weight to longer text blocks (which are more important) and less to short fragments

```
overallConfidence = Σ(confidence_i × length_i) / Σ(length_i)
```

---

## Tier 2: RecognizeDocumentsRequest

### Overview

Available in iOS 26+ (VisionKit), `RecognizeDocumentsRequest` returns structured document data: paragraphs, tables, and semantic strings (URLs, emails, phone numbers, dates).

### When to Use

This tier is most valuable for:
- Settings screens (key-value pairs in table layout)
- Chat apps (message bubbles with usernames, timestamps)
- Forms (labeled fields with values)
- Web pages (articles with headings, paragraphs, lists)
- Receipts and invoices (tabular data)

It is less valuable for:
- Simple text on a plain background (Tier 1 handles this fine)
- Highly stylized or artistic text (Tier 3 / VLM is better)
- Very small text or watermarks

### Output Structure

```
DocumentObservation
  ├── body: [Block]
  │   ├── Block.paragraph → [Line] → [Word]
  │   │   Word: string, boundingBox, confidence
  │   ├── Block.table → [Row] → [Cell] → [Block]
  │   │   Cell: columnIndex, rowIndex, columnSpan, rowSpan
  │   └── Block.list → [ListItem] → [Block]
  │
  └── semanticStrings: [SemanticString]
      ├── .url(URL)
      ├── .emailAddress(String)
      ├── .phoneNumber(String)
      ├── .date(DateComponents)
      └── .currency(Decimal, currencyCode: String)
```

### Storage as Derivate

The `documentStructured` derivate should store:
- The full text (assembled from paragraphs in reading order)
- Structured metadata: table data as JSON, semantic strings as typed values
- This enables future features like "show me all phone numbers from my captures" or "export table to CSV"

### CJK Limitations

RecognizeDocumentsRequest inherits Vision's CJK behavior: no word-level segmentation for Chinese. Paragraphs and lines are correctly detected, but individual Chinese words are not isolated. This is not a bug — Chinese word boundaries are inherently ambiguous without NLP. The line/paragraph grouping is still valuable for structure detection.

---

## Tier 3: On-Device VLM

### Runtime Integration

The VLM runtime (CoreML or MLX) runs in the main app process. The pipeline coordinator manages the VLM as an async background task.

**CoreML path:**
- Load model as `MLModel` with specified compute units
- Compute units preference: `.cpuAndNeuralEngine` (avoid GPU to leave it free for display compositing)
- Input: the original frame as `CVPixelBuffer` (may need resizing to model's expected input dimensions)
- Prompt: "Extract all text from this screenshot. Preserve the original language and formatting."
- Output: text string from the model

**MLX path:**
- Load model via `mlx-swift`
- Input: the original frame (may need preprocessing/tokenization depending on the vision encoder)
- Leverage prefix caching for consecutive similar frames in Monitor mode
- Output: text string from the model

### Prompt Engineering

The VLM prompt should be minimal and focused on text extraction, not interpretation:

```
System: You are a text extraction tool. Extract all visible text from the screenshot.
Output the text exactly as it appears, preserving the original language, line breaks,
and formatting. Do not translate, summarize, or interpret the content.

If text appears in multiple columns, extract left column first, then right column.
If text appears in a table, extract row by row, separating cells with tabs.
```

For CJK content, add:
```
For Chinese text, output the exact characters as shown. Do not convert between
simplified and traditional Chinese. Preserve any mixed-language content exactly.
```

### VLM Result Merging

When the VLM result arrives (1–4 seconds after snap):

1. Create a new `ClipDerivate` with type `vlmRefined`
2. Attach it to the existing `Clip` (same clip, new derivate)
3. Save to Core Data
4. The keyboard extension receives the update via Remote Change Notification
5. If the clip pill is visible, update it with a subtle "refined" badge
6. **Do not** overwrite the clipboard — the user may have already pasted the Vision result

### VLM Cancellation

If a new snap is triggered while a VLM inference is still running for the previous snap:
1. Cancel the in-progress VLM task
2. Start the new snap's Vision OCR immediately
3. The cancelled snap's clip retains its Vision derivate (no VLM refinement)
4. Queue the new snap for VLM refinement

Rationale: The user's most recent snap is always more important than refining a previous one.

---

## Pipeline Coordinator

The `PipelineCoordinator` orchestrates the entire extraction flow. Its responsibilities:

### Input Management

- Receives a raw frame (CGImage or CVPixelBuffer) from the shared memory reader
- Validates frame dimensions and pixel format
- Computes pHash for dedup (skip extraction if identical to the last processed frame)

### Tier Orchestration

- Runs Tier 1 synchronously (it's fast enough to be the critical path)
- Evaluates Tier 2 trigger conditions
- Runs Tier 2 if triggered (still relatively fast, can be part of the snap latency budget)
- Schedules Tier 3 asynchronously if VLM is enabled and trigger conditions are met

### Output Management

- Creates the Clip and initial ClipDerivate(s)
- Saves to Core Data
- Copies the best available text to system clipboard
- Posts notifications (Darwin + Core Data)

### Concurrency Model

```
Snap triggered
    │
    ├── [Main queue] Create Clip entity, prepare for save
    │
    ├── [Background queue - high priority]
    │   Run VNRecognizeTextRequest
    │   Wait for result
    │   Create ClipDerivate
    │   Save Clip + Derivate to Core Data
    │   Copy text to UIPasteboard (must be main thread)
    │   Post notifications
    │
    └── [Background queue - default priority]
        (If VLM enabled)
        Run VLM inference
        Create vlmRefined ClipDerivate
        Save to Core Data
        Post notifications
```

### Derivate Priority for Display/Clipboard

When presenting a clip's text (in the keyboard, in the clipboard, in the main app), use the highest-quality available derivate:

1. `vlmRefined` (if available — most accurate)
2. `documentStructured` (if available — preserves structure)
3. `visionAccurate` (standard OCR result)
4. `visionFast` (fastest, lowest quality)

The clipboard always gets the first available result (typically `visionAccurate` within 200ms). It is not updated when the VLM completes — the user may have already pasted.

---

## Performance Targets

| Operation | Target Latency | Notes |
|-----------|---------------|-------|
| Vision OCR (.fast) | 30–80ms | Monitor mode |
| Vision OCR (.accurate) | 50–200ms | Snap mode |
| RecognizeDocumentsRequest | 100–400ms | When triggered |
| VLM inference (2B params) | 1–4 seconds | Background, async |
| Full Snap-to-clipboard | <300ms | Vision only, no VLM wait |

### Thermal Considerations

Monitor `ProcessInfo.thermalState` and degrade gracefully:

| Thermal State | Response |
|---------------|----------|
| `.nominal` | Full pipeline, all tiers available |
| `.fair` | Disable automatic VLM refinement, keep on-demand |
| `.serious` | Switch to `.fast` recognition level, increase Monitor interval to 5s |
| `.critical` | Pause Monitor mode entirely, Snap-only with `.fast` |

---

## Debug & Quality Metrics

Each clip's derivate should record:

```
ClipDerivate {
    ...
    processingTimeMs: Int          // Wall-clock time for this derivate's extraction
    observationCount: Int          // Number of text observations (Tier 1)
    averageConfidence: Float       // Weighted average confidence
    languagePreset: String         // Which preset was active
    recognitionLevel: String       // "fast" or "accurate"
    thermalState: String           // Device thermal state at extraction time
    modelVersion: String           // Vision framework version or VLM model ID
}
```

The main app's debug panel should show:
- Extraction time distribution (histogram of processingTimeMs across recent clips)
- Confidence distribution
- Tier escalation frequency (how often does Tier 2/3 trigger?)
- VLM improvement rate (how often does VLM produce meaningfully different text from Vision?)

This data is invaluable for tuning thresholds and deciding whether the VLM is actually adding value for specific content types.
