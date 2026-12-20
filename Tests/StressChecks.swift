import AppKit
import Darwin
import ImageIO
import UniformTypeIdentifiers

/// Keep the test catalog, preferences, history and the production image cache
/// private, even when this executable runs directly instead of through Make.
@MainActor
private final class NoHistory: RecentPhotoHistory {
    let maximumRecentDocumentCount = 0
    let recentDocumentURLs = [URL]()
    func noteNewRecentDocumentURL(_ url: URL) { preconditionFailure("Unexpected recent photo") }
    func clearRecentDocuments(_ sender: Any?) { preconditionFailure("Unexpected history mutation") }
}

@main @MainActor
enum StressChecks {
    static func main() async {
        do {
            if let root = ProcessInfo.processInfo.environment["FOCAL_STRESS_HOME"] {
                let home = URL(fileURLWithPath: root, isDirectory: true)
                let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                guard caches?.path == home.appendingPathComponent("Library/Caches").path,
                      home.lastPathComponent.hasPrefix("Focal.Stress.") else {
                    throw CatalogError(message: "The test cache is not isolated.")
                }
                try await run(in: home, endurance: CommandLine.arguments.contains("--endurance"))
            } else {
                try await launchIsolated()
            }
        } catch {
            fputs("Focal stress check failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func launchIsolated() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("Focal.Stress." + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: home.appendingPathComponent("Library/Caches"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        // Generating a full-size raster would inflate the app's peak RSS.
        try await fixtures(in: home.appendingPathComponent("Photos", isDirectory: true))
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        worker.arguments = Array(CommandLine.arguments.dropFirst())
        var environment = ProcessInfo.processInfo.environment
        for key in ["HOME", "CFFIXED_USER_HOME", "FOCAL_STRESS_HOME"] { environment[key] = home.path }
        worker.environment = environment
        try worker.run()
        worker.waitUntilExit()
        guard worker.terminationStatus == 0 else { throw CatalogError(message: "Worker exited with \(worker.terminationStatus).") }
    }

    private static func run(in home: URL, endurance: Bool) async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let name = home.lastPathComponent
        let preferences = UserDefaults(suiteName: name)!
        defer { preferences.removePersistentDomain(forName: name) }
        let photos = home.appendingPathComponent("Photos", isDirectory: true)
        let library = PhotoLibrary(databaseURL: home.appendingPathComponent("Catalog.sqlite"), watchChanges: false)
        library.addFolders([photos])
        try await wait("indexing mixed media", seconds: 90) { !library.isIndexing }
        let owner = WindowCoordinator(library: library, preferences: preferences)
        owner.commands.install()
        defer {
            for controller in owner.windows { controller.close() }
            app.windowsMenu = nil
            app.mainMenu = nil
        }
        let window = openWindow(owner)
        let model = window.model
        model.setSort(.filename, ascending: true)
        let items = library.page(in: model.query, offset: 0, limit: 1_000)
        try require(items.count == 518 && items.contains(where: \.isLivePhoto), "Mixed catalog or Live Photo pairing failed")
        let urls = items.map(\.url)
        try await waitForGrid(window)
        let start = now
        var pass = 0
        var lastPreview: HistogramSource
        repeat {
            pass += 1
            log("Stress pass \(pass) begins with \(items.count) indexed items")
            try await checkWindowRelease(owner, urls: urls)
            try await scroll(window)
            try await checkExportWhileNavigating(window, urls: urls, home: home)
            try await checkOpening(window, urls: urls)
            try await checkToggles(window)
            lastPreview = try await checkLargeEdit(window, url: photos.appendingPathComponent("Large.jpg"))
            try await sample("Pass \(pass) after \(Int(now - start)) seconds")
        } while endurance && now - start < 3_600
        if endurance {
            for minute in 1...5 {
                try await Task.sleep(for: .seconds(60))
                try await sample("Idle minute \(minute)")
            }
        } else {
            try await Task.sleep(for: .seconds(5))
            try await sample("Five seconds idle")
        }
        try require(lastPreview.image == nil, "The last editor preview is still alive after library cleanup")
        try require(owner.windows.count == 1 && model.photo == nil && !model.isEditing, "Unfinished work after stress run")
        log("Stress checks passed in \(Int(now - start)) seconds.")
    }

    nonisolated private static func fixtures(in folder: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        func jpeg(_ url: URL, _ width: Int, _ height: Int) throws {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
                  let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
            else { throw CatalogError(message: "Cannot allocate JPEG fixture") }
            for i in 0..<32 {
                let level = CGFloat(i) / 32
                context.setFillColor(red: level, green: 1 - level, blue: 0.3, alpha: 1)
                context.fill(CGRect(x: CGFloat(width) * level, y: 0, width: CGFloat(width) / 32, height: CGFloat(height)))
            }
            guard let image = context.makeImage() else { throw CatalogError(message: "Empty JPEG fixture") }
            CGImageDestinationAddImage(output, image, nil)
            guard CGImageDestinationFinalize(output) else { throw CatalogError(message: "Failed to write JPEG fixture") }
        }
        try autoreleasepool { try jpeg(file("Large.jpg"), 8_000, 6_000) }
        try jpeg(file("Photo 0.jpg"), 1280, 854)
        for i in 1..<512 { try fm.copyItem(at: file("Photo 0.jpg"), to: file("Photo \(i).jpg")) }
        try AnimationFixture.gif().write(to: file("Animation.gif"))
        try AnimationFixture.webp().write(to: file("Animation.webp"))
        try bayerDNG().write(to: file("Camera.dng"))
        let identifier = UUID().uuidString
        try VideoFixture.writeStill(file("Live.jpg"), identifier: identifier)
        try await VideoFixture.write(file("Live.mov"), identifier: identifier)
        try await VideoFixture.write(file("Movie.mp4"), portrait: true)
    }

    private static func openWindow(_ owner: WindowCoordinator) -> FocalWindow {
        let controller = owner.newWindow()
        controller.model.recents = RecentPhotos(controller: NoHistory())
        controller.window?.orderBack(nil)
        return controller
    }

    private final class Closed {
        weak var controller: FocalWindow?
        weak var workspace: Workspace?
        init(_ window: FocalWindow) {
            controller = window
            workspace = window.model
        }
    }

    private static func checkWindowRelease(_ owner: WindowCoordinator, urls: [URL]) async throws {
        var closed = [Closed]()
        for index in 0..<20 {
            let controller = openWindow(owner)
            closed.append(Closed(controller))
            controller.model.openFromGrid(urls[index])
            try await Task.sleep(for: .milliseconds(20))
            controller.close()
            try require(owner.windows.count == 1, "A closed window remained in the coordinator")
        }
        try await wait("closed windows and workspaces to release") {
            closed.allSatisfy { $0.controller == nil && $0.workspace == nil }
        }
        try require(owner.active?.window?.toolbar?.items.contains { $0.itemIdentifier.rawValue == "libraryView" } == true,
                    "The remaining library inherited a closed viewer’s toolbar")
        try await sample("20 closed windows and workspaces released")
    }

    private static func waitForGrid(_ controller: FocalWindow) async throws {
        try await wait("library grid to become visible") {
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            guard let window = controller.window, controller.model.photo == nil,
                  window.toolbar?.items.contains(where: { $0.itemIdentifier.rawValue == "libraryView" }) == true,
                  let grid = window.contentView?.descendant(NSCollectionView.self) else { return false }
            return grid.visibleItems().contains { ($0 as? GridPhotoTile)?.thumbnail != nil }
        }
    }

    private static func waitForPhoto(_ controller: FocalWindow, url: URL) async throws {
        let model = controller.model
        try await wait("displaying \(url.lastPathComponent)") {
            guard model.viewerReadyForActions, model.photo == url, controller.window?.representedURL == url else { return false }
            if model.viewingVideo { return model.video.phase == .ready && model.video.url == url }
            return controller.window?.contentView?.descendant(ImageSurfaceView.self)?.transitionPhoto?.url == url
        }
        try require(model.photoActions.activeURL == url, "Displayed photo and action target differ")
    }

    private static func scroll(_ controller: FocalWindow) async throws {
        try await waitForGrid(controller)
        guard let grid = controller.window?.contentView?.descendant(NSCollectionView.self),
              let scroll = grid.enclosingScrollView else { throw CatalogError(message: "Missing grid scroll view") }
        let distance = min(12_000, grid.bounds.height - scroll.contentSize.height)
        try require(distance > 0, "Grid is not scrollable")
        var work = [Double]()
        var cadence = [Double]()
        var previous = now
        for tick in 0...240 {
            let start = now
            if tick > 0 { cadence.append((start - previous) * 1_000) }
            previous = start
            let y = distance * (1 - cos(CGFloat(tick) * .pi / 120)) / 2
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y - scroll.contentInsets.top))
            scroll.reflectScrolledClipView(scroll.contentView)
            grid.layoutSubtreeIfNeeded()
            let elapsed = now - start
            work.append(elapsed * 1_000)
            try await Task.sleep(for: .seconds(max(0.001, 1.0 / 60 - elapsed)))
        }
        try require(grid.visibleItems().count < 150, "Scrolling instantiated off-screen items")
        log(String(format: "Continuous scroll, 240 updates. Main work median %.2f ms, p95 %.2f ms. Update interval p95 %.2f ms.",
                   percentile(work, 0.5), percentile(work, 0.95), percentile(cadence, 0.95)))
    }

    private static func checkExportWhileNavigating(_ controller: FocalWindow, urls: [URL], home: URL) async throws {
        let folder = home.appendingPathComponent("Exports", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let sources = urls.filter { $0.pathExtension == "jpg" && $0.lastPathComponent != "Live.jpg" }
        try require(sources.count == 513 && sources[0].lastPathComponent == "Large.jpg", "Missing export fixtures")
        // The 512 small JPEGs are byte-for-byte copies of Photo 0.
        let (large, small, targets) = try await Task.detached {
            (try Data(contentsOf: sources[0]), try Data(contentsOf: sources[1]),
             sources.map { PhotoActionTarget(url: $0, edit: PhotoEdit()) })
        }.value
        let model = controller.model
        let job = try await model.startBatch(targets, to: folder, format: .jpeg, options: ExportOptions())
        do {
            try await checkNavigation(controller, urls: urls)
        } catch {
            job.cancel()
            _ = await job.value
            throw error
        }
        let report = await job.value
        try require(!report.cancelled && report.failed == 0 && report.saved == sources.count, "Incomplete stress export")
        try require(!model.isExporting && model.batchTask == nil, "Export retained its job")
        model.library.endMoving(try model.library.beginMoving(Set(sources)))
        let intact = try await Task.detached {
            try sources.allSatisfy { try Data(contentsOf: $0) == ($0 == sources[0] ? large : small) }
        }.value
        try require(intact, "Export changed an original")
        try require(try fm.contentsOfDirectory(atPath: folder.path).count == report.saved, "Missing export output")
        log("Exported \(report.saved) JPEGs including one 48 MP photo. All originals unchanged.")
    }

    private static func checkNavigation(_ controller: FocalWindow, urls: [URL]) async throws {
        let model = controller.model
        model.openFromGrid(urls[6])
        try await waitForPhoto(controller, url: urls[6])
        var position = 6
        var direction = 1
        var settle = [Double]()
        var duringExport = [Double]()
        for step in 1...1_000 {
            if position == urls.count - 1 { direction = -1 }
            if position == 0 { direction = 1 }
            position += direction
            model.step(direction)
            try require(model.photo == urls[position] && !model.viewerReadyForActions, "Navigation exposed the preceding photo")
            if step.isMultiple(of: 10) {
                let exporting = model.isExporting
                let start = now
                try await waitForPhoto(controller, url: urls[position])
                let elapsed = (now - start) * 1_000
                settle.append(elapsed)
                if exporting { duringExport.append(elapsed) }
            } else {
                try await Task.sleep(for: .milliseconds(6))
            }
        }
        model.backToLibrary()
        try await waitForGrid(controller)
        log(String(format: "1,000 navigation steps. Burst settle median %.2f ms, p95 %.2f ms.",
                   percentile(settle, 0.5), percentile(settle, 0.95)))
        try require(!duringExport.isEmpty, "No navigation bursts overlapped the export")
        log(String(format: "%d bursts during export. Settle median %.2f ms, p95 %.2f ms.",
                   duringExport.count, percentile(duringExport, 0.5), percentile(duringExport, 0.95)))
    }

    private static func checkOpening(_ controller: FocalWindow, urls: [URL]) async throws {
        let model = controller.model
        for index in 0..<100 {
            let url = urls[index]
            model.openFromGrid(url)
            try await waitForPhoto(controller, url: url)
            if index < 6 { try await Task.sleep(for: .milliseconds(120)) }
            model.backToLibrary()
            try await waitForGrid(controller)
            try require(model.selection == url && model.playback.url == nil && model.video.url == nil,
                        "Return lost selection or retained playback")
        }
        try await sample("100 viewer open/return cycles")
    }

    private static func checkToggles(_ controller: FocalWindow) async throws {
        let model = controller.model
        let initial = model.showLibrarySidebar
        for _ in 0..<100 {
            let old = model.showLibrarySidebar
            controller.toggleSidebar()
            try await wait("sidebar toggle") { model.showLibrarySidebar != old }
            try await Task.sleep(for: .milliseconds(190))
        }
        try require(model.showLibrarySidebar == initial, "Sidebar state drifted")
        try await waitForGrid(controller)
        try await sample("100 sidebar toggles")
    }

    private static func checkLargeEdit(_ controller: FocalWindow, url: URL) async throws -> HistogramSource {
        let model = controller.model
        let original = try Data(contentsOf: url)
        model.openFromGrid(url)
        try await waitForPhoto(controller, url: url)
        model.beginEditing()
        try await wait("48 MP editor dimensions") { model.sourceSize == CGSize(width: 8_000, height: 6_000) }
        let start = now
        for index in 0..<60 {
            model.updateEdit(PhotoEdit(exposure: Double(index) / 60), continuous: true)
            try await Task.sleep(for: .milliseconds(16))
        }
        let surface = controller.window?.contentView?.descendant(ImageSurfaceView.self)
        let preview = HistogramSource(image: surface?.transitionPhoto?.image)
        try require(preview.image != nil, "Missing editor preview during adjustments")
        model.endAdjustment()
        model.beginCrop()
        model.moveCrop(to: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        let edit = model.pendingEdit
        try require(model.commit() && model.library.savedEdit(for: url) == edit, "48 MP crop did not persist")
        try require(try Data(contentsOf: url) == original, "Editing modified the original")
        model.revert()
        model.backToLibrary()
        try await waitForGrid(controller)
        log(String(format: "48 MP edit, 60 live adjustments plus crop and revert in %.2f s.", now - start))
        return preview
    }

    private static func sample(_ label: String) async throws {
        let bytes = try await ImagePipeline.shared.thumbnailCacheSize()
        try require(bytes > 0 && bytes <= 256 * 1_048_576, "Thumbnail cache outside its disk budget")
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        try require(status == KERN_SUCCESS, "Cannot sample resident memory")
        log(String(format: "%@. RSS %.1f MiB, peak %.1f MiB, disk thumbnails %.1f MiB.", label,
                   Double(info.resident_size) / 1_048_576, Double(usage.ru_maxrss) / 1_048_576, Double(bytes) / 1_048_576))
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    private static func percentile(_ values: [Double], _ fraction: Double) -> Double {
        values.sorted()[Int(Double(values.count - 1) * fraction)]
    }

    private static func log(_ message: String) {
        print(message)
        fflush(stdout)
    }

    private static func require(_ condition: Bool, _ error: String) throws {
        if !condition { throw CatalogError(message: error) }
    }

    private static func wait(_ description: String, seconds: Double = 12, until condition: () -> Bool) async throws {
        let deadline = now + seconds
        while !condition() {
            try require(now < deadline, "Timed out waiting for " + description)
            try await Task.sleep(for: .milliseconds(8))
        }
    }
}
