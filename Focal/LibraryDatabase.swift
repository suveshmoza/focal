import Foundation
import SQLite3

struct PhotoItem: Identifiable, Hashable, Sendable {
    let url: URL
    let modified: Date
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

struct SupportedPhotoFiles {
    static let extensions: Set<String> = ["jpg", "jpeg", "jpe", "png", "heic", "heif", "tif", "tiff", "webp"]

    static func contains(_ url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }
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

    // Each connection stays on its owning queue. WAL lets the grid read during scans.
    init(path: String, createSchema: Bool = true) throws {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_URI, nil)
        guard result == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Couldn’t open Focal’s library."
            if let handle { sqlite3_close(handle) }
            throw CatalogError(message: message)
        }
        db = handle
        sqlite3_busy_timeout(handle, 2000)
        try exec("PRAGMA foreign_keys=ON; PRAGMA synchronous=NORMAL;")
        if createSchema {
            try exec("""
                PRAGMA journal_mode=WAL;
                CREATE TABLE IF NOT EXISTS folders(id TEXT PRIMARY KEY, path TEXT NOT NULL, bookmark BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS entries(
                    folder TEXT NOT NULL REFERENCES folders(id) ON DELETE CASCADE,
                    path TEXT NOT NULL, modified REAL NOT NULL, PRIMARY KEY(folder,path)
                ) WITHOUT ROWID;
                CREATE INDEX IF NOT EXISTS entry_order ON entries(folder,modified DESC,path);
                CREATE INDEX IF NOT EXISTS membership ON entries(path);
                CREATE TABLE IF NOT EXISTS photos(path TEXT PRIMARY KEY, modified REAL NOT NULL);
                CREATE INDEX IF NOT EXISTS photo_order ON photos(modified DESC,path);
                CREATE TABLE IF NOT EXISTS edits(path TEXT PRIMARY KEY, recipe BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS displaced_edits(identity TEXT PRIMARY KEY, recipe BLOB NOT NULL);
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
        guard source < 1 else { return }
        try transaction {
            try exec("""
                ALTER TABLE folders ADD COLUMN writable INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE photos ADD COLUMN identity TEXT;
                ALTER TABLE edits ADD COLUMN identity TEXT;
                ALTER TABLE edits ADD COLUMN movable INTEGER NOT NULL DEFAULT 0;
                CREATE INDEX edit_identity ON edits(identity) WHERE identity IS NOT NULL;
                PRAGMA user_version=1;
                """)
        }
    }

    deinit { sqlite3_close(db) }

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

    func transaction(_ action: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE")
        do {
            try action()
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func selection(_ folder: UUID?) -> (table: String, conditions: [String], values: [CatalogValue]) {
        if let folder { return ("entries", ["folder=?"], [.text(folder.uuidString)]) }
        return ("photos", [], [])
    }

    private func predicate(_ conditions: [String]) -> String {
        conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator: " AND ")
    }

    func count(in folder: UUID?) throws -> Int {
        let s = selection(folder)
        let q = try query("SELECT count(*) FROM " + s.table + predicate(s.conditions), s.values)
        return try q.step() ? q.integer(0) : 0
    }

    private func orderedPhotos(in folder: UUID?, offset: Int, limit: Int) throws -> CatalogStatement {
        let s = selection(folder)
        return try query(
            "SELECT path,modified FROM " + s.table + predicate(s.conditions) + " ORDER BY modified DESC,path LIMIT ? OFFSET ?",
            s.values + [.integer(limit), .integer(offset)]
        )
    }

    func page(in folder: UUID?, offset: Int, limit: Int) throws -> [PhotoItem] {
        guard offset >= 0, limit > 0 else { return [] }
        let q = try orderedPhotos(in: folder, offset: offset, limit: limit)
        var items: [PhotoItem] = []
        while try q.step() {
            items.append(PhotoItem(url: URL(fileURLWithPath: q.string(0)), modified: Date(timeIntervalSince1970: q.double(1))))
        }
        return items
    }

    func periods(in folder: UUID?, by unit: Calendar.Component, calendar: Calendar) throws -> [PhotoPeriod] {
        // Stream the grid's covering index in one snapshot. Only the first row
        // in a period needs a URL or a calendar calculation.
        let rows = try orderedPhotos(in: folder, offset: 0, limit: -1)
        var result: [PhotoPeriod] = []
        var hasRow = try rows.step()
        while hasRow {
            let date = Date(timeIntervalSince1970: rows.double(1))
            guard let start = calendar.dateInterval(of: unit, for: date)?.start else {
                throw CatalogError(message: "Couldn’t group photos by date.")
            }
            let cover = PhotoItem(url: URL(fileURLWithPath: rows.string(0)), modified: date)
            let lowerBound = start.timeIntervalSince1970
            var count = 0
            repeat {
                if count.isMultiple(of: 512) { try Task.checkCancellation() }
                count += 1
                hasRow = try rows.step()
            } while hasRow && rows.double(1) >= lowerBound
            result.append(PhotoPeriod(start: start, cover: cover, count: count))
        }
        return result
    }

    func index(of path: String, in folder: UUID?) throws -> Int? {
        let s = selection(folder)
        let match = try query("SELECT modified FROM " + s.table + predicate(s.conditions + ["path=?"]), s.values + [.text(path)])
        guard try match.step() else { return nil }
        let timestamp = CatalogValue.number(match.double(0))
        let q = try query(
            "SELECT count(*) FROM " + s.table + predicate(s.conditions + ["(modified>? OR (modified=? AND path<?))"]),
            s.values + [timestamp, timestamp, .text(path)]
        )
        return try q.step() ? q.integer(0) : nil
    }
}
