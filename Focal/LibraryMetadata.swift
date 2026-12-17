import Foundation
import ImageIO

// A path can be reused for another photo. Pair an inode with its volume and
// birth time, and never infer moves for multiply linked files.
struct CatalogFile {
    let path: String
    let modified: Double
    let attributeChanged: Double
    let bytes: Int
    let identity: String?
    let movable: Bool

    init?(_ url: URL, volumes: inout [dev_t: String]) {
        path = url.path
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
        attributeChanged = Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1_000_000_000
        bytes = Int(info.st_size)
        let birth = info.st_birthtimespec
        if volumes[info.st_dev] == nil {
            volumes[info.st_dev] = (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) ?? ""
        }
        if let volume = volumes[info.st_dev], !volume.isEmpty, info.st_ino != 0, birth.tv_sec > 0 {
            identity = "\(volume):\(info.st_ino):\(birth.tv_sec):\(birth.tv_nsec)"
        } else {
            identity = nil
        }
        movable = identity != nil && info.st_nlink == 1
    }

    init?(_ url: URL) {
        var volumes = [dev_t: String]()
        self.init(url, volumes: &volumes)
    }
}

enum CatalogMetadata {
    case photo(filename: String, order: String, capture: CaptureProperties, tags: [String])
    case tagsOnly([String])
}

struct CaptureProperties {
    var isAnimated = false
    var liveIdentifier: String?
    var taken: CatalogValue = .null
    var uprightSize: CGSize = .zero
    var camera = ""
    var lens = ""
    var iso: CatalogValue = .null
}

private let membershipTables = ["favorites", "album_items"]

// This object belongs to one scanner. All filesystem and Image I/O work
// happens before opening a write transaction.
final class CatalogIndexer {
    private let known: CatalogStatement
    private let update: CatalogStatement
    private let stampTags: CatalogStatement
    private let clearTags: CatalogStatement
    private let addTag: CatalogStatement
    private let editsExist: CatalogStatement
    private let membershipsExist: CatalogStatement
    private let memberships: [(move: CatalogStatement, pin: CatalogStatement)]
    private let attach: CatalogStatement
    private let move: CatalogStatement
    private let ambiguous: CatalogStatement
    private let occupant: CatalogStatement
    private let displace: CatalogStatement
    private let clear: CatalogStatement
    private let recover: CatalogStatement
    private let forget: CatalogStatement
    private let parser = DateFormatter()
    private var properties: [String: (file: CatalogFile, capture: CaptureProperties, tags: [String])] = [:]
    private var volumes: [dev_t: String] = [:]

    init(_ db: LibraryDatabase) throws {
        // A NULL camera means a pre-migration row. Empty strings record that
        // the scan completed but the file had no camera or lens information.
        known = try db.query("SELECT modified,bytes,identity,camera IS NOT NULL,animated,finderTagStamp,liveID FROM photos WHERE path=?")
        stampTags = try db.query("UPDATE photos SET finderTagStamp=? WHERE path=?")
        clearTags = try db.query("DELETE FROM finder_tags WHERE path=?")
        addTag = try db.query("INSERT OR IGNORE INTO finder_tags(path,tag) VALUES(?,?)")
        update = try db.query("""
            INSERT INTO photos(path,modified,bytes,identity,filename,nameOrder,taken,pixelWidth,pixelHeight,orientation,camera,lens,iso,animated,finderTagStamp,liveID)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(path) DO UPDATE SET modified=excluded.modified,bytes=excluded.bytes,identity=excluded.identity,
                filename=excluded.filename,nameOrder=excluded.nameOrder,taken=excluded.taken,
                pixelWidth=excluded.pixelWidth,pixelHeight=excluded.pixelHeight,orientation=excluded.orientation,
                camera=excluded.camera,lens=excluded.lens,iso=excluded.iso,animated=excluded.animated,
                finderTagStamp=excluded.finderTagStamp,liveID=excluded.liveID
            """)
        editsExist = try db.query("SELECT EXISTS(SELECT 1 FROM edits) OR EXISTS(SELECT 1 FROM displaced_edits)")
        membershipsExist = try db.query("SELECT EXISTS(SELECT 1 FROM favorites) OR EXISTS(SELECT 1 FROM album_items)")
        // A photo may appear in several albums. Only multiple paths for one
        // identity make a Finder move ambiguous.
        memberships = try membershipTables.map { table in
            let move = try db.query("""
                UPDATE OR IGNORE \(table) SET path=? WHERE identity=? AND movable=1 AND path!=?
                AND (SELECT count(DISTINCT path) FROM \(table) WHERE identity=?)=1
                """)
            let pin = try db.query("UPDATE \(table) SET movable=0 WHERE identity=? AND movable=1")
            return (move, pin)
        }
        attach = try db.query("UPDATE edits SET identity=?,movable=? WHERE path=? AND identity IS NULL")
        occupant = try db.query("SELECT identity,recipe FROM edits WHERE path=?")
        displace = try db.query("""
            INSERT OR REPLACE INTO displaced_edits(identity,recipe)
            SELECT identity,recipe FROM edits WHERE path=? AND movable=1 AND identity IS NOT NULL
            """)
        clear = try db.query("DELETE FROM edits WHERE path=?")
        recover = try db.query("""
            INSERT OR IGNORE INTO edits(path,recipe,identity,movable)
            SELECT ?,recipe,identity,1 FROM displaced_edits WHERE identity=?
            AND NOT EXISTS (SELECT 1 FROM edits WHERE identity=?)
            """)
        forget = try db.query("DELETE FROM displaced_edits WHERE identity=?")
        ambiguous = try db.query("UPDATE edits SET movable=0 WHERE identity=? AND movable=1")
        move = try db.query("""
            UPDATE OR IGNORE edits SET path=? WHERE identity=? AND movable=1 AND path!=?
            AND (SELECT count(*) FROM edits WHERE identity=?)=1
            """)
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
        parser.isLenient = false
    }

