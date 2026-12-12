import Foundation

// A path can be reused for another photo. Pair an inode with its volume and
// birth time, and never infer moves for multiply linked files.
struct CatalogFile {
    let path: String
    let modified: Double
    let identity: String?
    let movable: Bool

    init?(_ url: URL, volumes: inout [dev_t: String]) {
        path = url.path
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000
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

final class CatalogIndexer {
    private let update: CatalogStatement
    private let editsExist: CatalogStatement
    private let attach: CatalogStatement
    private let move: CatalogStatement
    private let ambiguous: CatalogStatement
    private let occupant: CatalogStatement
    private let displace: CatalogStatement
    private let clear: CatalogStatement
    private let recover: CatalogStatement
    private let forget: CatalogStatement
    private var volumes: [dev_t: String] = [:]

    init(_ db: LibraryDatabase) throws {
        update = try db.query("UPDATE photos SET identity=? WHERE path=? AND identity IS NOT ?")
        editsExist = try db.query("SELECT EXISTS(SELECT 1 FROM edits) OR EXISTS(SELECT 1 FROM displaced_edits)")
        attach = try db.query("UPDATE edits SET identity=?,movable=? WHERE path=? AND identity IS NULL")
        occupant = try db.query("SELECT identity FROM edits WHERE path=?")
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
    }

    func file(at url: URL) -> CatalogFile? {
        CatalogFile(url, volumes: &volumes)
    }

    // The write transaction keeps this answer valid for the entire batch.
    func hasEdits() throws -> Bool {
        try editsExist.bind([])
        guard try editsExist.step() else { return false }
        let result = editsExist.integer(0) != 0
        try editsExist.step()
        return result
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

    func write(_ file: CatalogFile, reconcileEdits: Bool = true) throws {
        let path = CatalogValue.text(file.path)
        let value = file.identity.map(CatalogValue.text) ?? .null
        try update.bind([value, path, value])
        try update.step()
        guard reconcileEdits, let identity = file.identity else { return }
        let key = CatalogValue.text(identity)
        try vacate(path, keeping: identity, allowLegacy: true)
        try attach.bind([key, .integer(file.movable ? 1 : 0), path])
        try attach.step()
        if file.movable {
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
    // The destination can be inside the system Trash. No read of that path
    // is required to retain the recipe for a later restoration.
    func recordMoves(_ changes: [URL: URL], roots: [LibraryFolder], trashing: Bool) throws {
        let indexer = try CatalogIndexer(self)
        var restored: [CatalogFile] = []
        var identities = [URL: String]()
        if !trashing {
            for destination in changes.values {
                guard let file = indexer.file(at: destination) else { continue }
                identities[destination] = file.identity
                if roots.contains(where: { pathIsWithin(destination.path, directory: $0.url.path) }) {
                    restored.append(file)
                }
            }
        }
        let remove = try query("DELETE FROM entries WHERE path=?")
        let moveEdit = try query("""
            UPDATE OR IGNORE edits SET path=? WHERE path=? AND (identity IS NULL OR ? IS NULL OR identity=?)
            """)
        let add = try query("INSERT OR REPLACE INTO entries(folder,path,modified) VALUES(?,?,?)")
        try transaction {
            for (source, destination) in changes {
                try remove.bind([.text(source.path)])
                try remove.step()
                let key = identities[destination].map(CatalogValue.text) ?? .null
                try indexer.vacate(.text(destination.path), keeping: identities[destination], allowLegacy: false)
                try moveEdit.bind([.text(destination.path), .text(source.path), key, key])
                try moveEdit.step()
            }
            for file in restored {
                for folder in roots where pathIsWithin(file.path, directory: folder.url.path) {
                    try add.bind([.text(folder.id.uuidString), .text(file.path), .number(file.modified)])
                    try add.step()
                }
                try indexer.write(file)
            }
        }
    }
}
