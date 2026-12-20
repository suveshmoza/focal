import CoreImage
import CryptoKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

/// Static event names only. Never attach file paths, metadata or search terms.
struct FocalInterval {
    private static let log = OSSignposter(subsystem: "app.focal.viewer", category: "Performance")
    private let name: StaticString
    private let state: OSSignpostIntervalState?

    init(_ name: StaticString) {
        self.name = name
        state = Self.log.isEnabled ? Self.log.beginInterval(name, id: Self.log.makeSignpostID()) : nil
    }

    func end() {
        if let state { Self.log.endInterval(name, state) }
    }
}

/// Geometry is stored in application order. Crop coordinates are fractions of
/// the upright image as it appeared when the user made the selection.
struct PhotoEdit: Codable, Hashable {
    enum Geometry: Codable, Hashable {
        case rotateLeft, rotateRight, flipHorizontal, flipVertical
        case straighten(degrees: Double)
        case crop(x: Double, y: Double, width: Double, height: Double)
    }

    var geometry: [Geometry] = []
    var exposure = 0.0
    var contrast = 1.0
    var saturation = 1.0
    var highlights = 0.0
    var shadows = 0.0
    var warmth = 0.0
    var tint = 0.0

    mutating func crop(to rect: CGRect) {
        let r = rect.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !r.isEmpty, !r.isNull, r.width > 0, r.height > 0,
              r.width < 1 || r.height < 1 else { return }
        geometry.append(.crop(x: r.minX, y: r.minY, width: r.width, height: r.height))
    }

    private var straightenIndex: Int? {
        geometry.lastIndex {
            if case .straighten = $0 { return true }
            return false
        }
    }

    var lastCropIndex: Int? {
        geometry.lastIndex {
            if case .crop = $0 { return true }
            return false
        }
    }

    /// A reflection after the correction reverses the apparent rotation.
    /// Keep the angle in place so resetting it restores the exact previous crop.
    private func rotationSign(from index: Int) -> Double {
        geometry[index...].reduce(1.0) { sign, step in
            step == .flipHorizontal || step == .flipVertical ? -sign : sign
        }
    }

    var straightenAngle: Double {
        get {
            guard let index = straightenIndex, case let .straighten(degrees) = geometry[index] else { return 0 }
            return degrees * rotationSign(from: index)
        }
        set { setStraightenAngle(newValue, beforeLastCrop: true) }
    }

    mutating func setStraightenAngle(_ value: Double, beforeLastCrop: Bool) {
        guard value.isFinite else { return }
        let degrees = (min(45, max(-45, value)) * 10).rounded() / 10
        let existing = straightenIndex
        if let existing { geometry.remove(at: existing) }
        guard degrees != 0 else { return }
        let index = existing ?? (beforeLastCrop ? lastCropIndex : nil) ?? geometry.endIndex
        geometry.insert(.straighten(degrees: degrees * rotationSign(from: index)), at: index)
    }

    /// Largest centered rectangle of the same aspect that fits the rotated
    /// image. Round inward so the exported frame has no uncovered corners.
    static func straightenedSize(_ size: CGSize, degrees: Double) -> CGSize {
        guard size.width > 0, size.height > 0, degrees != 0 else { return size }
        let angle = degrees * .pi / 180
        let aspect = max(size.width, size.height) / min(size.width, size.height)
        let zoom = abs(cos(angle)) + aspect * abs(sin(angle))
        return CGSize(width: max(1, floor(size.width / zoom)), height: max(1, floor(size.height / zoom)))
    }

    /// Integral pixel bounds in Core Image's bottom-left coordinate system.
    fileprivate static func cropBounds(in size: CGSize, x: Double, y: Double,
                                       width: Double, height: Double) -> CGRect {
        let left = max(0, min(size.width - 1, (x * size.width).rounded()))
        let top = max(0, min(size.height - 1, (y * size.height).rounded()))
        let right = min(size.width, max(left + 1, ((x + width) * size.width).rounded()))
        let bottom = min(size.height, max(top + 1, ((y + height) * size.height).rounded()))
        return CGRect(x: left, y: size.height - bottom, width: right - left, height: bottom - top)
    }

    func outputSize(for uprightSize: CGSize) -> CGSize {
        geometry.reduce(uprightSize) { size, step in
            switch step {
            case .rotateLeft, .rotateRight: return CGSize(width: size.height, height: size.width)
            case .flipHorizontal, .flipVertical: return size
            case let .straighten(degrees): return Self.straightenedSize(size, degrees: degrees)
            case let .crop(x, y, w, h): return Self.cropBounds(in: size, x: x, y: y, width: w, height: h).size
            }
        }
    }
}

extension PhotoEdit {
    private enum CodingKeys: String, CodingKey {
        case geometry, exposure, contrast, saturation, highlights, shadows, warmth, tint
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        geometry = try values.decode([Geometry].self, forKey: .geometry)
        exposure = try values.decode(Double.self, forKey: .exposure)
        contrast = try values.decode(Double.self, forKey: .contrast)
        saturation = try values.decode(Double.self, forKey: .saturation)
        highlights = try values.decodeIfPresent(Double.self, forKey: .highlights) ?? 0
        shadows = try values.decodeIfPresent(Double.self, forKey: .shadows) ?? 0
        warmth = try values.decodeIfPresent(Double.self, forKey: .warmth) ?? 0
        tint = try values.decodeIfPresent(Double.self, forKey: .tint) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(geometry, forKey: .geometry)
        try values.encode(exposure, forKey: .exposure)
        try values.encode(contrast, forKey: .contrast)
        try values.encode(saturation, forKey: .saturation)
        // Keep the same disk cache keys for existing thumbnails and recipes.
        if highlights != 0 { try values.encode(highlights, forKey: .highlights) }
        if shadows != 0 { try values.encode(shadows, forKey: .shadows) }
        if warmth != 0 { try values.encode(warmth, forKey: .warmth) }
        if tint != 0 { try values.encode(tint, forKey: .tint) }
    }
}

