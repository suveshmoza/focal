import AppKit
import SwiftUI

@MainActor
class SliderToolbarItem: NSToolbarItem {
    private weak var window: NSWindow?
    private let control: AnyView

    init(id: String, title: String, window: NSWindow?, control: some View) {
        self.window = window
        self.control = AnyView(control)
        super.init(itemIdentifier: .init(id))
        label = title
        visibilityPriority = .high
        autovalidates = false

        // Let AppKit use the compact slider before moving it to overflow.
        let host = NSHostingView(rootView: control)
        host.sizingOptions = [.minSize, .maxSize]
        view = host

        // AppKit archives the view when copying an overflow item. A hosting
        // view can't be decoded, so present the slider only on demand.
        let overflow = NSMenuItem(title: title + "…", action: #selector(showSlider), keyEquivalent: "")
        overflow.target = self
        menuFormRepresentation = overflow
    }

    @objc private func showSlider() {
        guard let window, let content = window.contentView else { return }
        let controller = NSHostingController(rootView: control.padding(8))
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = controller.view.fittingSize
        let layout = window.contentLayoutRect
        let anchor = NSRect(x: layout.maxX - 28, y: layout.maxY, width: 1, height: 1)
        popover.show(relativeTo: content.convert(anchor, from: nil), of: content, preferredEdge: .minY)
    }
}

final class ThumbnailSizeItem: SliderToolbarItem {
    init(model: Workspace, window: NSWindow?) {
        super.init(id: "thumbnailSize", title: "Thumbnail Size", window: window,
                   control: ThumbnailSizeControl(model: model))
    }
}

private struct ThumbnailSizeControl: View {
    @ObservedObject var model: Workspace

    private var slider: some View {
        Slider(value: $model.cellSize, in: 100...256) {
            Text("Thumbnail size")
        }
        .labelsHidden()
        .help("Resize thumbnails in the grid")
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                Image(systemName: "square.grid.3x3").accessibilityHidden(true)
                slider.frame(width: 88)
                Image(systemName: "square.grid.2x2").accessibilityHidden(true)
            }
            slider.frame(minWidth: 64, maxWidth: 100)
        }
        .font(.callout)
        .padding(.horizontal, 12)
    }
}
