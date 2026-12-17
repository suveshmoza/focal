import Combine
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension ImageFile {
    var isAnimated: Bool {
        guard CGImageSourceGetCount(source) > 1, let type = CGImageSourceGetType(source) as String? else { return false }
        return type == UTType.gif.identifier || type == UTType.webP.identifier
    }

    /// Image I/O composites partial frames and applies disposal rules even for
    /// random access. Omit the pixel limit when copying, printing or exporting.
    func animationFrame(at index: Int, pixels: Int? = nil) throws -> CGImage {
        guard isAnimated, (0..<CGImageSourceGetCount(source)).contains(index) else {
            throw ImagePipeline.Failure.unreadable
        }
        // Image I/O's thumbnail path can retain dozens of expanded frames.
        // Let Core Image resize each composite instead, then drop its cache.
        defer { CGImageSourceRemoveCacheAtIndex(source, index) }
        guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else {
            throw ImagePipeline.Failure.unreadable
        }
        if pixels == nil && orientation == .up { return image }
        let upright = CIImage(cgImage: image).oriented(orientation)
        return try ImagePipeline.shared.render(PhotoEdit(), image: upright, space: image.colorSpace,
                                               export: ExportOptions(maxLongEdge: pixels))
    }
}

// A cancelled Image I/O call can still be decoding a large canvas. Serialize
// reads across visits so rapid navigation never queues multiple such buffers.
@globalActor
actor AnimationDecoder {
    static let shared = AnimationDecoder()
}

@AnimationDecoder
final class AnimatedImageSource {
    struct Frame {
        let index: Int
        let image: CGImage
        let duration: Duration
    }

    nonisolated let count: Int
    nonisolated let passes: Int?
    nonisolated let fullSize: Int
    private let gif: Bool
    private let file: ImageFile
    private let access: [any Sendable]

    init?(url: URL, access: [any Sendable] = [], expectedSource: ImageSourceVersion? = nil) {
        guard !Task.isCancelled, expectedSource == nil || expectedSource == ImageSourceVersion(url),
              let file = try? ImageFile(url), file.isAnimated,
              expectedSource == nil || expectedSource == ImageSourceVersion(url) else { return nil }
        self.file = file
        self.access = access
        fullSize = Int(max(file.uprightSize.width, file.uprightSize.height))
        count = CGImageSourceGetCount(file.source)
        gif = CGImageSourceGetType(file.source) as String? == UTType.gif.identifier
        let properties = CGImageSourceCopyProperties(file.source, nil) as? [CFString: Any]
        let info = properties?[gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyWebPDictionary] as? [CFString: Any]
        // Image I/O normalizes GIF repeats to a total play count, like WebP.
        // An explicit zero means infinite playback.
        let loops = info?[gif ? kCGImagePropertyGIFLoopCount : kCGImagePropertyWebPLoopCount] as? Int ?? 1
        passes = loops == 0 ? nil : loops
    }

    func decode(_ index: Int, pixels: Int) throws -> Frame {
        try Task.checkCancellation()
        return try autoreleasepool {
            let image = try file.animationFrame(at: index, pixels: pixels)
            let properties = CGImageSourceCopyPropertiesAtIndex(file.source, index, nil) as? [CFString: Any]
            let info = properties?[gif ? kCGImagePropertyGIFDictionary : kCGImagePropertyWebPDictionary] as? [CFString: Any]
            let delay = info?[gif ? kCGImagePropertyGIFUnclampedDelayTime : kCGImagePropertyWebPUnclampedDelayTime] as? Double
                ?? info?[gif ? kCGImagePropertyGIFDelayTime : kCGImagePropertyWebPDelayTime] as? Double
                ?? 0.1
            // A malformed or zero delay must never create a busy loop.
            let seconds = delay.isFinite && delay > 0 ? max(1.0 / 120, delay) : 0.1
            return Frame(index: index, image: image, duration: .seconds(seconds))
        }
    }

    func firstReadable(pixels: Int) -> Frame? {
        for index in 0..<count {
            if Task.isCancelled { return nil }
            if let frame = try? decode(index, pixels: pixels) { return frame }
        }
        return nil
    }
}

@MainActor
final class ImagePlaybackController: ObservableObject {
    @Published private(set) var url: URL?
    @Published private(set) var isPrepared = false
    @Published private(set) var isAnimated = false
    @Published private(set) var isPlaying = false
    @Published private(set) var finished = false

    // Only the image surface needs updating for each decoded frame.
    private(set) var frameIndex = 0
    private(set) var frame: CGImage?
    private var onFrame: (@MainActor (URL, Int, CGImage) -> Void)?
    private var source: AnimatedImageSource?
    private var task: Task<Void, Never>?
    private var pixels = 0
    private var displayedPixels = 0
    private var pass = 1
    private var wantsPlayback = false
    private var suspended = false
    private var remaining = Duration.zero
    private var deadline: ContinuousClock.Instant?

