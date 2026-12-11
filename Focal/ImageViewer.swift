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
    let onCrop: (CGRect) -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var photo: DisplayPhoto?
    @State private var loadError: (url: URL, message: String)?
    @State private var retry = 0

    var body: some View {
        GeometryReader { geometry in
            let backing = max(displayScale, 1)
            let longestSide = max(geometry.size.width, geometry.size.height) * backing
            let pixels = ImagePipeline.fitPixelBudget(longestSide)
            let request = PreviewRequest(url: url, edit: edit, viewportPixels: pixels, retry: retry, zoom: zoom)
            ZStack {
                if let photo, photo.request.url == url {
                    ImageSurface(photo: photo, zoom: $zoom, cropping: isCropping && photo.request.edit == edit,
                                 onCrop: onCrop)
                        .accessibilityLabel(url.lastPathComponent)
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
                    ProgressView().controlSize(.small).accessibilityLabel("Opening photo")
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
        if photo?.request.url != request.url { photo = nil }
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
            photo = DisplayPhoto(request: request, image: image, fullSize: size)
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { loadError = (request.url, error.localizedDescription) }
        }
    }
}

private struct ImageSurface: NSViewRepresentable {
    let photo: DisplayPhoto
    @Binding var zoom: PhotoZoom
    let cropping: Bool
    let onCrop: (CGRect) -> Void

    func makeNSView(context: Context) -> ImageSurfaceView { ImageSurfaceView() }

    func updateNSView(_ view: ImageSurfaceView, context: Context) {
        view.onZoom = { zoom = $0 }
        view.onCrop = onCrop
        view.update(photo: photo, zoom: zoom, cropping: cropping)
    }
}

private final class ImageSurfaceView: NSView {
    var onZoom: ((PhotoZoom) -> Void)?
    var onCrop: ((CGRect) -> Void)?
    private var rendered: CGImage?
    private var displayed: NSImage?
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

    func update(photo: DisplayPhoto, zoom: PhotoZoom, cropping: Bool) {
        if imageURL != photo.request.url || fullSize != photo.fullSize {
            pan = .zero
            selection = nil
        }
        if cropping != self.cropping {
            selection = nil
            window?.invalidateCursorRects(for: self)
        }
        imageURL = photo.request.url
        fullSize = photo.fullSize
        if rendered !== photo.image {
            rendered = photo.image
            displayed = NSImage(cgImage: photo.image, size: CGSize(width: photo.image.width, height: photo.image.height))
        }
        self.cropping = cropping
        if self.zoom != zoom {
            self.zoom = zoom
            window?.invalidateCursorRects(for: self)
            if zoom == .fit { pan = .zero }
        }
        constrainPan()
        needsDisplay = true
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
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let displayed else { return }
        NSGraphicsContext.current?.imageInterpolation = .high
        displayed.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        if cropping, let selection {
            let shade = NSBezierPath(rect: imageRect.intersection(bounds))
            shade.append(NSBezierPath(rect: selection))
            shade.windingRule = .evenOdd
            NSColor.black.withAlphaComponent(0.5).setFill()
            shade.fill()
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: selection)
            border.lineWidth = 1.5
            border.stroke()
            let grid = NSBezierPath()
            for fraction in [CGFloat(1.0 / 3), CGFloat(2.0 / 3)] {
                let x = selection.minX + selection.width * fraction
                let y = selection.minY + selection.height * fraction
                grid.move(to: CGPoint(x: x, y: selection.minY))
                grid.line(to: CGPoint(x: x, y: selection.maxY))
                grid.move(to: CGPoint(x: selection.minX, y: y))
                grid.line(to: CGPoint(x: selection.maxX, y: y))
            }
            NSColor.white.withAlphaComponent(0.5).setStroke()
            grid.lineWidth = 0.5
            grid.stroke()
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if cropping { addCursorRect(visibleRect.intersection(imageRect), cursor: .crosshair) }
        else if imageRect.width > bounds.width || imageRect.height > bounds.height {
            addCursorRect(visibleRect, cursor: .openHand)
        }
    }

    private func changeZoom(to mode: PhotoZoom, around anchor: CGPoint) {
        let original = imageRect
        guard original.width > 0, original.height > 0 else { return }
        let local = CGPoint(x: (anchor.x - original.minX) / original.width,
                            y: (anchor.y - original.minY) / original.height)
        zoom = mode
        pan = .zero
        let updated = imageRect
        pan = CGPoint(x: anchor.x - (updated.minX + local.x * updated.width),
                      y: anchor.y - (updated.minY + local.y * updated.height))
        constrainPan()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        onZoom?(mode)
    }

    override func magnify(with event: NSEvent) {
        guard dragStart == nil else { return }
        let lowerLimit = min(fitScale, 0.1)
        let scale = min(max(8, fitScale), max(lowerLimit, currentScale * (1 + event.magnification)))
        changeZoom(to: .scale(scale), around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        changeZoom(to: zoom == .fit ? .actual : .fit, around: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        if imageRect.width <= bounds.width && imageRect.height <= bounds.height {
            super.scrollWheel(with: event)
            return
        }
        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        pan.x += event.scrollingDeltaX * multiplier
        pan.y += event.scrollingDeltaY * multiplier
        constrainPan()
        needsDisplay = true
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
            pan.x += point.x - previous.x
            pan.y += point.y - previous.y
            previousPoint = point
            constrainPan()
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragStart = nil
            previousPoint = nil
            selection = nil
            needsDisplay = true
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