enum ExportFormat: String, CaseIterable, Sendable {
    case jpeg = "jpg", png, heic, tiff, webP = "webp"

    var title: String { self == .webP ? "WebP" : String(describing: self).uppercased() }
    var type: UTType {
        switch self {
        case .jpeg: return .jpeg
        case .png: return .png
        case .heic: return .heic
        case .tiff: return .tiff
        case .webP: return .webP
        }
    }
}

struct ExportOptions: Equatable, Sendable {
    let includeCameraDetails: Bool
    let includeLocation: Bool
    let quality: Int
    let maxLongEdge: Int?

    init(includeCameraDetails: Bool = true, includeLocation: Bool = true,
         quality: Int = 94, maxLongEdge: Int? = nil) {
        self.includeCameraDetails = includeCameraDetails
        self.includeLocation = includeLocation
        self.quality = min(100, max(1, quality))
        self.maxLongEdge = maxLongEdge
    }

    // Use the same pixel rounding for the save panel and the final render.
    func outputSize(for editedSize: CGSize) -> CGSize {
        let longEdge = max(editedSize.width, editedSize.height)
        guard let maxLongEdge, maxLongEdge > 0, CGFloat(maxLongEdge) < longEdge else { return editedSize }
        let scale = CGFloat(maxLongEdge) / longEdge
        return CGSize(width: max(1, (editedSize.width * scale).rounded()),
                      height: max(1, (editedSize.height * scale).rounded()))
    }
}

/// Use the same camera names and sensitivity in Info and library searches.
struct CameraMetadata {
    let camera: String
    let lens: String
    let iso: Int?
    let exif: [CFString: Any]

    init(_ properties: [CFString: Any]) {
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        func name(_ make: Any?, _ model: Any?) -> String {
            let brand = (make as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let model = (model as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if brand.isEmpty || model.lowercased().hasPrefix(brand.lowercased()) { return model }
            return model.isEmpty ? brand : brand + " " + model
        }
        camera = name(tiff[kCGImagePropertyTIFFMake], tiff[kCGImagePropertyTIFFModel])
        lens = name(exif[kCGImagePropertyExifLensMake], exif[kCGImagePropertyExifLensModel])
        let rating = (exif[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first
        let speed = exif[kCGImagePropertyExifISOSpeed] as? Int
        iso = [rating, speed].compactMap { $0 }.first { $0 > 0 }
    }
}

struct ImageFile {
    // Only these containers need a frame-count check before offering playback.
    static func mayAnimate(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "gif", "webp": return true
        default: return false
        }
    }

    // Query Image I/O once. The installed macOS version determines which
    // camera containers can be read. Some old Canon RAW files use ".tif",
    // which still belongs in the TIFF filter when matching by filename.
    private static let rawTypes = (CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
        .compactMap { UTType($0) }.filter { $0.conforms(to: .rawImage) }
    static let rawExtensions: [String] = {
        let tags = rawTypes.flatMap { $0.tags[.filenameExtension] ?? [] }
        // Launch Services may be unavailable in a restricted process.
        if tags.isEmpty {
            return ["3fr", "arw", "cr2", "cr3", "crw", "dcr", "dng", "erf", "fff", "iiq", "mos", "mrw",
                    "nef", "nrw", "orf", "pef", "raf", "raw", "rw2", "rwl", "sr2", "srf", "srw"]
        }
        return Set(tags.map { $0.lowercased() }).subtracting(["tif", "tiff"]).sorted()
    }()
    private static let rawIdentifiers = Set(rawTypes.map(\.identifier))

    let source: CGImageSource
    let index: Int
    let properties: [CFString: Any]
    let uprightSize: CGSize
    let orientation: CGImagePropertyOrientation
    let isRAW: Bool

    init(_ url: URL) throws {
        guard let src = Self.openSource(url),
              let identifier = CGImageSourceGetType(src) else {
            if Self.rawExtensions.contains(url.pathExtension.lowercased()), FileManager.default.isReadableFile(atPath: url.path) {
                throw ImagePipeline.Failure.unsupportedRAW
            }
            throw ImagePipeline.Failure.unreadable
        }
        let idx = CGImageSourceGetPrimaryImageIndex(src)
        isRAW = Self.rawIdentifiers.isEmpty ? Self.rawExtensions.contains(url.pathExtension.lowercased())
            : Self.rawIdentifiers.contains(identifier as String)
        guard idx < CGImageSourceGetCount(src),
              let props = CGImageSourceCopyPropertiesAtIndex(src, idx, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, w > 0,
              let h = props[kCGImagePropertyPixelHeight] as? Int, h > 0 else {
            throw isRAW ? ImagePipeline.Failure.unsupportedRAW : ImagePipeline.Failure.unreadable
        }
        source = src
        index = idx
        properties = props
        orientation = CGImagePropertyOrientation(rawValue: props[kCGImagePropertyOrientation] as? UInt32 ?? 1) ?? .up
        uprightSize = orientation.rawValue >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    func preview(_ pixels: Int, edit: PhotoEdit, thumbnail: Bool = false,
                 check: () throws -> Void = {}) throws -> CGImage {
        let output = edit.outputSize(for: uprightSize)
        let ratio = min(1, CGFloat(max(1, pixels)) / max(output.width, output.height))
        let sourcePixels = Int(ceil(ratio * max(uprightSize.width, uprightSize.height)))
        // Bound source decoding for tiny crops requested by the grid.
        let target = thumbnail ? min(sourcePixels, max(2048, pixels * 3)) : sourcePixels
        if isAnimated {
            // The native thumbnail cache can hold many full animation frames.
            // Keep just the first readable frame as the static poster.
            for index in 0..<CGImageSourceGetCount(source) {
                try check()
                if let frame = try? animationFrame(at: index, pixels: target) { return frame }
            }
            throw ImagePipeline.Failure.unreadable
        }
        var options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: target,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        // Camera previews are cheap but can be tiny or have their own
        // processing. Develop the sensor for zooming and all saved edits.
        if thumbnail, isRAW, edit == PhotoEdit() {
            options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
            if let embedded = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
               max(embedded.width, embedded.height) * 2 >= target {
                return embedded
            }
            options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = nil
        }
        options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary) else {
            throw isRAW ? ImagePipeline.Failure.unsupportedRAW : ImagePipeline.Failure.unreadable
        }
        return image
    }
}

private final class WorkCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.withLock { cancelled = true } }
    func check() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }
}

/// A path and modification date can both survive replacement. Read the file
/// directly, since a URL can cache resource values across visits.
struct ImageSourceVersion: Codable, Hashable, Sendable {
    private let device: dev_t
    private let inode: ino_t
    private let createdSeconds: Int
    private let createdNanos: Int
    private let modifiedSeconds: Int
    private let modifiedNanos: Int
    private let bytes: off_t

    init?(_ url: URL) {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        device = info.st_dev
        inode = info.st_ino
        createdSeconds = info.st_birthtimespec.tv_sec
        createdNanos = info.st_birthtimespec.tv_nsec
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanos = info.st_mtimespec.tv_nsec
        bytes = info.st_size
    }

    func sameFile(as other: Self) -> Bool {
        device == other.device && inode == other.inode &&
            createdSeconds == other.createdSeconds && createdNanos == other.createdNanos
    }

    func validate(at url: URL) throws {
        guard let current = Self(url) else { throw ImagePipeline.Failure.unreadable }
        guard current == self else { throw ImagePipeline.Failure.sourceChanged }
    }
}

private struct ThumbnailKey: Codable, Hashable {
    let url: URL
    let date: Date
    let edit: PhotoEdit
    let pixels: Int
}

private final class ImageCacheKey: NSObject {
    let value: ThumbnailKey
    let version: ImageSourceVersion?
    init(_ value: ThumbnailKey, version: ImageSourceVersion?) {
        self.value = value
        self.version = version
    }
    override var hash: Int { value.hashValue ^ version.hashValue }
    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? ImageCacheKey else { return false }
        return value == other.value && version == other.version
    }
}

/// Disposable compressed thumbnails. Filenames contain only a hash of the
/// photo identity and edit. All disk access happens on the decode workers.
private final class ThumbnailDiskCache: @unchecked Sendable {
    private let folder: URL
    private let limit: Int
    private let lock = NSLock()
    private var total: Int?
    private var awaitingMaintenance: Bool

