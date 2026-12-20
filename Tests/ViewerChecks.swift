import AppKit
import SwiftUI

@MainActor private final class ViewerState: ObservableObject {
    @Published var url: URL
    @Published var zoom: PhotoZoom = .fitOrActual
    @Published var cropping = false
    @Published var adjusting = false
    @Published var zooming = false
    @Published var backdrop = ViewerBackground.system
    let playback = ImagePlaybackController()
    @Published var visit = 0
    @Published var playingOriginal = false
    var autoplay = false
    var previewCount = 0
    var fitScale: CGFloat?
    var photoUnderToolbar = false
    @Published var edit = PhotoEdit()
    @Published var cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @Published var aspect: CGFloat?
    @Published var cropPresetRevision = 0
    var cropGestures = 0
    init(_ url: URL) { self.url = url }
}

private struct ViewerHarness: View {
    @ObservedObject var state: ViewerState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityPlayAnimatedImages) private var playAnimatedImages

    var body: some View {
        PhotoCanvas(url: state.url, source: ImageSourceVersion(state.url), onRetry: { state.visit += 1 },
                    edit: state.playingOriginal ? PhotoEdit() : state.edit,
                    zoom: $state.zoom, isCropping: state.cropping,
                    backdrop: state.backdrop, isZooming: state.zooming, onFitScale: { _, scale in state.fitScale = scale },
                    onTopOverflow: { state.photoUnderToolbar = $0 },
                    isAdjusting: state.adjusting,
                    cropRect: state.cropRect, cropAspect: state.aspect,
                    cropPresetRevision: state.cropPresetRevision,
                    onCropEnded: { state.cropGestures += 1 }, onPreview: { _, _ in state.previewCount += 1 },
                    onCrop: { state.cropRect = $0 },
                    photoMenu: { NSMenu(title: $0.lastPathComponent) },
                    photoDrag: { $0.lastPathComponent as NSString },
                    playback: state.playback, visit: state.visit)
            .modifier(AnimationControls(player: state.playback, url: state.url,
                                        hasEditedStill: state.edit != PhotoEdit(), playingOriginal: state.playingOriginal,
                                        toggle: state.playback.togglePlayback, showStill: {}))
            .onAppear { state.autoplay = playAnimatedImages && !reduceMotion }
    }
}

@main @MainActor private enum ViewerChecks {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Focal-viewer-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let wide = try fixture(in: folder, width: 3600, height: 2400)
        let tall = try fixture(in: folder, width: 240, height: 360)
        let square = try fixture(in: folder, width: 300, height: 300)
        let unreadable = folder.appendingPathComponent("unreadable.png")
        try Data("Invalid image".utf8).write(to: unreadable)

