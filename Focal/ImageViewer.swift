import AppKit
import SwiftUI

enum PhotoZoom: Equatable, Hashable {
    case fit, actual, scale(CGFloat)
}

private struct PreviewRequest: Hashable {
    let url: URL
    let edit: PhotoEdit
    let viewportPixels: Int
    let retry: Int
    let zoom: PhotoZoom
}

private struct DisplayPhoto {
    let request: PreviewRequest
    let image: CGImage
    let fullSize: CGSize
}

struct PhotoCanvas: View {
    let url: URL
    let edit: PhotoEdit
    @Binding var zoom: PhotoZoom
    let isCropping: Bool
    var onPreview: ((URL, CGImage) -> Void)?
    let onCrop: (CGRect) -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var photo: DisplayPhoto?
    @State private var loadError: (url: URL, message: String)?
    @State private var retry = 0
    @State private var progressURL: URL?

    var body: some View {
        GeometryReader { geometry in
            let backing = max(displayScale, 1)
            let longestSide = max(geometry.size.width, geometry.size.height) * backing
            let pixels = ImagePipeline.fitPixelBudget(longestSide)
            let request = PreviewRequest(url: url, edit: edit, viewportPixels: pixels, retry: retry, zoom: zoom)
            ZStack {
                if let photo {
                    // Leave the last frame mounted until its replacement is ready.
                    // Never apply gestures or edits to a pending photo's placeholder.
                    let current = photo.request.url == url
                    ImageSurface(photo: photo, url: url, zoom: $zoom,
                                 cropping: isCropping && photo.request.edit == edit, onCrop: onCrop)
                        .allowsHitTesting(current)
                        .accessibilityHidden(!current)
                        .accessibilityLabel(photo.request.url.lastPathComponent)
                }
                if let loadError, loadError.url == url {
                    ContentUnavailableView {
                        Label("Photo Unavailable", systemImage: "photo.badge.exclamationmark")
                    } description: {
                        Text(loadError.message)
                    } actions: {
                        Button("Try Again") { retry += 1 }
                    }
                } else if photo?.request.url != url {
                    Color.clear.task(id: url) {
                        progressURL = nil
                        try? await Task.sleep(for: .milliseconds(150))
                        if !Task.isCancelled { progressURL = url }
                    }
                    if progressURL == url {
                        ProgressView().controlSize(.small).accessibilityLabel("Opening photo")
                            .padding(10)
                            .background(.regularMaterial, in: Circle())
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: request) {
                await load(request)
            }
        }
    }

    @MainActor
    private func load(_ request: PreviewRequest) async {
        guard !Task.isCancelled else { return }
        loadError = nil
        do {
            // Give a live pinch priority over decoding at each intermediate scale.
            if case .scale = request.zoom, photo?.request.url == request.url {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let size = try await ImagePipeline.shared.dimensions(url: request.url, edit: request.edit)
            let length = max(size.width, size.height)
            let desired: CGFloat
            switch request.zoom {
            case .fit: desired = CGFloat(request.viewportPixels)
            case .actual: desired = length
            case let .scale(scale): desired = length * min(scale, 1)
            }
            let pixels = max(1, Int(ceil(min(length, desired))))
            let image = try await ImagePipeline.shared.preview(url: request.url, edit: request.edit, pixels: pixels)
            try Task.checkCancellation()
            progressURL = nil
            onPreview?(request.url, image)
            photo = DisplayPhoto(request: request, image: image, fullSize: size)
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled {
                photo = nil
                loadError = (request.url, error.localizedDescription)
            }
        }
    }
}

private struct ImageSurface: NSViewRepresentable {
    let photo: DisplayPhoto
    let url: URL
    @Binding var zoom: PhotoZoom
    let cropping: Bool
    let onCrop: (CGRect) -> Void

    func makeNSView(context: Context) -> ImageSurfaceView { ImageSurfaceView() }

    func updateNSView(_ view: ImageSurfaceView, context: Context) {
        let current = photo.request.url == url
        view.onZoom = current ? { zoom = $0 } : nil
        view.onCrop = current ? onCrop : nil
        view.update(photo: photo, url: url, zoom: zoom, cropping: cropping,
                    reduceMotion: context.environment.accessibilityReduceMotion)
    }
}

final class ImageSurfaceView: NSView {
    var onZoom: ((PhotoZoom) -> Void)?
    var onCrop: ((CGRect) -> Void)?
    private var rendered: CGImage?
    private let imageLayer = CALayer()
    private let shade = CAShapeLayer()
    private let guides = CAShapeLayer()
    private var requestedURL: URL?
    private var lastRequestTime: CFTimeInterval = 0
    private var crossfade = false
    private var reduceMotion = false
    private var imageURL: URL?
    private var fullSize = CGSize.zero
    private var zoom = PhotoZoom.fit
    private var pan = CGPoint.zero
    private var cropping = false
    private var selection: CGRect?
    private var dragStart: CGPoint?
    private var previousPoint: CGPoint?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { cropping }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(imageLayer)
        shade.fillRule = .evenOdd
        shade.fillColor = NSColor.black.withAlphaComponent(0.5).cgColor
        guides.strokeColor = NSColor.white.withAlphaComponent(0.75).cgColor
        guides.fillColor = nil
        layer?.addSublayer(shade)
        layer?.addSublayer(guides)
    }

    required init?(coder: NSCoder) { nil }

    var transitionPhoto: (url: URL, image: CGImage, rect: CGRect)? {
        guard let imageURL, imageURL == requestedURL, let rendered else { return nil }
        return (imageURL, rendered, presentedRect)
    }

    fileprivate func update(photo: DisplayPhoto, url: URL, zoom: PhotoZoom,
                            cropping: Bool, reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        if requestedURL != url {
            let now = CACurrentMediaTime()
            let event = NSApp?.currentEvent
            let held = event?.type == .keyDown && event?.isARepeat == true
            crossfade = !held && now - lastRequestTime > 0.15
            requestedURL = url
            lastRequestTime = now
            layer?.removeAnimation(forKey: "transition")
            dragStart = nil
            previousPoint = nil
        }
        guard photo.request.url == url else { return }
        let switching = imageURL != url
        let resizing = fullSize != photo.fullSize
        let zoomChanged = self.zoom != zoom
        if switching || resizing {
            pan = .zero
            selection = nil
        }
        if cropping != self.cropping {
            selection = nil
            window?.invalidateCursorRects(for: self)
        }
        if reduceMotion || cropping || resizing || switching {
            imageLayer.removeAnimation(forKey: "zoom")
        }
        if switching, imageURL != nil, crossfade, !reduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.125
            layer?.add(fade, forKey: "transition")
        }
        imageURL = url
        fullSize = photo.fullSize
        self.cropping = cropping
        if zoomChanged {
            self.zoom = zoom
            window?.invalidateCursorRects(for: self)
            if zoom == .fit { pan = .zero }
        }
        constrainPan()
        updateLayers(image: photo.image, animateZoom: zoomChanged && !switching && !resizing)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(photo.request.url.lastPathComponent)
        setAccessibilityHelp(cropping ? "Drag a rectangle to crop the photo." : "Pinch to zoom. Scroll or drag to pan a zoomed photo.")
    }

    private var backing: CGFloat { max(1, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1) }

    private var fitScale: CGFloat {
        guard fullSize.width > 0, fullSize.height > 0 else { return 1 }
        return min(bounds.width / fullSize.width, bounds.height / fullSize.height) * backing
    }

    private var currentScale: CGFloat {
        switch zoom {
        case .fit: return fitScale
        case .actual: return 1
        case let .scale(value): return value
        }
    }

    private var imageRect: CGRect {
        let scale = currentScale / backing
        let w = fullSize.width * scale
        let h = fullSize.height * scale
        return CGRect(x: bounds.midX - w / 2 + pan.x, y: bounds.midY - h / 2 + pan.y, width: w, height: h)
    }

    private func constrainPan() {
        let rect = imageRect
        let x = max(0, (rect.width - bounds.width) / 2)
        let y = max(0, (rect.height - bounds.height) / 2)
        pan.x = min(x, max(-x, pan.x))
        pan.y = min(y, max(-y, pan.y))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        constrainPan()
        updateLayers()
    }

    private var presentedRect: CGRect {
        guard imageLayer.animation(forKey: "zoom") != nil else { return imageLayer.frame }
        return imageLayer.presentation()?.frame ?? imageLayer.frame
    }

    // Only animate the transform. A higher resolution preview may arrive
    // during a zoom without restarting it or changing its destination.
    private func updateLayers(image: CGImage? = nil, animateZoom: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let image, image !== rendered {
            rendered = image
            imageLayer.contents = image
        }
        let target = imageRect
        let center = CGPoint(x: target.midX, y: target.midY)
        if imageLayer.position != center || imageLayer.bounds.size != target.size {
            let from = presentedRect
            imageLayer.removeAnimation(forKey: "zoom")
            imageLayer.position = center
            imageLayer.bounds = CGRect(origin: .zero, size: target.size)
            if animateZoom, !reduceMotion, !cropping, !from.isEmpty, !target.isEmpty {
                let animation = CABasicAnimation(keyPath: "transform")
                let initial = CGAffineTransform(a: from.width / target.width, b: 0, c: 0,
                                               d: from.height / target.height,
                                               tx: from.midX - target.midX, ty: from.midY - target.midY)
                animation.fromValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(initial))
                animation.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                animation.duration = 0.2
                animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
                imageLayer.add(animation, forKey: "zoom")
            }
        }
        guard cropping, let selection else {
            shade.path = nil
            guides.path = nil
            return
        }
        shade.frame = bounds
        guides.frame = bounds
        let mask = CGMutablePath()
        mask.addRect(target.intersection(bounds))
        mask.addRect(selection)
        shade.path = mask
        let grid = CGMutablePath()
        grid.addRect(selection)
        for fraction in [CGFloat(1.0 / 3), CGFloat(2.0 / 3)] {
            let x = selection.minX + selection.width * fraction
            let y = selection.minY + selection.height * fraction
            grid.move(to: CGPoint(x: x, y: selection.minY))
            grid.addLine(to: CGPoint(x: x, y: selection.maxY))
            grid.move(to: CGPoint(x: selection.minX, y: y))
            grid.addLine(to: CGPoint(x: selection.maxX, y: y))
        }
        guides.path = grid
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if cropping { addCursorRect(visibleRect.intersection(imageRect), cursor: .crosshair) }
        else if imageRect.width > bounds.width || imageRect.height > bounds.height {
            addCursorRect(visibleRect, cursor: .openHand)
        }
    }

