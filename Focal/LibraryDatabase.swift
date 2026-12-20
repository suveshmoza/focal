import Foundation
import SQLite3

struct PhotoItem: Identifiable, Hashable, Sendable {
    let url: URL
    let modified: Date
    var isFavorite = false
    var isAnimated = false
    var isLivePhoto = false
    // Only a catalog page can rule out an edit without a filesystem lookup.
    var mayHaveEdit = true
    // A rescan can replace a file without changing its path or timestamp.
    var sourceIdentity: String?
    var uprightSize: CGSize = .zero
    var id: URL { url }
}

struct PhotoPeriod: Identifiable, Equatable, Sendable {
    let start: Date
    let cover: PhotoItem
    let count: Int
    var id: Date { start }
}

struct LibraryFolder: Identifiable, Equatable {
    let id: UUID
    var url: URL
    var isAvailable: Bool
}

struct CatalogError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum CatalogValue {
    case text(String), number(Double), integer(Int), data(Data), null
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class CatalogStatement {
    private let db: OpaquePointer
    private let statement: OpaquePointer

    init(_ db: OpaquePointer, sql: String) throws {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let handle else {
            throw CatalogError(message: String(cString: sqlite3_errmsg(db)))
        }
        self.db = db
        self.statement = handle
    }

    deinit { sqlite3_finalize(statement) }

    func bind(_ values: [CatalogValue]) throws {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let rc: Int32
            switch value {
            case .null:
                rc = sqlite3_bind_null(statement, index)
            case .text(let string):
                rc = sqlite3_bind_text(statement, index, string, -1, sqliteTransient)
            case .number(let number):
                rc = sqlite3_bind_double(statement, index, number)
            case .integer(let integer):
                rc = sqlite3_bind_int64(statement, index, Int64(integer))
            case .data(let data):
                rc = data.withUnsafeBytes { buffer in
                    sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(buffer.count), sqliteTransient)
                }
            }
            guard rc == SQLITE_OK else { throw error() }
        }
    }

    @discardableResult
    func step() throws -> Bool {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw error()
        }
    }

    func isNull(_ column: Int32) -> Bool { sqlite3_column_type(statement, column) == SQLITE_NULL }
    func string(_ column: Int32) -> String { String(cString: sqlite3_column_text(statement, column)) }
    func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
    func integer(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
    func data(_ column: Int32) -> Data {
        Data(bytes: sqlite3_column_blob(statement, column), count: Int(sqlite3_column_bytes(statement, column)))
    }

    private func error() -> CatalogError { CatalogError(message: String(cString: sqlite3_errmsg(db))) }
}

final class LibraryDatabase {
    private let db: OpaquePointer

    struct Revision: Equatable {
        let version: Int
        let changes: Int
    }

    // Keep recent window queries hot without retaining photos. Bound the
    // backing arrays, including spare capacity, to 8 MiB per connection.
    private static let matchCapacity = 8 * 1024 * 1024 / MemoryLayout<Int>.stride
    private var matchCache: [(query: LibraryQuery, revision: Revision, ids: [Int])] = []

    // Each connection stays on its owning queue. WAL lets the grid read during scans.
    private init(path: String, flags: Int32) throws {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(path, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Couldn’t open Focal’s library."
            if let handle { sqlite3_close(handle) }
            throw CatalogError(message: message)
        }
        db = handle
    }

