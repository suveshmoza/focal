import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct ImageChecks {
    struct CheckError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw CheckError(message: message) }
    }

    static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

    static func createPhoto(_ url: URL, type: UTType, width: Int, height: Int,
                            orientation: CGImagePropertyOrientation = .up, grayscale: Bool = false,
                            alpha: CGFloat = 1) throws {
        let alphaInfo: CGImageAlphaInfo = alpha < 1 ? .premultipliedLast : .noneSkipLast
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: rgb, bitmapInfo: alphaInfo.rawValue) else {
            throw CheckError(message: "Cannot allocate fixture")
        }
        let hw = CGFloat(width) / 2, hh = CGFloat(height) / 2
        let colors: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = grayscale ? [
            (0.25, 0.25, 0.25, 0, hh), (0.75, 0.75, 0.75, hw, hh),
            (0.5, 0.5, 0.5, 0, 0), (1, 1, 1, hw, 0)
        ] : [
            (1, 0, 0, 0, hh), (0, 1, 0, hw, hh), (0, 0, 1, 0, 0), (1, 1, 0, hw, 0)
        ]
        for (r, g, b, x, y) in colors {
            ctx.setFillColor(red: r, green: g, blue: b, alpha: alpha)
            ctx.fill(CGRect(x: x, y: y, width: hw, height: hh))
        }
        guard let image = ctx.makeImage(), let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else { throw CheckError(message: "Cannot encode fixture: " + type.identifier) }
        let props: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation.rawValue,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Focal", kCGImagePropertyTIFFModel: "Camera"],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2026:08:10 12:13:14", kCGImagePropertyExifLensModel: "Prime"
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 35.25, kCGImagePropertyGPSLongitudeRef: "E"
            ] as [CFString: Any]
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        try check(CGImageDestinationFinalize(dest), "Encoding " + type.identifier)
    }

    static func sample(_ image: CGImage, _ x: Double, _ y: Double, includeAlpha: Bool = false) throws -> [Int] {
        let pixelRect = CGRect(x: floor(x * Double(image.width)), y: floor(y * Double(image.height)), width: 1, height: 1)
        guard let pixel = image.cropping(to: pixelRect) else { throw CheckError(message: "Missing sample") }
        var buffer = [UInt8](repeating: 0, count: 4)
        try buffer.withUnsafeMutableBytes {
            guard let ctx = CGContext(data: $0.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                      space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw CheckError(message: "Cannot allocate sample") }
            ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return buffer.prefix(includeAlpha ? 4 : 3).map(Int.init)
    }

    static func quadrantNames(_ image: CGImage) throws -> String {
        let swatches = [("R", [255, 0, 0]), ("G", [0, 255, 0]), ("B", [0, 0, 255]), ("Y", [255, 255, 0])]
        var names = ""
        for (x, y) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
            let color = try sample(image, x, y)
            guard let match = swatches.min(by: { a, b in
                zip(a.1, color).reduce(0) { $0 + abs($1.0 - $1.1) } < zip(b.1, color).reduce(0) { $0 + abs($1.0 - $1.1) }
            }) else { throw CheckError(message: "Missing color match") }
            names += match.0
        }
        return names
    }

    static func source(_ url: URL) throws -> CGImageSource {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw CheckError(message: "Missing output") }
        return src
    }

    static func checkTones(in dir: URL, pipeline: ImagePipeline) async throws {
        let legacy = Data(#"{"contrast":1.25,"exposure":-0.5,"geometry":[{"rotateRight":{}}],"saturation":0.75}"#.utf8)
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let previous = try decoder.decode(PhotoEdit.self, from: legacy)
        try check(previous == PhotoEdit(geometry: [.rotateRight], exposure: -0.5, contrast: 1.25, saturation: 0.75),
                  "Older edits must load with neutral tone settings")
        try check(try encoder.encode(previous) == legacy, "Existing thumbnail cache keys changed")

        let file = dir.appendingPathComponent("tones.png")
        try createPhoto(file, type: .png, width: 128, height: 80, grayscale: true)
        let original = try Data(contentsOf: file)
        let savedWarmth = PhotoEdit(warmth: 0.35)
        let previousData = try encoder.encode(savedWarmth)
        try check(!String(decoding: previousData, as: UTF8.self).contains("tint")
                  && (try decoder.decode(PhotoEdit.self, from: previousData)) == savedWarmth,
                  "Existing temperature adjustments should keep neutral tint and cache keys")
        for direction in [-1.0, 1.0] {
            for shadows in [true, false] {
                let tones = shadows ? PhotoEdit(shadows: direction) : PhotoEdit(highlights: direction)
                let image = try await pipeline.preview(url: file, edit: tones, pixels: 128)
                let dark = try sample(image, 0.25, 0.25)[0] - 64
                let bright = try sample(image, 0.75, 0.25)[0] - 191
                let middle = try sample(image, 0.25, 0.75)[0] - 128
                try check(Double(shadows ? dark : bright) * direction > 8, "Tone slider direction")
                try check(abs(shadows ? bright : dark) <= 3 && abs(middle) <= 3,
                          "One tone adjustment changed the opposite range or middle gray")
            }
            let temperature = try await pipeline.preview(url: file, edit: PhotoEdit(warmth: direction), pixels: 128)
            let gray = try sample(temperature, 0.25, 0.75)
            try check(Double(gray[0] - gray[2]) * direction > 8, "Incorrect temperature adjustment")
            let tinted = try await pipeline.preview(url: file, edit: PhotoEdit(tint: direction), pixels: 128)
            let color = try sample(tinted, 0.25, 0.75)
            try check(Double((color[0] + color[2]) / 2 - color[1]) * direction > 8,
                      "Tint should shift gray toward green on the left and magenta on the right")
        }
        let edit = PhotoEdit(highlights: -0.4, shadows: 0.7, warmth: 0.8, tint: -0.35)
        try check(try decoder.decode(PhotoEdit.self, from: encoder.encode(edit)) == edit, "Tone settings did not persist")
        let preview = try await pipeline.preview(url: file, edit: edit, pixels: 128)
        let thumbnail = try await pipeline.thumbnail(url: file, modified: .distantPast, edit: edit, pixels: 64)
        let copy = dir.appendingPathComponent("tones-edited.png")
        try await pipeline.export(url: file, edit: edit, to: copy)
        let exported = try await pipeline.preview(url: copy, edit: PhotoEdit(), pixels: 128)
        try check(preview.width == 128 && preview.height == 80 && exported.width == 128 && exported.height == 80,
                  "Tone edits changed the image dimensions")
        try check(thumbnail.width == 64 && thumbnail.height == 40, "Tone edits changed the thumbnail dimensions")
        for x in [0.25, 0.75] {
            let expected = try sample(preview, x, 0.25)
            for image in [thumbnail, exported] {
                let actual = try sample(image, x, 0.25)
                try check(zip(expected, actual).allSatisfy { abs($0 - $1) <= 2 }, "Tone preview and output differ")
            }
        }
        try check(try Data(contentsOf: file) == original, "Tone edits changed the original")
    }

    static func allocatedBytes(_ file: URL) throws -> Int {
        let values = try file.resourceValues(forKeys: [.fileAllocatedSizeKey, .fileSizeKey])
        return values.fileAllocatedSize ?? values.fileSize ?? 0
    }

    static func checkThumbnailBudget(in dir: URL, fullSize: Bool) async throws {
        let fm = FileManager.default
        let cache = dir.appendingPathComponent("budget", isDirectory: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        func slot(_ number: Int) -> URL {
            cache.appendingPathComponent(String(format: "%064x", number))
        }
        // Run at filesystem block scale by default. Pass --cache-budget to
        // exercise the production 256 MiB budget with actual 8 MiB files.
        let data = Data(repeating: 42, count: fullSize ? 8 * 1024 * 1024 : 1)
        func fill(_ indices: Range<Int>) throws {
            for index in indices {
                try data.write(to: slot(index))
                try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(index))],
                                     ofItemAtPath: slot(index).path)
            }
        }
        try fill(0..<25)
        let unit = try allocatedBytes(slot(0))
        let pipeline = fullSize ? ImagePipeline(thumbnailDirectory: cache)
            : ImagePipeline(thumbnailDirectory: cache, diskLimit: unit * 32)
        try check(unit > 0 && (!fullSize || unit == data.count), "Unexpected fixture allocation")
        await pipeline.maintainThumbnailCache()
        try check(try await pipeline.thumbnailCacheSize() == 25 * unit, "Maintenance evicted below the limit")
        try fill(25..<32)
        await pipeline.maintainThumbnailCache()
        try check(try await pipeline.thumbnailCacheSize() == 32 * unit, "Maintenance evicted at the limit")
        try fill(32..<33)
        let unrelated = cache.appendingPathComponent("notes")
        try data.write(to: unrelated)
        try fm.createSymbolicLink(at: slot(33), withDestinationURL: unrelated)
        try fm.linkItem(at: unrelated, to: slot(34))
        await pipeline.maintainThumbnailCache()
        try check(try await pipeline.thumbnailCacheSize() == 24 * unit, "Over-budget cache missed its 75% target")
        for index in 0..<35 {
            try check(fm.fileExists(atPath: slot(index).path) == (index >= 9), "Eviction removed the wrong file")
        }
        try await pipeline.clearThumbnailCache()
        try check([slot(33), slot(34), unrelated].allSatisfy { fm.fileExists(atPath: $0.path) }, "Clearing followed a link")
        // The shared pipeline must be able to publish its first grid tile
        // before it measures or trims an already over-budget directory.
        let photo = dir.appendingPathComponent("first-grid.jpg")
        try createPhoto(photo, type: .jpeg, width: 128, height: 96)
        try fill(0..<3)
        let startup = ImagePipeline(thumbnailDirectory: cache, diskLimit: 2 * unit, deferInitialMaintenance: true)
        let tile = try await startup.thumbnail(url: photo, modified: Date(), edit: PhotoEdit(), pixels: 128)
        try check(tile.width == 128 && fm.fileExists(atPath: slot(0).path), "First grid tile waited on eviction")
        await startup.maintainThumbnailCache()
        try check(try await startup.thumbnailCacheSize() <= 2 * unit, "Launch maintenance skipped existing previews")
        try check(!fm.fileExists(atPath: slot(0).path), "Launch maintenance left the oldest preview in place")
        try await startup.clearThumbnailCache()
        try fill(0..<4)
        try fm.setAttributes([.immutable: true], ofItemAtPath: slot(0).path)
        defer { try? fm.setAttributes([.immutable: false], ofItemAtPath: slot(0).path) }
        await startup.maintainThumbnailCache()
        try check(try await startup.thumbnailCacheSize() == unit && fm.fileExists(atPath: slot(0).path),
                  "A locked preview blocked eviction of older writable previews")
        if fullSize { print("Thumbnail budget passed. Kept 200 and 256 MiB, trimmed 264 to 192 MiB.") }
    }

    static func checkThumbnailReuse(in dir: URL) async throws {
        let fm = FileManager.default
        let folder = dir.appendingPathComponent("thumbnail-reuse", isDirectory: true)
        let photo = dir.appendingPathComponent("transparent.png")
        let detached = dir.appendingPathComponent("unmounted.png")
        let edit = PhotoEdit(geometry: [.rotateRight])
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try createPhoto(photo, type: .png, width: 1024, height: 768, alpha: 0.5)
        let pipeline = ImagePipeline(thumbnailDirectory: folder)
        func files() throws -> [URL] { try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) }
        @Sendable func load(_ cache: ImagePipeline, _ pixels: Int) async throws -> CGImage {
            try await cache.thumbnail(url: photo, modified: date, edit: edit, pixels: pixels)
        }
        _ = try await load(pipeline, 128)
        let initial = try Data(contentsOf: files()[0])
        async let grid = load(pipeline, 512)
        async let strip = load(pipeline, 192)
        let outputs = try await (grid, strip)
        try check(outputs.0.height == 512 && outputs.1.height == 192, "Concurrent thumbnail dimensions")
        let saved = try files()
        try check(saved.count == 1, "Different sizes created redundant disk thumbnails")
        let shared = saved[0]
        let data = try Data(contentsOf: shared)
        try fm.moveItem(at: photo, to: detached)
        let offline = ImagePipeline(thumbnailDirectory: folder)
        let large = try await load(offline, 512)
        let small = try await load(offline, 192)
        try check(large.height == 512 && small.width == 144 && small.height == 192, "Offline resize lost the largest preview")
        try check(try (126...129).contains(sample(small, 0.25, 0.25, includeAlpha: true)[3]), "Thumbnail reuse lost transparency")
        try check(try Data(contentsOf: shared) == data, "A smaller request overwrote the larger thumbnail")

        // Simulate the old, size-specific property list on a disconnected volume.
        struct LegacyKey: Encodable { let url: URL; let date: Date; let edit: PhotoEdit; let pixels: Int }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        func legacyFile(_ pixels: Int) throws -> URL {
            let key = try encoder.encode(LegacyKey(url: photo, date: date, edit: edit, pixels: pixels))
            return folder.appendingPathComponent(SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined())
        }
        let location = try legacyFile(512)
        var entry = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        entry.removeValue(forKey: "pixels")
        try PropertyListSerialization.data(fromPropertyList: entry, format: .binary, options: 0).write(to: location)
        try fm.removeItem(at: shared)
        let legacy = ImagePipeline(thumbnailDirectory: folder)
        try check(try await load(legacy, 192).height == 192, "Offline filmstrip missed a larger legacy grid preview")
        try check(try await load(legacy, 512).height == 512, "Legacy exact thumbnail missing offline")
        try check(try files().map(\.lastPathComponent) == [location.lastPathComponent],
                  "A disconnected thumbnail was migrated without validation")
        try fm.moveItem(at: detached, to: photo)
        try initial.write(to: legacyFile(128))
        _ = try await load(legacy, 512)
        _ = try await load(legacy, 128)
        try check(try files().map(\.lastPathComponent) == [shared.lastPathComponent],
                  "A validated legacy thumbnail was duplicated or lost")
        _ = try await legacy.thumbnail(url: photo, modified: date, edit: PhotoEdit(), pixels: 192)
        try check(try files().count == 2, "Different edits incorrectly shared a thumbnail")
        async let maintenance: Void = legacy.maintainThumbnailCache()
        try await legacy.clearThumbnailCache()
        await maintenance
        try check(try files().isEmpty, "Background maintenance repopulated a cleared cache")

        // A same-date replacement has a smaller, newer tile. Prefer it over a
        // stale large preview until the drive is reconnected.
        try fm.moveItem(at: photo, to: detached)
        try createPhoto(photo, type: .png, width: 768, height: 1024)
        _ = try await load(legacy, 192)
        try data.write(to: location)
        try fm.moveItem(at: photo, to: dir.appendingPathComponent("replacement.png"))
        let fallback = try await load(legacy, 512)
        try check(fallback.width > fallback.height, "Offline grid used a stale preview of a replaced source")
    }

    static func checkThumbnailCache(in dir: URL) async throws {
        let folder = dir.appendingPathComponent("thumbnail-test", isDirectory: true)
        let pipeline = ImagePipeline(thumbnailDirectory: folder)
        let fm = FileManager.default
        try check(try await pipeline.thumbnailCacheSize() == 0, "A new cache should be empty")
        try await pipeline.clearThumbnailCache()
        try check(!fm.fileExists(atPath: folder.path), "Measuring an empty cache created a directory")

        let photo = dir.appendingPathComponent("thumbnail-source.png")
        try createPhoto(photo, type: .png, width: 640, height: 480)
        let original = try Data(contentsOf: photo)
        let edit = PhotoEdit(geometry: [.rotateRight])
        func thumbnail() async throws -> CGImage {
            try await pipeline.thumbnail(url: photo, modified: .distantPast, edit: edit, pixels: 120)
        }
        let first = try await thumbnail()
        let saved = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        try check(saved.count == 1, "Missing thumbnail on disk")
        let bytes = try allocatedBytes(saved[0])
        let nested = folder.appendingPathComponent(String(repeating: "a", count: 64))
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        let other = folder.appendingPathComponent("Notes.txt")
        try Data("unrelated".utf8).write(to: other)
        let link = folder.appendingPathComponent(String(repeating: "b", count: 64))
        try fm.createSymbolicLink(at: link, withDestinationURL: photo)
        try check(try await pipeline.thumbnailCacheSize() == bytes && bytes > 0, "Incorrect thumbnail storage usage")
        try await pipeline.clearThumbnailCache()
        try check(try await pipeline.thumbnailCacheSize() == 0, "Clearing left cached thumbnails")
        try check(try Data(contentsOf: photo) == original, "Cache management altered the original")
        try check([nested, other, link].allSatisfy { fm.fileExists(atPath: $0.path) }, "Cache management removed unrelated files")
        let rebuilt = try await thumbnail()
        try check(first !== rebuilt && rebuilt.width == 90 && rebuilt.height == 120, "Memory cache or edit survived incorrectly")
        try check(try await pipeline.thumbnailCacheSize() == bytes, "Rebuilding lost cache accounting")
        let alias = dir.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: folder)
        do {
            try await ImagePipeline(thumbnailDirectory: alias).clearThumbnailCache()
            throw CheckError(message: "Clearing followed a symlink to another directory")
        } catch CocoaError.fileReadNoPermission {}
        try check(try await pipeline.thumbnailCacheSize() == bytes, "Clearing a linked directory affected its target")

        // The replacement can arrive before the next scan, with the very same mtime.
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: photo.path)
        _ = try await thumbnail()
        _ = try await pipeline.preview(url: photo, edit: edit, pixels: 120)
        try fm.moveItem(at: photo, to: dir.appendingPathComponent("previous.png"))
        try createPhoto(photo, type: .png, width: 640, height: 480, grayscale: true)
        try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: photo.path)
        let replacement = try await thumbnail()
        let preview = try await pipeline.preview(url: photo, edit: edit, pixels: 120)
        try fm.moveItem(at: photo, to: dir.appendingPathComponent("offline.png"))
        let offline = try await ImagePipeline(thumbnailDirectory: folder)
            .thumbnail(url: photo, modified: .distantPast, edit: edit, pixels: 120)
        for image in [replacement, preview, offline] {
            let rgb = try sample(image, 0.25, 0.25)
            try check(rgb.max()! - rgb.min()! < 10, "Reused a previous file’s pixels after a same-date replacement")
        }
    }

    static func checkExportMetadata(_ original: URL, pipeline: ImagePipeline) async throws {
        let edit = PhotoEdit(geometry: [.rotateRight])
        let combinations = [
            ExportOptions(),
            ExportOptions(includeCameraDetails: false),
            ExportOptions(includeLocation: false),
            ExportOptions(includeCameraDetails: false, includeLocation: false)
        ]
        for ext in ["jpg", "png", "heic", "tiff", "webp"] {
            let copy = original.deletingLastPathComponent().appendingPathComponent("metadata." + ext)
            for options in combinations {
                try await pipeline.export(url: original, edit: edit, to: copy, options: options)
                let output = try ImageFile(copy)
                let tiff = output.properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
                let exif = output.properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
                let gps = output.properties[kCGImagePropertyGPSDictionary] as? [CFString: Any]
                let camera = options.includeCameraDetails
                try check(output.uprightSize == CGSize(width: 80, height: 128), "Incorrect rotated \(ext) dimensions")
                try check(tiff?[kCGImagePropertyTIFFMake] as? String == (camera ? "Focal" : nil)
                          && tiff?[kCGImagePropertyTIFFModel] as? String == (camera ? "Camera" : nil)
                          && exif?[kCGImagePropertyExifLensModel] as? String == (camera ? "Prime" : nil)
                          && exif?[kCGImagePropertyExifDateTimeOriginal] as? String == (camera ? "2026:08:10 12:13:14" : nil),
                          "Incorrect camera metadata for \(ext) with \(options)")
                if options.includeLocation {
                    try check(gps?[kCGImagePropertyGPSLatitude] as? Double == 12.5
                              && gps?[kCGImagePropertyGPSLongitude] as? Double == 35.25, "Missing \(ext) location")
                } else {
                    try check(gps == nil, "Unexpected \(ext) location")
                }
            }
        }
        // The last export excluded both options. Share still uses its own policy.
        let shared = try await pipeline.shareCopy(url: original, edit: edit, in: original.deletingLastPathComponent())
        let properties = try ImageFile(shared).properties
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any]
        try check(exif?[kCGImagePropertyExifLensModel] as? String == "Prime"
                  && gps?[kCGImagePropertyGPSLatitude] as? Double == 12.5, "Export preferences affected sharing")
    }

    static func checkExportSize(_ original: URL, pipeline: ImagePipeline) async throws {
        let dir = original.deletingLastPathComponent()
        let jpeg = dir.appendingPathComponent("resized.jpg")
        let reduced = ExportOptions(maxLongEdge: 64)
        try await pipeline.export(url: original, edit: PhotoEdit(), to: jpeg, options: reduced)
        try check(try ImageFile(jpeg).uprightSize == CGSize(width: 64, height: 40), "Landscape downsample")
        let edit = PhotoEdit(geometry: [.rotateRight, .crop(x: 0.5, y: 0, width: 0.5, height: 1), .flipVertical])
        for format in ExportFormat.allCases {
            let copy = dir.appendingPathComponent("resized." + format.rawValue)
            try await pipeline.export(url: original, edit: edit, to: copy, options: reduced)
            let image = try ImageFile(copy)
            let exif = image.properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
            try check(image.uprightSize == CGSize(width: 20, height: 64)
                      && exif?[kCGImagePropertyExifPixelXDimension] as? Int == 20
                      && exif?[kCGImagePropertyExifPixelYDimension] as? Int == 64, "Incorrect resized dimensions in metadata")
            let preview = try await pipeline.preview(url: copy, edit: PhotoEdit(), pixels: 128)
            try check(try quadrantNames(preview) == "GGRR", "Downsample must follow rotation and crop")
        }
        try await pipeline.export(url: original, edit: edit, to: jpeg, options: ExportOptions(maxLongEdge: 2048))
        try check(try ImageFile(jpeg).uprightSize == CGSize(width: 40, height: 128), "Cannot enlarge a small image")
        let before = try Data(contentsOf: jpeg)
        do {
            try await pipeline.export(url: original, edit: edit, to: jpeg, options: ExportOptions(maxLongEdge: 0))
            throw CheckError(message: "Accepted an invalid long edge")
        } catch ImagePipeline.Failure.invalidLongEdge {}
        try check(try Data(contentsOf: jpeg) == before, "Invalid dimensions overwrote an existing export")
        try await pipeline.export(url: original, edit: edit, to: jpeg, options: ExportOptions(quality: 15))
        try check(try Data(contentsOf: jpeg) != before, "JPEG quality had no effect")

        let transparent = dir.appendingPathComponent("transparent.png")
        try createPhoto(transparent, type: .png, width: 128, height: 80, alpha: 0.5)
        var adjustment = edit
        adjustment.exposure = -0.5
        let drag = try await pipeline.displayPreview(url: transparent, edit: adjustment, pixels: 128, adjusting: true)
        let settled = try await pipeline.preview(url: transparent, edit: adjustment, pixels: 128)
        try check(drag.image.width == 40 && drag.image.height == 128, "Drag preview lost the rotated crop")
        for y in [0.25, 0.75] {
            let live = try sample(drag.image, 0.5, y, includeAlpha: true)
            let final = try sample(settled, 0.5, y, includeAlpha: true)
            try check(zip(live, final).allSatisfy { abs($0 - $1) <= 1 }, "Drag preview color or alpha changed on release")
        }
        for ext in ["png", "tiff", "webp", "heic"] {
            let copy = dir.appendingPathComponent("alpha." + ext)
            try await pipeline.export(url: transparent, edit: PhotoEdit(), to: copy, options: ExportOptions(maxLongEdge: 37))
            let preview = try await pipeline.preview(url: copy, edit: PhotoEdit(), pixels: 128)
            let color = try sample(preview, 0, 0, includeAlpha: true)
            try check(preview.width == 37 && preview.height == 23 && abs(color[3] - 128) <= 1, ext + " edge transparency")
        }
        try await checkWebP(in: dir, pipeline: pipeline)
        let shared = try await pipeline.shareCopy(url: original, edit: edit, in: dir)
        try check(try ImageFile(shared).uprightSize == CGSize(width: 40, height: 128), "Share inherited a resize")
    }

    private static func checkWebP(in dir: URL, pipeline: ImagePipeline) async throws {
        // Asymmetric gradient spanning two full encoder strips and a partial strip.
        let w = 113, h = 173
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h {
            for x in 0..<w {
                let i = 4 * (y * w + x)
                pixels[i] = UInt8(y)
                pixels[i + 1] = UInt8(x)
                pixels[i + 2] = UInt8(truncatingIfNeeded: x * y)
                pixels[i + 3] = 255
            }
        }
        let input = dir.appendingPathComponent("gradient.png")
        let dest = CGImageDestinationCreateWithURL(input as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, context.makeImage()!, nil)
        try check(CGImageDestinationFinalize(dest), "Gradient fixture")
        let output = dir.appendingPathComponent("gradient.webp")
        try await pipeline.export(url: input, edit: PhotoEdit(), to: output)
        let image = try await pipeline.preview(url: output, edit: PhotoEdit(), pixels: 512)
        try check(image.width == w && image.height == h, "WebP output size")
        let expected = Data(bytes: pixels, count: h * w * 4)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        try check(Data(bytes: pixels, count: h * w * 4) == expected, "Lossless WebP changed pixel data")
    }

    static func main() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("Focal-ImageChecks-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let disk = dir.appendingPathComponent("cache", isDirectory: true)
        let pipeline = ImagePipeline(thumbnailDirectory: disk, diskLimit: 8 * 1024)
        try await checkThumbnailBudget(in: dir, fullSize: CommandLine.arguments.contains("--cache-budget"))
        try await checkThumbnailReuse(in: dir)
        try await checkThumbnailCache(in: dir)
        try await checkTones(in: dir, pipeline: pipeline)
        try await checkRAW(in: dir, pipeline: pipeline)
        let original = dir.appendingPathComponent("original.jpg")
        try createPhoto(original, type: .jpeg, width: 128, height: 80)
        let originalBytes = try Data(contentsOf: original)
        try await checkExportMetadata(original, pipeline: pipeline)
        try await checkExportSize(original, pipeline: pipeline)
        for (type, ext) in [(UTType.jpeg, "jpg"), (.png, "png"), (.tiff, "tiff"), (.heic, "heic"), (.heic, "heif")] {
            let file = dir.appendingPathComponent("input." + ext)
            try createPhoto(file, type: type, width: 128, height: 80)
            let preview = try await pipeline.preview(url: file, edit: PhotoEdit(), pixels: 160)
            try check(preview.width == 128 && preview.height == 80, "Dimensions for " + ext)
        }

        // Image I/O decodes WebP. This tiny lossless fixture came from the supplied logo.
        let webp = dir.appendingPathComponent("input.webp")
        let encoded = "UklGRlYAAABXRUJQVlA4TEoAAAAvA4AAECdApG0z/0rmbPj8QtS0bcCUfVFOGr3IpG3q30TNlZnYQ5htNJrBTPu+BxXbDliq/0iFQjaS4OR+BHsEh3AGF9H/uH52AA=="
        try Data(base64Encoded: encoded)!.write(to: webp)
        let webpPreview = try await pipeline.preview(url: webp, edit: PhotoEdit(), pixels: 160)
        try check(webpPreview.width == 4 && webpPreview.height == 3, "WebP decoding")

        let orientations: [String] = ["RGBY", "GRYB", "YBGR", "BYRG", "RBGY", "BRYG", "YGBR", "GYRB"]
        for n in 1...8 {
            let file = dir.appendingPathComponent("oriented-\(n).tiff")
            try createPhoto(file, type: .tiff, width: 128, height: 80, orientation: CGImagePropertyOrientation(rawValue: UInt32(n))!)
            let preview = try await pipeline.preview(url: file, edit: PhotoEdit(), pixels: 160)
            let names = try quadrantNames(preview)
            try check(names == orientations[n - 1], "EXIF \(n) preview: \(names)")
            let dest = dir.appendingPathComponent("oriented-\(n).png")
            try await pipeline.export(url: file, edit: PhotoEdit(), to: dest)
            let output = try await pipeline.preview(url: dest, edit: PhotoEdit(), pixels: 160)
            try check(try quadrantNames(output) == names, "EXIF \(n) export")
        }

        var edit = PhotoEdit()
        edit.geometry.append(.rotateRight)
        edit.crop(to: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        edit.geometry.append(.flipVertical)
        let exported = dir.appendingPathComponent("edited.jpg")
        try await pipeline.export(url: original, edit: edit, to: exported)
        let actual = try await pipeline.preview(url: exported, edit: PhotoEdit(), pixels: 256)
        try check(actual.width == 40 && actual.height == 128, "Rotated crop dimensions")
        try check(try quadrantNames(actual) == "GGRR", "Rotated crop coordinates or flip")
        let clipboard = try await pipeline.clipboardPNG(url: original, edit: edit)
        guard let clipboardSource = CGImageSourceCreateWithData(clipboard as CFData, nil),
              let copied = CGImageSourceCreateImageAtIndex(clipboardSource, 0, nil)
        else { throw CheckError(message: "Clipboard PNG is unreadable") }
        try check(copied.width == 40 && copied.height == 128 && (try quadrantNames(copied)) == "GGRR",
                  "Clipboard must match the full-resolution rotated, cropped and flipped image")
        let props = CGImageSourceCopyPropertiesAtIndex(try source(exported), 0, nil) as? [CFString: Any]
        let exif = props?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        try check(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:08:10 12:13:14", "Metadata lost")
        edit.exposure = -1
        edit.saturation = 0
        edit.contrast = 0.8
        try await pipeline.export(url: original, edit: edit, to: exported)
        let adjusted = try await pipeline.preview(url: exported, edit: PhotoEdit(), pixels: 256)
        let gray = try sample(adjusted, 0.5, 0.25)
        try check(abs(gray[0] - gray[1]) < 4 && abs(gray[0] - gray[2]) < 4, "Saturation adjustment")
        try check(try Data(contentsOf: original) == originalBytes, "Original changed during export")
        let link = dir.appendingPathComponent("hard-link.jpg")
        try fm.linkItem(at: original, to: link)
        for refused in [original, link] {
            do {
                try await pipeline.export(url: original, edit: edit, to: refused)
                throw CheckError(message: "Original overwrite was allowed")
            } catch ImagePipeline.Failure.originalDestination {}
        }
        let bad = dir.appendingPathComponent("broken.png")
        try Data([1, 2, 3]).write(to: bad)
        let before = try Data(contentsOf: exported)
        do {
            try await pipeline.export(url: bad, edit: edit, to: exported)
            throw CheckError(message: "Corrupt input accepted")
        } catch ImagePipeline.Failure.unreadable {}
        try check(try Data(contentsOf: exported) == before, "Existing export damaged on failure")

        let large = dir.appendingPathComponent("large.jpg")
        try autoreleasepool { try createPhoto(large, type: .jpeg, width: 8000, height: 6000, orientation: .right) }
        let started = Date()
        let thumb = try await pipeline.thumbnail(url: large, modified: .distantPast, edit: PhotoEdit(), pixels: 320)
        try check(thumb.width == 240 && thumb.height == 320, "48 MP downsampling")
        print(String(format: "48 MP JPEG to 240 × 320 thumbnail in %.3f s", -started.timeIntervalSinceNow))
        let size = try await pipeline.dimensions(url: large, edit: PhotoEdit())
        try check(size == CGSize(width: 6000, height: 8000), "48 MP upright dimensions")
        let viewerStart = ProcessInfo.processInfo.systemUptime
        let largePreview = try await pipeline.preview(url: large, edit: PhotoEdit(), pixels: 2048)
        try check(largePreview.width == 1536 && largePreview.height == 2048, "48 MP viewer preview dimensions")
        let viewerTime = ProcessInfo.processInfo.systemUptime - viewerStart
        // Neutral edits return the decoded image itself, so identity reveals duplicate work.
        async let firstDrag = pipeline.displayPreview(url: large, edit: PhotoEdit(), pixels: 1536, adjusting: true)
        async let nextDrag = pipeline.displayPreview(url: large, edit: PhotoEdit(), pixels: 1536, adjusting: true)
        let (firstFrame, nextFrame) = try await (firstDrag, nextDrag)
        try check(firstFrame.image === nextFrame.image && firstFrame.image.height == 1536,
                  "Concurrent adjustments did not share the drag-sized decode")
        let scrub = try await pipeline.displayPreview(url: large, edit: PhotoEdit(exposure: 0.2),
                                                     pixels: 1536, adjusting: true)
        try check(scrub.image.width == 1152 && scrub.image.height == 1536, "A cached fit preview exceeded the drag budget")
        let sharp = try await pipeline.preview(url: large, edit: PhotoEdit(), pixels: 2048)
        try check(sharp.height == 2048, "Finishing an adjustment left the reduced preview visible")
        pipeline.releaseWorkingMemory(underPressure: true)
        let reloaded = try await pipeline.preview(url: large, edit: PhotoEdit(), pixels: 2048)
        try check(reloaded !== sharp && reloaded.height == sharp.height, "Preview cache did not recover after pressure")
        var largeEdit = PhotoEdit()
        largeEdit.geometry.append(.rotateRight)
        largeEdit.crop(to: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        largeEdit.exposure = 0.3
        let largeCopy = dir.appendingPathComponent("large-edited.jpg")
        let exportStart = ProcessInfo.processInfo.systemUptime
        try await pipeline.export(url: large, edit: largeEdit, to: largeCopy)
        let exportedSize = try await pipeline.dimensions(url: largeCopy, edit: PhotoEdit())
        try check(exportedSize == CGSize(width: 4000, height: 3000), "48 MP original-resolution crop export")
        print(String(format: "48 MP viewer preview %.3f s, original-resolution crop and export %.3f s",
                     viewerTime, ProcessInfo.processInfo.systemUptime - exportStart))


        let date = Date()
        _ = try await pipeline.thumbnail(url: original, modified: date, edit: PhotoEdit(), pixels: 96)
        try fm.moveItem(at: original, to: dir.appendingPathComponent("temporarily-moved.jpg"))
        let second = ImagePipeline(thumbnailDirectory: disk, diskLimit: 8 * 1024)
        let fromDisk = try await second.thumbnail(url: original, modified: date, edit: PhotoEdit(), pixels: 96)
        try check(fromDisk.width == 96 && fromDisk.height == 60, "Persistent cache missed a previous thumbnail")
        for step in 0..<12 {
            var variant = PhotoEdit()
            variant.exposure = Double(step) / 10
            _ = try await pipeline.thumbnail(url: link, modified: date, edit: variant, pixels: 96)
        }
        let cacheFiles = try fm.contentsOfDirectory(at: disk, includingPropertiesForKeys: nil)
        let total = try cacheFiles.reduce(0) { $0 + (try allocatedBytes($1)) }
        try check(total <= 8 * 1024, "Disk cache exceeded its byte limit")
        print("Image checks passed.")
    }
}