    func file(at url: URL) -> CatalogFile? {
        CatalogFile(url, volumes: &volumes)
    }

    // The write transaction keeps this answer valid for the entire batch.
    func hasEdits() throws -> Bool {
        try exists(editsExist)
    }

    func hasMemberships() throws -> Bool {
        try exists(membershipsExist)
    }

    private func exists(_ statement: CatalogStatement) throws -> Bool {
        try statement.bind([])
        guard try statement.step() else { return false }
        let result = statement.integer(0) != 0
        try statement.step()
        return result
    }

    func metadata(for file: CatalogFile) throws -> CatalogMetadata? {
        try known.bind([.text(file.path)])
        if try known.step() {
            // Recheck only files eligible for metadata added since their last scan.
            var needsBackfill = false
            if known.isNull(4) || known.isNull(6) {
                let url = URL(fileURLWithPath: file.path, isDirectory: false)
                needsBackfill = (known.isNull(4) && ImageFile.mayAnimate(url))
                    || (known.isNull(6) && (LivePhoto.isStill(url) || LivePhoto.isMotion(url)))
            }
            let current = !needsBackfill && known.double(0) == file.modified && known.integer(1) == file.bytes
                && known.integer(3) == 1 && (known.isNull(2) ? nil : known.string(2)) == file.identity
            // Finder changes file attributes without touching the photo's
            // modification date. Backfill tags without reopening the image.
            let tagsCurrent = !known.isNull(5) && known.double(5) == file.attributeChanged
            try known.step() // Release the read snapshot before BEGIN IMMEDIATE.
            if current { return tagsCurrent ? nil : .tagsOnly(readTags(for: file)) }
        }
        return readMetadata(for: file)
    }

    func readMetadata(for file: CatalogFile) -> CatalogMetadata {
        let start = file.path.lastIndex(of: "/").map { file.path.index(after: $0) } ?? file.path.startIndex
        let name = LibraryQuery.normalized(String(file.path[start...]))
        let capture: CaptureProperties
        let tags: [String]
        if let key = file.identity, let cached = properties[key],
           cached.file.modified == file.modified, cached.file.bytes == file.bytes {
            capture = cached.capture
            // Hard links share extended attributes as well as image data.
            tags = cached.file.attributeChanged == file.attributeChanged ? cached.tags : readTags(for: file)
        } else {
            capture = autoreleasepool { readProperties(file) }
            tags = readTags(for: file)
            if let key = file.identity {
                if properties.count >= 1024 { properties.removeAll(keepingCapacity: true) }
                properties[key] = (file, capture, tags)
            }
        }
        return .photo(filename: name, order: LibraryQuery.nameOrder(name), capture: capture, tags: tags)
    }

