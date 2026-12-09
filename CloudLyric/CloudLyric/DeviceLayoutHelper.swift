import SwiftUI

struct DeviceLayoutHelper {
    let size: CGSize
    let insets: EdgeInsets
    let isLandscape: Bool
    private let padding: CGFloat = 8

    init(geometry: GeometryProxy, compactHeight: Bool) {
        let insets = geometry.safeAreaInsets
        size = CGSize(width: geometry.size.width + insets.leading + insets.trailing,
                      height: geometry.size.height + insets.top + insets.bottom)
        self.insets = insets
        isLandscape = compactHeight || size.width > size.height
    }

    var panelWidth: CGFloat {
        let safeWidth = size.width - insets.leading - insets.trailing
        return max(0, min(safeWidth - 2 * padding, safeWidth * (isLandscape ? 0.60 : 0.85)))
    }

    func initialCenter(height: CGFloat) -> CGPoint {
        // 440×956 pt 时约 374 pt 宽，底边距 34 pt 安全区再留 16 pt。
        // 横屏使用系统实时左右安全区，默认右靠，同时避开灵动岛一侧。
        let x = isLandscape ? size.width - insets.trailing - panelWidth / 2 - 16 : size.width / 2
        let y = size.height - insets.bottom - height / 2 - 16
        return clampedCenter(CGPoint(x: x, y: y), height: height)
    }

    func clampedCenter(_ point: CGPoint, height: CGFloat) -> CGPoint {
        let halfWidth = panelWidth / 2
        let halfHeight = height / 2
        let minX = insets.leading + padding + halfWidth
        let maxX = size.width - insets.trailing - padding - halfWidth
        let minY = insets.top + padding + halfHeight
        let maxY = size.height - insets.bottom - padding - halfHeight
        return CGPoint(x: min(max(point.x, minX), max(minX, maxX)),
                       y: min(max(point.y, minY), max(minY, maxY)))
    }
}