    deinit { task?.cancel() }

    func load(url: URL, pixels: Int, autoplay: Bool, access: [any Sendable] = [],
              expectedSource: ImageSourceVersion? = nil,
              onFrame: @escaping @MainActor (URL, Int, CGImage) -> Void) {
        stop()
        self.url = url
        self.pixels = max(1, pixels)
        wantsPlayback = autoplay
        task = Task { [weak self] in
            let source = await AnimatedImageSource(url: url, access: access, expectedSource: expectedSource)
            guard !Task.isCancelled, let self else { return }
            guard let source else {
                isPrepared = true
                return
            }
            self.source = source
            self.onFrame = onFrame
            self.pixels = min(self.pixels, source.fullSize)
            isAnimated = true
            request(0)
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        source = nil
        onFrame = nil
        frame = nil
        frameIndex = 0
        pass = 1
        deadline = nil
        remaining = .zero
        wantsPlayback = false
        if isPlaying { isPlaying = false }
        if finished { finished = false }
        if isPrepared { isPrepared = false }
        if isAnimated { isAnimated = false }
        if url != nil { url = nil }
    }

    func updatePixels(_ pixels: Int) {
        let target = min(max(1, pixels), source?.fullSize ?? Int.max)
        guard target != self.pixels else { return }
        self.pixels = target
        // While playing, the next decode picks up the new size without
        // resetting the clock or starving playback during a continuous pinch.
        if !isPlaying, frame != nil { request(frameIndex) }
    }

    func togglePlayback() {
        if wantsPlayback { pause() } else { play() }
    }

    func play() {
        guard url != nil, !wantsPlayback else { return }
        wantsPlayback = true
        if finished {
            finished = false
            pass = 1
            request(0)
        } else {
            syncPlayback()
        }
    }

    func pause() {
        wantsPlayback = false
        syncPlayback()
    }

    func setSuspended(_ suspended: Bool) {
        guard self.suspended != suspended else { return }
        self.suspended = suspended
        syncPlayback()
    }

    private func syncPlayback() {
        let active = wantsPlayback && !suspended && frame != nil
        guard isPlaying != active else { return }
        isPlaying = active
        if active {
            advance()
        } else if let deadline {
            remaining = max(.zero, ContinuousClock.now.duration(to: deadline))
            self.deadline = nil
            task?.cancel()
            if displayedPixels != pixels { request(frameIndex) }
        }
    }

    private func advance() {
        guard let source, isPlaying else { return }
        let wraps = frameIndex + 1 == source.count
        let ending = wraps && source.passes == pass
        request(ending ? nil : (wraps ? 0 : frameIndex + 1), at: .now + remaining)
    }

    /// Keep one displayed and one pending frame. Decode ahead of the deadline
    /// so reading time does not increase the requested frame duration.
    private func request(_ index: Int?, at deadline: ContinuousClock.Instant? = nil) {
        guard let source else { return }
        task?.cancel()
        self.deadline = deadline
        task = Task { [weak self, pixels] in
            do {
                let next: AnimatedImageSource.Frame?
                if let index { next = try await source.decode(index, pixels: pixels) }
                else { next = nil } // Hold the final frame for its full duration.
                if let deadline { try await Task.sleep(until: deadline, clock: .continuous) }
                guard !Task.isCancelled, let self else { return }
                self.deadline = nil
                guard let next else {
                    finished = true
                    wantsPlayback = false
                    isPlaying = false
                    if displayedPixels != self.pixels { request(frameIndex) }
                    return
                }
                if deadline != nil && next.index == 0 { pass += 1 }
                if frame == nil || frameIndex != next.index { remaining = next.duration }
                display(next, pixels: pixels)
                guard !Task.isCancelled else { return }
                if !isPlaying && self.pixels != pixels {
                    request(next.index)
                } else if isPlaying {
                    advance()
                } else {
                    syncPlayback()
                }
            } catch {
                guard !Task.isCancelled else { return }
                let fallback = await source.firstReadable(pixels: pixels)
                guard !Task.isCancelled, let self else { return }
                self.deadline = nil
                wantsPlayback = false
                isPlaying = false
                if let fallback {
                    remaining = fallback.duration
                    display(fallback, pixels: pixels)
                } else {
                    isPrepared = true
                }
            }
        }
    }

    private func display(_ next: AnimatedImageSource.Frame, pixels: Int) {
        guard let url else { return }
        frameIndex = next.index
        frame = next.image
        displayedPixels = pixels
        if !isPrepared { isPrepared = true }
        onFrame?(url, frameIndex, next.image)
    }
}
