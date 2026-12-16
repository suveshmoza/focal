import Foundation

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

        var extensions: [String] {
            switch self {
            case .jpeg: return ["jpg", "jpeg", "jpe"]
            case .heif: return ["heic", "heif"]
            case .png: return ["png"]
            case .tiff: return ["tif", "tiff"]
            case .webP: return ["webp"]
            }
        }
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

    var isEmpty: Bool { self == LibraryFilters() }
    var summary: String {
        [favoritesOnly ? "Favorites" : nil, edits?.rawValue, format?.rawValue, orientation?.rawValue,
         metadata.isEmpty ? nil : metadata.summary]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

struct LibraryQuery: Hashable, Sendable {
    var folder: UUID? = nil
    var search = ""
    var sort: LibrarySort = .dateTaken
    var ascending = false
    var favoritesOnly = false
    var filters = LibraryFilters()

    // Removable volumes don't always supply a stable inode and volume UUID.
    // Such marks are path-local and expire when the file's signature changes.
    static let favoriteIdentity = "coalesce(photos.identity,printf('local:%!.17g:%d',photos.modified,photos.bytes))"
    // In a SELECT column a tuple IN may scan every favorite to check for NULL
    // on a miss. Use an indexed lookup for each visible photo instead.
    static let isFavorite = "EXISTS (SELECT 1 FROM favorites WHERE favorites.path=photos.path AND favorites.identity=\(favoriteIdentity))"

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
        var predicates: [String] = []
        var values: [CatalogValue] = []
        if favoritesOnly || filters.favoritesOnly {
            // In WHERE, tuple membership lets SQLite start with the smaller favorites table.
            predicates.append("(photos.path,\(Self.favoriteIdentity)) IN (SELECT path,identity FROM favorites)")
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
        if let format = filters.format {
            let clauses = format.extensions.map { _ in "coalesce(filename, lower(path)) GLOB ?" }
            predicates.append("(" + clauses.joined(separator: " OR ") + ")")
            values.append(contentsOf: format.extensions.map { .text("*." + $0) })
        }
        if let orientation = filters.orientation {
            predicates.append("orientation=?")
            values.append(.text(orientation.rawValue))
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
        return (predicates.isEmpty ? "" : " WHERE " + predicates.joined(separator: " AND "), values)
    }
}