    private func readTags(for file: CatalogFile) -> [String] {
        autoreleasepool {
            let url = URL(fileURLWithPath: file.path, isDirectory: false)
            return (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
        }
    }

    private func readProperties(_ file: CatalogFile) -> CaptureProperties {
        let url = URL(fileURLWithPath: file.path, isDirectory: false)
        if VideoFile.contains(url) {
            guard let movie = VideoFile.metadata(url) else { return CaptureProperties() }
            var capture = CaptureProperties(uprightSize: movie.uprightSize)
            if LivePhoto.isMotion(url) { capture.liveIdentifier = movie.contentIdentifier }
            if let date = movie.creationDate { capture.taken = .number(date.timeIntervalSince1970) }
            return capture
        }
        guard let image = try? ImageFile(url) else { return CaptureProperties() }
        let metadata = CameraMetadata(image.properties)
        var capture = CaptureProperties(isAnimated: image.isAnimated, uprightSize: image.uprightSize)
        if LivePhoto.isStill(url) { capture.liveIdentifier = LivePhoto.stillIdentifier(image.properties) }
        capture.camera = LibraryQuery.normalized(metadata.camera)
        capture.lens = LibraryQuery.normalized(metadata.lens)
        if let iso = metadata.iso { capture.iso = .integer(iso) }
        if let raw = metadata.exif[kCGImagePropertyExifDateTimeOriginal] as? String, let date = parser.date(from: raw) {
            capture.taken = .number(date.timeIntervalSince1970)
        }
        return capture
    }

    // Trash and Finder can reuse a path while the previous photo's recipe
    // still occupies it. Keep identifiable recipes available for a later scan.
    func vacate(_ path: CatalogValue, keeping identity: String?, allowLegacy: Bool) throws {
        try occupant.bind([path])
        guard try occupant.step() else { return }
        let keep = occupant.isNull(0) ? allowLegacy : identity == occupant.string(0)
        try occupant.step()
        guard !keep else { return }
        try displace.bind([path])
        try displace.step()
        try clear.bind([path])
        try clear.step()
    }

    func write(_ metadata: CatalogMetadata, for file: CatalogFile, reconcileEdits: Bool = true,
               reconcileMemberships: Bool = true) throws {
        let path = CatalogValue.text(file.path)
        switch metadata {
        case .tagsOnly(let tags):
            try stampTags.bind([.number(file.attributeChanged), path])
            try stampTags.step()
            try writeTags(tags, at: path)
        case .photo(let filename, let order, let capture, let tags):
            try writePhoto(file, filename: filename, order: order, capture: capture,
                           reconcileEdits: reconcileEdits, reconcileMemberships: reconcileMemberships)
            try writeTags(tags, at: path)
        }
    }

    private func writeTags(_ tags: [String], at path: CatalogValue) throws {
        try clearTags.bind([path])
        try clearTags.step()
        for tag in tags where !tag.isEmpty {
            try addTag.bind([path, .text(tag.precomposedStringWithCanonicalMapping)])
            try addTag.step()
        }
    }

    private func writePhoto(_ file: CatalogFile, filename: String, order: String, capture: CaptureProperties,
                            reconcileEdits: Bool, reconcileMemberships: Bool) throws {
        let path = CatalogValue.text(file.path)
        if let identity = file.identity {
            try reconcile(path, identity: identity, movable: file.movable, reconcileEdits: reconcileEdits,
                          reconcileMemberships: reconcileMemberships)
        }
        // A rename or volume reconnect may just have recovered an existing
        // recipe. Classify the rendered photo, keeping the original size too.
        var size = capture.uprightSize
        if reconcileEdits && size != .zero {
            try occupant.bind([path])
            if try occupant.step() {
                if occupant.isNull(0) || file.identity == occupant.string(0),
                   let edit = try? JSONDecoder().decode(PhotoEdit.self, from: occupant.data(1)) {
                    size = edit.outputSize(for: size)
                }
                try occupant.step()
            }
        }
        try update.bind([path, .number(file.modified), .integer(file.bytes), file.identity.map(CatalogValue.text) ?? .null,
                         .text(filename), .text(order), capture.taken,
                         .integer(Int(capture.uprightSize.width)), .integer(Int(capture.uprightSize.height)),
                         LibraryFilters.Orientation.value(for: size), .text(capture.camera), .text(capture.lens), capture.iso,
                         .integer(capture.isAnimated ? 1 : 0), .number(file.attributeChanged),
                         .text(LivePhoto.key(file.path, identifier: capture.liveIdentifier))])
        try update.step()
    }

    private func reconcile(_ path: CatalogValue, identity: String, movable: Bool,
                           reconcileEdits: Bool, reconcileMemberships: Bool) throws {
        let key = CatalogValue.text(identity)
        if reconcileMemberships {
            for pair in memberships {
                let statement = movable ? pair.move : pair.pin
                try statement.bind(movable ? [path, key, path, key] : [key])
                try statement.step()
            }
        }
        guard reconcileEdits else { return }
        try vacate(path, keeping: identity, allowLegacy: true)
        try attach.bind([key, .integer(movable ? 1 : 0), path])
        try attach.step()
        if movable {
            try move.bind([path, key, path, key])
            try move.step()
            try recover.bind([path, key, key])
            try recover.step()
            try forget.bind([key])
            try forget.step()
        } else {
            try ambiguous.bind([key])
            try ambiguous.step()
        }
    }
}

extension LibraryDatabase {
    func backfillNames() throws -> Bool {
        let rows = try query("SELECT rowid,path FROM photos WHERE rowid>? AND filename IS NULL LIMIT 256")
        let update = try query("UPDATE photos SET filename=?,nameOrder=? WHERE path=? AND filename IS NULL")
        var last = 0
        while true {
            try rows.bind([.integer(last)])
            var batch = [(String, String)]()
            while try rows.step() {
                last = rows.integer(0)
                let path = rows.string(1)
                batch.append((path, LibraryQuery.normalized((path as NSString).lastPathComponent)))
            }
            if batch.isEmpty { return last != 0 }
            try transaction {
                for (path, name) in batch {
                    try update.bind([.text(name), .text(LibraryQuery.nameOrder(name)), .text(path)])
                    try update.step()
                }
            }
        }
    }

