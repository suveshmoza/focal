import Foundation

func checkCatalogMaintenance(_ base: URL) throws {
    let require = LibraryChecks.require
    try require(!LibraryDatabase.needsCompaction(pageSize: 4096, pages: 12_000, free: 8_191),
                "Compaction ran below 32 MiB")
    try require(!LibraryDatabase.needsCompaction(pageSize: 4096, pages: 32_769, free: 8_192),
                "Compaction ran below 25 percent")
    try require(LibraryDatabase.needsCompaction(pageSize: 4096, pages: 32_768, free: 8_192),
                "Compaction skipped the threshold")

    let manager = FileManager.default
    let directory = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: directory) }
    let path = directory.appendingPathComponent("library.sqlite").path
    func compact() throws -> Bool { try LibraryDatabase.reclaimSpace(at: path) { false } }
    func bytes() throws -> Int {
        try [path, path + "-wal", path + "-shm"].reduce(0) { total, file in
            guard manager.fileExists(atPath: file) else { return total }
            return total + (try manager.attributesOfItem(atPath: file)[.size] as? Int ?? 0)
        }
    }
    try require(try !compact() && !manager.fileExists(atPath: path), "Maintenance created a missing catalog")
    let db = try LibraryDatabase(path: path)
    let folder = UUID()
    let query = LibraryQuery(folder: folder)
    let photo = directory.appendingPathComponent("photo.jpg")
    try db.run("INSERT INTO folders(id,path,bookmark) VALUES(?,?,?)",
               [.text(folder.uuidString), .text(directory.path), .data(Data([5, 7]))])
    try db.run("INSERT INTO entries VALUES(?,?,?)", [.text(folder.uuidString), .text(photo.path), .number(1)])
    try db.run("INSERT INTO edits(path,recipe) VALUES(?,?)", [.text(photo.path), .data(Data([8, 9]))])
    try db.setFavorite(true, for: [photo])
    let album = try db.createAlbum(named: "Keep", photos: [photo])
    try require(try !compact(), "A small healthy catalog was rewritten")

    func hasLegacyIndex(_ connection: LibraryDatabase) throws -> Bool {
        try connection.query("SELECT 1 FROM sqlite_master WHERE name='entry_order'").step()
    }
    try require(try !hasLegacyIndex(db), "New libraries built an unused folder sort index")
    try db.exec("CREATE INDEX entry_order ON entries(folder,modified DESC,path)")
    try require(try !LibraryDatabase.reclaimSpace(at: path, availableBytes: 0) { false } && hasLegacyIndex(db),
                "An index was changed without sufficient disk space")
    try require(try !compact() && !hasLegacyIndex(db) && !hasLegacyIndex(LibraryDatabase(path: path)),
                "Idle index removal must survive relaunch without rebuilding a small catalog")
    try require(try db.page(in: query, offset: 0, limit: 1).first?.url == photo, "Folder lookup lost a photo")

    // Keep enough real rows for the progress handler to interrupt VACUUM.
    // Create free pages independently of the schema's per-photo footprint.
    try db.exec("""
        WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<2048)
        INSERT INTO photos(path,modified) SELECT printf('/fixture/%d.jpg',i),i FROM n;
        CREATE TABLE padding(chunk BLOB);
        WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<33)
        INSERT INTO padding SELECT zeroblob(1048576) FROM n;
        DROP TABLE padding;
        """)
    try db.exec("UPDATE photos SET iso=200 WHERE path='/fixture/1.jpg'")
    try db.transaction(readOnly: true) {
        let page = try db.page(in: query, offset: 0, limit: 1)
        try require(try page.first?.url == photo && !compact(), "Maintenance ignored an active WAL reader")
    }
    try db.exec("PRAGMA wal_checkpoint(TRUNCATE)")
    let before = try bytes()
    try require(try !LibraryDatabase.reclaimSpace(at: path, availableBytes: 0) { false },
                "Maintenance ran without temporary disk space")
    try db.transaction {
        try require(try !compact(), "Maintenance interfered with an active writer")
    }
    try require(try !LibraryDatabase.reclaimSpace(at: path) { true }, "Maintenance ignored cancellation")
    final class Interrupt: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        func cancelled() -> Bool {
            lock.withLock {
                calls += 1
                return calls >= 10
            }
        }
    }
    let interrupt = Interrupt()
    try require(try !LibraryDatabase.reclaimSpace(at: path) { interrupt.cancelled() },
                "VACUUM ignored cancellation during the rebuild")
    try require(interrupt.cancelled() && (try bytes()) >= before, "Interrupted compaction changed the catalog")

    // An existing reader must invalidate cached row IDs after another connection commits.
    let revision = try db.revision()
    db.cache([], for: query, at: revision)
    try require(try compact(), "Maintenance skipped a fragmented catalog")
    try require(try bytes() + 32 * 1024 * 1024 <= before, "Compaction left the space in the WAL")
    let page = try db.page(in: query, offset: 0, limit: 10)
    try require(try db.revision() != revision && page.count == 1 && page.first?.url == photo
                && db.index(of: photo.path, in: query) == 0, "Compaction left stale cached rows")
    try require(try page.first?.isFavorite == true && db.containsPhoto(photo, in: album.id),
                "Maintenance lost favorites or album membership")
    let saved = try db.query("SELECT bookmark,recipe FROM folders,edits")
    try require(try saved.step() && saved.data(0) == Data([5, 7]) && saved.data(1) == Data([8, 9]),
                "Maintenance changed folder access or saved edits")
    let integrity = try db.query("PRAGMA integrity_check")
    try require(try integrity.step() && integrity.string(0) == "ok" && !db.query("PRAGMA foreign_key_check").step(),
                "Compacted catalog failed integrity checks")
    try require(try !compact(), "A second maintenance pass repeated the rebuild")
}
