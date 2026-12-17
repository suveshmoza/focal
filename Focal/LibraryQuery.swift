import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Finder declares all candidate types. Image I/O determines still formats.
/// AVFoundation checks individual movie codecs when playback starts.
enum SupportedPhotoFiles {
    private static let readers = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
    static let formats = LibraryFilters.Format.allCases.filter { $0 == .livePhoto || !$0.supportedTypes.isEmpty }
    private static let types = formats.flatMap(\.supportedTypes)
    private static let extensions = Set(types.flatMap(\.extensions))
    static let contentTypes = types.compactMap { UTType($0.identifier) }

    static func contains(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }

    static func canRead(_ identifier: String) -> Bool {
        // Camera readers advertise concrete formats under a common parent.
        identifier == UTType.rawImage.identifier || readers.contains(identifier)
            || VideoFile.types.contains { $0.identifier == identifier }
    }
}

enum LibrarySort: String, CaseIterable, Sendable {
    case dateTaken, dateModified, filename, fileSize

    var title: String {
        switch self {
        case .dateTaken: return "Date Taken"
        case .dateModified: return "Date Modified"
        case .filename: return "Filename"
        case .fileSize: return "File Size"
        }
    }

    var defaultAscending: Bool { self == .filename }

    // Match the expression and direction of each SQLite index. A reverse scan
    // reverses both the key and path, keeping ties deterministic in either order.
    fileprivate var key: String {
        switch self {
        case .dateTaken: return "coalesce(taken,modified)"
        case .dateModified: return "modified"
        case .filename: return "nameOrder"
        case .fileSize: return "bytes"
        }
    }
}

struct MetadataSearch: Hashable, Sendable {
    enum Comparison: String, CaseIterable, Sendable {
        case exactly = "Is"
        case atLeast = "At least"
        case atMost = "At most"

        var sql: String {
            switch self {
            case .exactly: return "="
            case .atLeast: return ">="
            case .atMost: return "<="
            }
        }

        var prefix: String {
            switch self {
            case .exactly: return ""
            case .atLeast: return "≥ "
            case .atMost: return "≤ "
            }
        }
    }

    var camera = ""
    var lens = ""
    var iso: Int?
    var isoComparison: Comparison = .exactly
    var width: Int?
    var height: Int?
    var sizeComparison: Comparison = .exactly
    var from: Date?
    var through: Date?

    var isEmpty: Bool { self == MetadataSearch() }

    var summary: String {
        var parts = [camera, lens].filter { !$0.isEmpty }
        if let iso { parts.append("ISO \(isoComparison.prefix)\(iso)") }
        if let width, let height {
            parts.append("\(sizeComparison.prefix)\(width) × \(height) px")
        } else if let width {
            parts.append("Width \(sizeComparison.prefix)\(width) px")
        } else if let height {
            parts.append("Height \(sizeComparison.prefix)\(height) px")
        }
        let start = from?.formatted(date: .abbreviated, time: .omitted)
        let end = through?.formatted(date: .abbreviated, time: .omitted)
        if let start, let end {
            parts.append(start == end ? start : "\(start) – \(end)")
        } else if let start {
            parts.append("From \(start)")
        } else if let end {
            parts.append("Through \(end)")
        }
        return parts.joined(separator: ", ")
    }
}

struct LibraryFilters: Hashable, Sendable {
    enum Edits: String, CaseIterable, Sendable {
        case edited = "Edited"
        case unedited = "Unedited"
    }

    enum Format: String, CaseIterable, Sendable {
        case jpeg = "JPEG"
        case heif = "HEIC / HEIF"
        case png = "PNG"
        case tiff = "TIFF"
        case webP = "WebP"
        case avif = "AVIF"
        case jpegXL = "JPEG XL"
        case jpeg2000 = "JPEG 2000"
        case gif = "GIF"
        case bmp = "BMP"
        case raw = "RAW"
        case video = "Video"
        case livePhoto = "Live Photos"

        typealias FileType = (identifier: String, extensions: [String])

