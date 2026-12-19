import AppKit
import SwiftUI

@MainActor
enum ViewerToolbar {
    static let shareID = NSToolbarItem.Identifier("share")

    static func shareItem(actions: PhotoActions) -> NSToolbarItem {
        // NSMenuToolbarItem doesn't expose its generated button as a picker anchor.
        let item = NSToolbarItem(itemIdentifier: shareID)
        item.label = "Share"
        item.autovalidates = false
        item.visibilityPriority = .high
        let menu = NSMenu(title: item.label)
        actions.addSharing(to: menu)
        let overflow = NSMenuItem(title: item.label, action: nil, keyEquivalent: "")
        overflow.submenu = menu.copy() as? NSMenu

        // A pull-down button reserves the first item for its face.
        let icon = menu.insertItem(withTitle: "", action: nil, keyEquivalent: "", at: 0)
        icon.image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: item.label)
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        button.bezelStyle = .texturedRounded
        button.imagePosition = .imageOnly
        button.menu = menu
        button.setAccessibilityLabel(item.label)
        item.view = button
        item.toolTip = "Share or Export"

        item.menuFormRepresentation = overflow
        return item
    }

    static func resize(_ items: [NSToolbarItem], windowWidth: CGFloat) {
        // Centering needs equal space on both sides. Reserve the traffic lights,
        // Back and spacing on the leading side, then share the rest with zoom.
        let leading: CGFloat = 150
        let preferredTitleWidth: CGFloat = 152
        let available = floor((windowWidth - preferredTitleWidth) / 2) - leading
        let zoomWidth = min(PhotoZoomItem.maximumWidth, max(124, available))
        let titleWidth = windowWidth - 2 * (leading + zoomWidth)
        for item in items {
            // Compact the Edit label before AppKit moves navigation or
            // share controls into the toolbar overflow.
            if item.itemIdentifier.rawValue == "edit", let button = item.view as? NSButton {
                let position: NSControl.ImagePosition = available < PhotoZoomItem.maximumWidth ? .imageOnly : .imageLeading
                if button.imagePosition != position { button.imagePosition = position }
            }
            if let zoom = item as? PhotoZoomItem { zoom.widthLimit?.constant = zoomWidth }
            if let title = item as? PhotoTitleItem { title.widthLimit.constant = min(360, max(100, titleWidth)) }
        }
    }
}

// A native button owns the bezel and focus ring. Only its symbol bounces.
final class FavoriteButton: NSButton {
    private let heart = NSImageView()
    private var photo: URL?
    private var filled: Bool?

    init(target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        title = ""
        bezelStyle = .texturedRounded
        identifier = NSUserInterfaceItemIdentifier("favorite")
        self.target = target
        self.action = action
        heart.setAccessibilityElement(false)
        heart.symbolConfiguration = .init(pointSize: NSFont.systemFontSize, weight: .medium)
        addSubview(heart)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        let height = super.intrinsicContentSize.height
        return NSSize(width: height, height: height)
    }

    override func layout() {
        super.layout()
        heart.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    func update(url: URL, marked: Bool, bounce: Bool = false) {
        heart.isEnabled = isEnabled
        if photo != url || filled != marked {
            heart.removeAllSymbolEffects(animated: false)
            photo = url
            filled = marked
            heart.image = NSImage(systemSymbolName: marked ? "heart.fill" : "heart", accessibilityDescription: nil)
        }
        if marked && bounce { heart.addSymbolEffect(.bounce, options: .speed(1.5)) }
    }
}

@MainActor
final class PhotoTitleItem: NSToolbarItem {
    private let filename = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private let stack = NSStackView()
    fileprivate lazy var widthLimit = stack.widthAnchor.constraint(lessThanOrEqualToConstant: 360)