    init(folder: URL, limit: Int, deferInitialMaintenance: Bool) {
        self.folder = folder
        self.limit = limit
        awaitingMaintenance = deferInitialMaintenance
    }

    func location(for key: ThumbnailKey, legacy: Bool = false) -> URL? {
        // A shared disk slot keeps only the largest requested preview. Decoded
        // images in the memory cache are still sized for each individual view.
        let identity = legacy ? key : ThumbnailKey(url: key.url, date: key.date, edit: key.edit, pixels: 0)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let encoded = try? encoder.encode(identity) else { return nil }
        let name = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name)
    }

    // Keep the lookup path stable for disconnected volumes. Store the version
    // beside the encoded pixels so the two are replaced atomically.
    private struct Entry: Codable {
        let version: ImageSourceVersion
        let image: Data
        let pixels: Int? // Older entries encoded the size in the filename.
    }

    func read(_ url: URL, key: ImageCacheKey) -> CGImage? {
        guard (try? checkDirectory()) != nil else { return nil }
        let requested = key.value.pixels
        if let hit = readFile(url, key: key, shared: true), let entry = hit.entry {
            let size = entry.pixels ?? 0
            if size > requested, let version = key.version, let legacy = location(for: key.value, legacy: true) {
                // A previous release may have written both sizes. Retire the
                // smaller one lazily, only after reading a valid replacement.
                if let file = try? fileInfo(legacy), let old = try? Data(contentsOf: legacy),
                   (try? PropertyListDecoder().decode(Entry.self, from: old))?.version == version {
                    lock.withLock {
                        guard (try? fileInfo(url)) != nil, (try? FileManager.default.removeItem(at: legacy)) != nil else { return }
                        total? -= file.bytes
                    }
                }
            } else if size < requested, let legacy = location(for: key.value, legacy: true),
                      let larger = readFile(legacy, key: key, shared: false), larger.entry?.version == entry.version {
                return larger.image
            }
            return hit.image
        }
        if let legacy = location(for: key.value, legacy: true),
           let hit = readFile(legacy, key: key, shared: false) {
            if let version = key.version, let entry = hit.entry {
                // Migrate only a verified exact match, without another lossy encode.
                store(Entry(version: version, image: entry.image, pixels: requested),
                      at: url, source: key.value.url, replacing: legacy)
            }
            return hit.image
        }
        // The old grid and date covers used 64-pixel steps. Probe a bounded
        // set of larger keys only when the original cannot be decoded offline.
        if key.version == nil {
            for size in stride(from: 128, through: 1024, by: 64) where size > requested {
                let other = ThumbnailKey(url: key.value.url, date: key.value.date, edit: key.value.edit, pixels: size)
                if let legacy = location(for: other, legacy: true),
                   let hit = readFile(legacy, key: key, shared: false) { return hit.image }
            }
        }
        return nil
    }

