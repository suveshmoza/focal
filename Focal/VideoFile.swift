import AVFoundation
import UniformTypeIdentifiers

enum VideoFile {
    static let types: [(identifier: String, extensions: [String])] = [
        (UTType.quickTimeMovie.identifier, ["mov"]),
        (UTType.mpeg4Movie.identifier, ["mp4"]),
        ("com.apple.m4v-video", ["m4v"])
    ]

    static func contains(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return types.contains { $0.extensions.contains(ext) }
    }

    struct Metadata {
        let uprightSize: CGSize
        let duration: Double
        let creationDate: Date?
        let contentIdentifier: String?
    }

    // The scanner and Info reader have dedicated background workers. Read
    // the local movie header once, without decoding a frame or its audio.
    static func metadata(_ url: URL) -> Metadata? {
        guard url.isFileURL else { return nil }
        let movie = AVMutableMovie(url: url)
        guard let track = movie.tracks(withMediaType: .video).first else { return nil }
        let size = CGRect(origin: .zero, size: track.naturalSize).applying(track.preferredTransform).size
        let duration = movie.duration.seconds
        guard size.width > 0, size.width < CGFloat(Int.max), size.height > 0, size.height < CGFloat(Int.max),
              duration.isFinite, duration > 0 else { return nil }
        let id = movie.metadata.first { $0.identifier == .quickTimeMetadataContentIdentifier }
        let identifier = (id?.mutableCopy() as? AVMutableMetadataItem)?.value as? String
        let creation = (movie.creationDate?.mutableCopy() as? AVMutableMetadataItem)?.value
        let date = creation as? Date ?? (creation as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
        return Metadata(uprightSize: size, duration: duration, creationDate: date, contentIdentifier: identifier)
    }

    private static let posters = PosterDecoder()

    static func poster(url: URL, pixels: Int) async throws -> CGImage {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        return try await posters.decode(url, pixels: pixels)
    }

    // Limit simultaneous video decoders independently of the photo workers.
    // Cancelled tiles skip AVFoundation entirely when their turn arrives.
    private actor PosterDecoder {
        private var permits = 2
        private var waiting = [CheckedContinuation<Void, Never>]()

        func decode(_ url: URL, pixels: Int) async throws -> CGImage {
            try Task.checkCancellation()
            if permits > 0 { permits -= 1 }
            else { await withCheckedContinuation { waiting.append($0) } }
            defer {
                if waiting.isEmpty { permits += 1 }
                else { waiting.removeFirst().resume() }
            }
            try Task.checkCancellation()
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            let edge = max(1, pixels)
            generator.maximumSize = CGSize(width: edge, height: edge)
            return try await withTaskCancellationHandler {
                try await generator.image(at: .zero).image
            } onCancel: {
                generator.cancelAllCGImageGeneration()
            }
        }
    }
}
