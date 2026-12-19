import AppKit
import Foundation

// A revision invalidates the grid, but an open viewer also needs the identity
// of the changed file. Send these only after the catalog transaction succeeds.
@MainActor
protocol LibraryObserver: AnyObject {
    var editingPhoto: URL? { get }
    func libraryDidChange(_ change: PhotoLibrary.Change)
}

@MainActor
final class PhotoLibrary: ObservableObject {
    enum Change {
        case edited(URL, PhotoEdit, sender: ObjectIdentifier?)
        case renamed(URL, URL, ScopedAccess?)
        case trashed(Set<URL>)
        case restored([URL])
        case removedFavorites(Set<URL>)
        case removedFromAlbum(UUID, Set<URL>)
        case deletedAlbum(UUID)
        case removedFolder(UUID, ScopedAccess?)
    }

    private let observers = NSHashTable<AnyObject>.weakObjects()
    private var moving = [UUID: Set<URL>]()
    private var exportSources = [UUID: Set<URL>]()

    func observe(_ observer: any LibraryObserver) { observers.add(observer) }

    func notify(_ change: Change) {
        for case let observer as any LibraryObserver in observers.allObjects {
            observer.libraryDidChange(change)
        }
    }

    // A file can be edited in another window while a confirmation sheet is
    // open. Reserve the affected URLs before yielding for a rename or Trash.
    func beginMoving(_ urls: Set<URL>) throws -> UUID {
        cancelMaintenance()
        guard exportSources.values.allSatisfy({ $0.isDisjoint(with: urls) }) else {
            throw CatalogError(message: "Wait for these photos to finish exporting before moving them.")
        }
        for case let observer as any LibraryObserver in observers.allObjects {
            if let url = observer.editingPhoto, urls.contains(url) {
                throw CatalogError(message: "Finish editing “\(url.lastPathComponent)” in the other window first.")
            }
        }
        guard moving.values.allSatisfy({ $0.isDisjoint(with: urls) }) else {
            throw CatalogError(message: "Another window is already moving one of these photos.")
        }
        let id = UUID()
        moving[id] = urls
        return id
    }

    func isMoving(_ url: URL) -> Bool { moving.values.contains { $0.contains(url) } }
    func endMoving(_ id: UUID) { moving[id] = nil }

    // Readers may share a source, including across windows. Only a move conflicts.
    func beginExporting(_ urls: Set<URL>) throws -> UUID {
        cancelMaintenance()
        guard moving.values.allSatisfy({ $0.isDisjoint(with: urls) }) else {
            throw CatalogError(message: "Wait for the selected photos to finish moving before exporting.")
        }
        let id = UUID()
        exportSources[id] = urls
        return id
    }

    func finishedExporting(_ url: URL, in id: UUID) { exportSources[id]?.remove(url) }
    func endExporting(_ id: UUID) { exportSources[id] = nil }

    @Published private(set) var folders: [LibraryFolder] = []
    @Published private(set) var albums: [LibraryAlbum] = []
    @Published private(set) var revision = 0
    @Published private(set) var isIndexing = false
    @Published var statusMessage: String?

    private let databasePath: String
    private let watchChanges: Bool
    private let worker = DispatchQueue(label: "Focal.Library.Index", qos: .utility)
    private var maintenance: ScanToken?
    private var backgroundRequests = 0
    private var db: LibraryDatabase?
    private var access: [UUID: ScopedAccess] = [:]
    private var bookmarks: [UUID: Data] = [:]
    private var writableFolders = Set<UUID>()
    private var pending: [UUID: Set<String>] = [:]
    private var active: [UUID: ScanToken] = [:]
    private var watcher: LibraryEvents?
    private var eventRoots: [UUID: String] = [:]
    private var mountObservers: [NSObjectProtocol] = []
    private var activatedObserver: NSObjectProtocol?