        var types: [FileType] {
            switch self {
            case .jpeg: return [(UTType.jpeg.identifier, ["jpg", "jpeg", "jpe"])]
            case .heif: return [(UTType.heic.identifier, ["heic"]), (UTType.heif.identifier, ["heif", "hif"])]
            case .png: return [(UTType.png.identifier, ["png"])]
            case .tiff: return [(UTType.tiff.identifier, ["tif", "tiff"])]
            case .webP: return [(UTType.webP.identifier, ["webp"])]
            case .avif: return [("public.avif", ["avif"])]
            case .jpegXL: return [("public.jpeg-xl", ["jxl"])]
            case .jpeg2000: return [("public.jpeg-2000", ["jp2", "jpf", "jpx", "j2k", "j2c"])]
            case .gif: return [(UTType.gif.identifier, ["gif"])]
            case .bmp: return [(UTType.bmp.identifier, ["bmp", "dib"])]
            case .raw: return [(UTType.rawImage.identifier, ImageFile.rawExtensions)]
            case .video: return VideoFile.types
            case .livePhoto: return [] // These are pairs of existing file types.
            }
        }

        var supportedTypes: [FileType] { types.filter { SupportedPhotoFiles.canRead($0.identifier) } }
        var extensions: [String] { types.flatMap(\.extensions) }
    }

    enum Orientation: String, CaseIterable, Sendable {
        case landscape = "Landscape"
        case portrait = "Portrait"
        case square = "Square"

        static func value(for size: CGSize) -> CatalogValue {
            guard size.width > 0, size.height > 0 else { return .null }
            if size.width == size.height { return .text(square.rawValue) }
            return .text(size.width > size.height ? landscape.rawValue : portrait.rawValue)
        }
    }

    var favoritesOnly = false
    var edits: Edits?
    var format: Format?
    var orientation: Orientation?
    var metadata = MetadataSearch()
    var finderTag: String?

