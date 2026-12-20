import AppKit
import SwiftUI

enum ViewerBackground: String, CaseIterable {
    case system = "System"
    case black = "Black"
    case gray = "Gray"
    case white = "White"

    var color: NSColor {
        switch self {
        case .system: return .windowBackgroundColor
        case .black: return .black
        case .gray: return NSColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1)
        case .white: return .white
        }
    }
}

enum PhotoZoom: Equatable, Hashable {
    case fitOrActual, fit, actual, scale(CGFloat)

    var followsViewport: Bool { self == .fitOrActual || self == .fit }

    func usesFit(at fit: CGFloat) -> Bool {
        self == .fit || (self == .fitOrActual && fit < 1)
    }

    static func fitScale(image: CGSize, viewport: CGSize, backing: CGFloat) -> CGFloat {
        guard image.width > 0, image.height > 0 else { return 1 }
        return max(0, min(viewport.width / image.width, viewport.height / image.height)) * backing
    }

    static func limits(fit: CGFloat) -> ClosedRange<CGFloat> {
        min(fit, 0.1)...max(fit, 8)
    }

    func scale(fit: CGFloat) -> CGFloat {
        switch self {
        case .fitOrActual: return min(1, fit)
        case .fit: return fit
        case .actual: return 1
        case .scale(let value): return value
        }
    }

    func stepped(increasing: Bool, fit: CGFloat) -> PhotoZoom {
        let current = scale(fit: fit)
        let stops: [CGFloat] = [0.1, 0.125, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4, 6, 8, fit]
        let next = increasing ? stops.filter { $0 > current }.min() : stops.filter { $0 < current }.max()
        guard let next else { return self }
        if next == fit { return .fit }
        return next == 1 ? .actual : .scale(next)
    }
}

private struct PreviewRequest: Hashable {
    let url: URL
    let source: ImageSourceVersion?
    let visit: Int
    let editing: Bool
    let edit: PhotoEdit
    let viewportPixels: Int
    let retry: Int
    let zoom: PhotoZoom
    let adjusting: Bool
}

private struct DisplayPhoto {
    let request: PreviewRequest
    let image: CGImage
    let fullSize: CGSize
}

// One weak destination survives SwiftUI updates without sending every frame
// through the workspace, histogram, Recents or photo transition machinery.
@MainActor
private final class AnimationTarget {
    weak var view: ImageSurfaceView?
}

