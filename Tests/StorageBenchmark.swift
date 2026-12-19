import Foundation

// Reuse the on-disk archive after its cold and warm scan timings have been recorded.
func benchmarkStorage(_ base: URL) throws {
    let path = base.appendingPathComponent("archive.sqlite").path
    let db = try LibraryDatabase(path: path, createSchema: false)
    let require = LibraryChecks.require
    let mib = 1_048_576.0

    func footprint(_ stage: String) throws -> Int {
        let bytes = try ["", "-wal", "-shm"].map { suffix -> Int in
            var info = stat()
            if stat(path + suffix, &info) == 0 { return Int(info.st_blocks) * 512 }
            if !suffix.isEmpty && errno == ENOENT { return 0 }
            throw CatalogError(message: "Couldn’t measure archive.sqlite\(suffix).")
        }
        let total = bytes.reduce(0, +)
        print(String(format: "Catalog %@ (MiB allocated) DB %.2f, WAL %.2f, SHM %.2f, total %.2f",
                     stage, Double(bytes[0]) / mib, Double(bytes[1]) / mib, Double(bytes[2]) / mib, Double(total) / mib))
        return total
    }

    func checkpoint() throws {
        let result = try db.query("PRAGMA wal_checkpoint(TRUNCATE)")
        try require(try result.step() && result.integer(0) == 0, "Archive checkpoint was busy.")
    }

    func browse(_ count: Int) throws -> [PhotoItem] {
        try require(try db.count(in: nil) == count, "Unexpected archive size.")
        var pages = [PhotoItem]()
        var timings = [String]()
        for sort in LibrarySort.allCases {
            let query = LibraryQuery(sort: sort, ascending: sort.defaultAscending)
            let start = ProcessInfo.processInfo.systemUptime
            let page = try db.page(in: query, offset: count / 2, limit: 128)
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            try require(page.count == 128, "Incomplete \(sort.title) page.")
            timings.append(String(format: "%@ %.2f", sort.title, elapsed * 1000))
            pages += page
        }
        // Each set contains 99.jpg, 199.jpg, …, 999.jpg.
        let query = LibraryQuery(search: "99.JPG", sort: .filename, ascending: true)
        let start = ProcessInfo.processInfo.systemUptime
        let matches = try db.count(in: query)
        let page = try db.page(in: query, offset: 0, limit: 128)
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        try require(matches == count / 100 && page.count == min(matches, 128), "Archive search lost results.")
        timings.append(String(format: "search %.2f", elapsed * 1000))
        print("Catalog \(count) photos, midpoint pages and search (ms) " + timings.joined(separator: ", "))
        return pages + page
    }

    try checkpoint()
    _ = try footprint("100k photos")
    _ = try browse(100_000)
    // dbstat is optional in system SQLite. Report the large secondary indexes when available.
    if let sizes = try? db.query("""
        SELECT name,sum(pgsize) FROM dbstat
        WHERE name IN (SELECT name FROM sqlite_schema WHERE type='index' AND sql IS NOT NULL)
        GROUP BY name HAVING sum(pgsize)>=1048576 ORDER BY name
        """) {
        var indexes = [String]()
        while try sizes.step() {
            indexes.append(String(format: "%@ %.2f", sizes.string(0), Double(sizes.integer(1)) / mib))
        }
        print("Catalog indexes ≥1 MiB " + indexes.joined(separator: ", "))
    }

    // Keep one overlapping folder when removing the parent through the normal cascade.
    let root = base.appendingPathComponent("Archive", isDirectory: true).resolvingSymlinksInPath().standardizedFileURL
    let nested = root.appendingPathComponent("Set-99", isDirectory: true)
    let id = UUID()
    try db.run("INSERT INTO folders(id,path,bookmark) VALUES(?,?,?)",
               [.text(id.uuidString), .text(nested.path), .data(try nested.bookmarkData())])
    try db.run("INSERT INTO entries(folder,path,modified) SELECT ?,path,modified FROM photos WHERE path GLOB '*/Set-99/*.jpg'",
               [.text(id.uuidString)])
    try require(try db.count(in: id) == 1_000 && db.count(in: nil) == 100_000, "Archive membership mismatch.")
    let keep = nested.appendingPathComponent("99.jpg")
    try db.setFavorite(true, for: [keep])
    let album = try db.createAlbum(named: "Keep", photos: [keep])
    let recipe = try JSONEncoder().encode(PhotoEdit(exposure: 0.25))
    try db.run("INSERT INTO edits(path,recipe) VALUES(?,?)", [.text(keep.path), .data(recipe)])
    try db.run("DELETE FROM folders WHERE path=?", [.text(root.path)])
    _ = try footprint("after removal")
    // Isolate the actual database savings from the transient WAL written by the removal.
    try checkpoint()
    let before = try footprint("before cleanup")
    let expected = try browse(1_000)
    let start = ProcessInfo.processInfo.systemUptime
    let reclaimed = try LibraryDatabase.reclaimSpace(at: path, cancelled: { false })
    let elapsed = ProcessInfo.processInfo.systemUptime - start
    let after = try footprint("after cleanup")
    try require(reclaimed && after < before / 2, "Cleanup failed to reclaim the removed folder’s storage.")
    print(String(format: "Catalog reclaimed %.2f MiB in %.3f s", Double(before - after) / mib, elapsed))
    try require(try browse(1_000) == expected, "Cleanup changed sorted pages or cached search results.")

    let reopened = try LibraryDatabase(path: path, createSchema: false)
    try require(try reopened.count(in: id) == 1_000 && reopened.favoriteStatus(at: keep.path) == true
                && reopened.containsPhoto(keep, in: album.id), "Cleanup lost folder, favorite or album membership.")
    let edit = try reopened.query("SELECT recipe FROM edits WHERE path=?", [.text(keep.path)])
    try require(try edit.step() && edit.data(0) == recipe, "Cleanup changed the saved edit.")
    let integrity = try reopened.query("PRAGMA integrity_check")
    try require(try integrity.step() && integrity.string(0) == "ok", "Archive integrity check failed.")
    try require(try !reopened.query("PRAGMA foreign_key_check").step(), "Archive has dangling foreign keys.")
}