    private func readFile(_ url: URL, key: ImageCacheKey, shared: Bool) -> (image: CGImage, entry: Entry?)? {
        guard let file = try? fileInfo(url),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let pixels: Data
        let requested = key.value.pixels
        let entry = try? PropertyListDecoder().decode(Entry.self, from: data)
        if let entry {
            // Offline, a smaller verified tile is preferable to a placeholder.
            // A reconnected volume always checks the source and requested size.
            guard key.version == nil || (key.version == entry.version &&
                  (!shared || (entry.pixels ?? 0) >= requested)) else { return nil }
            pixels = entry.image
        } else {
            // Unversioned exact-size thumbnails remain available offline.
            guard !shared, key.version == nil else { return nil }
            pixels = data
        }
        guard let src = CGImageSourceCreateWithData(pixels as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, requested)
              ] as CFDictionary) else { return nil }
        // Refresh the eviction order at most daily for frequently viewed photos.
        if file.modified.timeIntervalSinceNow < -86_400 {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        }
        return (image, entry)
    }

    // Eviction, storage reporting and Clear Cache must agree on which files
    // belong to Focal. Never descend into folders or follow links.
    private typealias FileInfo = (url: URL, bytes: Int, modified: Date)
    private static let fileKeys: Set<URLResourceKey> = [
        .fileAllocatedSizeKey, .fileSizeKey, .contentModificationDateKey,
        .isRegularFileKey, .isSymbolicLinkKey, .linkCountKey
    ]

    private func checkDirectory() throws {
        var directory = folder
        directory.removeAllCachedResourceValues()
        let root = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard root.isDirectory == true, root.isSymbolicLink == false else { throw CocoaError(.fileReadNoPermission) }
    }

    private func fileInfo(_ url: URL) throws -> FileInfo {
        let values = try url.resourceValues(forKeys: Self.fileKeys)
        guard values.isRegularFile == true, values.isSymbolicLink == false, values.linkCount == 1,
              let bytes = values.fileAllocatedSize ?? values.fileSize else { throw CocoaError(.fileReadNoPermission) }
        return (url, bytes, values.contentModificationDate ?? .distantPast)
    }

    private func entries() throws -> [FileInfo] {
        let files: [URL]
        do {
            try checkDirectory()
            files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(Self.fileKeys),
                                                                 options: [.skipsHiddenFiles])
        } catch CocoaError.fileReadNoSuchFile { return [] }
        return files.compactMap { file in
            let name = file.lastPathComponent.utf8
            guard name.count == 64, name.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
            return try? fileInfo(file)
        }
    }

    func size() throws -> Int {
        try lock.withLock {
            let bytes = try entries().reduce(0) { $0 + $1.bytes }
            total = bytes
            awaitingMaintenance = false
            return bytes
        }
    }

    func maintain() throws {
        try lock.withLock {
            awaitingMaintenance = false
            try trimIfNeeded()
        }
    }

    // Reclaim in batches only when over budget, including on the first launch
    // with an existing cache. Always measure the files already on disk.
    private func trimIfNeeded() throws {
        total = nil
        let files = try entries()
        var bytes = files.reduce(0) { $0 + $1.bytes }
        if bytes > limit {
            for file in files.sorted(by: { $0.modified < $1.modified }) {
                if bytes <= limit * 3 / 4 { break }
                // A locked preview must not block eviction of all later files.
                do { try FileManager.default.removeItem(at: file.url) }
                catch { continue }
                bytes -= file.bytes
            }
        }
        total = bytes
    }

    func clear() throws {
        try lock.withLock {
            awaitingMaintenance = false
            total = nil
            for file in try entries() {
                try FileManager.default.removeItem(at: file.url)
            }
            total = 0
        }
    }

    func write(_ image: CGImage, to url: URL, key: ImageCacheKey) {
        guard let version = key.version else { return }
        let encoded = NSMutableData()
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let type = opaque ? UTType.jpeg : .png
        guard let dest = CGImageDestinationCreateWithData(encoded, type.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return }
        store(Entry(version: version, image: encoded as Data, pixels: key.value.pixels), at: url, source: key.value.url)
    }

    private func store(_ entry: Entry, at url: URL, source: URL, replacing legacy: URL? = nil) {
        guard let data = try? PropertyListEncoder().encode(entry), data.count <= limit else { return }
        lock.withLock {
            let fm = FileManager.default
            do {
                // If protected files alone exceed the cap, wait for the next
                // maintenance pass instead of retrying a full scan per tile.
                if let total, total > limit, !awaitingMaintenance { return }
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                try checkDirectory()
                var target = url
                target.removeAllCachedResourceValues()
                var previous = 0
                do {
                    previous = try fileInfo(target).bytes
                    // Concurrent workers can finish a smaller request last.
                    if let bytes = try? Data(contentsOf: target, options: .mappedIfSafe),
                       let current = try? PropertyListDecoder().decode(Entry.self, from: bytes),
                       current.version == entry.version, (current.pixels ?? 0) > (entry.pixels ?? 0) { return }
                } catch CocoaError.fileReadNoSuchFile {}
                try entry.version.validate(at: source)
                try data.write(to: target, options: .atomic)
                target.removeAllCachedResourceValues()
                let published = try fileInfo(target).bytes
                total? += published - previous
                if let legacy, legacy != target, let file = try? fileInfo(legacy) {
                    try fm.removeItem(at: legacy)
                    total? -= file.bytes
                }
                // At launch the shared pipeline gets an explicit background
                // pass after the first grid. Never scan the directory before it.
                if !awaitingMaintenance && (total == nil || (total ?? 0) > limit) { try trimIfNeeded() }
            } catch {
                total = nil
            }
        }
    }
}

