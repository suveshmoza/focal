import CoreGraphics
import Foundation
import ImageIO

@main
private struct PlaybackChecks {
    private struct Failure: Error { let message: String }

    @MainActor
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }

        let gif = folder.appendingPathComponent("Animation.GIF")
        let webP = folder.appendingPathComponent("Animation.webp")
        let still = folder.appendingPathComponent("Single.gif")
        let broken = folder.appendingPathComponent("Broken.webp")
        try AnimationFixture.gif(loops: 1).write(to: gif)
        try AnimationFixture.webp(loops: 2).write(to: webP)
        // Stop immediately after the first frame and append the GIF trailer.
        try (AnimationFixture.gif().prefix(82) + [0x3b]).write(to: still)
        try Data("Unreadable".utf8).write(to: broken)
        for url in [gif, webP] {
            try await checkSource(url)
            try await checkFinitePlayback(url)
        }
        try await checkOrientation(folder.appendingPathComponent("Sideways.webp"))
        try AnimationFixture.gif().write(to: gif)
        try AnimationFixture.webp().write(to: webP)
        try await checkControls(gif, webP)
        try await checkNavigation(gif, webP, still, broken)
        print("GIF and WebP composition, frame timing, replay, pause, suspension and cancellation passed.")
    }

    private static func checkOrientation(_ url: URL) async throws {
        try AnimationFixture.sidewaysWebP().write(to: url)
        let file = try ImageFile(url)
        guard let source = await AnimatedImageSource(url: url) else { throw Failure(message: "Missing rotated source") }
        let original = try file.animationFrame(at: 2)
        let preview = try await source.decode(2, pixels: 12)
        precondition(original.width == 16 && original.height == 24)
        precondition(preview.image.width == 8 && preview.image.height == 12)
        precondition(preview.duration > .milliseconds(149) && preview.duration < .milliseconds(151))
    }

    private static func checkSource(_ url: URL) async throws {
        let file = try ImageFile(url)
        precondition(file.isAnimated)
        guard let source = await AnimatedImageSource(url: url) else { throw Failure(message: "Expected animation") }
        precondition(source.count == 3 && source.passes == 2)
        for index in [2, 0, 1, 2, 1] {
            let original = try file.animationFrame(at: index)
            let smaller = try await source.decode(index, pixels: 12)
            precondition(original.width == 24 && original.height == 16)
            precondition(smaller.image.width == 12 && smaller.image.height == 8)
            let expected = Duration.milliseconds((index + 1) * 50)
            precondition((expected - .milliseconds(1)...expected + .milliseconds(1)).contains(smaller.duration))
            for image in [original, smaller.image] {
                let bitmap = CGContext(data: nil, width: 24, height: 16, bitsPerComponent: 8, bytesPerRow: 96,
                                       space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                bitmap.draw(image, in: CGRect(x: 0, y: 0, width: 24, height: 16))
                func color(_ x: Int) -> [UInt8] {
                    let bytes = bitmap.data!.assumingMemoryBound(to: UInt8.self)
                    return (0..<4).map { bytes[96 * 8 + 4 * x + $0] }
                }
                let red: [UInt8] = [255, 0, 0, 255]
                precondition(color(4) == red, "Partial frames lost the original left edge")
                precondition(color(12) == [red, [0, 255, 0, 255], [0, 0, 0, 0]][index], "Frame disposal")
                precondition(color(20) == (index == 2 ? [0, 0, 255, 255] : red))
            }
        }
        for invalid in [-1, 3] {
            do {
                _ = try file.animationFrame(at: invalid)
                throw Failure(message: "Invalid frame accepted")
            } catch ImagePipeline.Failure.unreadable {}
        }
    }

    @MainActor
    private static func wait(_ message: String, until test: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !test() {
            guard ContinuousClock.now < end else { throw Failure(message: message) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor
    private static func checkFinitePlayback(_ url: URL) async throws {
        let player = ImagePlaybackController()
        defer { player.stop() }
        var frames = [Int]()
        let start = ContinuousClock.now
        player.load(url: url, pixels: 1200, autoplay: true) { current, index, image in
            precondition(current == url && image.width == 24)
            frames.append(index)
        }
        try await wait("Playback did not finish") { player.finished }
        precondition(frames == [0, 1, 2, 0, 1, 2])
        precondition(start.duration(to: .now) >= .milliseconds(590), "Last frame ended too soon")
        precondition(player.isPrepared && !player.isPlaying && player.frameIndex == 2)
        player.togglePlayback()
        try await wait("Replay did not begin") { frames.count >= 7 }
        precondition(frames[6] == 0 && !player.finished && player.isPlaying)
    }

    @MainActor
    private static func checkControls(_ gif: URL, _ webP: URL) async throws {
        let player = ImagePlaybackController()
        defer { player.stop() }
        var frames = [Int]()
        player.load(url: gif, pixels: 12, autoplay: false) { _, index, _ in frames.append(index) }
        try await wait("Poster missing") { player.isPrepared }
        precondition(player.isAnimated && !player.isPlaying && frames == [0])
        player.togglePlayback()
        try await wait("Infinite playback stopped") { frames.count >= 5 }
        player.pause()
        let paused = player.frameIndex
        let last = frames.count
        player.setSuspended(true)
        player.setSuspended(false)
        try await Task.sleep(for: .milliseconds(175))
        precondition(frames.count == last && !player.isPlaying, "Interrupted a user pause")
        player.updatePixels(24)
        player.updatePixels(24)
        try await wait("Paused frame not sharpened") { player.frame?.width == 24 }
        precondition(player.frameIndex == paused && frames.count == last + 1)
        player.setSuspended(true)
        frames.removeAll()
        player.load(url: webP, pixels: 24, autoplay: true) { _, index, _ in frames.append(index) }
        try await wait("Suspended poster missing") { player.isPrepared }
        try await Task.sleep(for: .milliseconds(100))
        precondition(!player.isPlaying && frames == [0])
        player.setSuspended(false)
        player.setSuspended(false)
        player.updatePixels(12)
        try await wait("Playback did not continue while resizing") { frames.count >= 4 && player.frame?.width == 12 }
        player.setSuspended(true)
        let suspended = frames.count
        try await Task.sleep(for: .milliseconds(175))
        precondition(frames.count == suspended && !player.isPlaying)
        player.setSuspended(false)
        try await wait("Playback did not resume") { frames.count > suspended }
    }

    @MainActor
    private static func checkNavigation(_ gif: URL, _ webP: URL, _ still: URL, _ broken: URL) async throws {
        final class Grant: Sendable {}
        let player = ImagePlaybackController()
        var frames = [Int]()
        player.load(url: gif, pixels: 12, autoplay: true) { _, index, _ in frames.append(index) }
        try await wait("Initial frame not rendered") { player.isPlaying }
        let count = frames.count
        for index in 0..<20 {
            player.load(url: index.isMultiple(of: 2) ? webP : gif, pixels: 12, autoplay: true) { _, _, _ in
                preconditionFailure("Cancelled playback reached the image surface")
            }
        }
        weak var retained: Grant?
        do {
            let grant = Grant()
            retained = grant
            player.load(url: gif, pixels: 12, autoplay: false, access: [grant]) { _, _, _ in }
        }
        try await wait("Last selection lost") { player.isPrepared }
        try await Task.sleep(for: .milliseconds(100))
        precondition(player.url == gif && player.frameIndex == 0 && frames.count == count && retained != nil)
        player.stop()
        try await wait("Grant not released") { retained == nil }
        precondition(player.url == nil && player.frame == nil && !player.isAnimated && !player.isPrepared)
        let single = try ImageFile(still)
        precondition(!single.isAnimated)
        for url in [still, broken] {
            player.load(url: url, pixels: 12, autoplay: true) { _, _, _ in preconditionFailure("Not an animation") }
            try await wait("Missing inspection result") { player.isPrepared }
            precondition(!player.isAnimated && !player.isPlaying && player.frame == nil)
        }
    }
}
