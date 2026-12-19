import AVFoundation
import Foundation
import Security

@main @MainActor
struct FocalMediaSmoke {
    struct Failure: Error { let message: String }
    static func log(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }
    static func check(_ result: Bool, _ message: String) throws {
        guard result else { throw Failure(message: message) }
        log("PASS " + message)
    }
    static func wait(_ message: String, until test: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !test() {
            guard ContinuousClock.now < deadline else { throw Failure(message: message) }
            try await Task.sleep(for: .milliseconds(10))
        }
        log("PASS " + message)
    }
    static func main() async {
        do { try await run(); log("DONE") }
        catch { log("ERROR " + String(describing: error)); exit(1) }
    }
    static func run() async throws {
        guard let id = Bundle.main.bundleIdentifier, id == "dev.focaltesting.MediaSmoke.local",
              let me = SecTaskCreateFromSelf(nil) else { throw Failure(message: "Different executable") }
        let sandboxed = SecTaskCopyValueForEntitlement(me, "com.apple.security.app-sandbox" as CFString, nil) as? Bool
        try check(sandboxed == true, "Signed sandbox entitlement active")
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        try check(applicationSupport.path.contains("/Containers/" + id + "/Data/"), "Application data isolated to " + id)
        let scope = applicationSupport.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = scope.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scope) }
        let movie = folder.appendingPathComponent("Portrait.mp4")
        let still = folder.appendingPathComponent("Shore.HEIC")
        let motion = folder.appendingPathComponent("Motion.MOV")
        let identifier = UUID().uuidString
        try VideoFixture.writeStill(still, identifier: identifier)
        try await VideoFixture.write(motion, identifier: identifier)
        try await VideoFixture.write(movie, portrait: true)
        try (still as NSURL).setResourceValue(["Red"], forKey: .tagNamesKey)
        try (motion as NSURL).setResourceValue(["Blue"], forKey: .tagNamesKey)
        let details = try await PhotoInfoReader.shared.read(still, motion: motion)
        try check(details.finderTags == ["Blue", "Red"], "Finder tags read in Info from both components")
        let paired = await LivePhoto.pairs(in: [movie, still, motion])
        try check(paired == [still: motion], "HEIC and MOV recognized by content identifier")
        let videoDetails = try await PhotoInfoReader.shared.read(movie)
        try check(videoDetails.size == CGSize(width: 96, height: 128), "Video orientation and dimensions")
        let catalog = scope.appendingPathComponent("Index.sqlite")
        let library = PhotoLibrary(databaseURL: catalog, watchChanges: false)
        library.addFolders([folder])
        try await wait("Private media folder indexed") { !library.isIndexing }
        if let issue = library.statusMessage { throw Failure(message: issue) }
        // Exercise capacity lookup, SQLite temporary files and checkpointing
        // with exactly the same sandbox entitlements as the shipping app.
        let db = try LibraryDatabase(path: catalog.path, createSchema: false)
        try db.exec("CREATE TABLE padding(data BLOB); INSERT INTO padding VALUES(zeroblob(33 * 1024 * 1024)); DROP TABLE padding;")
        let revision = library.revision
        library.startMaintenanceIfIdle()
        try await wait("Sandboxed catalog compacted") { library.revision > revision }
        let free = try db.query("PRAGMA freelist_count")
        try check(try free.step() && free.integer(0) == 0, "Catalog free pages reclaimed")
        try check(library.count(in: nil) == 2, "One Live Photo, one standalone video")
        try check(library.liveMotion(for: still) == motion, "Live motion lookup")
        let query = LibraryQuery(filters: .init(finderTag: "Blue"))
        try check(library.page(in: query, offset: 0, limit: 5).map(\.url) == [still], "Tag on motion file finds paired still")
        let thumb = try await ImagePipeline().thumbnail(url: movie, modified: .distantPast, edit: PhotoEdit(), pixels: 64)
        try check(thumb.width == 48 && thumb.height == 64, "Video thumbnail dimensions")
        let transport = VideoPlaybackController()
        defer { transport.stop() }
        for url in [movie, motion] {
            let live = url == motion
            let label = live ? "Live Photo" : "Video"
            transport.load(url: url, livePhoto: live, access: library.accessCovering(url).map { [$0] } ?? [])
            if live { transport.togglePlayback() }
            try await wait(label + " native player ready") { transport.phase == .ready }
            guard let player = transport.player, let item = player.currentItem else { throw Failure(message: "Missing player") }
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
            item.add(output)
            if !live { transport.togglePlayback() }
            try await wait(label + " playback clock advances") { player.currentTime().seconds > 0.05 }
            try await wait(label + " decoded frame") {
                let time = item.currentTime()
                return output.hasNewPixelBuffer(forItemTime: time) && output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) != nil
            }
            if live {
                try await wait("Live Photo returns to still") { transport.phase == .idle && transport.player == nil }
            } else {
                transport.togglePlayback()
                try check(player.rate == 0, "Video pause")
                transport.togglePlayback()
                try await wait("Video resume") { player.rate > 0 }
            }
            transport.stop()
        }
    }
}
