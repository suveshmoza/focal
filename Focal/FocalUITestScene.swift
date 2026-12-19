#if FOCAL_UI_TESTS
import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Only compiled for the UITesting configuration. Every fixture lives in the
/// test app's sandbox. Never remove a path supplied by the test runner.
@MainActor
enum FocalUITestScene {
    // Do not publish fixture paths in the system Recent Items menu.
    static let history = History()
    final class History: RecentPhotoHistory {
        let maximumRecentDocumentCount = 10
        var recentDocumentURLs = [URL]()
        func noteNewRecentDocumentURL(_ url: URL) {
            recentDocumentURLs.removeAll { $0 == url }
            recentDocumentURLs.insert(url, at: 0)
        }
        func clearRecentDocuments(_ sender: Any?) { recentDocumentURLs.removeAll() }
    }

    private static let identifier = "app.focal.viewer.uitesting"
    private static let environment = ProcessInfo.processInfo.environment
    private static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FocalScenes", isDirectory: true)
    private static var folder: URL { root.appendingPathComponent("Coast", isDirectory: true) }
    private static let testTrash = root.appendingPathComponent("Trash-\(UUID().uuidString)", isDirectory: true)

    private static weak var exportModel: Workspace?

    // Keep the destination out of the indexed folder and inside the test sandbox.
    static var batchDestination: URL? {
        let scene = environment["FOCAL_SCENE"]
        guard scene == "batchExport" || scene == "batchError" else { return nil }
        let destination = root.appendingPathComponent("Exports", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            if scene == "batchError" {
                // Simulate a source being moved in Finder after selection.
                try FileManager.default.moveItem(at: folder.appendingPathComponent("Island.png"),
                                                 to: root.appendingPathComponent("Island.png"))
            }
        } catch { fatalError("Could not prepare the test export folder: \(error)") }
        return destination
    }

    // Hold the eighth write until the viewer confirms a copy or the test cancels.
    // Waiting for an observable action keeps slow CI runs independent of render speed.
    static func waitDuringExport(index: Int) async {
        guard index == 7, let model = exportModel else { return }
        let deadline = ContinuousClock.now + .seconds(45)
        while !Task.isCancelled && ContinuousClock.now < deadline {
            if model.actionNotice == "Image copied" {
                // Keep the notice and progress visible together.
                try? await Task.sleep(for: .seconds(2))
                return
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    static func makeCoordinator() -> WindowCoordinator {
        precondition(Bundle.main.bundleIdentifier == identifier)
        precondition(root.pathComponents.contains(identifier), "Requires the isolated UI test sandbox")
        if environment["FOCAL_RESUME"] != "1" {
            if FileManager.default.fileExists(atPath: root.path) {
                do { try FileManager.default.removeItem(at: root) }
                catch { fatalError("Could not clear test fixtures: \(error)") }
            }
            UserDefaults.standard.removePersistentDomain(forName: identifier)
            UserDefaults.standard.set("filename", forKey: "librarySort")
        }
        NSApp.appearance = NSAppearance(named: environment["FOCAL_APPEARANCE"] == "dark" ? .darkAqua : .aqua)
        return WindowCoordinator(library: PhotoLibrary(databaseURL: root.appendingPathComponent("Library.sqlite")))
    }

    static func present(_ owner: WindowCoordinator) {
        guard let main = owner.active, let window = main.window else { return }
        window.setFrame(NSRect(origin: .zero, size: environment["FOCAL_COMPACT"] == "1"
                              ? NSSize(width: 660, height: 430) : NSSize(width: 1100, height: 735)), display: true)
        if let screen = window.screen ?? NSScreen.main {
            window.setFrameTopLeftPoint(NSPoint(x: screen.visibleFrame.minX + 8, y: screen.visibleFrame.maxY - 8))
        }
        guard environment["FOCAL_RESUME"] != "1", let scene = environment["FOCAL_SCENE"], scene != "welcome" else { return }
        if scene == "batchExport" { exportModel = main.model }
        Task {
            do {
                let photos = try await makeFiles(scene)
                if scene == "finder" {
                    owner.openExternal([photos[0]])
                } else {
                    main.model.library.addFolders([folder])
                }
            } catch { fatalError("Could not seed UI fixtures: \(error)") }
        }
    }

    // Keep the actual move and Undo paths, but never send fixtures to Finder's Trash.
    static func recycle(_ urls: [URL]) async -> ([URL: URL], String?) {
        let files = FileManager.default
        let parent = folder.resolvingSymlinksInPath().standardizedFileURL.path
        guard urls.allSatisfy({ $0.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == parent }) else {
            return ([:], "UI tests can only move generated photos.")
        }
        if files.fileExists(atPath: testTrash.path) {
            // Let XCTest inspect the first completed move while the second is pending.
            if environment["FOCAL_SCENE"] == "batchTrash" {
                try? await Task.sleep(for: .seconds(2))
            } else if let model = exportModel {
                let deadline = ContinuousClock.now + .seconds(15)
                while model.isExporting && !Task.isCancelled && ContinuousClock.now < deadline {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
        }
        var moved = [URL: URL]()
        do {
            try files.createDirectory(at: testTrash, withIntermediateDirectories: true)
            for source in urls {
                let destination = testTrash.appendingPathComponent(source.lastPathComponent)
                try files.moveItem(at: source, to: destination)
                moved[source] = destination
            }
            return (moved, nil)
        } catch { return (moved, error.localizedDescription) }
    }

    nonisolated private static func draw(_ url: URL, index: Int) throws {
        let width = 640, height = 400
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        context.setFillColor(red: 0.09 + CGFloat(index) * 0.08, green: 0.37, blue: 0.48, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 1, green: 0.83, blue: 0.62, alpha: 1)
        context.fillEllipse(in: CGRect(x: 80 + index * 36, y: 170, width: 150, height: 150))
        context.setFillColor(red: 0.05, green: 0.21, blue: 0.29, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: 110 + index * 12))
        guard let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        let date = Date(timeIntervalSince1970: 1_705_000_000 - Double(index * 11_000_000))
        try FileManager.default.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: url.path)
    }

    private static func makeFiles(_ scene: String) async throws -> [URL] {
        let directory = folder
        return try await Task.detached {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if scene == "empty" { return [] }
            let photos = ["Bay 2.png", "Bay 10.png", "Cape.png", "Côte.png", "Island.png", "Lagoon.png", "Pier.png",
                          "Reef.png"].map { directory.appendingPathComponent($0) }
            for (i, url) in photos.enumerated() { try draw(url, index: i) }
            if scene == "filmstrip" || scene == "batchExport" {
                for i in 1...(scene == "batchExport" ? 4 : 32) {
                    let url = directory.appendingPathComponent("Shot \(i).png")
                    try FileManager.default.copyItem(at: photos[i % photos.count], to: url)
                }
            }
            if scene == "media" {
                let id = UUID().uuidString
                try VideoFixture.writeStill(directory.appendingPathComponent("Beach.jpg"), identifier: id)
                try await VideoFixture.write(directory.appendingPathComponent("Beach.mov"), identifier: id)
                try await VideoFixture.write(directory.appendingPathComponent("Boat.mp4"))
                try AnimationFixture.gif().write(to: directory.appendingPathComponent("Bird.gif"))
            }
            if scene == "broken" {
                try Data([0, 1]).write(to: directory.appendingPathComponent("Broken.jpg"))
            }
            return photos
        }.value
    }
}
#endif