private final class PreviewSource {
    let image: CGImage
    // Core Image can reuse the same input surface across the entire drag.
    let filterInput: CIImage
    let pixels: Int
    let fullLength: Int
    let isAnimated: Bool
    init(image: CGImage, pixels: Int, fullLength: Int, isAnimated: Bool) {
        self.isAnimated = isAnimated
        self.filterInput = CIImage(cgImage: image)
        self.fullLength = fullLength
        self.image = image
        self.pixels = pixels
    }
}

final class ImagePipeline: @unchecked Sendable {
    static let shared = ImagePipeline(
        thumbnailDirectory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Focal/Thumbnails-v1", isDirectory: true),
        deferInitialMaintenance: true
    )

    enum Failure: LocalizedError {
        case unreadable, sourceChanged, unsupportedRAW, unsupportedExport, invalidLongEdge, webPSize, originalDestination, writing
        var errorDescription: String? {
            switch self {
            case .unreadable: return "Focal couldn’t read this image. Check that the file is available and readable."
            case .sourceChanged: return "The original file has changed. Reopen it and try again."
            case .unsupportedRAW: return "macOS couldn’t decode this RAW photo. Check that the file is complete and your camera is supported."
            case .unsupportedExport: return "Choose JPEG, PNG, HEIC, TIFF, or WebP as the export format."
            case .invalidLongEdge: return "Enter a whole number of pixels greater than zero."
            case .webPSize: return "Set the long edge to \(WebPEncoder.maximumDimension.formatted()) pixels or less for WebP, or choose another format."
            case .originalDestination: return "Choose a different filename to preserve the original photo."
            case .writing: return "The edited photo couldn’t be saved to this location."
            }
        }
    }

    private let workers = OperationQueue()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let thumbnails = NSCache<ImageCacheKey, CGImage>()
    // Read on workers, advanced only by the cache clearing barrier.
    private var thumbnailGeneration = 0
    private let previewSources = NSCache<ImageCacheKey, PreviewSource>()
    private let adjustmentCondition = NSCondition()
    private var adjustmentDecodes = Set<ImageCacheKey>()
    private let diskCache: ThumbnailDiskCache?

    init(thumbnailDirectory: URL? = nil, diskLimit: Int = 256 * 1024 * 1024, deferInitialMaintenance: Bool = false) {
        diskCache = thumbnailDirectory.map {
            ThumbnailDiskCache(folder: $0, limit: diskLimit, deferInitialMaintenance: deferInitialMaintenance)
        }
        workers.name = "Focal image rendering"
        workers.maxConcurrentOperationCount = 2
        workers.qualityOfService = .userInitiated
        thumbnails.totalCostLimit = 48 * 1024 * 1024
        thumbnails.countLimit = 400
        previewSources.totalCostLimit = 64 * 1024 * 1024
        previewSources.countLimit = 3
    }