    var isEmpty: Bool { self == LibraryFilters() }
    var summary: String {
        [favoritesOnly ? "Favorites" : nil, edits?.rawValue, format?.rawValue, orientation?.rawValue,
         metadata.isEmpty ? nil : metadata.summary, finderTag.map { "Tag “\($0)”" }]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

struct LibraryQuery: Hashable, Sendable {
    var folder: UUID? = nil
    var album: UUID? = nil
    var search = ""
    var sort: LibrarySort = .dateTaken
    var ascending = false
    var favoritesOnly = false
    var filters = LibraryFilters()

    var isFiltered: Bool {
        folder != nil || album != nil || !search.isEmpty || favoritesOnly || !filters.isEmpty
    }

    // Removable volumes don't always supply a stable inode and volume UUID.
    // Such marks are path-local and expire when the file's signature changes.
    static let membershipIdentity = "coalesce(photos.identity,printf('local:%!.17g:%d',photos.modified,photos.bytes))"
    // In a SELECT column a tuple IN may scan every favorite to check for NULL
    // on a miss. Use an indexed lookup for each visible photo instead.
    static let isFavorite = "EXISTS (SELECT 1 FROM favorites WHERE favorites.path=photos.path AND favorites.identity=\(membershipIdentity))"

    static func normalized(_ name: String) -> String {
        if name.utf8.allSatisfy({ $0 < 128 }) { return name.lowercased() }
        return name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
    }

    // Prefix each numeric run with its significant length. SQLite can then
    // compare filenames naturally using an ordinary indexed text comparison.
    static func nameOrder(_ normalized: String) -> String {
        var bytes = [UInt8]()
        let source = normalized.utf8
        var i = source.startIndex
        while i < source.endIndex {
            if !(48...57).contains(source[i]) {
                bytes.append(source[i])
                source.formIndex(after: &i)
                continue
            }
            while i < source.endIndex, source[i] == 48 { source.formIndex(after: &i) }
            let start = i
            while i < source.endIndex, (48...57).contains(source[i]) { source.formIndex(after: &i) }
            let count = source.distance(from: start, to: i)
            bytes.append(48)
            bytes.append(UInt8(48 + count / 100))
            bytes.append(UInt8(48 + count / 10 % 10))
            bytes.append(UInt8(48 + count % 10))
            bytes.append(contentsOf: source[start..<i])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    var order: String {
        let direction = ascending ? "ASC" : "DESC"
        let pathDirection = ascending == sort.defaultAscending ? "ASC" : "DESC"
        return "\(sort.key) \(direction),path \(pathDirection)"
    }

    var filter: (sql: String, values: [CatalogValue]) {
        var predicates = ["photos.path NOT IN (SELECT motion FROM live_pairs)"]
        var values: [CatalogValue] = []
        if let album {
            predicates.append("(photos.path,\(Self.membershipIdentity)) IN (SELECT path,identity FROM album_items WHERE album=?)")
            values.append(.text(album.uuidString))
        }
        if favoritesOnly || filters.favoritesOnly {
            // In WHERE, tuple membership lets SQLite start with the smaller favorites table.
            predicates.append("(photos.path,\(Self.membershipIdentity)) IN (SELECT path,identity FROM favorites)")
        }
        if let edits = filters.edits {
            let edited = """
                photos.rowid IN (
                    SELECT p.rowid FROM edits JOIN photos p ON p.path=edits.path
                    WHERE edits.identity IS NULL OR edits.identity=p.identity
                )
                """
            predicates.append(edits == .edited ? edited : "NOT " + edited)
        }
        if filters.format == .livePhoto {
            predicates.append("photos.path IN (SELECT still FROM live_pairs)")
        } else if let format = filters.format {
            // RAW has dozens of extensions. Compare the suffix once per
            // length instead of scanning the whole name for every pattern.
            let groups = Dictionary(grouping: format.extensions, by: \.count)
            let clauses = groups.sorted(by: { $0.key < $1.key }).map { length, extensions in
                let parameters = Array(repeating: "?", count: extensions.count).joined(separator: ",")
                values.append(contentsOf: extensions.map { .text("." + $0) })
                return "substr(coalesce(filename,lower(path)),-\(length + 1)) IN (\(parameters))"
            }
            predicates.append("(" + clauses.joined(separator: " OR ") + ")")
        }
        if let orientation = filters.orientation {
            predicates.append("orientation=?")
            values.append(.text(orientation.rawValue))
        }
        if let tag = filters.finderTag {
            // A tag on either component identifies the single Live Photo.
            predicates.append("""
                photos.path IN (SELECT coalesce(still,path) FROM finder_tags
                                LEFT JOIN live_pairs ON motion=path WHERE tag=?)
                """)
            values.append(.text(tag.precomposedStringWithCanonicalMapping))
        }
        let metadata = filters.metadata
        if !metadata.camera.isEmpty {
            predicates.append("instr(camera,?)>0")
            values.append(.text(Self.normalized(metadata.camera)))
        }
        if !metadata.lens.isEmpty {
            predicates.append("instr(lens,?)>0")
            values.append(.text(Self.normalized(metadata.lens)))
        }
        if let iso = metadata.iso {
            predicates.append("iso\(metadata.isoComparison.sql)?")
            values.append(.integer(iso))
        }
        // Size refers to the original photo in its EXIF orientation. A zero
        // dimension is an unreadable file and must not match an upper bound.
        if let width = metadata.width {
            predicates.append("pixelWidth>0 AND pixelWidth\(metadata.sizeComparison.sql)?")
            values.append(.integer(width))
        }
        if let height = metadata.height {
            predicates.append("pixelHeight>0 AND pixelHeight\(metadata.sizeComparison.sql)?")
            values.append(.integer(height))
        }
        // Unlike the timeline, an explicit capture date excludes files with
        // only a modification date. Calendar boundaries include the last day.
        if let from = metadata.from {
            predicates.append("taken>=?")
            values.append(.number(Calendar.current.startOfDay(for: from).timeIntervalSince1970))
        }
        if let through = metadata.through, let day = Calendar.current.dateInterval(of: .day, for: through) {
            predicates.append("taken<?")
            values.append(.number(day.end.timeIntervalSince1970))
        }
        if let folder {
            predicates.append("EXISTS (SELECT 1 FROM entries WHERE folder=? AND entries.path=photos.path)")
            values.append(.text(folder.uuidString))
        }
        if !search.isEmpty {
            predicates.append("instr(filename,?)>0")
            values.append(.text(Self.normalized(search)))
        }
        return (" WHERE " + predicates.joined(separator: " AND "), values)
    }
}
