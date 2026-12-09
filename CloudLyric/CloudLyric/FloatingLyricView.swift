import SwiftUI

struct FloatingLyricView: View {
    let primary: String
    let secondary: String?
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @GestureState private var translation: CGSize = .zero
    @State private var restingCenter: CGPoint?
    @State private var height: CGFloat = 70

    var body: some View {
        GeometryReader { geometry in
            let layout = DeviceLayoutHelper(geometry: geometry, compactHeight: verticalSizeClass == .compact)
            let origin = restingCenter ?? layout.initialCenter(height: height)
            let moving = CGPoint(x: origin.x + translation.width, y: origin.y + translation.height)
            let center = layout.clampedCenter(moving, height: height)
            VStack(spacing: 4) {
                Text(primary.isEmpty ? "♪" : primary)
                    .font(.system(.headline, design: .rounded, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                if let secondary, !secondary.isEmpty {
                    Text(secondary)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.73))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .frame(width: layout.panelWidth)
            .frame(minHeight: secondary == nil ? 64 : 72)
            .background(.black.opacity(0.76), in: RoundedRectangle(cornerRadius: 18))
            .background {
                GeometryReader { panel in
                    Color.clear.preference(key: LyricPanelHeight.self, value: panel.size.height)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 18))
            .gesture(DragGesture(coordinateSpace: .named("lyricCanvas"))
                .updating($translation) { value, state, _ in state = value.translation }
                .onEnded { value in
                    let target = CGPoint(x: origin.x + value.translation.width, y: origin.y + value.translation.height)
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        restingCenter = layout.clampedCenter(target, height: height)
                    }
                })
            .position(x: center.x - layout.insets.leading, y: center.y - layout.insets.top)
            .onPreferenceChange(LyricPanelHeight.self) { if $0 > 0 { height = $0 } }
            .onChange(of: layout.isLandscape) { _ in restingCenter = nil }
            .onChange(of: verticalSizeClass) { _ in restingCenter = nil }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("悬浮歌词 \(primary)")
        }
        .coordinateSpace(name: "lyricCanvas")
    }
}

private struct LyricPanelHeight: PreferenceKey {
    static let defaultValue: CGFloat = 70
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
