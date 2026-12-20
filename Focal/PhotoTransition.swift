import AppKit
import QuartzCore

/// Animate the content pane without duplicating the live grid or its responders.
@MainActor
final class LibraryTransition {
    weak var host: NSView?

    func cancel() {
        host?.layer?.removeAnimation(forKey: kCATransition)
        host?.layer?.removeAnimation(forKey: "libraryZoom")
    }

    func change(from previous: LibraryView, to next: LibraryView, reduced: Bool) {
        cancel()
        guard !reduced, let host, host.window?.isVisible == true, !host.inLiveResize,
              let layer = host.layer, !layer.bounds.isEmpty else { return }

        // A sidebar change stays at the same level of detail.
        let dissolve = CATransition()
        dissolve.type = .fade
        dissolve.duration = (previous == next ? FocalMotion.control : .zoom).rawValue
        dissolve.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(dissolve, forKey: kCATransition)
        guard previous != next else { return }

        // Scale the incoming content inside the dissolve so the outgoing
        // pane stays still. AppKit can anchor its layer at a corner.
        let scale: CGFloat = next.rawValue > previous.rawValue ? 0.975 : 1.025
        let offset = CGVector(dx: layer.bounds.width * (0.5 - layer.anchorPoint.x),
                              dy: layer.bounds.height * (0.5 - layer.anchorPoint.y))
        let zoom = CABasicAnimation(keyPath: "sublayerTransform")
        zoom.fromValue = CATransform3DMakeAffineTransform(
            CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                              tx: offset.dx * (1 - scale), ty: offset.dy * (1 - scale))
        )
        zoom.toValue = CATransform3DIdentity
        zoom.isAdditive = true
        zoom.duration = dissolve.duration
        zoom.timingFunction = FocalMotion.timing
        layer.add(zoom, forKey: "libraryZoom")
    }
}

/// A short-lived overlay above the split view keeps photo coordinates stable
/// while AppKit hides the sidebar and SwiftUI changes the content underneath.
@MainActor
final class PhotoTransition {
    private(set) var poster: CGImage?
    private(set) var posterLimit: CGSize?
    fileprivate var active: PhotoOverlay?
    private var windowSize = CGSize.zero
    private weak var awaitingGrid: PhotoOverlay?

    func cancelIfResized(in window: NSWindow) {
        guard active != nil, windowSize != window.frame.size else { return }
        cancel()
    }

    func cancel() {
        active?.destination?.cancelReveal()
        active?.container.removeFromSuperlayer()
        active = nil
        awaitingGrid = nil
    }

    // Called by the photo publisher before the old view is removed.
    func change(from old: URL?, to new: URL?, in window: NSWindow?, fromGrid: Bool,
                background: NSColor, bottomInset: CGFloat, enlargeSmallPhotos: Bool) {
        let interrupted = active?.photo.presentation()?.frame
        let previous = active
        cancel()
        poster = nil
        posterLimit = nil
        guard fromGrid, old == nil || new == nil, let window, window.isVisible, let root = window.contentView else { return }
        let tiles = old == nil ? root.descendant(NSCollectionView.self)?.visibleItems().compactMap { $0 as? GridPhotoTile } ?? [] : []
        let selected = tiles.first { $0.url == new }
        poster = selected?.thumbnail
        // The thumbnail may be downsampled. Limit the transition and loading
        // poster to the edited photo's actual display size, even with Reduce Motion.
        if !enlargeSmallPhotos, let new, !VideoFile.contains(new), let pixels = selected?.photoSize {
            posterLimit = CGSize(width: pixels.width / window.backingScaleFactor,
                                 height: pixels.height / window.backingScaleFactor)
        }
        guard !root.inLiveResize, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let host = root.layer else { return }
        windowSize = window.frame.size
        let viewport = root.convert(window.contentLayoutRect, from: nil).intersection(root.bounds)
        guard !viewport.isEmpty else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if old == nil, let url = new {
            guard let tile = selected, let image = poster else { return }
            let overlay = PhotoOverlay(owner: self, url: url, image: image, viewport: viewport)
            let start = (previous?.url == url ? interrupted : nil) ?? overlay.frame(of: tile, in: root)
            guard !start.isEmpty, start.intersects(overlay.container.bounds) else { return }
            // Reuse decoded contents, avoiding a synchronous window screenshot
            // or an extra full-resolution decode on the main thread.
            for other in tiles where other !== tile {
                guard let thumbnail = other.thumbnail else { continue }
                let layer = PhotoOverlay.imageLayer(thumbnail)
                layer.frame = overlay.frame(of: other, in: root)
                overlay.background.addSublayer(layer)
            }
            overlay.container.backgroundColor = background.cgColor
            host.addSublayer(overlay.container)
            active = overlay
            let size = posterLimit ?? CGSize(width: image.width, height: image.height)
            let height = max(1, viewport.height - bottomInset)
            let fit = min(viewport.width / size.width, height / size.height)
            let scale = posterLimit == nil ? fit : min(1, fit)
            let target = CGRect(x: (viewport.width - size.width * scale) / 2,
                                y: (root.isFlipped ? 0 : bottomInset) + (height - size.height * scale) / 2,
                                width: size.width * scale, height: size.height * scale)
            overlay.animate(from: start, to: target)
        } else if let url = old, new == nil {
            let overlay: PhotoOverlay
            if let previous, previous.url == url, let interrupted {
                overlay = PhotoOverlay(owner: self, url: url, image: previous.image, viewport: viewport)
                overlay.photo.frame = interrupted
            } else {
                guard let viewer = root.descendant(ImageSurfaceView.self),
                      let photo = viewer.transitionPhoto, photo.url == url else { return }
                overlay = PhotoOverlay(owner: self, url: url, image: photo.image, viewport: viewport)
                let frame = viewer.convert(photo.rect, to: root)
                overlay.photo.frame = frame.offsetBy(dx: -viewport.minX, dy: -viewport.minY)
                overlay.photo.cornerRadius = 0
            }
            overlay.background.backgroundColor = background.cgColor
            host.addSublayer(overlay.container)
            active = overlay
            awaitingGrid = overlay
            // The photo may have disappeared, or the window may have resized
            // since opening. Never wait indefinitely for a grid layout callback.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak overlay] in
                guard let self, let overlay, self.awaitingGrid === overlay else { return }
                self.awaitingGrid = nil
                overlay.fadeOut()
            }
        }
    }

    // Swap in the viewer's sharper image as soon as it arrives, without
    // restarting the zoom or issuing a second decode request.
    func previewReady(_ url: URL, image: CGImage) {
        guard let active, active.url == url, active.destination == nil,
              awaitingGrid == nil, image.width > active.image.width else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        active.image = image
        active.photo.contents = image
        CATransaction.commit()
    }

    func restored(_ tile: GridPhotoTile) {
        guard let overlay = awaitingGrid, tile.url == overlay.url,
              let root = tile.view.window?.contentView, overlay.container.superlayer === root.layer else { return }
        let target = overlay.frame(of: tile, in: root)
        guard !target.isEmpty, target.intersects(overlay.container.bounds) else { return }
        awaitingGrid = nil
        overlay.destination = tile
        overlay.animate(from: overlay.photo.frame, to: target)
    }
}

