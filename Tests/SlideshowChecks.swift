import AppKit
import SwiftUI

@MainActor
func checkSlideshow() async throws {
    let name = "Focal-Slideshow-" + UUID().uuidString
    let preferences = UserDefaults(suiteName: name)!
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
    let folder = root.appendingPathComponent("Library", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
        preferences.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: root)
    }
    func wait(_ message: String, for predicate: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        while !predicate() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CatalogError(message: message) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 32, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    memset(bitmap.bitmapData!, 225, bitmap.bytesPerRow * bitmap.pixelsHigh)
    let png = bitmap.representation(using: .png, properties: [:])!
    let urls = ["Boat 2.png", "Boat 10.png", "Lake.png"].map { folder.appendingPathComponent($0) }
    for url in urls { try png.write(to: url) }
    let library = PhotoLibrary(databaseURL: root.appendingPathComponent("Catalog.sqlite"), watchChanges: false)
    let model = Workspace(library: library, preferences: preferences)
    precondition(!model.canPlaySlideshow)
    let menu = NSMenu()
    model.photoActions.addSlideshow(to: menu)
    menu.update()
    precondition(!menu.items[0].isEnabled)
    library.addFolders([folder])
    try await wait("Slideshow fixture not indexed") { !library.isIndexing && model.libraryCount == 3 }
    model.setSort(.filename)
    menu.update()
    precondition(menu.items[0].isEnabled, "Play the entire view without requiring a selection")
    func expect(_ order: [URL]) async throws {
        let slides = try await model.slideshowSource().resolve(in: library)
        precondition(slides == order, "Slideshow order did not match the current photo source")
    }
    try await expect(urls)
    model.selectedPhotos = .resolving
    precondition(!model.canPlaySlideshow)
    model.selection = urls[1]
    try await expect([urls[1], urls[2], urls[0]])
    model.selectedPhotos = PhotoSelection(urls: [urls[0], urls[2]], primary: urls[2])
    try await expect([urls[0], urls[2]])
    model.openFromGrid(urls[2])
    try await expect([urls[2], urls[0]])
    model.backToLibrary()
    model.search("boat")
    precondition(!model.canPlaySlideshow)
    model.search("boat", immediately: true)
    precondition(model.canPlaySlideshow)
    try await expect(Array(urls.prefix(2)))
    model.search("")
    try await library.setFavorite(true, for: [urls[0], urls[2]])
    model.chooseLibraryFolder(nil, favorites: true)
    try await expect([urls[0], urls[2]])
    model.chooseLibraryFolder(library.folders.first!.id)
    try library.saveEdit(PhotoEdit(geometry: [.rotateRight]), for: urls[0])
    model.setFilters(LibraryFilters(edits: .unedited))
    try await expect([urls[1], urls[2]])
    model.setFilters(LibraryFilters())
    model.openExternal(urls.reversed())
    model.step(1)
    model.zoom = .actual
    try await expect([urls[1], urls[2], urls[0]])
    model.beginEditing()
    precondition(!model.canPlaySlideshow)
    model.cancelEditing()
    checkSlideshowControls(model, photo: urls[0])
    let player = Slideshow(model: model)
    defer { player.stop() }
    player.begin(urls)
    try await wait("Edited preview missing") { player.image?.height == 64 && player.image?.width == 32 }
    precondition(!player.paused && !player.canGoBack && player.canGoForward)
    player.togglePlayback()
    player.advance()
    precondition(player.index == 0 && player.paused)
    player.step(1)
    let middle = player.current
    player.toggleShuffle()
    precondition(player.current == middle && player.shuffled && Set(player.order) == Set(urls))
    player.toggleShuffle()
    precondition(player.index == 1 && player.order == urls && player.paused)
    player.step(1)
    player.toggleRepeat()
    player.step(1)
    precondition(player.current == urls[0])
    player.step(-1)
    player.toggleRepeat()
    player.togglePlayback()
    player.advance()
    precondition(player.finished && player.paused && !player.canGoForward)
    player.setInterval(2)
    player.setInterval(0)
    precondition(Slideshow(model: model).seconds == 2)
    player.togglePlayback()
    try await wait("Replay failed") { player.current == urls[0] && !player.finished }
    try await wait("Playback did not advance on schedule") { player.current == urls[1] }
    player.togglePlayback()
    try FileManager.default.removeItem(at: urls[2])
    player.step(1)
    try await wait("Missing slide kept an unrelated photo visible") { player.errorMessage != nil && player.image == nil }
    player.step(-1)
    try await wait("Could not recover after an unavailable slide") { player.image?.width == 64 && player.errorMessage == nil }
    precondition(model.photo == urls[1] && model.zoom == .actual && model.position == 1)
    let animated = root.appendingPathComponent("Moving.gif")
    try AnimationFixture.gif().write(to: animated)
    let motion = Slideshow(model: model)
    defer { motion.stop() }
    motion.begin([animated, urls[1]])
    try await wait("No animated slide") { motion.animation.isPlaying && motion.animation.frameIndex > 0 }
    motion.togglePlayback()
    let held = motion.image
    try await Task.sleep(for: .milliseconds(220))
    precondition(motion.image === held && !motion.animation.isPlaying)
    motion.togglePlayback()
    try await wait("Slideshow failed to resume animation") { motion.animation.isPlaying && motion.image !== held }
    try await wait("A looping GIF delayed the slide timer") { motion.current == urls[1] && motion.image?.width == 64 }
    precondition(!motion.animation.isPlaying && motion.animation.url == nil)
    motion.allowsAnimation = false
    motion.step(-1)
    try await wait("Static slide poster missing") { motion.animation.isPrepared }
    precondition(!motion.animation.isPlaying && motion.animation.frameIndex == 0)
    print("Slideshow sources, saved edits, playback controls, timing and recovery passed.")
}

@MainActor
private func checkSlideshowControls(_ model: Workspace, photo: URL) {
    // A single filled triangle opens into two distinct bars without shrinking away.
    let bounds = CGRect(x: 0, y: 0, width: 18, height: 18)
    var glyph = PlayPauseGlyph(progress: 0)
    let triangle = glyph.path(in: bounds)
    precondition(triangle.contains(CGPoint(x: 9, y: 9)) && !triangle.contains(CGPoint(x: 15, y: 2)))
    glyph.animatableData = 0.75
    let partial = glyph.path(in: bounds)
    precondition(partial.contains(CGPoint(x: 3, y: 9)) && partial.contains(CGPoint(x: 15, y: 9)))
    glyph.animatableData = 1
    let pause = glyph.path(in: bounds)
    precondition(!pause.contains(CGPoint(x: 9, y: 9)) && pause.contains(CGPoint(x: 15, y: 2)))
    glyph.animatableData = 0
    precondition(glyph.path(in: bounds) == triangle)

    let player = Slideshow(model: model)
    let originalInterval = player.seconds
    defer {
        player.setInterval(originalInterval)
        player.stop()
    }
    player.begin(Array(repeating: photo, count: 12))
    player.togglePlayback()
    for _ in 1..<9 { player.step(1) }
    let bar = NSHostingView(rootView: SlideshowControls(player: player))
    let initial = bar.fittingSize
    precondition(initial.width > 0 && initial.height > 0)
    player.step(1)
    player.setInterval(15)
    player.toggleRepeat()
    player.togglePlayback()
    precondition(bar.fittingSize == initial, "Changing slide, timing or playback state moved the controls")
}
