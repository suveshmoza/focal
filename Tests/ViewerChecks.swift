import AppKit
import SwiftUI

@MainActor private final class ViewerState: ObservableObject {
    @Published var url: URL
    @Published var zoom: PhotoZoom = .fit
    init(_ url: URL) { self.url = url }
}

private struct ViewerHarness: View {
    @ObservedObject var state: ViewerState

    var body: some View {
        PhotoCanvas(url: state.url, edit: PhotoEdit(), zoom: $state.zoom, isCropping: false) { _ in }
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
        let wide = try fixture(in: folder, width: 1800, height: 1200)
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
        precondition(view.layer?.animation(forKey: "transition") == nil, "Initial load should not crossfade")

        state.zoom = .actual
        hosting.layoutSubtreeIfNeeded()
        precondition((imageLayer.animation(forKey: "zoom") != nil) == !reduceMotion,
                     "Discrete zoom should honor Reduce Motion")
        eventually("Actual size did not settle at one image pixel per display pixel") {
            guard let photo = view.transitionPhoto else { return false }
            return photo.image.width == 1800 && abs(photo.rect.width * window.backingScaleFactor - 1800) < 0.01
        }
        state.zoom = .fit
        eventually("Zoom to fit did not settle") { view.transitionPhoto?.rect == original.rect }

        // Flush the URL change before the async decode can complete. Preserve the
        // old frame visually, but never hand it to the grid as the new selection.
        state.url = tall
        hosting.layoutSubtreeIfNeeded()
        precondition(surface(in: hosting) === view && view.transitionPhoto == nil && imageLayer.contents != nil)
        eventually("The portrait did not replace the landscape") { view.transitionPhoto?.url == tall }
        precondition(view.transitionPhoto?.rect == CGRect(x: 120, y: 0, width: 240, height: 360))

        for url in [wide, square, unreadable, tall, square] {
            state.url = url
            hosting.layoutSubtreeIfNeeded()
        }
        eventually("Rapid navigation lost the final selection") { view.transitionPhoto?.url == square }
        precondition(view.transitionPhoto?.image.width == 300)
        precondition(view.layer?.animation(forKey: "transition") == nil, "Rapid navigation queued a fade")
        state.url = unreadable
        eventually("A failed load left a stale preview") { surface(in: hosting) == nil }
        state.url = tall
        eventually("The viewer did not recover after a failed load") { surface(in: hosting)?.transitionPhoto?.url == tall }
        print("Viewer navigation, failure recovery, and zoom checks passed.")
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
