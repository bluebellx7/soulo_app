import ActivityKit
import SwiftUI
import WidgetKit

@available(iOSApplicationExtension 16.2, *)
struct SouloDownloadLiveActivity: Widget {
    private let downloadsURL = URL(string: "soulo://downloads")

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SouloDownloadActivityAttributes.self) { context in
            DownloadActivityProgress(context: context)
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .widgetURL(downloadsURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    DownloadActivityProgress(context: context).padding(.horizontal, 4)
                }
            } compactLeading: {
                if context.state.phase == .downloading, let percent = context.state.percent, !context.isStale {
                    ZStack {
                        Circle()
                            .strokeBorder(.blue.opacity(0.28), lineWidth: 1.6)
                        if percent > 0 {
                            Circle()
                                .trim(from: 0, to: CGFloat(percent) / 100)
                                .stroke(.blue, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .padding(0.8)
                        }
                        Image(systemName: "arrow.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.blue)
                    }
                    .frame(width: 18, height: 18)
                    .accessibilityLabel(Text("downloads_in_progress"))
                } else {
                    image(for: context.state.phase)
                }
            } compactTrailing: {
                if let percent = context.state.percent, !context.isStale {
                    Text(Double(percent) / 100, format: .percent).monospacedDigit()
                } else if context.state.taskCount > 1 {
                    Text(context.state.taskCount, format: .number).monospacedDigit()
                } else {
                    Image(systemName: context.isStale ? "clock" : "ellipsis")
                }
            } minimal: {
                image(for: context.state.phase)
            }
            .widgetURL(downloadsURL)
            .keylineTint(.blue)
        }
    }
}

@available(iOSApplicationExtension 16.2, *)
private struct DownloadActivityProgress: View {
    let context: ActivityViewContext<SouloDownloadActivityAttributes>

    var body: some View {
        let state = context.state
        HStack(spacing: 12) {
            image(for: state.phase)
                .font(.title3.weight(.medium))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    title(for: state.phase, isStale: context.isStale)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    if state.taskCount > 1 {
                        Label {
                            Text(state.taskCount, format: .number)
                        } icon: {
                            Image(systemName: "square.stack")
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text("downloads"))
                        .accessibilityValue(Text(state.taskCount, format: .number))
                    }
                    if let percent = state.percent, state.phase != .finished, !context.isStale {
                        Text(Double(percent) / 100, format: .percent)
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                }
                if state.phase == .downloading, !context.isStale {
                    if let percent = state.percent {
                        ProgressView(value: Double(percent), total: 100)
                            .progressViewStyle(.linear)
                            .tint(.blue)
                    } else if let bytes = state.receivedBytes {
                        Text(bytes, format: .byteCount(style: .file))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func title(for phase: SouloDownloadActivityAttributes.ContentState.Phase, isStale: Bool) -> Text {
        switch phase {
        case .downloading: isStale ? Text("intent_open_downloads_title") : Text("downloads_in_progress")
        case .saving: isStale ? Text("intent_open_downloads_title") : Text("save") + Text("…")
        case .requiresForeground: Text("downloads_keep_app_open")
        case .paused: Text("downloads_paused")
        case .finished: Text("resource_download_complete")
        case .failed: Text("downloads_failed")
        case .canceled: Text("downloads_canceled")
        }
    }
}

@available(iOSApplicationExtension 16.2, *)
private func image(for phase: SouloDownloadActivityAttributes.ContentState.Phase) -> some View {
    let symbol: String
    let tint: Color
    switch phase {
    case .downloading: (symbol, tint) = ("arrow.down.circle", .blue)
    case .saving: (symbol, tint) = ("tray.and.arrow.down", .blue)
    case .requiresForeground: (symbol, tint) = ("iphone", .orange)
    case .paused: (symbol, tint) = ("pause.circle", .secondary)
    case .finished: (symbol, tint) = ("checkmark.circle.fill", .green)
    case .failed: (symbol, tint) = ("exclamationmark.circle.fill", .orange)
    case .canceled: (symbol, tint) = ("xmark.circle", .secondary)
    }
    return Image(systemName: symbol).foregroundStyle(tint)
}
