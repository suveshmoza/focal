import Foundation
import ImageIO

/// Match the Apple maker note on the still to the movie's QuickTime content
/// identifier. A shared basename alone could hide an unrelated video.
enum LivePhoto {
    static func isStill(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg", "jpe", "heic", "heif", "hif": return true
        default: return false
        }
    }

    static func isMotion(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "mov"
    }

    static func stillIdentifier(_ properties: [CFString: Any]) -> String? {
        let maker = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any]
        return maker?["17"] as? String
    }

    // Copies in different folders are independent. Empty means "checked,
    // no identifier" in the catalog, while NULL means "not scanned yet".
    static func key(_ path: String, identifier: String?) -> String {
        guard let identifier, !identifier.isEmpty, identifier.utf8.count <= 256,
              !identifier.contains("/"), !identifier.utf8.contains(0) else { return "" }
        let id = UUID(uuidString: identifier)?.uuidString ?? identifier
        return (path as NSString).deletingLastPathComponent + "/" + id
    }

    private struct Reader {
        private var volumes = [dev_t: String]()
        private let lookup: CatalogStatement?

        init(_ db: LibraryDatabase? = nil) {
            // Reuse header metadata on Finder opens only while the file's
            // identity and timestamps still match this catalog snapshot.
            lookup = try? db?.query("""
                SELECT liveID FROM photos WHERE path=? AND modified=? AND bytes=? AND identity IS ?
                    AND finderTagStamp=? AND liveID IS NOT NULL
                """)
        }

        mutating func read(_ url: URL, motion: Bool) -> String? {
            autoreleasepool {
                // Never follow a symlink introduced after directory enumeration.
                guard let file = CatalogFile(url, volumes: &volumes) else { return nil }
                if let id = try? cachedID(for: file) { return id.isEmpty ? nil : id }
                let identifier: String?
                if motion {
                    identifier = VideoFile.metadata(url)?.contentIdentifier
                } else {
                    guard let image = try? ImageFile(url) else { return nil }
                    identifier = stillIdentifier(image.properties)
                }
                let id = key(file.path, identifier: identifier)
                return id.isEmpty ? nil : id
            }
        }

        private func cachedID(for file: CatalogFile) throws -> String? {
            guard let lookup else { return nil }
            try lookup.bind([.text(file.path), .number(file.modified), .integer(file.bytes),
                             file.identity.map(CatalogValue.text) ?? .null, .number(file.attributeChanged)])
            return try lookup.step() ? lookup.string(0) : nil
        }
    }

    static func matches(still: URL, motion: URL) async -> Bool {
        var reader = Reader()
        guard !Task.isCancelled, isStill(still), isMotion(motion),
              let id = reader.read(still, motion: false), !Task.isCancelled else { return false }
        return reader.read(motion, motion: true) == id
    }

    // Inspect only the supplied URLs, one header at a time. Skip still-image
    // reads where none of the movies carries a Live Photo identifier.
    static func pairs(in urls: [URL], catalogPath: String? = nil) async -> [URL: URL] {
        guard urls.contains(where: isMotion), urls.contains(where: isStill) else { return [:] }
        let db = catalogPath.flatMap { try? LibraryDatabase(path: $0, createSchema: false) }
        return withExtendedLifetime(db) { collectPairs(in: urls, catalog: db) }
    }

    private static func collectPairs(in urls: [URL], catalog: LibraryDatabase?) -> [URL: URL] {
        var reader = Reader(catalog)
        var motionFolders = Set<URL>()
        var movies = [String: URL]()
        var ambiguous = Set<String>()
        for url in urls where isMotion(url) {
            guard !Task.isCancelled else { return [:] }
            guard let id = reader.read(url, motion: true) else { continue }
            if let prior = movies[id], prior != url { ambiguous.insert(id) }
            movies[id] = url
            motionFolders.insert(url.deletingLastPathComponent())
        }
        guard !movies.isEmpty else { return [:] }
        var stills = [String: URL]()
        for url in urls where isStill(url) {
            guard !Task.isCancelled else { return [:] }
            guard motionFolders.contains(url.deletingLastPathComponent()),
                  let id = reader.read(url, motion: false), movies[id] != nil else { continue }
            if let prior = stills[id], prior != url { ambiguous.insert(id) }
            stills[id] = url
        }
        var pairs = [URL: URL]()
        for (id, still) in stills where !ambiguous.contains(id) {
            pairs[still] = movies[id]
        }
        return pairs
    }
}

extension LibraryDatabase {
    // Keep both file records for incremental scans and overlapping folders.
    // Only unambiguous pairs hide a movie. Reconcile each affected identifier
    // within the catalog write, including when a component disappears.
    func installLivePhotos() throws {
        func rebuild(_ key: String) -> String {
            """
            DELETE FROM live_pairs WHERE liveID=\(key);
            INSERT INTO live_pairs(liveID,still,motion)
            SELECT liveID,
                   max(path) FILTER (WHERE substr(filename,-4)!='.mov') AS still,
                   max(path) FILTER (WHERE substr(filename,-4)='.mov') AS motion
            FROM photos WHERE liveID=\(key) AND liveID!=''
            GROUP BY liveID HAVING count(*)=2 AND still IS NOT NULL AND motion IS NOT NULL;
            """
        }
        try exec("""
            ALTER TABLE photos ADD COLUMN liveID TEXT;
            CREATE INDEX live_components ON photos(liveID) WHERE liveID!='';
            CREATE TABLE live_pairs(
                liveID TEXT PRIMARY KEY, still TEXT NOT NULL UNIQUE, motion TEXT NOT NULL UNIQUE
            ) WITHOUT ROWID;
            CREATE TRIGGER live_add AFTER INSERT ON photos WHEN NEW.liveID!='' BEGIN
                \(rebuild("NEW.liveID"))
            END;
            CREATE TRIGGER live_remove AFTER DELETE ON photos WHEN OLD.liveID!='' BEGIN
                \(rebuild("OLD.liveID"))
            END;
            CREATE TRIGGER live_change AFTER UPDATE OF liveID ON photos
                WHEN OLD.liveID IS NOT NEW.liveID AND (OLD.liveID!='' OR NEW.liveID!='') BEGIN
                \(rebuild("OLD.liveID"))
                \(rebuild("NEW.liveID"))
            END;
            """)
    }
}
