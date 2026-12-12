import AppKit
import SwiftUI

/// A standard hover tooltip can't follow a drag. Keep the slider as the
/// accessible control and show its value in a nonactivating child panel.
struct ZoomFeedback: NSViewRepresentable, Equatable {
    let photo: URL?
    let zoom: PhotoZoom
    let text: String?
    let dragging: Bool
    let hovering: Bool

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.update(self) }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.hide() }

    final class Anchor: NSView {
        private var last: ZoomFeedback?
        private var timer: Task<Void, Never>?
        private var tip: ZoomTip?

        func update(_ value: ZoomFeedback) {
            guard last != value else { return }
            let previous = last
            last = value
            guard let previous, previous.photo == value.photo, value.text != nil else {
                hide()
                return
            }
            if value.dragging || previous.dragging || previous.zoom != value.zoom {
                timer?.cancel()
                show()
                if !value.dragging {
                    timer = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(750))
                        if !Task.isCancelled { self?.hide() }
                    }
                }
            } else if value.hovering != previous.hovering {
                if value.hovering {
                    timer?.cancel()
                    timer = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(350))
                        if !Task.isCancelled { self?.show() }
                    }
                } else {
                    hide()
                }
            } else if tip?.isVisible == true {
                show()
            }
        }

        private func show() {
            guard let window, window.isKeyWindow, let text = last?.text else { return }
            let tip = self.tip ?? ZoomTip()
            self.tip = tip
            tip.show(text, above: window.convertToScreen(convert(bounds, to: nil)), in: window)
        }

        func hide() {
            timer?.cancel()
            timer = nil
            guard let tip else { return }
            tip.parent?.removeChildWindow(tip)
            tip.orderOut(nil)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow != window {
                hide()
                NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
                if let newWindow {
                    NotificationCenter.default.addObserver(self, selector: #selector(resignedKey),
                                                           name: NSWindow.didResignKeyNotification, object: newWindow)
                }
            }
            super.viewWillMove(toWindow: newWindow)
        }

        @objc private func resignedKey() { hide() }
    }
}

@MainActor
final class ZoomTip: NSPanel {
    private let label = NSTextField(labelWithString: "")

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        animationBehavior = .none
        let material = NSVisualEffectView()
        material.material = .toolTip
        material.state = .active
        material.wantsLayer = true
        material.layer?.cornerRadius = 6
        material.layer?.masksToBounds = true
        label.font = .toolTipsFont(ofSize: 0)
        label.alignment = .center
        material.addSubview(label)
        contentView = material
    }

    func show(_ value: String, above slider: NSRect, in owner: NSWindow) {
        let center = NSPoint(x: slider.midX, y: slider.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? owner.screen else { return }
        if appearance != owner.effectiveAppearance { appearance = owner.effectiveAppearance }
        if label.stringValue != value { label.stringValue = value }
        let text = label.intrinsicContentSize
        let size = NSSize(width: max(48, ceil(text.width) + 14), height: ceil(text.height) + 8)
        let target = Self.placement(size: size, slider: slider, screen: screen.visibleFrame)
        if frame != target {
            setFrame(target, display: false)
            label.frame = NSRect(x: 0, y: 4, width: size.width, height: size.height - 8)
        }
        if parent !== owner { owner.addChildWindow(self, ordered: .above) }
    }

    static func placement(size: NSSize, slider: NSRect, screen: NSRect) -> NSRect {
        let x = min(max(screen.minX, (slider.midX - size.width / 2).rounded()), screen.maxX - size.width)
        // Clear the toolbar's rounded background as well as the slider itself.
        let gap: CGFloat = 13
        let above = slider.maxY + gap
        let y = above + size.height <= screen.maxY ? above : slider.minY - gap - size.height
        return NSRect(origin: NSPoint(x: x, y: max(screen.minY, y)), size: size)
    }
}