    convenience init(path: String, createSchema: Bool = true) throws {
        try self.init(path: path, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_URI)
        sqlite3_busy_timeout(db, 2000)
        try exec("PRAGMA foreign_keys=ON; PRAGMA synchronous=NORMAL;")
        if createSchema {
            try exec("""
                PRAGMA journal_mode=WAL;
                CREATE TABLE IF NOT EXISTS folders(id TEXT PRIMARY KEY, path TEXT NOT NULL, bookmark BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS entries(
                    folder TEXT NOT NULL REFERENCES folders(id) ON DELETE CASCADE,
                    path TEXT NOT NULL, modified REAL NOT NULL, PRIMARY KEY(folder,path)
                ) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS membership ON entries(path);
                CREATE TABLE IF NOT EXISTS photos(path TEXT PRIMARY KEY, modified REAL NOT NULL);
                CREATE INDEX IF NOT EXISTS photo_order ON photos(modified DESC,path);
                CREATE TABLE IF NOT EXISTS finder_tags(
                    path TEXT NOT NULL REFERENCES photos(path) ON DELETE CASCADE,
                    tag TEXT NOT NULL, PRIMARY KEY(path,tag)
                ) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS finder_tag_names ON finder_tags(tag);
                CREATE TABLE IF NOT EXISTS edits(path TEXT PRIMARY KEY, recipe BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS displaced_edits(identity TEXT PRIMARY KEY, recipe BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS favorites(
                    path TEXT NOT NULL, identity TEXT NOT NULL, movable INTEGER NOT NULL,
                    PRIMARY KEY(path,identity)
                ) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS favorite_identity ON favorites(identity);
                CREATE TABLE IF NOT EXISTS albums(
                    id TEXT PRIMARY KEY, name TEXT NOT NULL, nameKey TEXT NOT NULL UNIQUE
                );
                CREATE TABLE IF NOT EXISTS album_items(
                    album TEXT NOT NULL REFERENCES albums(id) ON DELETE CASCADE,
                    path TEXT NOT NULL, identity TEXT NOT NULL, movable INTEGER NOT NULL,
                    PRIMARY KEY(album,path,identity)
                ) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS album_identity ON album_items(identity,path);
                CREATE TRIGGER IF NOT EXISTS add_photo AFTER INSERT ON entries BEGIN
                    INSERT INTO photos(path,modified) VALUES(NEW.path,NEW.modified)
                    ON CONFLICT(path) DO UPDATE SET modified=excluded.modified WHERE modified != excluded.modified;
                END;
                CREATE TRIGGER IF NOT EXISTS modify_photo AFTER UPDATE OF modified ON entries BEGIN
                    UPDATE photos SET modified=NEW.modified WHERE path=NEW.path;
                END;
                CREATE TRIGGER IF NOT EXISTS forget_photo AFTER DELETE ON entries BEGIN
                    DELETE FROM photos WHERE path=OLD.path AND NOT EXISTS(SELECT 1 FROM entries WHERE path=OLD.path);
                END;
                """)
            try migrateCatalog()
        }
    }

    private func migrateCatalog() throws {
        let version = try query("PRAGMA user_version")
        guard try version.step() else { return }
        let source = version.integer(0)
        guard source < 7 else { return }
        try transaction {
            if source < 1 {
                try exec("""
                    ALTER TABLE folders ADD COLUMN writable INTEGER NOT NULL DEFAULT 0;
                    ALTER TABLE photos ADD COLUMN identity TEXT;
                    ALTER TABLE edits ADD COLUMN identity TEXT;
                    ALTER TABLE edits ADD COLUMN movable INTEGER NOT NULL DEFAULT 0;
                    CREATE INDEX edit_identity ON edits(identity) WHERE identity IS NOT NULL;
                    PRAGMA user_version=1;
                    """)
            }
            let hasTaken = try query("SELECT 1 FROM pragma_table_info('photos') WHERE name='taken'")
            if try !hasTaken.step() {
                try exec("""
                    ALTER TABLE photos ADD COLUMN taken REAL;
                    ALTER TABLE photos ADD COLUMN bytes INTEGER NOT NULL DEFAULT 0;
                    ALTER TABLE photos ADD COLUMN filename TEXT;
                    ALTER TABLE photos ADD COLUMN nameOrder TEXT;
                    CREATE INDEX taken_order ON photos(coalesce(taken,modified) DESC,path);
                    CREATE INDEX size_order ON photos(bytes DESC,path);
                    CREATE INDEX name_order ON photos(nameOrder,path);
                    """)
            }
            if source < 3 {
                try exec("""
                    ALTER TABLE photos ADD COLUMN pixelWidth INTEGER;
                    ALTER TABLE photos ADD COLUMN pixelHeight INTEGER;
                    ALTER TABLE photos ADD COLUMN orientation TEXT;
                    """)
            }
            // Keep the cached grid readable while the background scanner
            // fills in metadata, including on drives that reconnect later.
            if source < 4 {
                try exec("""
                    ALTER TABLE photos ADD COLUMN camera TEXT;
                    ALTER TABLE photos ADD COLUMN lens TEXT;
                    ALTER TABLE photos ADD COLUMN iso INTEGER;
                    """)
            }
            if source < 5 {
                try exec("ALTER TABLE photos ADD COLUMN animated INTEGER")
            }
            if source < 6 {
                try exec("ALTER TABLE photos ADD COLUMN finderTagStamp REAL")
            }
            if source < 7 {
                try installLivePhotos()
            }
            try exec("PRAGMA user_version=7")
        }
    }