    init(databaseURL: URL? = nil, watchChanges: Bool = true) {
        self.watchChanges = watchChanges
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = databaseURL ?? base.appendingPathComponent("Focal", isDirectory: true).appendingPathComponent("Library.sqlite")
        databasePath = url.path
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            db = try LibraryDatabase(path: databasePath)
            albums = try database().albums()
            try restoreFolders()
            if folders.contains(where: { !$0.isAvailable }) { indexOfflineNames() }
            if watchChanges {
                let center = NSWorkspace.shared.notificationCenter
                for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
                    mountObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                        Task { @MainActor in self?.checkFolders() }
                    })
                }
                activatedObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                          object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.onActivation() }
                }
            }
            rebuildWatch()
            for folder in folders where folder.isAvailable { enqueue(folder.url, in: folder.id) }
        } catch { statusMessage = error.localizedDescription }
    }

    deinit {
        maintenance?.cancel()
        active.values.forEach { $0.cancel() }
        if let activatedObserver { NotificationCenter.default.removeObserver(activatedObserver) }
        for observer in mountObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    // Share the scanner's serial queue so compaction never competes with an
    // in-flight traversal, including one whose cancellation is still pending.
    func startMaintenanceIfIdle() {
        guard db != nil, maintenance == nil, active.isEmpty, pending.isEmpty,
              moving.isEmpty, exportSources.isEmpty, backgroundRequests == 0 else { return }
        let token = ScanToken()
        maintenance = token
        let path = databasePath
        worker.async { [weak self] in
            let changed = (try? LibraryDatabase.reclaimSpace(at: path) { token.isCancelled }) == true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.maintenance = nil
                // Even a last-moment cancellation may have raced a successful commit.
                if changed {
                    self.browsingPages.removeAll()
                    self.revision += 1
                }
            }
        }
    }

    func cancelMaintenance() {
        maintenance?.cancel()
    }

    private func database() throws -> LibraryDatabase {
        cancelMaintenance()
        guard let db else { throw CatalogError(message: "Focal’s photo catalog is unavailable.") }
        return db
    }

    private func record<T>(_ fallback: T, _ work: () throws -> T) -> T {
        do { return try work() }
        catch {
            let message = error.localizedDescription
            DispatchQueue.main.async { [weak self] in self?.statusMessage = message }
            return fallback
        }
    }

    func count(in folder: UUID?) -> Int { count(in: LibraryQuery(folder: folder)) }

    func count(in query: LibraryQuery) -> Int {
        record(0) { try database().count(in: query) }
    }

    func finderTags() -> [String] {
        record([]) {
            let rows = try database().query("SELECT DISTINCT tag FROM finder_tags")
            var names = [String]()
            while try rows.step() { names.append(rows.string(0)) }
            return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
    }

    // An uncatalogued photo (for example, one opened from Finder) still
    // has tags. Let Info read them from the file until its scan completes.
    func finderTags(for url: URL) -> [String]? {
        record(nil) {
            let rows = try database().query("""
                SELECT DISTINCT tag FROM photos
                LEFT JOIN live_pairs ON still=photos.path
                LEFT JOIN finder_tags ON finder_tags.path IN (photos.path,motion)
                WHERE photos.path=? AND finderTagStamp IS NOT NULL ORDER BY tag
                """, [.text(url.path)])
            guard try rows.step() else { return nil }
            var tags = [String]()
            repeat {
                if !rows.isNull(0) { tags.append(rows.string(0)) }
            } while try rows.step()
            return tags
        }
    }

    func page(in folder: UUID?, offset: Int, limit: Int) -> [PhotoItem] {
        page(in: LibraryQuery(folder: folder), offset: offset, limit: limit)
    }

    func page(in query: LibraryQuery, offset: Int, limit: Int) -> [PhotoItem] {
        record([]) { try database().page(in: query, offset: offset, limit: limit) }
    }

    // Reuse aligned grid pages for arrows, filmstrip and neighbor prefetch.
    // The SQLite stamp also handles other connections committing between scans.
    private struct Page {
        let query: LibraryQuery
        let stamp: LibraryDatabase.Revision
        let offset: Int
        let items: [PhotoItem]
    }
    private var browsingPages: [Page] = []
    private static let pageSize = 128

    func browsingPage(in query: LibraryQuery, offset: Int, limit: Int) -> [PhotoItem] {
        guard offset >= 0, limit > 0 else { return [] }
        let start = offset / Self.pageSize * Self.pageSize
        let skip = offset - start
        guard limit <= Self.pageSize - skip else { return page(in: query, offset: offset, limit: limit) }
        return record([]) {
            let db = try database()
            let stamp = try db.revision()
            browsingPages.removeAll { $0.stamp != stamp }
            if let index = browsingPages.firstIndex(where: { $0.query == query && $0.offset == start }) {
                browsingPages.append(browsingPages.remove(at: index))
            } else {
                let items = try db.page(in: query, offset: start, limit: Self.pageSize)
                if browsingPages.count == 8 { browsingPages.removeFirst() }
                browsingPages.append(Page(query: query, stamp: stamp, offset: start, items: items))
            }
            return Array(browsingPages.last!.items.dropFirst(skip).prefix(limit))
        }
    }

    func index(of url: URL, in folder: UUID?) -> Int? {
        index(of: url, in: LibraryQuery(folder: folder))
    }

    func index(of url: URL, in query: LibraryQuery) -> Int? {
        record(nil) {
            let db = try database()
            let stamp = try db.revision()
            for page in browsingPages.reversed() where page.stamp == stamp && page.query == query {
                if let index = page.items.firstIndex(where: { $0.url == url }) { return page.offset + index }
            }
            return try db.index(of: canonical(url).path, in: query)
        }
    }

    func urls(in query: LibraryQuery, at indexes: IndexSet) -> [URL] {
        record([]) { try database().urls(in: query, at: indexes) }
    }

    private func withBackgroundDatabase<T: Sendable>(_ work: @escaping @Sendable (LibraryDatabase) throws -> T) async throws -> T {
        cancelMaintenance()
        backgroundRequests += 1
        defer { backgroundRequests -= 1 }
        let path = databasePath
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let connection = try LibraryDatabase(path: path, createSchema: false)
            return try work(connection)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    // Build the unfiltered order on a reader once scrolling becomes expensive.
    // Never race a background rescan into publishing an obsolete order.
    func prepareBrowsingOrder(_ query: LibraryQuery, count: Int) async {
        guard !query.isFiltered, (4096...500_000).contains(count),
              let db, let stamp = try? db.revision() else { return }
        guard let ids = try? await withBackgroundDatabase({ try $0.matchIDs(in: query) }),
              !Task.isCancelled, ids.count == count, (try? db.revision()) == stamp else { return }
        db.cache(ids, for: query, at: stamp)
    }

    // Warm the debounced search on a separate reader. A revision mismatch
    // invalidates the result if a scan changed the catalog in the meantime.
    @discardableResult
    func prepare(_ query: LibraryQuery) async -> Int? {
        let interval = FocalInterval("Filter library")
        defer { interval.end() }
        guard let db, let stamp = try? db.revision() else { return nil }
        if !query.isFiltered {
            return try? db.count(in: query)
        }
        guard let ids = try? await withBackgroundDatabase({ try $0.matchIDs(in: query) }), !Task.isCancelled,
              (try? db.revision()) == stamp else { return nil }
        db.cache(ids, for: query, at: stamp)
        return ids.count
    }

    func periods(in folder: UUID?, by unit: Calendar.Component, calendar: Calendar = .current,
                 favoritesOnly: Bool = false, filters: LibraryFilters = LibraryFilters(),
                 album: UUID? = nil) async throws -> [PhotoPeriod] {
        try await withBackgroundDatabase {
            try $0.periods(in: folder, by: unit, calendar: calendar, favoritesOnly: favoritesOnly, filters: filters, album: album)
        }
    }

    func selectedURLs(in query: LibraryQuery, at indexes: IndexSet) async throws -> [URL] {
        let interval = FocalInterval("Resolve selection")
        defer { interval.end() }
        return try await withBackgroundDatabase { try $0.urls(in: query, at: indexes) }
    }

    func indexedURLs(of urls: Set<URL>, in query: LibraryQuery) async throws -> [(Int, URL)] {
        try await withBackgroundDatabase { try $0.indexedURLs(of: urls, in: query) }
    }

    func favoriteStatus(for url: URL) -> Bool? {
        record(nil) { try database().favoriteStatus(at: url.path) }
    }

    func liveMotion(for still: URL) -> URL? {
        record(nil) {
            let row = try database().query("SELECT motion FROM live_pairs WHERE still=?", [.text(still.path)])
            return try row.step() ? URL(fileURLWithPath: row.string(0), isDirectory: false) : nil
        }
    }

    nonisolated func livePhotoPairs(in urls: [URL]) async -> [URL: URL] {
        await LivePhoto.pairs(in: urls, catalogPath: databasePath)
    }

    func liveStill(for motion: URL) -> URL? {
        record(nil) {
            let row = try database().query("SELECT still FROM live_pairs WHERE motion=?", [.text(motion.path)])
            return try row.step() ? URL(fileURLWithPath: row.string(0), isDirectory: false) : nil
        }
    }

    // nil means the scanner has not classified this GIF or WebP yet.
    func animationStatus(for url: URL) -> Bool? {
        return record(nil) {
            let q = try database().query("SELECT animated FROM photos WHERE path=?", [.text(url.path)])
            guard try q.step(), !q.isNull(0) else { return ImageFile.mayAnimate(url) ? nil : false }
            return q.integer(0) != 0
        }
    }

    func animatedPhotos(in urls: [URL]) async throws -> Set<URL> {
        try await withBackgroundDatabase { db in
            let query = try db.query("SELECT animated FROM photos WHERE path=?")
            var animated = Set<URL>()
            for url in urls {
                try Task.checkCancellation()
                try query.bind([.text(url.path)])
                if try query.step(), !query.isNull(0) {
                    if query.integer(0) != 0 { animated.insert(url) }
                } else if ImageFile.mayAnimate(url) {
                    // A group may be shared before an upgraded catalog finishes scanning.
                    let isAnimated = try autoreleasepool { try ImageFile(url).isAnimated }
                    if isAnimated { animated.insert(url) }
                }
            }
            return animated
        }
    }

    func isFavorite(_ url: URL) -> Bool {
        favoriteStatus(for: url) == true
    }

    func allFavorites(_ urls: [URL]) async throws -> Bool {
        try await withBackgroundDatabase { try $0.allFavorites(urls) }
    }

    func setFavorite(_ favorite: Bool, for urls: [URL]) async throws {
        guard !urls.isEmpty else { return }
        let removed = try await withBackgroundDatabase { db -> Set<URL> in
            try db.setFavorite(favorite, for: urls)
            return favorite ? [] : Set(urls)
        }
        revision += 1
        if !removed.isEmpty { notify(.removedFavorites(removed)) }
    }

    @discardableResult
    func createAlbum(named name: String, photos: [URL] = []) async throws -> LibraryAlbum {
        let album = try await withBackgroundDatabase { try $0.createAlbum(named: name, photos: photos) }
        albums = try database().albums()
        revision += 1
        return album
    }

    func renameAlbum(_ id: UUID, to name: String) async throws {
        try await withBackgroundDatabase { try $0.renameAlbum(id, to: name) }
        albums = try database().albums()
        revision += 1
    }

    func deleteAlbum(_ id: UUID) async throws {
        try await withBackgroundDatabase { try $0.deleteAlbum(id) }
        albums = try database().albums()
        revision += 1
        notify(.deletedAlbum(id))
    }

    func containsPhoto(_ url: URL, in album: UUID) -> Bool {
        record(false) { try database().containsPhoto(url, in: album) }
    }

    func addPhotos(_ urls: [URL], to album: UUID) async throws {
        guard !urls.isEmpty else { return }
        try await withBackgroundDatabase { try $0.addPhotos(urls, to: album) }
        revision += 1
    }

    @discardableResult
    func removePhotos(_ urls: [URL], from album: UUID) async throws -> [AlbumMember] {
        guard !urls.isEmpty else { return [] }
        let (removed, paths) = try await withBackgroundDatabase { db in
            let members = try db.removePhotos(urls, from: album)
            return (members, Set(members.map(\.url)))
        }
        if !removed.isEmpty {
            revision += 1
            notify(.removedFromAlbum(album, paths))
        }
        return removed
    }

    @discardableResult
    func restorePhotos(_ members: [AlbumMember], to album: UUID) async throws -> Int {
        guard !members.isEmpty else { return 0 }
        let restored = try await withBackgroundDatabase { try $0.restorePhotos(members, to: album) }
        if restored > 0 { revision += 1 }
        return restored
    }

    func savedEdit(for url: URL) -> PhotoEdit {
        record(PhotoEdit()) { try loadEdit(for: url) }
    }

    // A quick edit must not replace a recipe that couldn't be read.
    func loadEdit(for url: URL) throws -> PhotoEdit {
        let target = canonical(url)
        let q = try database().query("SELECT recipe,identity FROM edits WHERE path=?", [.text(target.path)])
        guard try q.step(), q.isNull(1) || CatalogFile(target)?.identity == q.string(1) else { return PhotoEdit() }
        return try JSONDecoder().decode(PhotoEdit.self, from: q.data(0))
    }

    // Unedited photos are absent from this sparse result. Read only matching
    // recipes under a single snapshot, without decoding any image data.
    func savedEdits(for urls: [URL]) async throws -> [URL: PhotoEdit] {
        try await withBackgroundDatabase { db in
            let wanted = Set(urls)
            let rows = try db.query("SELECT path,recipe,identity FROM edits")
            var edits = [URL: PhotoEdit]()
            let decoder = JSONDecoder()
            while try rows.step() {
                try Task.checkCancellation()
                let target = URL(fileURLWithPath: rows.string(0), isDirectory: false)
                guard wanted.contains(target), rows.isNull(2) || CatalogFile(target)?.identity == rows.string(2) else { continue }
                edits[target] = try decoder.decode(PhotoEdit.self, from: rows.data(1))
            }
            return edits
        }
    }

    func saveEdit(_ edit: PhotoEdit, for url: URL, sender: ObjectIdentifier? = nil,
                  expectedSource: ImageSourceVersion? = nil) throws {
        guard !isMoving(url) else {
            throw CatalogError(message: "Finish moving this photo in the other window first.")
        }
        let db = try database()
        let target = canonical(url)
        let path = CatalogValue.text(target.path)
        guard let source = expectedSource ?? ImageSourceVersion(url) else { throw ImagePipeline.Failure.unreadable }
        try db.transaction {
            try source.validate(at: url)
            if edit == PhotoEdit() {
                try db.run("DELETE FROM edits WHERE path=?", [path])
            } else {
                guard let file = CatalogFile(target) else { throw ImagePipeline.Failure.unreadable }
                try db.run("INSERT OR REPLACE INTO edits(path,recipe,identity,movable) VALUES(?,?,?,?)",
                           [path, .data(try JSONEncoder().encode(edit)), file.identity.map(CatalogValue.text) ?? .null,
                            .integer(file.movable ? 1 : 0)])
            }
            // Use the upright source dimensions, so reverting or changing a
            // crop doesn't require another synchronous read of the image.
            let size = try db.query("SELECT pixelWidth,pixelHeight FROM photos WHERE path=?", [path])
            if try size.step(), size.integer(0) > 0, size.integer(1) > 0 {
                let output = edit.outputSize(for: CGSize(width: size.integer(0), height: size.integer(1)))
                try db.run("UPDATE photos SET orientation=? WHERE path=?", [LibraryFilters.Orientation.value(for: output), path])
            }
            try source.validate(at: url)
        }
        revision += 1
        notify(.edited(url, edit, sender: sender))
    }

    func containsAuthorized(_ url: URL) -> Bool {
        accessCovering(canonical(url)) != nil
    }

    func accessCovering(_ url: URL) -> ScopedAccess? {
        let path = url.path
        guard let folder = folders.first(where: { $0.isAvailable && pathIsWithin(path, directory: $0.url.path) }) else {
            return nil
        }
        return access[folder.id]
    }

    func writableAccessCovering(_ url: URL) -> ScopedAccess? {
        let folder = folders.first {
            writableFolders.contains($0.id) && $0.isAvailable && pathIsWithin(url.path, directory: $0.url.path)
        }
        return folder.flatMap { access[$0.id] }
    }

    @discardableResult
    func upgradeAccess(for folderID: UUID, using url: URL) throws -> ScopedAccess {
        let lease = ScopedAccess(url)
        guard let folder = folders.first(where: { $0.id == folderID && $0.isAvailable }),
              canonical(url) == folder.url, FileManager.default.isWritableFile(atPath: folder.url.path) else {
            throw CatalogError(message: "Choose the same library folder with write access.")
        }
        let data = try bookmark(url)
        try database().run("UPDATE folders SET bookmark=?,writable=1 WHERE id=?",
                           [.data(data), .text(folderID.uuidString)])
        bookmarks[folderID] = data
        access[folderID] = lease
        writableFolders.insert(folderID)
        return lease
    }

    func recordMoves(_ changes: [URL: URL], trashing: Bool = false) async throws {
        guard !changes.isEmpty else { return }
        cancelMaintenance()
        backgroundRequests += 1
        defer { backgroundRequests -= 1 }
        let roots = folders.filter(\.isAvailable)
        let affected = roots.filter { root in
            changes.contains { pathIsWithin($0.key.path, directory: root.url.path)
                || (!trashing && pathIsWithin($0.value.path, directory: root.url.path)) }
        }
        // A traversal already in progress may have staged the old path. Restart
        // only those traversals after committing the real filesystem outcome.
        let interrupted = affected.filter { active[$0.id] != nil }
        for root in interrupted { cancel(root.id) }
        defer {
            for root in interrupted where access[root.id] != nil { enqueue(root.url, in: root.id) }
        }
        let path = databasePath
        do {
            try await Task.detached(priority: .userInitiated) {
                let db = try LibraryDatabase(path: path, createSchema: false)
                try db.recordMoves(changes, roots: affected, trashing: trashing)
            }.value
            revision += 1
        } catch {
            for root in affected where access[root.id] != nil { enqueue(root.url, in: root.id) }
            throw error
        }
    }

    func addFolders(_ urls: [URL]) {
        for url in urls {
            do {
                let lease = ScopedAccess(url)
                let root = canonical(url)
                if folders.contains(where: { $0.url == root }) { continue }
                guard readableDirectory(root) else { throw CatalogError(message: "Focal couldn’t read “" + root.lastPathComponent + "”.") }
                let (data, writable) = try selectedBookmark(url)
                let id = UUID()
                try database().run("INSERT INTO folders(id,path,bookmark,writable) VALUES(?,?,?,?)",
                                   [.text(id.uuidString), .text(root.path), .data(data), .integer(writable ? 1 : 0)])
                access[id] = lease
                if writable { writableFolders.insert(id) }
                bookmarks[id] = data
                folders.append(LibraryFolder(id: id, url: root, isAvailable: true))
                enqueue(root, in: id)
                revision += 1
            } catch { statusMessage = error.localizedDescription }
        }
        rebuildWatch()
    }

    func removeFolder(_ id: UUID) {
        cancel(id)
        do {
            try database().run("DELETE FROM folders WHERE id=?", [.text(id.uuidString)])
            let lease = access.removeValue(forKey: id)
            bookmarks.removeValue(forKey: id)
            writableFolders.remove(id)
            folders.removeAll { $0.id == id }
            revision += 1
            notify(.removedFolder(id, lease))
            rebuildWatch()
        } catch { statusMessage = error.localizedDescription }
    }

    func reconnect(_ id: UUID, to url: URL) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        let lease = ScopedAccess(url)
        let root = canonical(url)
        do {
            guard readableDirectory(root) else { throw CatalogError(message: "Choose a folder Focal can read.") }
            guard !folders.contains(where: { $0.id != id && $0.url == root }) else {
                throw CatalogError(message: "This folder is already in Focal.")
            }
            let (data, writable) = try selectedBookmark(url)
            cancel(id)
            let db = try database()
            try db.transaction {
                if folders[index].url != root { try db.run("DELETE FROM entries WHERE folder=?", [.text(id.uuidString)]) }
                try db.run("UPDATE folders SET path=?,bookmark=?,writable=? WHERE id=?",
                           [.text(root.path), .data(data), .integer(writable ? 1 : 0), .text(id.uuidString)])
            }
            bookmarks[id] = data
            if writable { writableFolders.insert(id) } else { writableFolders.remove(id) }
            access[id] = lease
            folders[index] = LibraryFolder(id: id, url: root, isAvailable: true)
            revision += 1
            rebuildWatch()
            enqueue(root, in: id)
        } catch { statusMessage = error.localizedDescription }
    }

    private func canonical(_ url: URL) -> URL { url.resolvingSymlinksInPath().standardizedFileURL }

    private func readableDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)
            && directory.boolValue && FileManager.default.isReadableFile(atPath: url.path)
    }

    private func selectedBookmark(_ url: URL) throws -> (Data, Bool) {
        if FileManager.default.isWritableFile(atPath: url.path), let data = try? bookmark(url) {
            return (data, true)
        }
        return (try bookmark(url, writable: false), false)
    }

    private func bookmark(_ url: URL, writable: Bool = true) throws -> Data {
        var options: URL.BookmarkCreationOptions = .withSecurityScope
        if !writable { options.insert(.securityScopeAllowOnlyReadAccess) }
        return try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    // Folder scans fill all fields for online photos. Legacy disconnected
    // drives still have paths in SQLite, enough to provide search and sorting.
    private func indexOfflineNames() {
        let path = databasePath
        worker.async { [weak self] in
            do {
                let reader = try LibraryDatabase(path: path, createSchema: false)
                if try reader.backfillNames() {
                    DispatchQueue.main.async { [weak self] in self?.revision += 1 }
                }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async { [weak self] in self?.statusMessage = message }
            }
        }
    }

    private func restoreFolders() throws {
        let db = try database()
        let q = try db.query("SELECT id,path,bookmark,writable FROM folders ORDER BY rowid")
        var stored: [(UUID, URL, Data)] = []
        while try q.step() {
            guard let id = UUID(uuidString: q.string(0)) else { continue }
            if q.integer(3) != 0 { writableFolders.insert(id) }
            stored.append((id, URL(fileURLWithPath: q.string(1), isDirectory: true), q.data(2)))
        }
        for (id, oldURL, data) in stored {
            bookmarks[id] = data
            folders.append(LibraryFolder(id: id, url: oldURL, isAvailable: false))
            do { try resolveFolder(at: folders.count - 1) }
            catch { statusMessage = error.localizedDescription }
        }
    }

    private func resolveFolder(at index: Int) throws {
        let folder = folders[index]
        guard let data = bookmarks[folder.id] else { return }
        let db = try database()
        var stale = false
        let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                           relativeTo: nil, bookmarkDataIsStale: &stale)
        let lease = url.map(ScopedAccess.init)
        guard let lease, readableDirectory(lease.url) else {
            cancel(folder.id)
            access.removeValue(forKey: folder.id)
            folders[index].isAvailable = false
            return
        }
        let root = canonical(lease.url)
        if stale || root.path != folder.url.path {
            let renewedData = try bookmark(lease.url, writable: writableFolders.contains(folder.id))
            try db.transaction {
                if root.path != folder.url.path { try db.run("DELETE FROM entries WHERE folder=?", [.text(folder.id.uuidString)]) }
                try db.run("UPDATE folders SET path=?,bookmark=? WHERE id=?", [.text(root.path), .data(renewedData), .text(folder.id.uuidString)])
            }
            bookmarks[folder.id] = renewedData
        }
        access[folder.id] = lease
        folders[index] = LibraryFolder(id: folder.id, url: root, isAvailable: true)
    }

    private func onActivation() {
        cancelMaintenance()
        checkFolders()
        if watcher == nil {
            rebuildWatch()
            for folder in folders where folder.isAvailable { enqueue(folder.url, in: folder.id) }
        }
    }

    private func checkFolders() {
        var changed = false
        for index in folders.indices {
            let prior = folders[index]
            if prior.isAvailable && readableDirectory(prior.url) { continue }
            do {
                try resolveFolder(at: index)
                let current = folders[index]
                if current != prior {
                    changed = true
                    if current.isAvailable { enqueue(current.url, in: current.id) }
                }
            } catch { statusMessage = error.localizedDescription }
        }
        if changed {
            revision += 1
            rebuildWatch()
        }
    }

    private func rebuildWatch() {
        guard watchChanges else { return }
        eventRoots.removeAll()
        for folder in folders where folder.isAvailable {
            // FSEvents reports physical paths such as /private/var, while Foundation
            // can present /var. Map the root, even when the changed file was deleted.
            if let resolved = realpath(folder.url.path, nil) {
                eventRoots[folder.id] = String(cString: resolved)
                free(resolved)
            } else {
                eventRoots[folder.id] = folder.url.path
            }
        }
        let paths = Array(eventRoots.values)
        // Defer handling so a root-change event can safely replace its originating stream.
        watcher = LibraryEvents(paths: paths) { [weak self] events in
            DispatchQueue.main.async { self?.handle(events) }
        }
    }

    private func handle(_ events: [(String, FSEventStreamEventFlags)]) {
        let rootFlags = UInt32(kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
        if events.contains(where: { $0.1 & rootFlags != 0 }) { checkFolders() }
        let lost = UInt32(kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagEventIdsWrapped)
        let rescan = events.contains { $0.1 & lost != 0 }
        for folder in folders where folder.isAvailable {
            if rescan { queue(folder.url, in: folder.id); continue }
            for (path, flags) in events {
                let isFile = flags & UInt32(kFSEventStreamEventFlagItemIsFile) != 0
                if isFile && !SupportedPhotoFiles.contains(URL(fileURLWithPath: path)) { continue }
                let physical = eventRoots[folder.id] ?? folder.url.path
                let item: URL
                if pathIsWithin(path, directory: folder.url.path) {
                    item = URL(fileURLWithPath: path)
                } else if pathIsWithin(path, directory: physical) {
                    item = URL(fileURLWithPath: folder.url.path + path.dropFirst(physical.count))
                } else { continue }
                let components = item.pathComponents.dropFirst(folder.url.pathComponents.count)
                if !components.contains(where: { $0.hasPrefix(".") }) { queue(item, in: folder.id) }
            }
        }
        for folder in folders { startNext(folder.id) }
    }

    private func cancel(_ id: UUID) {
        active.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)
        isIndexing = !active.isEmpty
    }

    private func enqueue(_ url: URL, in id: UUID) {
        queue(url, in: id)
        startNext(id)
    }

    private func queue(_ url: URL, in id: UUID) {
        guard let root = folders.first(where: { $0.id == id })?.url else { return }
        cancelMaintenance()
        let path = url.standardizedFileURL.path
        var paths = pending[id] ?? []
        if paths.contains(where: { pathIsWithin(path, directory: $0) }) { return }
        if paths.count >= 128 { paths = [root.path] }
        else {
            paths = paths.filter { !pathIsWithin($0, directory: path) }
            paths.insert(path)
        }
        pending[id] = paths
    }

    private func startNext(_ id: UUID) {
        guard active[id] == nil, let paths = pending.removeValue(forKey: id), !paths.isEmpty,
              let lease = access[id], let folder = folders.first(where: { $0.id == id }) else { return }
        let token = ScanToken()
        active[id] = token
        isIndexing = true
        let databasePath = self.databasePath
        worker.async { [weak self] in
            var failure: String?
            do {
                guard !token.isCancelled else { return }
                let db = try LibraryDatabase(path: databasePath, createSchema: false)
                let scanner = LibraryScanner(db: db, folder: id, token: token) { [weak self] in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.active[id] === token else { return }
                        self.revision += 1
                    }
                }
                try withExtendedLifetime(lease) {
                    for path in paths where !token.isCancelled {
                        try scanner.scan(URL(fileURLWithPath: path), folderRoot: folder.url)
                    }
                }
            } catch { failure = error.localizedDescription }
            let message = failure
            DispatchQueue.main.async { [weak self] in
                guard let self, self.active[id] === token else { return }
                self.active.removeValue(forKey: id)
                if let message {
                    self.statusMessage = message
                    self.checkFolders()
                }
                self.revision += 1
                self.startNext(id)
                self.isIndexing = !self.active.isEmpty
            }
        }
    }
}
