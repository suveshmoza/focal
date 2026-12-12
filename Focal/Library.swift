import AppKit
import Foundation

@MainActor
final class PhotoLibrary: ObservableObject {
    @Published private(set) var folders: [LibraryFolder] = []
    @Published private(set) var revision = 0
    @Published private(set) var isIndexing = false
    @Published var statusMessage: String?

    private let databasePath: String
    private let watchChanges: Bool
    private let worker = DispatchQueue(label: "Focal.Library.Index", qos: .utility)
    private var db: LibraryDatabase?
    private var access: [UUID: ScopedAccess] = [:]
    private var bookmarks: [UUID: Data] = [:]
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
            try restoreFolders()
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
        active.values.forEach { $0.cancel() }
        if let activatedObserver { NotificationCenter.default.removeObserver(activatedObserver) }
        for observer in mountObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    private func database() throws -> LibraryDatabase {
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

    func count(in folder: UUID?) -> Int {
        record(0) { try database().count(in: folder) }
    }

    func page(in folder: UUID?, offset: Int, limit: Int) -> [PhotoItem] {
        record([]) { try database().page(in: folder, offset: offset, limit: limit) }
    }

    func periods(in folder: UUID?, by unit: Calendar.Component, calendar: Calendar = .current) async throws -> [PhotoPeriod] {
        let path = databasePath
        let query = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let reader = try LibraryDatabase(path: path, createSchema: false)
            return try reader.periods(in: folder, by: unit, calendar: calendar)
        }
        return try await withTaskCancellationHandler {
            try await query.value
        } onCancel: {
            query.cancel()
        }
    }

    func index(of url: URL, in folder: UUID?) -> Int? {
        record(nil) { try database().index(of: canonical(url).path, in: folder) }
    }

    func savedEdit(for url: URL) -> PhotoEdit {
        record(PhotoEdit()) {
            let q = try database().query("SELECT recipe FROM edits WHERE path=?", [.text(canonical(url).path)])
            return try q.step() ? JSONDecoder().decode(PhotoEdit.self, from: q.data(0)) : PhotoEdit()
        }
    }

    func saveEdit(_ edit: PhotoEdit, for url: URL) throws {
        let db = try database()
        let path = CatalogValue.text(canonical(url).path)
        if edit == PhotoEdit() {
            try db.run("DELETE FROM edits WHERE path=?", [path])
        } else {
            try db.run("INSERT OR REPLACE INTO edits(path,recipe) VALUES(?,?)", [path, .data(try JSONEncoder().encode(edit))])
        }
        revision += 1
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

    func addFolders(_ urls: [URL]) {
        for url in urls {
            do {
                let lease = ScopedAccess(url)
                let root = canonical(url)
                if folders.contains(where: { $0.url == root }) { continue }
                guard readableDirectory(root) else { throw CatalogError(message: "Focal couldn’t read “" + root.lastPathComponent + "”.") }
                let data = try bookmark(url)
                let id = UUID()
                try database().run("INSERT INTO folders(id,path,bookmark) VALUES(?,?,?)",
                                   [.text(id.uuidString), .text(root.path), .data(data)])
                access[id] = lease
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
            access.removeValue(forKey: id)
            bookmarks.removeValue(forKey: id)
            folders.removeAll { $0.id == id }
            revision += 1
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
            let data = try bookmark(url)
            cancel(id)
            let db = try database()
            try db.transaction {
                if folders[index].url != root { try db.run("DELETE FROM entries WHERE folder=?", [.text(id.uuidString)]) }
                try db.run("UPDATE folders SET path=?,bookmark=? WHERE id=?", [.text(root.path), .data(data), .text(id.uuidString)])
            }
            bookmarks[id] = data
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

    private func bookmark(_ url: URL) throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private func restoreFolders() throws {
        let db = try database()
        let q = try db.query("SELECT id,path,bookmark FROM folders ORDER BY rowid")
        var stored: [(UUID, URL, Data)] = []
        while try q.step() {
            guard let id = UUID(uuidString: q.string(0)) else { continue }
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
            let renewedData = try bookmark(lease.url)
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
