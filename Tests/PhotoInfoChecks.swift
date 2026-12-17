import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct PhotoInfoChecks {
    static func main() async throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }

        let original = directory.appendingPathComponent("Portrait.jpg")
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: CGImagePropertyOrientation.right.rawValue,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Focal", kCGImagePropertyTIFFModel: "Focal 1"],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2025:09:10 12:13:14",
                kCGImagePropertyExifLensModel: "Prime",
                kCGImagePropertyExifFNumber: 2,
                kCGImagePropertyExifFocalLength: 35,
                kCGImagePropertyExifExposureTime: 1.0 / 125,
                kCGImagePropertyExifISOSpeedRatings: [200]
            ] as [CFString: Any]
        ]
        try write(original, type: .jpeg, properties: properties)
        let bytes = try Data(contentsOf: original)
        let reader = PhotoInfoReader.shared
        let info = try await reader.read(original)
        precondition(info.url == original && info.type == .jpeg)
        precondition(info.size == CGSize(width: 20, height: 40), "Dimensions must follow camera orientation")
        precondition(info.bytes == bytes.count && info.created != nil && info.modified != nil)
        let camera = Dictionary(uniqueKeysWithValues: info.camera)
        precondition(camera["Camera"] == "Focal 1" && camera["Lens"] == "Prime" && camera["Taken"] != nil)
        precondition(camera["Aperture"] == "ƒ/2" && camera["Focal length"] == "35 mm")
        precondition(camera["Shutter"] == "1/125 s" && camera["ISO"] == "200")
        let alternate = CameraMetadata([kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifISOSpeed: 640,
            kCGImagePropertyExifLensMake: " Focal ",
            kCGImagePropertyExifLensModel: "Prime"
        ] as [CFString: Any]])
        precondition(alternate.iso == 640 && alternate.lens == "Focal Prime",
                     "Metadata search and Info must agree on lens make and fallback ISO")
        let unchanged = try Data(contentsOf: original)
        precondition(unchanged == bytes)

        try (original as NSURL).setResourceValue(["Red", "Blue"], forKey: .tagNamesKey)
        let refreshed = try await reader.read(original)
        precondition(Set(refreshed.finderTags) == ["Red", "Blue"], "Info reads Finder tags outside the library")

        let plain = directory.appendingPathComponent("Plain.png")
        try write(plain, type: .png, properties: [:])
        let next = try await reader.read(plain)
        precondition(next.type == .png && next.size == CGSize(width: 40, height: 20))
        precondition(next.camera.isEmpty && next.finderTags.isEmpty, "Missing metadata must not inherit previous fields")

        let broken = directory.appendingPathComponent("Broken.jpg")
        try Data([1, 2, 3]).write(to: broken)
        let partial = try await reader.read(broken)
        precondition(partial.bytes == 3 && partial.size == nil && partial.camera.isEmpty)
        let missing = try await reader.read(directory.appendingPathComponent("Missing.jpg"))
        precondition(missing.bytes == nil && missing.type == nil && missing.size == nil)

        let video = directory.appendingPathComponent("Portrait.mov")
        try await VideoFixture.write(video, portrait: true)
        try (video as NSURL).setResourceValue(["Blue", "Green"], forKey: .tagNamesKey)
        let combined = try await reader.read(original, motion: video)
        precondition(combined.finderTags == ["Blue", "Green", "Red"], "Combine tags when a Live Photo opens outside the library")
        let clip = try await reader.read(video)
        precondition(clip.type == .quickTimeMovie && clip.size == CGSize(width: 96, height: 128))
        precondition(abs((clip.duration ?? 0) - 1) < 0.1 && clip.camera.isEmpty && info.duration == nil)

        do {
            _ = try await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await reader.read(original)
            }.value
            preconditionFailure("A superseded metadata request must cancel")
        } catch is CancellationError {}
        print("Photo info, EXIF, orientation, missing files, and cancellation passed.")
    }

    private static func write(_ url: URL, type: UTType, properties: [CFString: Any]) throws {
        let context = CGContext(data: nil, width: 40, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let image = context?.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        if !CGImageDestinationFinalize(destination) { throw CocoaError(.fileWriteUnknown) }
    }
}