    override init(itemIdentifier: NSToolbarItem.Identifier) {
        super.init(itemIdentifier: itemIdentifier)
        label = "Photo Title"
        visibilityPriority = .high
        autovalidates = false
        filename.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        count.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        count.textColor = .labelColor
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 0
        for field in [filename, count] {
            stack.addArrangedSubview(field)
            field.alignment = .center
            field.lineBreakMode = .byTruncatingMiddle
        }
        filename.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 100).isActive = true
        widthLimit.isActive = true
        view = stack
        isBordered = false
    }

    func update(filename name: String, count position: String) {
        if filename.stringValue != name {
            filename.stringValue = name
            toolTip = name
        }
        if count.stringValue != position || count.isHidden != position.isEmpty {
            count.stringValue = position
            count.isHidden = position.isEmpty
        }
    }
}

final class PhotoZoomItem: SliderToolbarItem {
    fileprivate static let maximumWidth: CGFloat = 146
    fileprivate lazy var widthLimit = view?.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maximumWidth)

    init(model: Workspace, window: NSWindow?) {
        super.init(id: "zoom", title: "Zoom", window: window, control: PhotoZoomControl(model: model))
        widthLimit?.isActive = true
    }
}

/// Keep the thumb and its range together while the canvas replaces a photo.
struct ZoomSliderPosition: Equatable {
    let fit: CGFloat
    let scale: CGFloat
    var limits: ClosedRange<CGFloat> { PhotoZoom.limits(fit: fit) }

    init?(zoom: PhotoZoom, fit: CGFloat?, holding previous: Self?) {
        guard let fit else {
            guard let previous else { return nil }
            self = previous
            return
        }
        self.fit = fit
        scale = zoom.scale(fit: fit)
    }
}

private struct PhotoZoomControl: View {
    @ObservedObject var model: Workspace
    @State private var hovering = false
    @State private var lastPosition: ZoomSliderPosition?

    var body: some View {
        let position = ZoomSliderPosition(zoom: model.zoom, fit: model.fitScale, holding: lastPosition)
        HStack(spacing: 0) {
            zoomButton(increasing: false, disabled: position.map { $0.scale <= $0.limits.lowerBound } ?? true)
            Group {
                if let position {
                    slider(at: position)
                } else {
                    Capsule().fill(.quaternary).frame(height: 5).accessibilityHidden(true)
                }
            }
            .frame(minWidth: 68, maxWidth: 90)
            zoomButton(increasing: true, disabled: position.map { $0.scale >= $0.limits.upperBound } ?? true)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .disabled(model.fitScale == nil || model.isCropping)
        .onChange(of: position, initial: true) { _, value in lastPosition = value }
    }

    private func slider(at position: ZoomSliderPosition) -> some View {
        let limits = position.limits
        let zoomLabel = model.zoomLabel
        // Equal distances on the track double or halve the image scale.
        return Slider(value: Binding(
            get: { log2(min(limits.upperBound, max(limits.lowerBound, position.scale))) },
            set: { value in
                guard let fit = model.fitScale, !model.isCropping else { return }
                let next = min(limits.upperBound, max(limits.lowerBound, exp2(value)))
                model.zoom = value == log2(fit) ? .fit : .scale(next)
            }
        ), in: log2(limits.lowerBound)...log2(limits.upperBound),
               onEditingChanged: { model.isZooming = $0 })
            .onHover { hovering = $0 }
            .background {
                ZoomFeedback(photo: model.photo, zoom: model.zoom, text: zoomLabel,
                             dragging: model.isZooming, hovering: hovering)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .accessibilityLabel("Photo zoom")
            .accessibilityValue(zoomLabel ?? "")
    }

    private func zoomButton(increasing: Bool, disabled: Bool) -> some View {
        let title = increasing ? "Zoom In" : "Zoom Out"
        return Button {
            model.stepZoom(increasing: increasing)
        } label: {
            Image(systemName: increasing ? "plus" : "minus")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .disabled(disabled)
        .accessibilityLabel(title)
        .help(title)
    }
}
