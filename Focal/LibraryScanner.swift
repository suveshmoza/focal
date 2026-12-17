import CoreServices
import Foundation

final class ScanToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }
}

final class ScopedAccess: Sendable {
    let url: URL
    private let scoped: Bool

    init(_ url: URL) {
        self.url = url
        scoped = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
}

func pathIsWithin(_ path: String, directory: String) -> Bool {
    path == directory || path.hasPrefix(directory == "/" ? "/" : directory + "/")
}

private let scanKeys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isPackageKey,
                                             .isSymbolicLinkKey, .isHiddenKey]

struct LibraryScanner {
    let db: LibraryDatabase
    let folder: UUID
    let token: ScanToken
    let onProgress: () -> Void

    // A temporary table records the traversal. Only changed or newly discovered filenames
    // are written to the persistent catalog, and interrupted scans cannot prune valid rows.
    func scan(_ url: URL, folderRoot: URL) throws {
        let interval = FocalInterval("Index folder")
        defer { interval.end() }
        guard !token.isCancelled else { return }
        let folderID = CatalogValue.text(folder.uuidString)
        let path = url.standardizedFileURL.path
        let prefix = path == "/" ? "/" : path + "/"
        let afterPrefix = path == "/" ? "0" : path + "0"
        let range = "folder=? AND (path=? OR (path>=? AND path<?))"
        let bounds: [CatalogValue] = [folderID, .text(path), .text(prefix), .text(afterPrefix)]
        let fm = FileManager.default
        // Keep the indexer's working set bounded. Batching read snapshots
        // avoids opening a separate WAL transaction for every path.
        try db.exec("PRAGMA cache_size=-16384; PRAGMA wal_autocheckpoint=8192; CREATE TEMP TABLE IF NOT EXISTS seen(path TEXT PRIMARY KEY) WITHOUT ROWID; DELETE FROM seen;")
        let indexer = try CatalogIndexer(db)
        var files: [CatalogFile] = []
        var batchSize = 256
        var lastNotification = Date.distantPast
        var changedSinceNotification = false
        let seen = try db.query("INSERT OR IGNORE INTO seen VALUES(?)")
        let upsert = try db.query("""
            INSERT INTO entries(folder,path,modified) VALUES(?,?,?) ON CONFLICT(folder,path)
            DO UPDATE SET modified=excluded.modified WHERE modified != excluded.modified
            """)
        func flush() throws {
            guard !files.isEmpty, !token.isCancelled else { return }
            var records: [CatalogMetadata?] = []
            try db.transaction(readOnly: true) {
                for file in files {
                    guard !token.isCancelled else { return }
                    records.append(try indexer.metadata(for: file))
                }
            }
            guard !token.isCancelled else { return }
            try db.transaction {
                guard !token.isCancelled else { return }
                let reconcile = try indexer.hasEdits()
                let memberships = try indexer.hasMemberships()
                for (file, metadata) in zip(files, records) {
                    // Insert complete photo rows before membership. Otherwise
                    // the membership trigger inserts blank metadata and SQLite
                    // must update every sort index a second time.
                    if let metadata {
                        try indexer.write(metadata, for: file, reconcileEdits: reconcile, reconcileMemberships: memberships)
                        changedSinceNotification = true
                    }
                    try seen.bind([.text(file.path)])
                    try seen.step()
                    try upsert.bind([folderID, .text(file.path), .number(file.modified)])
                    try upsert.step()
                    changedSinceNotification = changedSinceNotification || db.changes > 0
                }
            }
            files.removeAll(keepingCapacity: true)
            batchSize = 2048
            if changedSinceNotification, Date().timeIntervalSince(lastNotification) >= 0.25 {
                lastNotification = Date()
                changedSinceNotification = false
                onProgress()
            }
        }
        var traversalError: Error?
        func accept(_ item: URL, attributes: URLResourceValues) {
            guard attributes.isRegularFile == true, attributes.isSymbolicLink != true,
                  attributes.isHidden != true, SupportedPhotoFiles.contains(item) else { return }
            guard let file = indexer.file(at: item.standardizedFileURL) else { return }
            files.append(file)
        }
        // Item-level events can point inside a package or symlink the recursive
        // enumerator would skip. Apply the same ancestor policy to these events.
        var includeItem = true
        var ancestor = url.deletingLastPathComponent()
        while ancestor.path != folderRoot.path, pathIsWithin(ancestor.path, directory: folderRoot.path) {
            if let info = try? ancestor.resourceValues(forKeys: [.isPackageKey, .isSymbolicLinkKey, .isHiddenKey]),
               info.isPackage == true || info.isSymbolicLink == true || info.isHidden == true {
                includeItem = false
                break
            }
            ancestor.deleteLastPathComponent()
        }
        var attributes: URLResourceValues?
        do {
            if includeItem { attributes = try url.resourceValues(forKeys: scanKeys) }
        } catch let error as NSError {
            // Finder renames and deletes frequently produce events for vanished paths.
            guard error.domain == NSCocoaErrorDomain,
                  error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError else { throw error }
        }
        if let attributes, attributes.isDirectory == true, attributes.isSymbolicLink != true,
           url.standardizedFileURL.path == folderRoot.standardizedFileURL.path || (attributes.isPackage != true && attributes.isHidden != true) {
            guard let paths = fm.enumerator(at: url, includingPropertiesForKeys: Array(scanKeys),
                                            options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
                traversalError = error
                return true
            }) else { throw CatalogError(message: "Couldn’t read " + url.lastPathComponent + ".") }
            for case let item as URL in paths {
                if token.isCancelled { return }
                do {
                    let values = try item.resourceValues(forKeys: scanKeys)
                    if values.isSymbolicLink == true || values.isPackage == true { paths.skipDescendants() }
                    accept(item, attributes: values)
                } catch {
                    traversalError = error
                }
                if files.count >= batchSize { try flush() }
            }
        } else if let attributes {
            accept(url, attributes: attributes)
        }
        try flush()
        guard !token.isCancelled else { return }
        if let traversalError { throw traversalError }
        try db.transaction {
            guard !token.isCancelled else { return }
            // A missing child is a deletion. A missing root can be a disconnected
            // drive, so keep its catalog until its bookmark is available again.
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: folderRoot.path, isDirectory: &isDirectory),
                  isDirectory.boolValue, fm.isReadableFile(atPath: folderRoot.path) else {
                throw CatalogError(message: "The folder “" + folderRoot.lastPathComponent + "” is offline.")
            }
            try db.run("DELETE FROM entries WHERE " + range + " AND path NOT IN (SELECT path FROM seen)", bounds)
            changedSinceNotification = changedSinceNotification || db.changes > 0
        }
        if changedSinceNotification { onProgress() }
    }
}

final class LibraryEvents {
    typealias Action = ([(String, FSEventStreamEventFlags)]) -> Void
    private var stream: FSEventStreamRef?
    private let action: Action

    init?(paths: [String], action: @escaping Action) {
        guard !paths.isEmpty else { return nil }
        self.action = action
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let options = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        let callback: FSEventStreamCallback = { _, context, count, rawPaths, flags, _ in
            guard let context, let paths = unsafeBitCast(rawPaths, to: NSArray.self) as? [String] else { return }
            let events = (0..<min(count, paths.count)).map { (paths[$0], flags[$0]) }
            Unmanaged<LibraryEvents>.fromOpaque(context).takeUnretainedValue().action(events)
        }
        guard let stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.35,
                                                FSEventStreamCreateFlags(options)) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else { return nil }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
