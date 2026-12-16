import Foundation

struct LibraryAlbum: Identifiable, Hashable, Sendable {
    let id: UUID
    let name: String

    static func validatedName(_ input: String, among albums: [LibraryAlbum] = [], excluding: UUID? = nil) throws -> String {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw CatalogError(message: "Enter an album name.") }
        guard name.count <= 100 else { throw CatalogError(message: "Use 100 characters or fewer.") }
        guard !name.unicodeScalars.contains(where: {
            $0.properties.generalCategory == .control || CharacterSet.newlines.contains($0)
        }) else {
            throw CatalogError(message: "Use a single line for the album name.")
        }
        let key = LibraryQuery.normalized(name)
        guard !albums.contains(where: { $0.id != excluding && LibraryQuery.normalized($0.name) == key }) else {
            throw CatalogError(message: "An album with this name already exists.")
        }
        return name
    }
}

// Undo records identify the actual removed files, not just names that may
// belong to different photos by the time the user chooses Undo.
struct AlbumMember: Hashable, Sendable {
    let url: URL
    let identity: String
    fileprivate let movable: Bool
}

extension LibraryDatabase {
    func albums() throws -> [LibraryAlbum] {
        let rows = try query("SELECT id,name FROM albums")
        var result = [LibraryAlbum]()
        while try rows.step() {
            guard let id = UUID(uuidString: rows.string(0)) else { continue }
            result.append(LibraryAlbum(id: id, name: rows.string(1)))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func requireAlbum(_ id: UUID) throws {
        let album = try query("SELECT 1 FROM albums WHERE id=?", [.text(id.uuidString)])
        guard try album.step() else { throw CatalogError(message: "This album no longer exists.") }
    }

    func createAlbum(named input: String, photos: [URL]) throws -> LibraryAlbum {
        let id = UUID()
        var name = input
        try withPhotoTargets(photos, adding: true) {
            name = try LibraryAlbum.validatedName(input, among: albums())
            try run("INSERT INTO albums(id,name,nameKey) VALUES(?,?,?)",
                    [.text(id.uuidString), .text(name), .text(LibraryQuery.normalized(name))])
            try addTargets(to: id)
        }
        return LibraryAlbum(id: id, name: name)
    }

    func renameAlbum(_ id: UUID, to input: String) throws {
        try transaction {
            try requireAlbum(id)
            let name = try LibraryAlbum.validatedName(input, among: albums(), excluding: id)
            try run("UPDATE albums SET name=?, nameKey=? WHERE id=?",
                    [.text(name), .text(LibraryQuery.normalized(name)), .text(id.uuidString)])
        }
    }

    func deleteAlbum(_ id: UUID) throws {
        try run("DELETE FROM albums WHERE id=?", [.text(id.uuidString)])
    }

    func containsPhoto(_ url: URL, in album: UUID) throws -> Bool {
        let row = try query("""
            SELECT 1 FROM photos JOIN album_items ON photos.path=album_items.path
                AND album_items.identity=\(LibraryQuery.membershipIdentity)
            WHERE photos.path=? AND album_items.album=?
            """, [.text(url.path), .text(album.uuidString)])
        return try row.step()
    }

    private func addTargets(to album: UUID) throws {
        try run("""
            INSERT OR IGNORE INTO album_items(album,path,identity,movable)
            SELECT ?,photos.path,\(LibraryQuery.membershipIdentity),targets.movable
            FROM targets CROSS JOIN photos USING(path)
            """, [.text(album.uuidString)])
    }

    func addPhotos(_ urls: [URL], to album: UUID) throws {
        try withPhotoTargets(urls, adding: true) {
            try requireAlbum(album)
            try addTargets(to: album)
        }
    }

    func removePhotos(_ urls: [URL], from album: UUID) throws -> [AlbumMember] {
        var removed = [AlbumMember]()
        try withPhotoTargets(urls, adding: false) {
            try requireAlbum(album)
            let result = try query("""
                DELETE FROM album_items WHERE album=? AND (path,identity) IN (
                    SELECT photos.path,\(LibraryQuery.membershipIdentity) FROM targets CROSS JOIN photos USING(path)
                ) RETURNING path,identity,movable
                """, [.text(album.uuidString)])
            while try result.step() {
                if removed.count.isMultiple(of: 512) { try Task.checkCancellation() }
                let url = URL(fileURLWithPath: result.string(0), isDirectory: false)
                removed.append(AlbumMember(url: url, identity: result.string(1), movable: result.integer(2) != 0))
            }
        }
        return removed
    }

    // Most removals can be undone by looking up the original path. Only scan
    // for moves if an identifiable photo is missing, once for the whole batch.
    private func resolveAlbumMoves() throws {
        let missing = """
            SELECT undo.identity FROM undo LEFT JOIN photos ON photos.path=undo.path
                AND \(LibraryQuery.membershipIdentity)=undo.identity
            WHERE photos.path IS NULL AND undo.movable=1 AND undo.identity NOT LIKE 'local:%'
            """
        guard try query(missing + " LIMIT 1").step() else { return }
        let rows = try query("""
            SELECT identity,path FROM photos WHERE identity IN (\(missing))
            GROUP BY identity HAVING count(*)=1
            """)
        var volumes = [dev_t: String]()
        var moved = [String: String]()
        while try rows.step() {
            try Task.checkCancellation()
            let url = URL(fileURLWithPath: rows.string(1), isDirectory: false)
            // The catalog can lag behind Finder. Check the actual file too,
            // including links outside the library, before following a move.
            guard let file = CatalogFile(url, volumes: &volumes), file.movable, file.identity == rows.string(0) else { continue }
            moved[rows.string(0)] = file.path
        }
        let update = try query("UPDATE OR IGNORE undo SET path=? WHERE identity=? AND movable=1")
        for (identity, path) in moved {
            try update.bind([.text(path), .text(identity)])
            try update.step()
        }
    }

    // Return the number of memberships satisfied, including photos the user
    // already added back. Never attach an album to a replacement file.
    func restorePhotos(_ members: [AlbumMember], to album: UUID) throws -> Int {
        try exec("CREATE TEMP TABLE undo(path TEXT, identity TEXT, movable INTEGER, PRIMARY KEY(identity,path)) WITHOUT ROWID")
        defer { try? exec("DROP TABLE temp.undo") }
        try transaction(readOnly: true) {
            let insert = try query("INSERT OR IGNORE INTO undo VALUES(?,?,?)")
            for member in members {
                try Task.checkCancellation()
                try insert.bind([.text(member.url.path), .text(member.identity), .integer(member.movable ? 1 : 0)])
                try insert.step()
            }
            try resolveAlbumMoves()
        }
        var restored = 0
        try transaction {
            try requireAlbum(album)
            let matching = "FROM undo CROSS JOIN photos USING(path) WHERE undo.identity=\(LibraryQuery.membershipIdentity)"
            try run("""
                INSERT OR IGNORE INTO album_items(album,path,identity,movable)
                SELECT ?,undo.path,undo.identity,undo.movable \(matching)
                """, [.text(album.uuidString)])
            let count = try query("SELECT count(*) " + matching)
            if try count.step() { restored = count.integer(0) }
            try Task.checkCancellation()
        }
        return restored
    }
}
