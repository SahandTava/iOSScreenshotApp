import WidgetKit
import SwiftUI
import ActivityKit

/// Widget extension providing the Live Activity UI for lock screen and Dynamic Island.
@main
struct ClipCaptureWidgetBundle: WidgetBundle {
    var body: some Widget {
        CaptureStatusLiveActivity()
    }
}

/// Live Activity that shows capture session status on the lock screen and Dynamic Island.
struct CaptureStatusLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: CaptureActivityAttributes.self) { context in
            // Lock Screen Live Activity
            LockScreenView(context: context)
        } dynamicIsland: { context in
            DynamicIsland {
                // Expanded Dynamic Island
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        StatusDot(state: context.state)
                        Text("ClipCapture")
                            .font(.caption2)
                            .fontWeight(.semibold)
                    }
                }

                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.mode.uppercased())
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                DynamicIslandExpandedRegion(.center) {
                    if context.state.isError {
                        Text(context.state.errorMessage ?? "Session stopped")
                            .font(.caption)
                            .foregroundColor(.red)
                    } else if !context.state.lastClipPreview.isEmpty {
                        Text(context.state.lastClipPreview)
                            .font(.caption)
                            .lineLimit(2)
                    }
                }

                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text("\(context.state.clipCount) clips")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Spacer()
                        Text("Armed \(context.attributes.sessionStartTime, style: .relative)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            } compactLeading: {
                // Compact leading — status dot
                StatusDot(state: context.state)
            } compactTrailing: {
                // Compact trailing — clip count
                Text("\(context.state.clipCount)")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .monospacedDigit()
            } minimal: {
                // Minimal — just the status dot
                StatusDot(state: context.state)
            }
        }
    }
}

// MARK: - Lock Screen View

struct LockScreenView: View {
    let context: ActivityViewContext<CaptureActivityAttributes>

    var body: some View {
        HStack(spacing: 12) {
            StatusDot(state: context.state)
                .frame(width: 12, height: 12)

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("ClipCapture")
                        .font(.subheadline)
                        .fontWeight(.semibold)

                    Spacer()

                    Text(context.state.mode.uppercased())
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            context.state.mode == "monitor"
                                ? Color.orange.opacity(0.2)
                                : Color.blue.opacity(0.2)
                        )
                        .cornerRadius(4)
                }

                if context.state.isError {
                    Text(context.state.errorMessage ?? "Capture stopped")
                        .font(.caption)
                        .foregroundColor(.red)
                } else if context.state.isProcessing {
                    Text("Processing...")
                        .font(.caption)
                        .foregroundColor(.yellow)
                } else if !context.state.lastClipPreview.isEmpty {
                    Text(context.state.lastClipPreview)
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text("\(context.state.clipCount) clips")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    Text("·")
                        .foregroundColor(.secondary)

                    Text("Armed \(context.attributes.sessionStartTime, style: .relative)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
        }
        .padding(12)
    }
}

// MARK: - Status Dot

struct StatusDot: View {
    let state: CaptureActivityAttributes.ContentState

    var color: Color {
        if state.isError { return .red }
        if state.isProcessing { return .yellow }
        return .green
    }

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 10, height: 10)
    }
}