        let state = ViewerState(wide)
        let hosting = NSHostingView(rootView: ViewerHarness(state: state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 360),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = hosting
        window.orderBack(nil)
        eventually("The first preview never appeared") { surface(in: hosting)?.transitionPhoto?.url == wide }
        guard let view = surface(in: hosting), let original = view.transitionPhoto,
              let imageLayer = view.layer?.sublayers?.first(where: { $0.contents != nil })
        else { fatalError("The viewer has no image layer") }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        precondition(original.rect == CGRect(x: 0, y: 20, width: 480, height: 320))
        func menu(_ x: CGFloat, _ y: CGFloat) -> NSMenu? {
            let point = view.convert(CGPoint(x: x, y: y), to: nil)
            let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: 1, pressure: 1)!
            return view.menu(for: event)
        }
        precondition(menu(240, 180)?.title == wide.lastPathComponent)
        let showMenu = #selector(NSView.accessibilityPerformShowMenu)
        precondition(view.isAccessibilitySelectorAllowed(showMenu))
        precondition(menu(240, 10) == nil, "Letterboxing is not part of the photo")
        let center = CGPoint(x: 240, y: 180)
        let pointer = CGPoint(x: 300, y: 220)
        let item = view.dragItem(from: center, to: pointer)
        precondition(item?.item as? String == wide.lastPathComponent)
        precondition(item?.draggingFrame.midX == pointer.x && item?.draggingFrame.midY == pointer.y)
        precondition(view.dragItem(from: CGPoint(x: 240, y: 10), to: pointer) == nil)
        precondition(view.dragItem(from: center, to: CGPoint(x: 242, y: 180)) == nil)
        precondition(view.layer?.animation(forKey: "transition") == nil, "Initial load should not crossfade")
        eventually("Toolbar and canvas disagree about fit") {
            state.fitScale == 480 * window.backingScaleFactor / 3600
        }
        precondition(PhotoZoom.fit.stepped(increasing: true, fit: 0.025) == .scale(0.1))
        precondition(PhotoZoom.fit.stepped(increasing: false, fit: 0.025) == .fit)
        precondition(PhotoZoom.fit.stepped(increasing: true, fit: 12) == .fit)
        precondition(PhotoZoom.scale(0.9).stepped(increasing: true, fit: 0.4) == .actual)
        state.zooming = true
        state.zoom = .scale(0.75)
        hosting.layoutSubtreeIfNeeded()
        precondition(imageLayer.animation(forKey: "zoom") == nil, "Dragging zoom should track the slider directly")
        precondition(abs(view.transitionPhoto!.rect.width * window.backingScaleFactor - 2700) < 0.01)
        state.zooming = false