    private func changeZoom(to mode: PhotoZoom, around anchor: CGPoint) {
        let original = presentedRect
        guard original.width > 0, original.height > 0 else { return }
        let local = CGPoint(x: (anchor.x - original.minX) / original.width,
                            y: (anchor.y - original.minY) / original.height)
        zoom = mode
        pan = .zero
        let updated = imageRect
        pan = CGPoint(x: anchor.x - (updated.minX + local.x * updated.width),
                      y: anchor.y - (updated.minY + local.y * updated.height))
        constrainPan()
        updateLayers(animateZoom: mode == .fit || mode == .actual)
        window?.invalidateCursorRects(for: self)
        onZoom?(mode)
    }

    override func magnify(with event: NSEvent) {
        guard dragStart == nil, fullSize.width > 0 else { return }
        let lowerLimit = min(fitScale, 0.1)
        let start = presentedRect.width * backing / fullSize.width
        let scale = min(max(8, fitScale), max(lowerLimit, start * (1 + event.magnification)))
        changeZoom(to: .scale(scale), around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        changeZoom(to: zoom == .fit ? .actual : .fit, around: convert(event.locationInWindow, from: nil))
    }

    private func interruptZoomForPan() {
        guard imageLayer.animation(forKey: "zoom") != nil, fullSize.width > 0 else { return }
        let rect = presentedRect
        guard rect.width > bounds.width || rect.height > bounds.height else { return }
        imageLayer.removeAnimation(forKey: "zoom")
        zoom = .scale(rect.width * backing / fullSize.width)
        pan = CGPoint(x: rect.midX - bounds.midX, y: rect.midY - bounds.midY)
        onZoom?(zoom)
    }

    override func scrollWheel(with event: NSEvent) {
        interruptZoomForPan()
        if imageRect.width <= bounds.width && imageRect.height <= bounds.height {
            super.scrollWheel(with: event)
            return
        }
        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        pan.x += event.scrollingDeltaX * multiplier
        pan.y += event.scrollingDeltaY * multiplier
        constrainPan()
        updateLayers()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if cropping {
            guard imageRect.contains(point) else { return }
            window?.makeFirstResponder(self)
            dragStart = point
        } else if event.clickCount == 2 {
            changeZoom(to: zoom == .fit ? .actual : .fit, around: point)
        } else {
            previousPoint = point
            if imageRect.width > bounds.width || imageRect.height > bounds.height { NSCursor.closedHand.set() }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let start = dragStart {
            let rect = imageRect.intersection(bounds)
            let end = CGPoint(x: min(rect.maxX, max(rect.minX, point.x)), y: min(rect.maxY, max(rect.minY, point.y)))
            selection = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                               width: abs(end.x - start.x), height: abs(end.y - start.y))
        } else if let previous = previousPoint {
            interruptZoomForPan()
            pan.x += point.x - previous.x
            pan.y += point.y - previous.y
            previousPoint = point
            constrainPan()
        }
        updateLayers()
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragStart = nil
            previousPoint = nil
            selection = nil
            updateLayers()
            window?.invalidateCursorRects(for: self)
        }
        if let selection, selection.width >= 4, selection.height >= 4 {
            let rect = imageRect
            onCrop?(CGRect(x: (selection.minX - rect.minX) / rect.width,
                           y: (selection.minY - rect.minY) / rect.height,
                           width: selection.width / rect.width, height: selection.height / rect.height))
        }
    }
}

