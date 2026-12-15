import SwiftUI

extension View {
    @ViewBuilder
    func softScrollEdges() -> some View {
        if #available(macOS 26, *) {
            self.scrollEdgeEffectStyle(.soft, for: .vertical)
        } else {
            self
        }
    }

    /// Reserve space for the last row while letting content slide behind the controls.
    @ViewBuilder
    func scrollControls<Controls: View>(@ViewBuilder _ controls: () -> Controls) -> some View {
        if #available(macOS 26, *) {
            self.safeAreaBar(edge: .bottom, spacing: 0, content: controls)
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
