import SwiftUI

struct SlideshowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var isMenu = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .symbolEffect(.scale.down, isActive: !isMenu && configuration.isPressed && !reduceMotion)
            .frame(width: isMenu ? 76 : 32, height: 32)
            .contentShape(Capsule())
            .contentShape(.focusEffect, Capsule())
            .background {
                if configuration.isPressed {
                    if #available(macOS 26, *) {
                        Color.clear.glassEffect(.regular.tint(.white.opacity(0.15)).interactive(), in: .capsule)
                    } else {
                        Capsule().fill(.primary.opacity(0.18))
                    }
                }
            }
            .opacity(isEnabled ? 1 : 0.4)
            .animation(reduceMotion || configuration.isPressed ? nil : .easeOut(duration: 0.18),
                       value: configuration.isPressed)
    }
}

// SF Symbols replaces play.fill and pause.fill by scaling them. Two joined
// halves of the triangle can instead open directly into the pause bars.
struct PlayPauseGlyph: Shape {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let t = min(1, max(0, progress))
        let radius = rect.height / 15
        let rect = rect.insetBy(dx: radius, dy: radius)
        let half = rect.height / 2
        let gap = rect.width * 0.18 * t
        let center = rect.midX + (1 - t) * rect.width * 0.07
        let inner = half * (1 + t) / 2
        var path = Path()
        func bar(_ left: CGFloat, _ right: CGFloat, _ leftHeight: CGFloat, _ rightHeight: CGFloat) {
            path.move(to: CGPoint(x: left, y: rect.midY - leftHeight))
            path.addLine(to: CGPoint(x: right, y: rect.midY - rightHeight))
            path.addLine(to: CGPoint(x: right, y: rect.midY + rightHeight))
            path.addLine(to: CGPoint(x: left, y: rect.midY + leftHeight))
            path.closeSubpath()
        }
        bar(center - rect.width / 2, center - gap, half, inner)
        bar(center + gap, center + rect.width / 2, inner, half * t)
        let corners = path.strokedPath(StrokeStyle(lineWidth: radius * 2, lineJoin: .round))
        return path.union(corners)
    }
}