        state.zoom = .actual
        hosting.layoutSubtreeIfNeeded()
        precondition((imageLayer.animation(forKey: "zoom") != nil) == !reduceMotion,
                     "Discrete zoom should honor Reduce Motion")
        eventually("Actual size did not settle at one image pixel per display pixel") {
            guard let photo = view.transitionPhoto else { return false }
            return photo.image.width == 3600 && abs(photo.rect.width * window.backingScaleFactor - 3600) < 0.01
                && imageLayer.animation(forKey: "zoom") == nil
        }
        precondition(view.dragItem(from: center, to: pointer) == nil, "Zoomed photos should pan")
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint, clicks: Int = 1) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                               timestamp: 0, windowNumber: window.windowNumber, context: nil,
                               eventNumber: 0, clickCount: clicks, pressure: 1)!
        }
        let before = view.transitionPhoto!.rect
        view.mouseDown(with: mouse(.leftMouseDown, center))
        view.mouseDragged(with: mouse(.leftMouseDragged, pointer))
        view.mouseUp(with: mouse(.leftMouseUp, pointer))
        precondition(view.transitionPhoto!.rect.origin != before.origin)
        state.adjusting = true
        state.edit.shadows = 0.3
        eventually("A slider drag kept rendering at full resolution") {
            view.transitionPhoto?.image.width == 1536
        }
        let frame = view.transitionPhoto!.rect
        let preview = view.transitionPhoto!.image
        for background in ViewerBackground.allCases {
            state.backdrop = background
            hosting.layoutSubtreeIfNeeded()
            precondition(view.transitionPhoto?.image === preview && view.transitionPhoto?.rect == frame && state.zoom == .actual,
                         "Changing the canvas color must not re-render or reposition a photo")
        }
        for step in 1...12 {
            state.edit.exposure = Double(step) / 24
            hosting.layoutSubtreeIfNeeded()
        }
        state.adjusting = false
        eventually("The full-size preview did not return at the end of the drag") {
            view.transitionPhoto?.image.width == 3600
        }
        precondition(view.transitionPhoto?.rect == frame, "Slider preview changed the zoom")
        state.edit = PhotoEdit()
        state.zoom = .fit
        eventually("Zoom to fit did not settle") { view.transitionPhoto?.rect == original.rect }
        checkCropping(state, view: view, window: window)
        eventually("Exiting crop did not restore the viewer") { view.transitionPhoto?.rect == original.rect }

        // Flush the URL change before the async decode can complete. Preserve the
        // old frame visually, but never hand it to the grid as the new selection.
        state.url = tall
        hosting.layoutSubtreeIfNeeded()
        precondition(surface(in: hosting) === view && view.transitionPhoto == nil && imageLayer.contents != nil)
        precondition(menu(240, 180) == nil, "A stale preview must not offer photo actions")
        precondition(view.dragItem(from: center, to: pointer) == nil)
        precondition(!view.isAccessibilitySelectorAllowed(showMenu))
        eventually("The portrait did not replace the landscape") { view.transitionPhoto?.url == tall }
        precondition(menu(240, 180)?.title == tall.lastPathComponent)
        precondition(menu(30, 180) == nil)
        eventually("The toolbar did not follow the portrait's fit scale") {
            state.fitScale == window.backingScaleFactor
        }
        precondition(view.transitionPhoto?.rect == CGRect(x: 120, y: 0, width: 240, height: 360))
        precondition(view.layer?.animation(forKey: "transition") == nil && imageLayer.animation(forKey: "zoom") == nil,
                     "A single navigation step should replace the photo without animation")

        // Revisiting the same path may load a different file. A prior visit
        // cannot provide a drag source, menu or transition target in between.
        let priorCount = state.previewCount
        state.visit += 1
        hosting.layoutSubtreeIfNeeded()
        precondition(view.transitionPhoto == nil && menu(240, 180) == nil)
        eventually("A repeated visit did not deliver a fresh preview") {
            view.transitionPhoto?.url == tall && state.previewCount > priorCount
        }
        precondition(FocalMotion.panel.animation(reduced: true) == nil)
        precondition(FocalMotion.panel.animation(reduced: false) != nil)

        state.zoom = .fitOrActual
        for url in [wide, square, unreadable, tall, square] {
            state.url = url
            hosting.layoutSubtreeIfNeeded()
        }
        eventually("Rapid navigation lost the final selection") { view.transitionPhoto?.url == square }
        precondition(view.transitionPhoto?.image.width == 300)
        let small = view.transitionPhoto!.rect
        precondition(small.width * window.backingScaleFactor == 300 && small.midX == center.x && small.midY == center.y,
                     "A small photo should open centered at one image pixel per display pixel")
        view.mouseDown(with: mouse(.leftMouseDown, center, clicks: 2))
        eventually("Double-click should still enlarge a small photo to fit") {
            state.zoom == .fit && view.transitionPhoto?.rect.width == 360
        }
        precondition(menu(240, 180)?.title == square.lastPathComponent)
        precondition(view.layer?.animation(forKey: "transition") == nil, "Rapid navigation queued a fade")
        state.url = unreadable
        eventually("A failed load left a stale preview") { surface(in: hosting) == nil }
        state.url = tall
        eventually("The viewer did not recover after a failed load") { surface(in: hosting)?.transitionPhoto?.url == tall }
        try checkAnimation(in: folder, state: state, host: hosting, still: square)
        checkBackdrop(tall)
        print("Viewer navigation, animation, backgrounds, failure recovery, zoom, and crop gestures passed.")
    }

    private static func checkAnimation(in folder: URL, state: ViewerState, host: NSView, still: URL) throws {
        let player = state.playback
        guard let view = surface(in: host) else { fatalError("Missing animation surface") }
        for (name, data) in [("movie.GIF", AnimationFixture.gif()), ("movie.webp", AnimationFixture.webp()),
                             ("misnamed.jpg", AnimationFixture.webp())] {
            let url = folder.appendingPathComponent(name)
            try data.write(to: url)
            let prior = state.previewCount
            state.url = url
            eventually("Animation never reached the viewer") {
                view.transitionPhoto?.url == url && player.isAnimated && player.frame != nil
            }
            precondition(player.isPlaying == state.autoplay, "Autoplay ignored system accessibility preferences")
            if !state.autoplay { player.play() }
            eventually("A decoded frame never reached the image layer") {
                player.frameIndex > 0 && view.transitionPhoto?.image === player.frame
            }
            if name.hasSuffix("GIF") { checkControls(player, url: url) }
            player.pause()
            let paused = player.frameIndex
            state.zoom = .actual
            host.layoutSubtreeIfNeeded()
            eventually("Zoom changed the paused frame") {
                guard let photo = view.transitionPhoto, let scale = host.window?.backingScaleFactor else { return false }
                return abs(photo.rect.width * scale - 24) < 0.01 && photo.image === player.frame
            }
            precondition(player.frameIndex == paused && state.previewCount == prior + 1)
            player.play()
            eventually("Zooming stopped playback") {
                player.frameIndex != paused && view.transitionPhoto?.image === player.frame
            }

            // A previous release could save still edits for an animated WebP.
            // Show them at rest, switch explicitly, then restore the edited size.
            state.zoom = .fit
            state.edit = PhotoEdit(geometry: [.rotateRight])
            state.visit += 1
            eventually("Saved still was replaced by the original animation") {
                guard let photo = view.transitionPhoto else { return false }
                return player.isAnimated && !player.isPlaying && photo.rect.height > photo.rect.width
                    && photo.image !== player.frame
            }
            state.playingOriginal = true
            player.play()
            eventually("Play Original did not restore the original dimensions") {
                guard let photo = view.transitionPhoto else { return false }
                return player.frameIndex > 0 && photo.rect.height < photo.rect.width && photo.image === player.frame
            }
            state.playingOriginal = false
            player.pause()
            eventually("Show Edited Still kept an animation frame") {
                guard let photo = view.transitionPhoto else { return false }
                return photo.rect.height > photo.rect.width && photo.image !== player.frame
            }
            state.edit = PhotoEdit()
            state.url = still
            eventually("A stale animation survived navigation") {
                view.transitionPhoto?.url == still && player.url == nil && player.frame == nil
            }
        }
    }

    private static func checkControls(_ player: ImagePlaybackController, url: URL) {
        guard !NSWorkspace.shared.isVoiceOverEnabled else { return } // VoiceOver keeps controls visible.
        // A flat canvas lets us check visibility independently of the current frame.
        let host = NSHostingView(rootView: Color(.sRGB, red: 1, green: 0, blue: 0)
            .modifier(AnimationControls(player: player, url: url, hasEditedStill: false, playingOriginal: false,
                                        toggle: player.togglePlayback, showStill: {})))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func visible() -> Bool {
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { fatalError("No overlay") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            for x in bitmap.pixelsWide / 2 - 14...bitmap.pixelsWide / 2 + 14 {
                for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                    if let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                       color.redComponent < 0.8 || color.greenComponent > 0.4 { return true }
                }
            }
            return false
        }
        eventually("Missing animation controls", visible)
        window.makeFirstResponder(nil)
        let deadline = ProcessInfo.processInfo.systemUptime + 2.5
        eventually("Animation controls did not hide") { ProcessInfo.processInfo.systemUptime >= deadline && !visible() }
        player.pause()
        eventually("Paused playback must keep the Play button visible", visible)
    }

    private static func checkBackdrop(_ url: URL) {
        let state = ViewerState(url)
        state.zoom = .fit
        let host = NSHostingView(rootView: ViewerHarness(state: state).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 430),
                              styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.toolbarStyle = .unified
        window.toolbar = NSToolbar(identifier: "BackdropTest")
        window.contentView = host
        window.orderBack(nil)
        eventually("Missing canvas under the toolbar") {
            host.safeAreaInsets.top > 0 && surface(in: host)?.transitionPhoto?.url == url
        }
        guard let view = surface(in: host), let fit = view.transitionPhoto else { fatalError("Missing portrait") }
        let frame = view.convert(fit.rect, to: nil)
        precondition(abs(frame.maxY - window.contentLayoutRect.maxY) < 1 && abs(frame.minY) < 1,
                     "Fit must show the entire portrait below the toolbar")
        // Sample the unobstructed margin beside a portrait and the toolbar
        // inset above it. Only the margin should change to the chosen color.
        for dark in [true, false] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            state.backdrop = dark ? .white : .black
            eventually("Viewer background leaked into the title bar") {
                host.layoutSubtreeIfNeeded()
                guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
                host.cacheDisplay(in: host.bounds, to: bitmap)
                func red(_ y: Int) -> CGFloat {
                    bitmap.colorAt(x: 10, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 0.5
                }
                let margin = red(bitmap.pixelsHigh / 2)
                let toolbar = red(10)
                return dark ? margin > 0.95 && toolbar < 0.5 : margin < 0.05 && toolbar > 0.5
            }
        }
        if #available(macOS 26, *) {
            guard let scroll = view.enclosingScrollView else { fatalError("Missing native photo scroll edge") }
            state.zoom = .scale(2 * window.backingScaleFactor)
            eventually("The zoomed portrait should extend behind the toolbar without moving the canvas") {
                guard let photo = view.transitionPhoto else { return false }
                let rect = view.convert(photo.rect, to: nil)
                return state.photoUnderToolbar && rect.maxY > window.frame.height
                    && abs(rect.midY - window.contentLayoutRect.midY) < 1
                    && !view.clipsToBounds && view.layer?.masksToBounds == false
                    && scroll.convert(scroll.bounds, to: nil).maxY > window.contentLayoutRect.maxY
            }
            state.zoom = .fit
            eventually("Fitting the photo should restore its original position below the toolbar") {
                guard let photo = view.transitionPhoto else { return false }
                return !state.photoUnderToolbar && view.convert(photo.rect, to: nil) == frame
            }
        }
    }

    private static func checkCropping(_ state: ViewerState, view: ImageSurfaceView, window: NSWindow) {
        state.cropping = true
        eventually("Crop tools did not activate") { view.acceptsFirstResponder }
        precondition(view.dragItem(from: CGPoint(x: 240, y: 180), to: CGPoint(x: 280, y: 200)) == nil)
        let base = view.transitionPhoto!
        let imageLayer = view.layer!.sublayers!.first { $0.contents != nil }!
        let overlays = view.layer!.sublayers!.compactMap { $0 as? CAShapeLayer }
        precondition(overlays.count == 4)
        func expectAnimation(_ animated: Bool) {
            let expected = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            precondition(overlays.allSatisfy { ($0.animation(forKey: "crop") != nil) == expected },
                         "The mask, guides, outline and handles must animate together")
        }
        func preset(_ rect: CGRect, aspect: CGFloat?) {
            let gestures = state.cropGestures
            state.cropPresetRevision += 1
            state.cropRect = rect
            state.aspect = aspect
            window.contentView?.layoutSubtreeIfNeeded()
            expectAnimation(true)
            let expected = CropSelection(image: base.rect, normalized: rect, aspect: aspect).frame
            precondition(overlays.contains { $0.path?.boundingBoxOfPath == expected })
            precondition(view.transitionPhoto?.image === base.image && state.cropGestures == gestures)
        }
        expectAnimation(false)
        preset(CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.75), aspect: 1)
        preset(CGRect(x: 0, y: 0.125, width: 1, height: 0.75), aspect: 2)
        preset(CGRect(x: 1.0 / 3, y: 0, width: 1.0 / 3, height: 1), aspect: 0.5)
        preset(CGRect(x: 0, y: 0, width: 1, height: 1), aspect: nil)
        for angle in [1.0, 3.5, -2.1, 45] {
            state.edit.straightenAngle = angle
            window.contentView?.layoutSubtreeIfNeeded()
            expectAnimation(false)
            precondition(view.acceptsFirstResponder && view.transitionPhoto?.image === base.image
                         && view.transitionPhoto?.rect == base.rect, "Straightening should keep the crop preview mounted")
            let transform = imageLayer.sublayers!.first!.affineTransform()
            precondition(imageLayer.masksToBounds && (angle > 0 ? transform.b > 0 : transform.b < 0))
        }
        state.edit.straightenAngle = 0
        window.contentView?.layoutSubtreeIfNeeded()
        precondition(imageLayer.contents != nil && !imageLayer.masksToBounds)
        func event(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            let image = view.transitionPhoto!.rect
            let point = CGPoint(x: image.minX + x * image.width, y: image.minY + y * image.height)
            return NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                                      timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                      eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func drag(_ x: CGFloat, _ y: CGFloat, to newX: CGFloat, _ newY: CGFloat) {
            let previous = state.cropRect
            let gestures = state.cropGestures
            view.mouseDown(with: event(.leftMouseDown, x, y))
            expectAnimation(false)
            view.mouseDragged(with: event(.leftMouseDragged, (x + newX) / 2, (y + newY) / 2))
            view.mouseDragged(with: event(.leftMouseDragged, newX, newY))
            precondition(state.cropRect != previous && state.cropGestures == gestures, "Crop did not track live")
            let tracked = state.cropRect
            view.mouseUp(with: event(.leftMouseUp, newX, newY))
            window.contentView?.layoutSubtreeIfNeeded()
            precondition(state.cropRect == tracked && state.cropGestures == gestures + 1,
                         "Mouse up must preserve the selection and finish exactly one gesture")
        }
        precondition(view.menu(for: event(.rightMouseDown, 0.5, 0.5)) == nil,
                     "Crop gestures must not open a photo menu")
        func expect(_ expected: CGRect) {
            let result = state.cropRect
            precondition(abs(result.minX - expected.minX) < 0.001 && abs(result.minY - expected.minY) < 0.001
                         && abs(result.width - expected.width) < 0.001 && abs(result.height - expected.height) < 0.001,
                         "Expected \(expected), got \(result)")
        }
        drag(0.75, 0.75, to: 0.25, 0.25)
        expect(CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        drag(0.5, 0.5, to: 1.2, 1.2)
        expect(CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        drag(0.5, 0.5, to: 0.25, 0.25)
        expect(CGRect(x: 0.25, y: 0.25, width: 0.75, height: 0.75))

        preset(CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.75), aspect: 1)
        drag(0.75, 0.5, to: 0.625, 0.5)
        let square = state.cropRect
        precondition(abs(square.midY - 0.5) < 0.0001 && abs(square.width * 1.5 - square.height) < 0.0001,
                     "Resizing a locked edge lost the aspect ratio or shifted its center")
        preset(CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.75), aspect: 1)
        window.setContentSize(NSSize(width: 660, height: 420))
        eventually("Window resize lost the crop canvas") { view.bounds.width == 660 }
        expectAnimation(false)
        state.cropRect = square
        window.contentView?.layoutSubtreeIfNeeded()
        expectAnimation(false)
        precondition(state.cropRect == square)
        drag(square.minX, square.minY, to: -1, -1)
        let larger = state.cropRect
        precondition(abs(larger.width * 1.5 - larger.height) < 0.0001 && larger.minY >= 0)
        precondition(abs(larger.maxX - square.maxX) < 0.0001 && abs(larger.maxY - square.maxY) < 0.0001,
                     "Resizing a corner moved its opposite anchor")
        state.cropping = false
        window.setContentSize(NSSize(width: 480, height: 360))
    }

    private static func surface(in view: NSView) -> ImageSurfaceView? {
        if let surface = view as? ImageSurfaceView { return surface }
        for subview in view.subviews {
            if let result = surface(in: subview) { return result }
        }
        return nil
    }

    private static func eventually(_ message: String, _ condition: () -> Bool) {
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !condition() {
            precondition(ProcessInfo.processInfo.systemUptime < deadline, message)
            RunLoop.current.run(until: Date().addingTimeInterval(0.002))
        }
    }

    private static func fixture(in folder: URL, width: Int, height: Int) throws -> URL {
        let url = folder.appendingPathComponent("\(width).png")
        let raster = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        memset(raster.bitmapData!, 0xAA, raster.bytesPerPlane)
        try raster.representation(using: .png, properties: [:])!.write(to: url)
        return url
    }
}
