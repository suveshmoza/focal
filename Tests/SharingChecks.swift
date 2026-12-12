import AppKit
import ImageIO
import UniformTypeIdentifiers

extension PhotoActionChecks {
    @MainActor static func checkSharing(_ directory: URL) async throws {
        let heic = directory.appendingPathComponent("Original.heic")
        let jpeg = directory.appendingPathComponent("Portrait.jpg")
        let png = directory.appendingPathComponent("Transparent.png")
        try writeShareFixture(heic, type: .heic)
        try writeShareFixture(jpeg, type: .jpeg)
        try writeShareFixture(png, type: .png)
        let originals = try [heic, jpeg, png].map { try Data(contentsOf: $0) }

        let original = PhotoShare.provider(for: PhotoActionTarget(url: heic, edit: PhotoEdit()))
        let unchanged = try await sharedBytes(original)
        precondition(unchanged == originals[0], "Sharing an unedited HEIC must preserve its original bytes")

        var crop = PhotoEdit()
        crop.crop(to: CGRect(x: 0, y: 0, width: 0.5, height: 1))
        let portrait = PhotoShare.provider(for: PhotoActionTarget(url: jpeg, edit: crop))
        let data = try await sharedBytes(portrait)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any]
        else { preconditionFailure("Expected an edited JPEG with EXIF and GPS") }
        precondition(image.width == 40 && image.height == 128, "Crop must follow EXIF orientation")
        precondition((properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        precondition(exif[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:08:10 12:13:14")
        precondition(gps[kCGImagePropertyGPSLatitude] as? Double == 12.5)
        precondition(gps[kCGImagePropertyGPSLongitude] as? Double == 35.25)

        let rotated = PhotoShare.provider(for: PhotoActionTarget(url: png, edit: PhotoEdit(geometry: [.rotateRight])))
        let transparent = try await sharedBytes(rotated)
        guard let output = CGImageSourceCreateWithData(transparent as CFData, nil),
              CGImageSourceGetType(output) as String? == UTType.png.identifier,
              let bitmap = NSBitmapImageRep(data: transparent),
              let color = bitmap.colorAt(x: 10, y: 10)
        else { preconditionFailure("Expected a PNG for a transparent edit") }
        precondition(bitmap.pixelsWide == 80 && bitmap.pixelsHigh == 128)
        precondition(abs(color.alphaComponent - 0.5) < 0.01, "Sharing flattened a translucent pixel")
        let after = try [heic, jpeg, png].map { try Data(contentsOf: $0) }
        precondition(after == originals, "Sharing modified a source file")

        // The service requests its file later, when the source may have disappeared.
        let missing = PhotoShare.provider(for: PhotoActionTarget(url: jpeg, edit: crop))
        try FileManager.default.removeItem(at: jpeg)
        do {
            _ = try await sharedBytes(missing)
            preconditionFailure("A missing source must fail at load time")
        } catch {}
    }

    private static func sharedBytes(_ provider: NSItemProvider) async throws -> Data {
        guard let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) })
        else { preconditionFailure("No image representation registered") }
        return try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                // The provider's temporary URL is valid only inside this callback.
                continuation.resume(with: Result {
                    if let error { throw error }
                    guard let url else { throw CocoaError(.fileReadUnknown) }
                    return try Data(contentsOf: url)
                })
            }
        }
    }

    private static func writeShareFixture(_ url: URL, type: UTType) throws {
        let alpha: CGImageAlphaInfo = type == .png ? .premultipliedLast : .noneSkipLast
        guard let context = CGContext(data: nil, width: 128, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: alpha.rawValue)
        else { throw CocoaError(.fileWriteUnknown) }
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: type == .png ? 0.5 : 1)
        context.fill(CGRect(x: 0, y: 0, width: 128, height: 80))
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        let metadata: [CFString: Any] = [
            kCGImagePropertyOrientation: type == .jpeg ? 6 : 1,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:08:10 12:13:14"],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 35.25, kCGImagePropertyGPSLongitudeRef: "E"
            ] as [CFString: Any]
        ]
        CGImageDestinationAddImage(destination, image, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