struct PhotoEditor: View {
    @Binding var edit: PhotoEdit
    @Binding var isCropping: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Transform").font(.headline)
                    HStack(spacing: 8) {
                        geometryButton("Rotate Left", icon: "rotate.left", step: .rotateLeft)
                        geometryButton("Rotate Right", icon: "rotate.right", step: .rotateRight)
                        geometryButton("Flip Horizontally", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right", step: .flipHorizontal)
                        geometryButton("Flip Vertically", icon: "arrow.up.and.down.righttriangle.up.righttriangle.down", step: .flipVertical)
                    }
                    Toggle(isOn: $isCropping) { Label("Crop", systemImage: "crop") }
                        .toggleStyle(.button)
                    if isCropping {
                        CropInsetsEditor { rect in
                            edit.crop(to: rect)
                            isCropping = false
                        }
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 18) {
                    Text("Adjustments").font(.headline)
                    adjustment("Exposure", binding: $edit.exposure, range: -2...2, neutral: 0)
                    adjustment("Contrast", binding: $edit.contrast, range: 0.5...1.5, neutral: 1)
                    adjustment("Saturation", binding: $edit.saturation, range: 0...2, neutral: 1)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func geometryButton(_ title: String, icon: String, step: PhotoEdit.Geometry) -> some View {
        Button { edit.geometry.append(step); isCropping = false } label: {
            Image(systemName: icon).frame(width: 19, height: 20)
        }
        .accessibilityLabel(title)
        .help(title)
    }

    private func adjustment(_ name: String, binding: Binding<Double>, range: ClosedRange<Double>, neutral: Double) -> some View {
        VStack(spacing: 5) {
            HStack {
                Text(name)
                Spacer()
                Text(binding.wrappedValue - neutral, format: .number.precision(.fractionLength(2)).sign(strategy: .always(includingZero: false)))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Slider(value: binding, in: range, step: 0.01) { Text(name) }
                .labelsHidden().accessibilityLabel(name)
        }
    }
}

/// Numeric insets offer the same crop operation to keyboard and VoiceOver users.
private struct CropInsetsEditor: View {
    let apply: (CGRect) -> Void
    @State private var left = "0"
    @State private var right = "0"
    @State private var top = "0"
    @State private var bottom = "0"

    private var cropRect: CGRect? {
        guard let l = Int(left), let r = Int(right), let t = Int(top), let b = Int(bottom),
              [l, r, t, b].allSatisfy({ (0..<100).contains($0) }),
              l + r < 100, t + b < 100 else { return nil }
        return CGRect(x: Double(l) / 100, y: Double(t) / 100,
                      width: Double(100 - l - r) / 100, height: Double(100 - t - b) / 100)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Drag across the photo, or enter the percentage to trim from each edge.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                field("Left", $left)
                field("Right", $right)
            }
            HStack {
                field("Top", $top)
                field("Bottom", $bottom)
            }
            if cropRect == nil {
                Text("Use whole percentages that leave part of the photo visible.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Button("Apply Crop") {
                if let cropRect { apply(cropRect) }
            }.disabled(cropRect == nil || cropRect == CGRect(x: 0, y: 0, width: 1, height: 1))
        }
    }

    private func field(_ label: String, _ text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 4) {
                TextField(label, text: text).labelsHidden()
                    .accessibilityLabel(label + " crop inset in percent")
                Text("%").foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
    }
}