    // The destination can be inside the system Trash. No read of that path
    // is required to retain the recipe for a later restoration.
    func recordMoves(_ changes: [URL: URL], roots: [LibraryFolder], trashing: Bool) throws {
        let indexer = try CatalogIndexer(self)
        var restored: [(CatalogFile, CatalogMetadata)] = []
        var identities = [URL: String]()
        if !trashing {
            for destination in changes.values {
                guard let file = indexer.file(at: destination) else { continue }
                identities[destination] = file.identity
                if roots.contains(where: { pathIsWithin(destination.path, directory: $0.url.path) }) {
                    // A filesystem event can index this path before the move
                    // transaction transfers its saved crop or rotation.
                    restored.append((file, indexer.readMetadata(for: file)))
                }
            }
        }
        let remove = try query("DELETE FROM entries WHERE path=?")
        let moveEdit = try query("""
            UPDATE OR IGNORE edits SET path=? WHERE path=? AND (identity IS NULL OR ? IS NULL OR identity=?)
            """)
        // A Focal rename identifies the exact path even for hard links. Keep
        // marks at their original path while in Trash so Undo restores them.
        let moveMemberships = try membershipTables.map { table in
            try query("""
                UPDATE OR IGNORE \(table) SET path=? WHERE path=? AND identity=coalesce(?,
                    (SELECT \(LibraryQuery.membershipIdentity) FROM photos WHERE path=? AND identity IS NULL))
                """)
        }
        let add = try query("INSERT OR REPLACE INTO entries(folder,path,modified) VALUES(?,?,?)")
        try transaction {
            for (source, destination) in changes {
                let key = identities[destination].map(CatalogValue.text) ?? .null
                if !trashing {
                    // With no file ID, use the cached signature before deleting
                    // the source. The destination must match it to retain membership.
                    for move in moveMemberships {
                        try move.bind([.text(destination.path), .text(source.path), key, .text(source.path)])
                        try move.step()
                    }
                }
                try remove.bind([.text(source.path)])
                try remove.step()
                try indexer.vacate(.text(destination.path), keeping: identities[destination], allowLegacy: false)
                try moveEdit.bind([.text(destination.path), .text(source.path), key, key])
                try moveEdit.step()
            }
            for (file, metadata) in restored {
                for folder in roots where pathIsWithin(file.path, directory: folder.url.path) {
                    try add.bind([.text(folder.id.uuidString), .text(file.path), .number(file.modified)])
                    try add.step()
                }
                try indexer.write(metadata, for: file)
            }
        }
    }
}
