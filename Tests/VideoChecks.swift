import AVFoundation
import Foundation

@main
private struct VideoChecks {
    private struct Failure: Error { let message: String }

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
        print("Video metadata and poster checks passed.")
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
}
