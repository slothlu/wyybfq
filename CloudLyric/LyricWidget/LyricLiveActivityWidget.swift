import ActivityKit
import SwiftUI
import WidgetKit

@main
struct LyricLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 8) {
                Label {
                    Text(context.attributes.song)
                        .lineLimit(1)
                } icon: {
                    Image(systemName: "music.note")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.72))
                lyrics(current: context.state.currentLine, next: context.state.nextLine, alignment: .leading)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: 160, alignment: .leading)
            .activityBackgroundTint(Color(hue: context.attributes.coverHue, saturation: 0.35, brightness: 0.19))
            .activitySystemActionForegroundColor(.white)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: "music.note")
                        .foregroundStyle(.white.opacity(0.78))
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.attributes.song)
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(.white.opacity(0.6))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    lyrics(current: context.state.currentLine, next: context.state.nextLine, alignment: .center)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 4)
                }
            } compactLeading: {
                Image(systemName: "music.note")
                    .accessibilityLabel("歌词")
            } compactTrailing: {
                Text(compact(context.state.currentLine))
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 64)
                    .accessibilityLabel(context.state.currentLine)
            } minimal: {
                Image(systemName: "music.note")
                    .accessibilityLabel("歌词")
            }
        }
    }

    private func lyrics(current: String, next: String, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 5) {
            Text(current.isEmpty ? "♪" : current)
                .font(.headline)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            if !next.isEmpty {
                Text(next)
                    .font(.subheadline)
                    .lineLimit(1)
                    .opacity(0.6)
            }
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(alignment == .center ? .center : .leading)
        .accessibilityElement(children: .combine)
    }

    private func compact(_ line: String) -> String {
        if line.isEmpty { return "♪" }
        return line.count > 12 ? String(line.prefix(11)) + "…" : line
    }
}