struct PhotoCanvas: View {
    let url: URL
    let source: ImageSourceVersion?
    let onRetry: () -> Void
    let edit: PhotoEdit
    @Binding var zoom: PhotoZoom
    let isCropping: Bool
    var backdrop: ViewerBackground = .system
    var isZooming = false
    var onFitScale: ((URL, CGFloat?) -> Void)?
    var onTopOverflow: ((Bool) -> Void)?
    var isAdjusting = false
    var cropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    var cropAspect: CGFloat? = nil
    var cropPresetRevision = 0
    var onCropEnded: (() -> Void)?
    var onPreview: ((URL, CGImage) -> Void)?
    let onCrop: (CGRect) -> Void
    var photoMenu: ((URL) -> NSMenu?)? = nil
    var photoDrag: ((URL) -> NSPasteboardWriting?)? = nil
    let playback: ImagePlaybackController
    var playbackAccess: () -> [any Sendable] = { [] }
    var visit = 0
    var isEditing = false
    var poster: CGImage?
    var posterLimit: CGSize?

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityPlayAnimatedImages) private var playAnimatedImages
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animationTarget = AnimationTarget()
    @State private var photo: DisplayPhoto?
    @State private var loadError: (url: URL, visit: Int, message: String)?
    @State private var retry = 0
    private var autoplay: Bool { playAnimatedImages && !reduceMotion }

    // Keep a single unrotated preview for the whole drag. The canvas applies
    // the angle directly, without scheduling an image decode per slider tick.
    private var renderEdit: PhotoEdit {
        guard isCropping else { return edit }
        var base = edit
        base.straightenAngle = 0
        return base
    }

    var body: some View {
        GeometryReader { geometry in
            let backing = max(displayScale, 1)
            let longestSide = max(geometry.size.width, geometry.size.height) * backing
            let pixels = ImagePipeline.fitPixelBudget(longestSide)
            let request = PreviewRequest(url: url, source: source, visit: visit, editing: isEditing, edit: renderEdit,
                                         viewportPixels: pixels, retry: retry,
                                         zoom: isCropping ? .fit : zoom, adjusting: isAdjusting)
            let current = photo?.request.url == url && photo?.request.visit == visit
            let fitScale = photo.flatMap { photo -> CGFloat? in
                guard current, geometry.size.width > 0, geometry.size.height > 0 else { return nil }
                return PhotoZoom.fitScale(image: photo.fullSize, viewport: geometry.size, backing: backing)
            }
            ZStack {
                if let photo {
                    // Leave the last frame mounted until its replacement is ready.
                    // Never apply gestures or edits to a pending photo's placeholder.
                    let matches = photo.request.edit.geometry == request.edit.geometry
                    let ready = !isCropping || matches
                    ImageSurface(photo: photo, current: current, zoom: $zoom, isZooming: isZooming,
                                 onTopOverflow: current ? onTopOverflow : nil,
                                 animationTarget: animationTarget,
                                 playback: current && !isEditing && edit == PhotoEdit() && photo.request.edit == edit
                                    ? playback : nil,
                                 cropping: isCropping && ready, cropRect: cropRect, cropAspect: cropAspect,
                                 cropPresetRevision: cropPresetRevision,
                                 angle: matches ? (isCropping ? edit.straightenAngle : 0) : nil,
                                 onCropEnded: onCropEnded, onCrop: onCrop,
                                 photoMenu: !isCropping && photo.request.edit == edit ? photoMenu : nil,
                                 photoDrag: !isCropping && photo.request.edit == edit ? photoDrag : nil)
                        .accessibilityLabel(photo.request.url.lastPathComponent)
                        .modifier(PhotoScrollEdge(size: geometry.size))
                        .allowsHitTesting(current && ready)
                        .accessibilityHidden(!current)
                }
                if let loadError, loadError.url == url, loadError.visit == visit {
                    ContentUnavailableView {
                        Label("Photo Unavailable", systemImage: "photo.badge.exclamationmark")
                    } description: {
                        Text(loadError.message)
                    } actions: {
                        Button("Try Again") {
                            // An open draft must stay tied to its original file.
                            if isEditing { retry += 1 } else { onRetry() }
                        }
                    }
                    .background(Color(nsColor: .windowBackgroundColor))
                } else if !current {
                    MediaLoadingView(poster: poster, background: Color(nsColor: backdrop.color),
                                     label: "Opening photo", posterLimit: posterLimit)
                        .id(url).id(visit)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Keep the transparent title bar on the system surface so the
            // filename stays legible on white in Dark Mode and black in Light Mode.
            .background(Color(nsColor: backdrop.color), ignoresSafeAreaEdges: [])
            .onChange(of: autoplay) { _, enabled in
                if !enabled { playback.pause() }
            }
            .onDisappear { playback.stop() }
            .onChange(of: current ? photo?.request : nil) {
                if current, let photo { onPreview?(url, photo.image) }
            }
            .onChange(of: fitScale, initial: true) { _, value in onFitScale?(url, value) }
            .task(id: request) {
                await load(request)
            }
        }
    }

    @MainActor
    private func load(_ request: PreviewRequest) async {
        let interval = FocalInterval("Viewer request")
        defer { interval.end() }
        guard !Task.isCancelled else { return }
        if let active = playback.url, active != request.url || request.editing || photo?.request.visit != request.visit {
            playback.stop()
        }
        loadError = nil
        do {
            guard let source = request.source else { throw ImagePipeline.Failure.unreadable }
            // Give a live pinch priority over decoding at each intermediate scale.
            if case .scale = request.zoom, photo?.request.url == request.url,
               photo?.request.visit == request.visit, photo?.request.edit == request.edit,
               photo?.request.adjusting == request.adjusting {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            let size: CGSize
            if let photo, photo.request.url == request.url, photo.request.visit == request.visit,
               photo.request.edit.geometry == request.edit.geometry {
                size = photo.fullSize
            } else {
                size = try await ImagePipeline.shared.dimensions(url: request.url, edit: request.edit, source: source)
            }
            let length = max(size.width, size.height)
            let desired: CGFloat
            switch request.zoom {
            case .fitOrActual, .fit: desired = CGFloat(request.viewportPixels)
            case .actual: desired = length
            case let .scale(scale): desired = length * min(scale, 1)
            }
            // While scrubbing, avoid repeated full-resolution renders at 1:1.
            // Ending a drag requests the sharp version at the current zoom.
            let budget = request.adjusting ? min(1536, desired) : desired
            let pixels = max(1, Int(ceil(min(length, budget))))
            try Task.checkCancellation()
            if playback.url == request.url, playback.isAnimated,
               request.edit == PhotoEdit(), photo?.request.edit == request.edit {
                // Resizing and zooming should sharpen the displayed frame, even
                // when paused. Loading another poster would snap back to frame 0.
                playback.updatePixels(pixels)
                return
            }
            let (image, animated) = try await ImagePipeline.shared.displayPreview(
                url: request.url, edit: request.edit, pixels: pixels, source: source, adjusting: request.adjusting)
            try Task.checkCancellation()
            photo = DisplayPhoto(request: request, image: image, fullSize: size)
            if !request.editing, animated || ImageFile.mayAnimate(request.url) {
                if playback.url == request.url {
                    playback.updatePixels(pixels)
                } else {
                    playback.load(url: request.url, pixels: pixels, autoplay: autoplay && request.edit == PhotoEdit(),
                                  access: playbackAccess(), expectedSource: source) { [weak animationTarget] url, _, frame in
                        animationTarget?.view?.presentFrame(frame, for: url)
                    }
                }
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled {
                playback.stop()
                photo = nil
                loadError = (request.url, request.visit, error.localizedDescription)
            }
        }
    }
}

/// Show the grid's already-decoded thumbnail until a sharper frame arrives.
/// During fast arrow navigation keep the previous frame only for the brief
/// delay before the progress indicator appears.
struct MediaLoadingView: View {
    let poster: CGImage?
    let background: Color
    let label: String
    var posterLimit: CGSize?
    @State private var delayed = false

    var body: some View {
        ZStack {
            if delayed || poster != nil { background }
            if let poster {
                Image(decorative: poster, scale: 1).resizable().scaledToFit()
                    .frame(maxWidth: posterLimit?.width, maxHeight: posterLimit?.height)
            }
            if delayed {
                ProgressView().controlSize(.small).accessibilityLabel(label)
                    .padding(10).background(.regularMaterial, in: Circle())
            }
        }
        .allowsHitTesting(false)
        .task {
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { delayed = true }
        }
    }
}

// The surface handles zoom and pan. Keep its viewport below the toolbar and let
// the native scroll edge sample only the part of the photo that extends above it.
private struct PhotoScrollEdge: ViewModifier {
    let size: CGSize

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            ScrollView(.vertical) {
                content.frame(width: size.width, height: size.height)
            }
            .scrollDisabled(true)
            .scrollIndicators(.hidden)
            .scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            content
        }
    }
}

private struct ImageSurface: NSViewRepresentable {
    let photo: DisplayPhoto
    let current: Bool
    @Binding var zoom: PhotoZoom
    let isZooming: Bool
    let onTopOverflow: ((Bool) -> Void)?
    let animationTarget: AnimationTarget
    let playback: ImagePlaybackController?
    let cropping: Bool
    let cropRect: CGRect
    let cropAspect: CGFloat?
    let cropPresetRevision: Int
    let angle: Double?
    let onCropEnded: (() -> Void)?
    let onCrop: (CGRect) -> Void
    let photoMenu: ((URL) -> NSMenu?)?
    let photoDrag: ((URL) -> NSPasteboardWriting?)?

    func makeNSView(context: Context) -> ImageSurfaceView { ImageSurfaceView() }

    func updateNSView(_ view: ImageSurfaceView, context: Context) {
        animationTarget.view = view
        view.playback = playback
        view.onTopOverflow = onTopOverflow
        view.onZoom = current ? { zoom = $0 } : nil
        view.onCrop = current ? onCrop : nil
        view.onCropEnded = current ? onCropEnded : nil
        view.photoMenu = current ? photoMenu : nil
        view.photoDrag = current ? photoDrag : nil
        view.update(photo: photo, current: current, zoom: cropping ? .fit : zoom,
                    cropping: cropping, cropRect: cropRect, cropAspect: cropAspect,
                    cropPresetRevision: cropPresetRevision, angle: angle,
                    reduceMotion: isZooming || context.environment.accessibilityReduceMotion)
    }
}

final class ImageSurfaceView: NSView, NSDraggingSource {
    fileprivate weak var playback: ImagePlaybackController?
    var onZoom: ((PhotoZoom) -> Void)?
    fileprivate var onTopOverflow: ((Bool) -> Void)?
    private var overflowsTop: Bool?
    var onCrop: ((CGRect) -> Void)?
    var onCropEnded: (() -> Void)?
    var photoMenu: ((URL) -> NSMenu?)?
    var photoDrag: ((URL) -> NSPasteboardWriting?)?
    private var rendered: CGImage?
    private let imageLayer = CALayer()
    private let angleLayer = CALayer()
    private var angle = 0.0
    private let shade = CAShapeLayer()
    private let guides = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let handles = CAShapeLayer()
    private var requestedURL: URL?
    private var reduceMotion = false
    private var imageURL: URL?
    private var fullSize = CGSize.zero
    private var zoom = PhotoZoom.fit
    private var pan = CGPoint.zero
    private var cropping = false
    private var cropRect: CGRect = .zero
    private var cropAspect: CGFloat?
    private var cropPresetRevision = 0
    private var cropDrag: (start: CGPoint, selection: CropSelection)?
    private var selection: CropSelection { CropSelection(image: imageRect, normalized: cropRect, aspect: cropAspect) }
    private var previousPoint: CGPoint?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { cropping }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        if #available(macOS 26, *) {
            // The enclosing scroll view clips the image at the window edges.
            clipsToBounds = false
            layer?.masksToBounds = false
        } else {
            layer?.masksToBounds = true
        }
        layer?.addSublayer(imageLayer)
        shade.fillRule = .evenOdd
        shade.fillColor = NSColor.black.withAlphaComponent(0.5).cgColor
        layer?.addSublayer(shade)
        for overlay in [guides, outline, handles] {
            overlay.strokeColor = NSColor.white.cgColor
            overlay.fillColor = nil
            overlay.shadowOpacity = 0.7
            overlay.shadowOffset = .zero
            overlay.shadowRadius = 1.25
            layer?.addSublayer(overlay)
        }
        guides.opacity = 0.65
        guides.lineWidth = 0.75
        handles.lineWidth = 3
        handles.lineCap = .round
        handles.lineJoin = .round
    }

    required init?(coder: NSCoder) { nil }

    var transitionPhoto: (url: URL, image: CGImage, rect: CGRect)? {
        guard let imageURL, imageURL == requestedURL, let rendered else { return nil }
        return (imageURL, rendered, presentedRect)
    }

    fileprivate func presentFrame(_ frame: CGImage, for url: URL) {
        guard playback?.url == url, requestedURL == url, imageURL == url, !cropping else { return }
        updateLayers(image: frame)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(point), let photo = transitionPhoto, photo.rect.contains(point) else { return nil }
        return photoMenu?(photo.url)
    }

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(accessibilityPerformShowMenu) { return photoMenu != nil && transitionPhoto != nil }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let photo = transitionPhoto, let menu = photoMenu?(photo.url) else { return false }
        let area = visibleRect.intersection(photo.rect)
        guard !area.isEmpty else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: area.midX, y: area.midY), in: self)
        return true
    }

    fileprivate func update(photo: DisplayPhoto, current: Bool, zoom: PhotoZoom,
                            cropping: Bool, cropRect: CGRect, cropAspect: CGFloat?,
                            cropPresetRevision: Int, angle: Double?,
                            reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        guard current else {
            requestedURL = nil
            cropDrag = nil
            previousPoint = nil
            imageLayer.removeAnimation(forKey: "zoom")
            stopCropAnimation()
            return
        }
        let url = photo.request.url
        let switching = requestedURL != url
        requestedURL = url
        let resizing = fullSize != photo.fullSize
        let zoomChanged = self.zoom != zoom
        // Only explicit presets animate. History, numeric edits and drags must
        // take effect immediately, even when a previous preset is in flight.
        let canAnimateCrop = cropping && self.cropping && !switching && !resizing && !reduceMotion
            && angle == self.angle && cropDrag == nil
        let animateCrop = canAnimateCrop && cropRect != self.cropRect && cropPresetRevision != self.cropPresetRevision
        if self.cropping && !animateCrop && (!canAnimateCrop || cropRect != self.cropRect || cropAspect != self.cropAspect) {
            stopCropAnimation()
        }
        self.cropPresetRevision = cropPresetRevision
        if switching || resizing { pan = .zero }
        if switching || resizing || cropping != self.cropping || cropAspect != self.cropAspect {
            cropDrag = nil
            previousPoint = nil
        }
        let cursorChanged = switching || resizing || zoomChanged || cropping != self.cropping || cropRect != self.cropRect
        if cropDrag == nil { self.cropRect = cropRect }
        self.cropAspect = cropAspect
        if reduceMotion || cropping || resizing || switching {
            imageLayer.removeAnimation(forKey: "zoom")
        }
        imageURL = url
        fullSize = photo.fullSize
        // Keep the live correction visible until the new render replaces it.
        if let angle { self.angle = angle }
        self.cropping = cropping
        if zoomChanged {
            self.zoom = zoom
            if zoom.followsViewport { pan = .zero }
        }
        constrainPan()
        let frame = playback?.url == url ? playback?.frame : nil
        updateLayers(image: frame ?? photo.image, animateZoom: zoomChanged && !switching && !resizing,
                     animateCrop: animateCrop)
        if cursorChanged && cropDrag == nil { window?.invalidateCursorRects(for: self) }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(photo.request.url.lastPathComponent)
        let help = "Pinch to zoom. Scroll or drag to pan a zoomed photo."
        setAccessibilityHelp(cropping ? "Drag to select a crop. Move it from inside or resize it from an edge or corner."
                             : photoDrag == nil ? help : help + " Drag a fitted photo to another app to copy it.")
    }

    private var backing: CGFloat { max(1, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1) }

    private var fitScale: CGFloat {
        let padding: CGFloat = cropping ? 24 : 0
        let viewport = CGSize(width: bounds.width - padding, height: bounds.height - padding)
        return PhotoZoom.fitScale(image: fullSize, viewport: viewport, backing: backing)
    }

    private var imageRect: CGRect {
        let scale = zoom.scale(fit: fitScale) / backing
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
        if cropping && newSize != frame.size { stopCropAnimation() }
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
    private func updateLayers(image: CGImage? = nil, animateZoom: Bool = false, animateCrop: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let replaceImage = image != nil && image !== rendered
        if let image { rendered = image }
        let target = imageRect
        let overflow = target.minY < -0.5
        if #available(macOS 26, *), let onTopOverflow, overflow != overflowsTop {
            overflowsTop = overflow
            // Layout and zoom updates can run inside updateNSView.
            DispatchQueue.main.async { onTopOverflow(overflow) }
        }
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
                animation.duration = FocalMotion.zoom.rawValue
                animation.timingFunction = FocalMotion.timing
                imageLayer.add(animation, forKey: "zoom")
            }
        }
        if angle != 0 && !target.isEmpty {
            let trimmed = PhotoEdit.straightenedSize(fullSize, degrees: angle)
            if angleLayer.superlayer == nil {
                imageLayer.contents = nil
                imageLayer.masksToBounds = true
                imageLayer.addSublayer(angleLayer)
            }
            if replaceImage || angleLayer.contents == nil { angleLayer.contents = rendered }
            angleLayer.bounds = imageLayer.bounds
            angleLayer.position = CGPoint(x: target.width / 2, y: target.height / 2)
            angleLayer.setAffineTransform(CGAffineTransform(scaleX: fullSize.width / trimmed.width,
                                                           y: fullSize.height / trimmed.height)
                .rotated(by: angle * .pi / 180))
        } else {
            if angleLayer.superlayer != nil {
                angleLayer.removeFromSuperlayer()
                angleLayer.contents = nil
                imageLayer.masksToBounds = false
            }
            if replaceImage || imageLayer.contents == nil { imageLayer.contents = rendered }
        }
        guard cropping, !target.isEmpty, !cropRect.isEmpty else {
            shade.path = nil
            guides.path = nil
            outline.path = nil
            handles.path = nil
            return
        }
        let box = selection.frame
        shade.frame = bounds
        for overlay in [guides, outline, handles] {
            overlay.frame = bounds
            overlay.contentsScale = backing
        }
        let mask = CGMutablePath()
        mask.addRect(target)
        mask.addRect(box)
        let grid = CGMutablePath()
        // Add a level center line and finer guides while correcting a horizon.
        let divisions = angle == 0 ? 3 : 6
        for step in 1..<divisions {
            let fraction = CGFloat(step) / CGFloat(divisions)
            let x = box.minX + box.width * fraction
            let y = box.minY + box.height * fraction
            grid.move(to: CGPoint(x: x, y: box.minY))
            grid.addLine(to: CGPoint(x: x, y: box.maxY))
            grid.move(to: CGPoint(x: box.minX, y: y))
            grid.addLine(to: CGPoint(x: box.maxX, y: y))
        }
        let marks = CGMutablePath()
        let length = min(16, box.width / 5, box.height / 5)
        for handle in selection.handles {
            let x = handle.hitBox.midX
            let y = handle.hitBox.midY
            if handle.x == 0 {
                marks.move(to: CGPoint(x: x - length / 2, y: y))
                marks.addLine(to: CGPoint(x: x + length / 2, y: y))
            } else if handle.y == 0 {
                marks.move(to: CGPoint(x: x, y: y - length / 2))
                marks.addLine(to: CGPoint(x: x, y: y + length / 2))
            } else {
                marks.move(to: CGPoint(x: x - handle.x * length, y: y))
                marks.addLine(to: CGPoint(x: x, y: y))
                marks.addLine(to: CGPoint(x: x, y: y - handle.y * length))
            }
        }
        // The four paths have matching topology across presets. Retarget each
        // from its presentation path without touching the photo or crop draft.
        func show(_ path: CGPath, on layer: CAShapeLayer) {
            if animateCrop, let from = layer.presentation()?.path ?? layer.path {
                let animation = CABasicAnimation(keyPath: "path")
                animation.fromValue = from
                animation.toValue = path
                animation.duration = FocalMotion.zoom.rawValue
                animation.timingFunction = FocalMotion.timing
                layer.add(animation, forKey: "crop")
            }
            layer.path = path
        }
        show(mask, on: shade)
        show(CGPath(rect: box, transform: nil), on: outline)
        show(grid, on: guides)
        show(marks, on: handles)
    }

    private func stopCropAnimation() {
        for overlay in [shade, outline, guides, handles] {
            overlay.removeAnimation(forKey: "crop")
        }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if cropping {
            addCursorRect(imageRect, cursor: .crosshair)
            if selection.movable { addCursorRect(selection.frame, cursor: .openHand) }
            for handle in selection.handles { addCursorRect(handle.hitBox, cursor: handle.cursor) }
        } else if imageRect.width > bounds.width || imageRect.height > bounds.height {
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
        guard !cropping, fullSize.width > 0 else { return }
        let limits = PhotoZoom.limits(fit: fitScale)
        let start = presentedRect.width * backing / fullSize.width
        let scale = min(limits.upperBound, max(limits.lowerBound, start * (1 + event.magnification)))
        changeZoom(to: .scale(scale), around: convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        guard !cropping else { return }
        changeZoom(to: zoom.usesFit(at: fitScale) ? .actual : .fit, around: convert(event.locationInWindow, from: nil))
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
        guard !cropping else { return }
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
            stopCropAnimation()
            let handle = selection.handles.first { $0.hitBox.contains(point) }
            guard imageRect.contains(point) || handle != nil else { return }
            window?.makeFirstResponder(self)
            cropDrag = (point, selection)
            if let handle { handle.cursor.set() }
            else if selection.movable && selection.frame.contains(point) { NSCursor.closedHand.set() }
        } else if event.clickCount == 2 {
            changeZoom(to: zoom.usesFit(at: fitScale) ? .actual : .fit, around: point)
        } else {
            previousPoint = point
            if canPan { NSCursor.closedHand.set() }
        }
    }

    // A fractional pixel at Fit can come from aspect-ratio rounding.
    private var canPan: Bool {
        imageRect.width > bounds.width + 0.5 || imageRect.height > bounds.height + 0.5
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func dragItem(from start: CGPoint, to point: CGPoint) -> NSDraggingItem? {
        guard !cropping, !canPan, hypot(point.x - start.x, point.y - start.y) >= 4,
              let photo = transitionPhoto, photo.rect.contains(start), let writer = photoDrag?(photo.url) else { return nil }
        // Keep the spot the user grabbed under the pointer as the preview shrinks.
        let scale = min(1, 144 / max(photo.rect.width, photo.rect.height))
        let frame = CGRect(x: point.x - (start.x - photo.rect.minX) * scale,
                           y: point.y - (start.y - photo.rect.minY) * scale,
                           width: photo.rect.width * scale, height: photo.rect.height * scale)
        let item = NSDraggingItem(pasteboardWriter: writer)
        item.setDraggingFrame(frame, contents: NSImage(cgImage: photo.image, size: frame.size))
        return item
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let drag = cropDrag {
            guard let next = drag.selection.dragged(from: drag.start, to: point), next != cropRect else { return }
            cropRect = next
            onCrop?(next)
        } else if let previous = previousPoint {
            interruptZoomForPan()
            if !canPan {
                if let item = dragItem(from: previous, to: point) {
                    previousPoint = nil
                    beginDraggingSession(with: [item], event: event, source: self)
                }
                return
            }
            pan.x += point.x - previous.x
            pan.y += point.y - previous.y
            previousPoint = point
            constrainPan()
        }
        updateLayers()
    }

    override func mouseUp(with event: NSEvent) {
        if cropDrag != nil {
            cropDrag = nil
            onCropEnded?()
        }
        previousPoint = nil
        window?.invalidateCursorRects(for: self)
    }
}
