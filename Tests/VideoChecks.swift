import AVFoundation
import Foundation

@main
private struct VideoChecks {
    private struct Failure: Error { let message: String }
    private final class Access: Sendable {}

    @MainActor
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let movie = folder.appendingPathComponent("Portrait.MOV")
        let video = folder.appendingPathComponent("Landscape.mp4")
        let m4v = folder.appendingPathComponent("Clip.M4V")
        let invalid = folder.appendingPathComponent("Unavailable.mov")
        let identifier = UUID().uuidString
        try await VideoFixture.write(movie, identifier: identifier, portrait: true)
        try await VideoFixture.write(video)
        try await VideoFixture.write(m4v)
        try Data("Not a movie".utf8).write(to: invalid)

        try await checkFiles(movie, video, m4v, invalid, identifier)
        try await checkPlayback(video)
        try await checkLivePhoto(movie)
        try await checkNavigation(movie, video, invalid)
        print("Video posters, playback controls, suspension, Live Photo replay and rapid navigation passed.")
    }

    private static func checkFiles(_ movie: URL, _ video: URL, _ m4v: URL, _ invalid: URL,
                                   _ identifier: String) async throws {
        let pipeline = ImagePipeline()
        precondition(!VideoFile.contains(video.appendingPathExtension("jpg")))
        for url in [movie, video, m4v] {
            precondition(VideoFile.contains(url))
            guard let metadata = VideoFile.metadata(url) else { throw Failure(message: "No video metadata") }
            let portrait = url == movie
            let size = portrait ? CGSize(width: 96, height: 128) : CGSize(width: 128, height: 96)
            precondition(metadata.uprightSize == size && abs(metadata.duration - 1) < 0.01)
            precondition(metadata.contentIdentifier == (portrait ? identifier : nil))
            let poster = try await pipeline.thumbnail(url: url, modified: .distantPast, edit: PhotoEdit(), pixels: 64)
            precondition(poster.width == Int(size.width / 2) && poster.height == Int(size.height / 2))
            let slide = try await pipeline.displayPreview(url: url, edit: PhotoEdit(), pixels: 128)
            precondition(!slide.isAnimated && slide.image.width == Int(size.width) && slide.image.height == Int(size.height))
        }
        precondition(VideoFile.metadata(invalid) == nil)
        let badPoster = try? await pipeline.thumbnail(url: invalid, modified: .distantPast, edit: PhotoEdit(), pixels: 64)
        precondition(badPoster == nil)
    }

    @MainActor
    private static func wait(_ message: String, until test: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !test() {
            guard ContinuousClock.now < deadline else { throw Failure(message: message) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor
    private static func checkPlayback(_ url: URL) async throws {
        let video = VideoPlaybackController()
        defer { video.stop() }
        weak var retained: Access?
        do {
            let access = Access()
            retained = access
            video.load(url: url, access: [access])
        }
        try await wait("Video did not load") { video.phase == .ready }
        guard let player = video.player else { throw Failure(message: "Missing native player") }
        precondition(retained != nil && player.rate == 0, "Browsing a folder started audio")
        video.togglePlayback()
        try await wait("Video clock did not advance") { player.currentTime().seconds > 0.05 }
        video.setSuspended(true)
        precondition(player.rate == 0)
        video.setSuspended(false)
        try await wait("Suspension did not resume") { player.rate > 0 }
        video.togglePlayback()
        video.setSuspended(true)
        video.setSuspended(false)
        precondition(player.rate == 0, "A deliberately paused video resumed")
        video.togglePlayback()
        try await wait("Video did not reach the end") { player.rate == 0 && player.currentTime().seconds >= 0.99 }
        video.togglePlayback()
        try await wait("Replay did not rewind") { player.rate > 0 && player.currentTime().seconds < 0.5 }
        video.stop()
        precondition(retained == nil && player.currentItem == nil && video.url == nil)
    }

    @MainActor
    private static func checkLivePhoto(_ url: URL) async throws {
        let live = VideoPlaybackController()
        defer { live.stop() }
        live.load(url: url, livePhoto: true)
        precondition(live.phase == .idle && live.player == nil, "Motion loaded before play was requested")
        live.togglePlayback()
        live.togglePlayback()
        precondition(live.phase == .idle)
        live.togglePlayback()
        try await wait("Live Photo did not start") { live.phase == .ready && live.player?.rate == 1 }
        try await wait("Still did not return after motion") { live.phase == .idle }
        precondition(live.url == url && live.player == nil)
        live.togglePlayback()
        try await wait("Live Photo did not replay") { live.phase == .ready }
        live.togglePlayback()
        precondition(live.phase == .idle && live.player == nil)
    }

    @MainActor
    private static func checkNavigation(_ movie: URL, _ video: URL, _ invalid: URL) async throws {
        let transport = VideoPlaybackController()
        defer { transport.stop() }
        transport.load(url: invalid)
        try await wait("Unreadable movie never failed") { transport.phase == .failed }
        transport.load(url: invalid, livePhoto: true)
        transport.togglePlayback()
        try await wait("Broken Live motion never failed") { transport.phase == .failed }
        precondition(transport.player == nil)
        for _ in 0..<10 {
            transport.load(url: movie, livePhoto: true)
            transport.togglePlayback()
            transport.load(url: invalid)
        }
        let previousVisit = UUID()
        transport.load(url: video, visit: previousVisit)
        transport.load(url: video)
        transport.stop(ifCurrent: previousVisit)
        transport.togglePlayback()
        try await wait("A stale visit cancelled playback") { transport.phase == .ready && transport.player?.rate == 1 }
        precondition((transport.player?.currentItem?.asset as? AVURLAsset)?.url == video)
    }
}
