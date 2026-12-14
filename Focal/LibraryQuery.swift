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

struct LibraryQuery: Hashable, Sendable {
    var folder: UUID? = nil
    var search = ""
    var sort: LibrarySort = .dateTaken
    var ascending = false
    var favoritesOnly = false

    // Removable volumes don't always supply a stable inode and volume UUID.
    // Such marks are path-local and expire when the file's signature changes.
    static let favoriteIdentity = "coalesce(photos.identity,printf('local:%!.17g:%d',photos.modified,photos.bytes))"
    static let isFavorite = "(photos.path,\(favoriteIdentity)) IN (SELECT path,identity FROM favorites)"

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
        if favoritesOnly { predicates.append(Self.isFavorite) }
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
