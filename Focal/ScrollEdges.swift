import SwiftUI

extension View {
    @ViewBuilder
    func softScrollEdges() -> some View {
        if #available(macOS 26, *) {
            self.scrollEdgeEffectStyle(.soft, for: .vertical)
                .overlay {
                    if #available(macOS 27, *) {
                        GeometryReader { proxy in
                            let height = proxy.safeAreaInsets.top
                            if height > 0 {
                                SoftScrollEdge(edge: .top)
                                    .frame(height: height + SoftScrollEdge.overhang)
                                    .offset(y: -height)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
        } else {
            self
        }
    }

    /// Reserve space for the last row while letting content slide behind the controls.
    @ViewBuilder
    func scrollControls<Controls: View>(@ViewBuilder _ controls: () -> Controls) -> some View {
        if #available(macOS 26, *) {
            self.safeAreaInset(edge: .bottom, spacing: 0) {
                controls().background {
                    SoftScrollEdge(edge: .bottom).padding(.top, -SoftScrollEdge.overhang)
                }
            }
            .softScrollEdges()
        } else {
            VStack(spacing: 0) {
                self
                Divider()
                controls()
            }
        }
    }
}

/// The custom footer and transparent titlebar need a backdrop shared by
/// SwiftUI scroll views and the AppKit collection view.
private struct SoftScrollEdge: View {
    static let overhang: CGFloat = 16
    let edge: VerticalEdge

    var body: some View {
        Rectangle()
            .fill(.regularMaterial)
            .mask {
                LinearGradient(colors: [.black, .black, .clear],
                               startPoint: edge == .top ? .top : .bottom,
                               endPoint: edge == .top ? .bottom : .top)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