    deinit { sqlite3_close(db) }

    // A maintenance connection cannot create a catalog or wait for a busy writer.
    // Return true only if VACUUM committed and cached row IDs may have changed.
    static func reclaimSpace(at path: String, availableBytes: Int? = nil,
                             cancelled: @escaping @Sendable () -> Bool) throws -> Bool {
        guard !cancelled(), FileManager.default.fileExists(atPath: path) else { return false }
        let worker = try LibraryDatabase(path: path, flags: SQLITE_OPEN_READWRITE)
        do {
            guard let work = try worker.maintenancePlan(), !cancelled() else { return false }
            let url = URL(fileURLWithPath: path)
            let capacity = availableBytes ?? (try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey])
                .volumeAvailableCapacity)
            // VACUUM can need up to twice the catalog size for its copy and journal.
            guard let capacity, capacity >= 2 * work.bytes, !cancelled() else { return false }
            sqlite3_wal_autocheckpoint(worker.db, 0)
            guard worker.checkpoint(), !cancelled() else { return false }
            return try withUnsafePointer(to: cancelled) { check in
                sqlite3_progress_handler(worker.db, 1_000, { context in
                    guard let context else { return 1 }
                    let isCancelled = context.assumingMemoryBound(to: (@Sendable () -> Bool).self).pointee
                    return isCancelled() ? 1 : 0
                }, UnsafeMutableRawPointer(mutating: check))
                defer { sqlite3_progress_handler(worker.db, 0, nil, nil) }
                if work.legacyIndex {
                    // Folder membership uses the (folder,path) primary key. All
                    // four sort orders read photos. Retire the old index off launch.
                    try worker.exec("DROP INDEX IF EXISTS entry_order")
                    guard !cancelled(), worker.checkpoint(), try worker.maintenancePlan() != nil,
                          !cancelled() else { return false }
                }
                try worker.exec("VACUUM")
                // A new reader can defer the final truncation until a later checkpoint.
                if !cancelled() { _ = worker.checkpoint() }
                return true
            }
        } catch {
            switch sqlite3_errcode(worker.db) {
            case SQLITE_BUSY, SQLITE_LOCKED, SQLITE_INTERRUPT: return false
            default: throw error
            }
        }
    }

    private func checkpoint() -> Bool {
        sqlite3_wal_checkpoint_v2(db, "main", SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK
    }

    private func maintenancePlan() throws -> (bytes: Int, legacyIndex: Bool)? {
        let space = try query("""
            SELECT page_size,page_count,freelist_count,
                   EXISTS(SELECT 1 FROM sqlite_master WHERE type='index' AND tbl_name='entries' AND name='entry_order')
            FROM pragma_page_size(),pragma_page_count(),pragma_freelist_count()
            """)
        guard try space.step() else { return nil }
        let pageSize = space.integer(0), pages = space.integer(1), free = space.integer(2)
        let legacyIndex = space.integer(3) == 1
        guard legacyIndex || Self.needsCompaction(pageSize: pageSize, pages: pages, free: free) else { return nil }
        return (pages * pageSize, legacyIndex)
    }

    static func needsCompaction(pageSize: Int, pages: Int, free: Int) -> Bool {
        free * pageSize >= 32 * 1024 * 1024 && free * 4 >= pages
    }

    var changes: Int { Int(sqlite3_changes(db)) }

    func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw CatalogError(message: String(cString: sqlite3_errmsg(db)))
        }
    }

    func query(_ sql: String, _ values: [CatalogValue] = []) throws -> CatalogStatement {
        let statement = try CatalogStatement(db, sql: sql)
        try statement.bind(values)
        return statement
    }

    func run(_ sql: String, _ values: [CatalogValue] = []) throws {
        try query(sql, values).step()
    }

    func transaction<Result>(readOnly: Bool = false, _ action: () throws -> Result) throws -> Result {
        if readOnly && sqlite3_get_autocommit(db) == 0 { return try action() }
        try exec(readOnly ? "BEGIN" : "BEGIN IMMEDIATE")
        do {
            let result = try action()
            try exec("COMMIT")
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    // SQLite data_version changes on commits made by other connections.
    // total_changes also invalidates results changed by this connection.
    func revision() throws -> Revision {
        let version = try query("PRAGMA data_version")
        guard try version.step() else { throw CatalogError(message: "Couldn’t read the catalog revision.") }
        return Revision(version: version.integer(0), changes: Int(sqlite3_total_changes(db)))
    }

    // nil means the item is outside the current catalog, even if it used to
    // have a mark before its folder was removed.
    func favoriteStatus(at path: String) throws -> Bool? {
        let row = try query("SELECT \(LibraryQuery.isFavorite) FROM photos WHERE path=?", [.text(path)])
        return try row.step() ? row.integer(0) != 0 : nil
    }

    func allFavorites(_ urls: [URL]) throws -> Bool {
        guard !urls.isEmpty else { return false }
        var marked = true
        try transaction(readOnly: true) {
            for start in stride(from: 0, to: urls.count, by: 512) {
                try Task.checkCancellation()
                let paths = Set(urls[start...].prefix(512).map(\.path))
                let args = Array(repeating: "?", count: paths.count).joined(separator: ",")
                // Aggregate the mark as a value. Two competing IN filters
                // can otherwise rescan every favorite for every small batch.
                let count = try query("SELECT sum(\(LibraryQuery.isFavorite)) FROM photos WHERE path IN (\(args))",
                                      paths.map(CatalogValue.text))
                guard try count.step(), count.integer(0) == paths.count else {
                    marked = false
                    return
                }
            }
        }
        return marked
    }

    func setFavorite(_ favorite: Bool, for urls: [URL]) throws {
        try withPhotoTargets(urls, adding: favorite) {
            if favorite {
                try exec("""
                    INSERT OR IGNORE INTO favorites(path,identity,movable)
                    SELECT photos.path,\(LibraryQuery.membershipIdentity),targets.movable
                    FROM targets CROSS JOIN photos USING(path)
                    """)
            } else {
                try exec("""
                    DELETE FROM favorites WHERE (path,identity) IN (
                        SELECT photos.path,\(LibraryQuery.membershipIdentity) FROM targets CROSS JOIN photos USING(path)
                    )
                    """)
            }
        }
    }

    // Favorites and albums identify photos the same way. The action runs
    // in one transaction with every selected path validated against photos.
    func withPhotoTargets(_ urls: [URL], adding: Bool, _ action: () throws -> Void) throws {
        // Stage the complete selection off the main thread before taking a
        // catalog write lock. A hard link must never lend its mark to a peer.
        try exec("CREATE TEMP TABLE targets(path TEXT PRIMARY KEY, movable INTEGER) WITHOUT ROWID")
        defer { try? exec("DROP TABLE temp.targets") }
        let insert = try query("INSERT OR IGNORE INTO targets VALUES(?,?)")
        try transaction(readOnly: true) {
            for url in urls {
                try Task.checkCancellation()
                let path = url.path
                var info = stat()
                let movable = adding && lstat(path, &info) == 0 && info.st_nlink == 1
                try insert.bind([.text(path), .integer(movable ? 1 : 0)])
                try insert.step()
            }
        }
        try transaction {
            try Task.checkCancellation()
            let missing = try query("SELECT 1 FROM targets LEFT JOIN photos USING(path) WHERE photos.path IS NULL LIMIT 1")
            guard try !missing.step() else {
                throw CatalogError(message: "Some selected photos aren’t in the library. Add their folders to Focal first.")
            }
            try action()
            try Task.checkCancellation()
        }
    }

    func matchIDs(in selection: LibraryQuery) throws -> [Int] {
        let filter = selection.filter
        let rows = try query("SELECT rowid FROM photos" + filter.sql + " ORDER BY " + selection.order, filter.values)
        var ids = [Int]()
        while try rows.step() {
            if ids.count.isMultiple(of: 1024) { try Task.checkCancellation() }
            ids.append(rows.integer(0))
        }
        return ids
    }

    func cache(_ ids: [Int], for selection: LibraryQuery, at revision: Revision) {
        matchCache.removeAll { $0.revision != revision || $0.query == selection }
        guard ids.capacity <= Self.matchCapacity else { return }
        matchCache.append((selection, revision, ids))
        while matchCache.count > 4 || matchCache.reduce(0, { $0 + $1.ids.capacity }) > Self.matchCapacity {
            matchCache.removeFirst()
        }
    }

    private func matches(_ selection: LibraryQuery) throws -> [Int]? {
        let stamp = try revision()
        if let index = matchCache.firstIndex(where: { $0.query == selection && $0.revision == stamp }) {
            if index != matchCache.count - 1 { matchCache.append(matchCache.remove(at: index)) }
            return matchCache.last?.ids
        }
        // For All Photos the first page must never wait for a full traversal.
        guard selection.isFiltered else { return nil }
        let ids = try matchIDs(in: selection)
        cache(ids, for: selection, at: stamp)
        return ids
    }

    func count(in folder: UUID?) throws -> Int { try count(in: LibraryQuery(folder: folder)) }

    func count(in selection: LibraryQuery) throws -> Int {
        if let ids = try matches(selection) { return ids.count }
        let q = try query("SELECT (SELECT count(*) FROM photos) - (SELECT count(*) FROM live_pairs)")
        return try q.step() ? q.integer(0) : 0
    }

    func page(in folder: UUID?, offset: Int, limit: Int) throws -> [PhotoItem] {
        try page(in: LibraryQuery(folder: folder), offset: offset, limit: limit)
    }

    func page(in selection: LibraryQuery, offset: Int, limit: Int) throws -> [PhotoItem] {
        guard offset >= 0, limit > 0 else { return [] }
        // VACUUM may renumber implicit rowids. Resolve and consume cached IDs
        // in one snapshot, even if another connection commits in between.
        return try transaction(readOnly: true) {
            try readPage(in: selection, offset: offset, limit: limit)
        }
    }

    private func readPage(in selection: LibraryQuery, offset: Int, limit: Int) throws -> [PhotoItem] {
        let q: CatalogStatement
        let fields = "path,modified,animated,path IN (SELECT still FROM live_pairs),"
            + (selection.favoritesOnly || selection.filters.favoritesOnly ? "1" : LibraryQuery.isFavorite)
            + ",EXISTS(SELECT 1 FROM edits WHERE edits.path=photos.path),identity,pixelWidth,pixelHeight"
        if limit <= 512, let ids = try matches(selection) {
            let page = ids.dropFirst(offset).prefix(limit)
            guard !page.isEmpty else { return [] }
            let args = Array(repeating: "?", count: page.count).joined(separator: ",")
            q = try query("SELECT " + fields + " FROM photos WHERE rowid IN (" + args + ") ORDER BY " + selection.order,
                          page.map(CatalogValue.integer))
        } else {
            q = try orderedPhotos(selection, fields: fields, offset: offset, limit: limit)
        }
        var items: [PhotoItem] = []
        while try q.step() {
            items.append(PhotoItem(url: URL(fileURLWithPath: q.string(0), isDirectory: false),
                                   modified: Date(timeIntervalSince1970: q.double(1)), isFavorite: q.integer(4) != 0,
                                   isAnimated: q.integer(2) != 0, isLivePhoto: q.integer(3) != 0,
                                   mayHaveEdit: q.integer(5) != 0, sourceIdentity: q.isNull(6) ? nil : q.string(6),
                                   uprightSize: CGSize(width: q.integer(7), height: q.integer(8))))
        }
        return items
    }

    private func orderedPhotos(_ selection: LibraryQuery, fields: String = "path", offset: Int = 0,
                               limit: Int = -1) throws -> CatalogStatement {
        let filter = selection.filter
        return try query("SELECT " + fields + " FROM photos" + filter.sql
                         + " ORDER BY " + selection.order + " LIMIT ? OFFSET ?",
                         filter.values + [.integer(limit), .integer(offset)])
    }

    func urls(in selection: LibraryQuery, at indexes: IndexSet) throws -> [URL] {
        guard let first = indexes.first, let last = indexes.last else { return [] }
        let rows = try orderedPhotos(selection, offset: first, limit: last - first + 1)
        var items = [URL]()
        items.reserveCapacity(indexes.count)
        var index = first
        while try rows.step() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            if indexes.contains(index) { items.append(URL(fileURLWithPath: rows.string(0), isDirectory: false)) }
            index += 1
        }
        return items
    }

    func indexedURLs(of urls: Set<URL>, in selection: LibraryQuery) throws -> [(Int, URL)] {
        guard !urls.isEmpty else { return [] }
        let rows = try orderedPhotos(selection)
        var items = [(Int, URL)]()
        var index = 0
        while try rows.step() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            let url = URL(fileURLWithPath: rows.string(0), isDirectory: false)
            if urls.contains(url) { items.append((index, url)) }
            if items.count == urls.count { break }
            index += 1
        }
        return items
    }

    func periods(in folder: UUID?, by unit: Calendar.Component, calendar: Calendar,
                 favoritesOnly: Bool = false, filters: LibraryFilters = LibraryFilters(),
                 album: UUID? = nil) throws -> [PhotoPeriod] {
        // Stream the grid's covering index in one snapshot. Only the first row
        // in a period needs a URL or a calendar calculation.
        let rows = try orderedPhotos(LibraryQuery(folder: folder, album: album, favoritesOnly: favoritesOnly, filters: filters),
                                     fields: "path,modified,coalesce(taken,modified)")
        let favorite = try query("SELECT \(LibraryQuery.isFavorite),animated,path IN (SELECT still FROM live_pairs),EXISTS(SELECT 1 FROM edits WHERE edits.path=photos.path),identity FROM photos WHERE path=?")
        var result: [PhotoPeriod] = []
        var hasRow = try rows.step()
        while hasRow {
            let date = Date(timeIntervalSince1970: rows.double(2))
            guard let start = calendar.dateInterval(of: unit, for: date)?.start else {
                throw CatalogError(message: "Couldn’t group photos by date.")
            }
            let path = rows.string(0)
            try favorite.bind([.text(path)])
            let found = try favorite.step()
            let marked = found && favorite.integer(0) != 0
            let cover = PhotoItem(url: URL(fileURLWithPath: path, isDirectory: false),
                                  modified: Date(timeIntervalSince1970: rows.double(1)), isFavorite: marked,
                                  isAnimated: found && favorite.integer(1) != 0,
                                  isLivePhoto: found && favorite.integer(2) != 0,
                                  mayHaveEdit: found && favorite.integer(3) != 0,
                                  sourceIdentity: found && !favorite.isNull(4) ? favorite.string(4) : nil)
            let lowerBound = start.timeIntervalSince1970
            var count = 0
            repeat {
                if count.isMultiple(of: 512) { try Task.checkCancellation() }
                count += 1
                hasRow = try rows.step()
            } while hasRow && rows.double(2) >= lowerBound
            result.append(PhotoPeriod(start: start, cover: cover, count: count))
        }
        return result
    }

    func index(of path: String, in folder: UUID?) throws -> Int? {
        try index(of: path, in: LibraryQuery(folder: folder))
    }

    func index(of path: String, in selection: LibraryQuery) throws -> Int? {
        try transaction(readOnly: true) { try readIndex(of: path, in: selection) }
    }

    private func readIndex(of path: String, in selection: LibraryQuery) throws -> Int? {
        let lookup = try query("SELECT rowid FROM photos WHERE path=?", [.text(path)])
        guard try lookup.step() else { return nil }
        let id = lookup.integer(0)
        if let ids = try matches(selection) { return ids.firstIndex(of: id) }
        let rows = try orderedPhotos(selection, fields: "rowid")
        var index = 0
        while try rows.step() {
            if rows.integer(0) == id { return index }
            index += 1
        }
        return nil
    }
}