    private func perform<T>(priority: Operation.QueuePriority, checkAfterWork: Bool = true,
                            _ work: @escaping (WorkCancellation) throws -> T) async throws -> T {
        let token = WorkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { result in
                let op = BlockOperation {
                    result.resume(with: Result { try autoreleasepool {
                        try token.check()
                        let value = try work(token)
                        if checkAfterWork { try token.check() }
                        return value
                    } })
                }
                op.queuePriority = priority
                workers.addOperation(op)
            }
        } onCancel: { token.cancel() }
    }

    func thumbnailCacheSize() async throws -> Int {
        try await perform(priority: .normal) { _ in try self.diskCache?.size() ?? 0 }
    }

    func maintainThumbnailCache() async {
        _ = try? await perform(priority: .veryLow) { _ in try self.diskCache?.maintain() }
    }

    // Release decoded working surfaces without touching offline disk thumbnails.
    // Wait for render operations already using the shared CIContext to finish.
    func releaseWorkingMemory(underPressure: Bool) {
        workers.addBarrierBlock { [weak self] in
            guard let self else { return }
            self.previewSources.removeAllObjects()
            self.context.clearCaches()
            if underPressure {
                self.thumbnailGeneration &+= 1
                self.thumbnails.removeAllObjects()
            }
        }
    }

    func clearThumbnailCache() async throws {
        // Drain outstanding writes before clearing. A late decode from another
        // window must not immediately repopulate either tier of the cache.
        try await withCheckedThrowingContinuation { continuation in
            workers.addBarrierBlock {
                self.thumbnailGeneration &+= 1
                self.thumbnails.removeAllObjects()
                continuation.resume(with: Result { try self.diskCache?.clear() ?? () })
            }
        }
    }

    func thumbnail(url: URL, modified: Date, edit: PhotoEdit, pixels: Int) async throws -> CGImage {
        let interval = FocalInterval("Thumbnail")
        defer { interval.end() }
        let (cached, generation, key) = try await perform(priority: .normal) { token -> (CGImage?, Int, ImageCacheKey) in
            let key = ImageCacheKey(ThumbnailKey(url: url, date: modified, edit: edit, pixels: pixels),
                                    version: ImageSourceVersion(url))
            let generation = self.thumbnailGeneration
            if let found = self.thumbnails.object(forKey: key) { return (found, generation, key) }
            let location = self.diskCache?.location(for: key.value)
            if let location, let hit = self.diskCache?.read(location, key: key) {
                self.thumbnails.setObject(hit, forKey: key, cost: hit.bytesPerRow * hit.height)
                return (hit, generation, key)
            }
            guard let version = key.version else { throw Failure.unreadable }
            guard !VideoFile.contains(url) else { return (nil, generation, key) }
            let file = try ImageFile(url)
            let decoded = try file.preview(pixels, edit: edit, thumbnail: true, check: token.check)
            try token.check()
            let result = try self.apply(edit, to: decoded)
            try token.check()
            try version.validate(at: url)
            self.storeThumbnail(result, key: key, location: location)
            return (result, generation, key)
        }
        if let cached { return cached }
        let poster = try await VideoFile.poster(url: url, pixels: pixels)
        return try await perform(priority: .normal) { _ in
            try key.version?.validate(at: url)
            if generation == self.thumbnailGeneration {
                self.storeThumbnail(poster, key: key, location: self.diskCache?.location(for: key.value))
            }
            return poster
        }
    }

    private func storeThumbnail(_ image: CGImage, key: ImageCacheKey, location: URL?) {
        thumbnails.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        if let location { diskCache?.write(image, to: location, key: key) }
    }

    func dimensions(url: URL, edit: PhotoEdit, source: ImageSourceVersion? = nil) async throws -> CGSize {
        try await perform(priority: .veryHigh) { _ in
            try source?.validate(at: url)
            return edit.outputSize(for: try ImageFile(url).uprightSize)
        }
    }

    func preview(url: URL, edit: PhotoEdit, pixels: Int) async throws -> CGImage {
        try await displayPreview(url: url, edit: edit, pixels: pixels).image
    }

    func displayPreview(url: URL, edit: PhotoEdit, pixels: Int,
                        source: ImageSourceVersion? = nil, adjusting: Bool = false) async throws -> (image: CGImage, isAnimated: Bool) {
        let interval = FocalInterval("Preview")
        defer { interval.end() }
        // Slideshows show a still poster for the configured slide duration.
        if VideoFile.contains(url) { return (try await VideoFile.poster(url: url, pixels: pixels), false) }
        return try await perform(priority: .veryHigh) { token in
            let decoded = try self.previewSource(url: url, edit: edit, pixels: pixels, token: token,
                                                 source: source, adjusting: adjusting)
            try token.check()
            let image = try self.apply(edit, to: decoded.image, adjustmentSource: adjusting ? decoded.filterInput : nil)
            return (image, decoded.isAnimated)
        }
    }

    func histogramPixels(_ image: CGImage) async throws -> [UInt8] {
        try await perform(priority: .normal) { _ in
            let side = 160
            // Sample actual pixels directly into a small sRGB buffer. Drawing
            // the original with Quartz can cache a full-size color conversion.
            let scale = CGAffineTransform(scaleX: CGFloat(side) / CGFloat(image.width),
                                          y: CGFloat(side) / CGFloat(image.height))
            let sampled = CIImage(cgImage: image).samplingNearest().transformed(by: scale, highQualityDownsample: false)
            var bytes = [UInt8](repeating: 0, count: side * side * 4)
            self.context.render(sampled, toBitmap: &bytes, rowBytes: side * 4,
                                bounds: CGRect(x: 0, y: 0, width: side, height: side),
                                format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return bytes
        }
    }

    static func fitPixelBudget(_ length: CGFloat) -> Int {
        max(128, Int(ceil(length / 128)) * 128)
    }

    func prefetch(url: URL, edit: PhotoEdit, pixels: Int) async {
        guard !VideoFile.contains(url) else { return }
        _ = try? await perform(priority: .low) { token in
            try self.previewSource(url: url, edit: edit, pixels: Self.fitPixelBudget(CGFloat(pixels)), token: token)
        }
    }

    private func previewSource(url: URL, edit: PhotoEdit, pixels: Int, token: WorkCancellation,
                               source: ImageSourceVersion? = nil, adjusting: Bool = false) throws -> PreviewSource {
        var geometryOnly = PhotoEdit()
        geometryOnly.geometry = edit.geometry
        guard let version = ImageSourceVersion(url) else { throw Failure.unreadable }
        if let source, source != version { throw Failure.sourceChanged }
        let wanted = max(1, pixels)
        func cacheKey(_ size: Int) -> ImageCacheKey {
            ImageCacheKey(ThumbnailKey(url: url, date: .distantPast, edit: geometryOnly, pixels: size), version: version)
        }
        var key = cacheKey(0)
        // A nearby prefetched decode can serve a smaller viewport immediately.
        if let cached = previewSources.object(forKey: key) {
            let effective = min(wanted, cached.fullLength)
            if cached.pixels == effective { return cached }
            if !adjusting, cached.pixels > effective, cached.pixels - effective <= effective { return cached }
        }
        // A warm Retina preview can be twice the requested length. Keep the
        // drag-sized decode separate so each tick stays within its render
        // budget and releasing the slider restores the sharp image immediately.
        if adjusting {
            key = cacheKey(wanted)
            if let cached = previewSources.object(forKey: key) { return cached }
            // Only the first worker decodes a given source. Different files,
            // geometries and pixel budgets can still decode in parallel.
            adjustmentCondition.withLock {
                while !adjustmentDecodes.insert(key).inserted { adjustmentCondition.wait() }
            }
        }
        defer {
            if adjusting {
                adjustmentCondition.withLock {
                    adjustmentDecodes.remove(key)
                    adjustmentCondition.broadcast()
                }
            }
        }
        if adjusting {
            try token.check()
            if let cached = previewSources.object(forKey: key) {
                try version.validate(at: url)
                return cached
            }
        }
        let file = try ImageFile(url)
        let decoded = try file.preview(wanted, edit: edit, check: token.check)
        // A new slider value can supersede this request while Image I/O is
        // busy. Cache the validated source even then. displayPreview checks
        // cancellation again before applying the superseded adjustment.
        if !adjusting { try token.check() }
        try version.validate(at: url)
        let cost = decoded.bytesPerRow * decoded.height
        let size = edit.outputSize(for: file.uprightSize)
        let fullLength = Int(max(size.width, size.height))
        let preview = PreviewSource(image: decoded, pixels: min(wanted, fullLength),
                                    fullLength: fullLength, isAnimated: file.isAnimated)
        if cost <= previewSources.totalCostLimit { previewSources.setObject(preview, forKey: key, cost: cost) }
        return preview
    }

    private func transformed(_ edit: PhotoEdit, input: CIImage) -> CIImage {
        var image = input
        for step in edit.geometry {
            switch step {
            case .rotateLeft: image = image.oriented(.left)
            case .rotateRight: image = image.oriented(.right)
            case .flipHorizontal: image = image.oriented(.upMirrored)
            case .flipVertical: image = image.oriented(.downMirrored)
            case let .straighten(degrees):
                let size = PhotoEdit.straightenedSize(image.extent.size, degrees: degrees)
                // Positive values turn clockwise. Core Image's Y axis points up.
                let transform = CGAffineTransform(translationX: size.width / 2, y: size.height / 2)
                    .rotated(by: -degrees * .pi / 180)
                    .translatedBy(x: -image.extent.midX, y: -image.extent.midY)
                image = image.clampedToExtent().transformed(by: transform)
                    .cropped(to: CGRect(origin: .zero, size: size))
            case let .crop(x, y, w, h):
                let r = PhotoEdit.cropBounds(in: image.extent.size, x: x, y: y, width: w, height: h)
                image = image.cropped(to: r.offsetBy(dx: image.extent.minX, dy: image.extent.minY))
            }
            let origin = image.extent.origin
            if origin != .zero { image = image.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y)) }
        }
        if edit.exposure != 0 {
            image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: edit.exposure])
        }
        if edit.warmth != 0 || edit.tint != 0 {
            // Preserve the temperature scale of saved Warmth edits. A lower
            // target tint moves neutral tones toward magenta in Core Image.
            image = image.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6500 - edit.warmth * 1900, y: -edit.tint * 100)
            ])
        }
        if edit.shadows != 0 || edit.highlights != 0 {
            // Anchor black, middle gray and white. Shift the quarter points
            // in a single pass, independent of preview or export resolution.
            image = image.applyingFilter("CIToneCurve", parameters: [
                "inputPoint0": CIVector(x: 0, y: 0),
                "inputPoint1": CIVector(x: 0.25, y: 0.25 + edit.shadows * 0.1),
                "inputPoint2": CIVector(x: 0.5, y: 0.5),
                "inputPoint3": CIVector(x: 0.75, y: 0.75 + edit.highlights * 0.1),
                "inputPoint4": CIVector(x: 1, y: 1)
            ])
        }
        if edit.contrast != 1 || edit.saturation != 1 {
            image = image.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: edit.contrast,
                                                                        kCIInputSaturationKey: edit.saturation])
        }
        return image
    }

    private func apply(_ edit: PhotoEdit, to input: CGImage, adjustmentSource: CIImage? = nil) throws -> CGImage {
        if edit == PhotoEdit() { return input }
        // BGRA lets the histogram read a slider frame without Core Image
        // allocating a separate conversion surface for each new image.
        return try render(edit, image: adjustmentSource ?? CIImage(cgImage: input), space: input.colorSpace,
                          format: adjustmentSource == nil ? .RGBA8 : .BGRA8)
    }

    func render(_ edit: PhotoEdit, image: CIImage, space: CGColorSpace?,
                export: ExportOptions? = nil, format: CIFormat = .RGBA8) throws -> CGImage {
        var output = transformed(edit, input: image)
        let original = output.extent.size
        if let size = export?.outputSize(for: original), size != original {
            // Clamp the crop boundary so the resampler won't blend in transparent edges.
            let scale = CGAffineTransform(scaleX: size.width / original.width, y: size.height / original.height)
            output = output.clampedToExtent().transformed(by: scale, highQualityDownsample: true)
                .cropped(to: CGRect(origin: .zero, size: size))
        }
        let rgb = space?.model == .rgb ? space : CGColorSpace(name: CGColorSpace.sRGB)
        guard let cg = context.createCGImage(output, from: output.extent, format: format, colorSpace: rgb) else {
            throw Failure.unreadable
        }
        return cg
    }

    private func renderOriginal(_ file: ImageFile, edit: PhotoEdit, frameIndex: Int? = nil,
                                export: ExportOptions? = nil) throws -> CGImage {
        if let frameIndex {
            let frame = try file.animationFrame(at: frameIndex)
            return try render(edit, image: CIImage(cgImage: frame), space: frame.colorSpace, export: export)
        }
        guard let raw = CGImageSourceCreateImageAtIndex(file.source, file.index, nil) else {
            throw file.isRAW ? Failure.unsupportedRAW : Failure.unreadable
        }
        let upright = CIImage(cgImage: raw).oriented(file.orientation)
        return try render(edit, image: upright, space: raw.colorSpace, export: export)
    }

    func printImage(url: URL, edit: PhotoEdit, frameIndex: Int? = nil, source: ImageSourceVersion) async throws -> CGImage {
        try await perform(priority: .high) { _ in
            try source.validate(at: url)
            let image = try self.renderOriginal(ImageFile(url), edit: edit, frameIndex: frameIndex)
            try source.validate(at: url)
            return image
        }
    }

    func clipboardPNG(url: URL, edit: PhotoEdit, frameIndex: Int? = nil, source: ImageSourceVersion? = nil) async throws -> Data {
        try await perform(priority: .high) { token in
            try source?.validate(at: url)
            let image = try self.renderOriginal(ImageFile(url), edit: edit, frameIndex: frameIndex)
            try token.check()
            let data = NSMutableData()
            guard let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
            else { throw Failure.writing }
            CGImageDestinationAddImage(output, image, nil)
            guard CGImageDestinationFinalize(output) else { throw Failure.writing }
            try source?.validate(at: url)
            return data as Data
        }
    }

    private func encode(_ result: CGImage, source file: ImageFile, type: UTType, to destination: URL,
                        export: ExportOptions? = nil, check: () throws -> Void = {}) throws {
        var metadata: [CFString: Any] = [kCGImagePropertyOrientation: 1]
        // Sharing keeps its EXIF and GPS policy independent of the export panel.
        let options = export ?? ExportOptions()
        if options.includeCameraDetails {
            if var exif = file.properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                exif[kCGImagePropertyExifPixelXDimension] = result.width
                exif[kCGImagePropertyExifPixelYDimension] = result.height
                metadata[kCGImagePropertyExifDictionary] = exif
            }
            if export != nil, let tiff = file.properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                let camera = tiff.filter {
                    $0.key == kCGImagePropertyTIFFMake || $0.key == kCGImagePropertyTIFFModel
                }
                if !camera.isEmpty { metadata[kCGImagePropertyTIFFDictionary] = camera }
            }
        }
        if options.includeLocation {
            metadata[kCGImagePropertyGPSDictionary] = file.properties[kCGImagePropertyGPSDictionary]
        }
        if type == .webP {
            try WebPEncoder.write(result, metadata: metadata, to: destination, check: check)
            return
        }
        if type == .jpeg || type == .heic {
            metadata[kCGImageDestinationLossyCompressionQuality] = Double(options.quality) / 100
        }
        if type == .jpeg {
            metadata[kCGImageDestinationBackgroundColor] = CGColor(gray: 1, alpha: 1)
        } else if type == .tiff {
            var tiff = metadata[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            tiff[kCGImagePropertyTIFFCompression] = 5 // Lossless LZW
            metadata[kCGImagePropertyTIFFDictionary] = tiff
        }
        guard let out = CGImageDestinationCreateWithURL(destination as CFURL, type.identifier as CFString, 1, nil) else {
            throw Failure.writing
        }
        CGImageDestinationAddImage(out, result, metadata as CFDictionary)
        guard CGImageDestinationFinalize(out) else { throw Failure.writing }
    }

    func shareCopy(url: URL, edit: PhotoEdit, in directory: URL, source: ImageSourceVersion? = nil) async throws -> URL {
        try await perform(priority: .high) { token in
            try source?.validate(at: url)
            let file = try ImageFile(url)
            let image = try self.renderOriginal(file, edit: edit)
            try token.check()
            // A render always has an alpha channel, even for JPEG. Test the cropped pixels.
            let transparent = file.properties[kCGImagePropertyHasAlpha] as? Bool != false
                && self.hasTransparency(image)
            let name = String(url.deletingPathExtension().lastPathComponent.prefix(80)) + " – Edited"
            let output = directory.appendingPathComponent(name).appendingPathExtension(transparent ? "png" : "jpg")
            try self.encode(image, source: file, type: transparent ? .png : .jpeg, to: output)
            try source?.validate(at: url)
            return output
        }
    }

    private func hasTransparency(_ image: CGImage) -> Bool {
        let input = CIImage(cgImage: image)
        let minimum = input.applyingFilter("CIAreaMinimumAlpha", parameters: [kCIInputExtentKey: CIVector(cgRect: input.extent)])
        var alpha: UInt8 = 0
        context.render(minimum, toBitmap: &alpha, rowBytes: 1, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .A8, colorSpace: nil)
        return alpha < 255
    }

    func export(url: URL, edit: PhotoEdit, to destination: URL,
                options: ExportOptions = ExportOptions(), replaceExisting: Bool = true,
                frameIndex: Int? = nil, source: ImageSourceVersion? = nil) async throws {
        let interval = FocalInterval("Export")
        defer { interval.end() }
        // Check cancellation inside writeStaged, before publishing. Once the move
        // succeeds the file exists and must be included in the saved count.
        try await perform(priority: .high, checkAfterWork: false) { token in
            try source?.validate(at: url)
            let sourcePath = url.standardizedFileURL.resolvingSymlinksInPath()
            let destPath = destination.standardizedFileURL.resolvingSymlinksInPath()
            let idKey: Set<URLResourceKey> = [.fileResourceIdentifierKey]
            let sourceID = try? sourcePath.resourceValues(forKeys: idKey).fileResourceIdentifier
            let destID = try? destPath.resourceValues(forKeys: idKey).fileResourceIdentifier
            guard sourcePath != destPath, !(sourceID?.isEqual(destID) ?? false) else { throw Failure.originalDestination }

            guard let type = UTType(filenameExtension: destination.pathExtension),
                  ExportFormat.allCases.contains(where: { $0.type == type }) else { throw Failure.unsupportedExport }
            if let edge = options.maxLongEdge, edge <= 0 { throw Failure.invalidLongEdge }
            let file = try ImageFile(url)
            if type == .webP {
                let size = options.outputSize(for: edit.outputSize(for: file.uprightSize))
                if max(size.width, size.height) > CGFloat(WebPEncoder.maximumDimension) { throw Failure.webPSize }
            }
            let result = try self.renderOriginal(file, edit: edit, frameIndex: frameIndex, export: options)
            try token.check()

            try Self.writeStaged(to: destination, replaceExisting: replaceExisting) { temp in
                try self.encode(result, source: file, type: type, to: temp, export: options, check: token.check)
                try token.check()
                try source?.validate(at: url)
            }
        }
    }

    // Publish only after the copy or render passes its final source check.
    static func writeStaged(to destination: URL, replaceExisting: Bool, write: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let staging = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                 appropriateFor: destination, create: true)
        defer { try? fm.removeItem(at: staging) }
        let temp = staging.appendingPathComponent(destination.lastPathComponent)
        try write(temp)
        if !replaceExisting {
            // Batch exports and file promises have no overwrite confirmation.
            guard renamex_np(temp.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
                let code = errno
                if code == EEXIST { throw CocoaError(.fileWriteFileExists) }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            }
        } else if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: temp)
        } else {
            try fm.moveItem(at: temp, to: destination)
        }
    }
}