extension NSView {
    func descendant<T: NSView>(_ type: T.Type) -> T? {
        if let match = self as? T { return match }
        for view in subviews {
            if let match = view.descendant(type) { return match }
        }
        return nil
    }
}

@MainActor
private final class PhotoOverlay {
    weak var owner: PhotoTransition?
    weak var destination: GridPhotoTile?
    var image: CGImage
    let url: URL
    let container = CALayer()
    let background = CALayer()
    let photo: CALayer
    private let viewport: CGRect

    init(owner: PhotoTransition, url: URL, image: CGImage, viewport: CGRect) {
        self.owner = owner
        self.image = image
        self.url = url
        self.viewport = viewport
        photo = Self.imageLayer(image)
        container.frame = viewport
        container.masksToBounds = true
        container.zPosition = 1
        background.frame = container.bounds
        container.addSublayer(background)
        container.addSublayer(photo)
    }

    static func imageLayer(_ image: CGImage) -> CALayer {
        let layer = CALayer()
        layer.contents = image
        layer.contentsGravity = .resizeAspectFill
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        layer.masksToBounds = true
        return layer
    }

    func frame(of tile: GridPhotoTile, in root: NSView) -> CGRect {
        tile.thumbnailFrame(in: root).offsetBy(dx: -viewport.minX, dy: -viewport.minY)
    }

    func animate(from start: CGRect, to end: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let opening = destination == nil
        let duration = (opening ? FocalMotion.open : .panel).rawValue
        destination?.reveal(after: duration - 0.08)
        let curve = FocalMotion.timing
        photo.frame = end
        photo.cornerRadius = opening ? 0 : 6
        func animate(_ key: String, from: Any, to: Any) {
            let motion = CABasicAnimation(keyPath: key)
            motion.duration = duration
            motion.timingFunction = curve
            motion.fromValue = from
            motion.toValue = to
            photo.add(motion, forKey: key)
        }
        animate("position", from: CGPoint(x: start.midX, y: start.midY), to: photo.position)
        animate("bounds", from: CGRect(origin: .zero, size: start.size), to: photo.bounds)
        animate("cornerRadius", from: opening ? 6 : 0, to: photo.cornerRadius)
        background.opacity = 0
        let dissolve = CABasicAnimation(keyPath: "opacity")
        dissolve.fromValue = 1
        dissolve.toValue = 0
        dissolve.duration = duration - 0.08
        background.add(dissolve, forKey: "opacity")
        CATransaction.commit()
        fadeOut(after: duration - 0.08)
    }

    func fadeOut(after delay: TimeInterval = 0) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.owner?.active === self else { return }
            self.owner?.cancel()
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.1
        fade.beginTime = CACurrentMediaTime() + delay
        fade.fillMode = .backwards
        container.opacity = 0
        container.add(fade, forKey: "opacity")
        CATransaction.commit()
    }
}
