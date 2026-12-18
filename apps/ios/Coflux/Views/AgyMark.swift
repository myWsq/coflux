import SwiftUI

/// The Antigravity mark for agy terminals, the desktop's `AgyLogo`: the path of lobehub/lobe-icons
/// (`@lobehub/icons-static-svg` 1.107.0, `icons/antigravity.svg`, MIT) in its 24×24 box, scaled
/// to fit the frame and centred in it.
struct AgyMark: Shape {
    func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        var path = Path()
        path.move(to: point(21.751, 22.607))
        path.addCurve(to: point(23.259, 21.099), control1: point(23.091, 23.612), control2: point(25.101, 22.942))
        path.addCurve(to: point(12.037, 1), control1: point(17.73, 15.74), control2: point(18.904, 1))
        path.addCurve(to: point(0.815, 21.1), control1: point(5.17, 1), control2: point(6.342, 15.74))
        path.addCurve(to: point(2.322, 22.606), control1: point(-1.195, 23.109), control2: point(0.982, 23.611))
        path.addCurve(to: point(12.037, 12.892), control1: point(7.514, 19.089), control2: point(7.179, 12.892))
        path.addCurve(to: point(21.751, 22.607), control1: point(16.894, 12.892), control2: point(16.559, 19.089))
        path.closeSubpath()
        let scale = min(rect.width, rect.height) / 24
        return path.applying(
            CGAffineTransform(translationX: rect.midX - 12 * scale, y: rect.midY - 12 * scale)
                .scaledBy(x: scale, y: scale)
        )
    }
}
