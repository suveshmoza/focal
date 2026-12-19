import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

@main
struct LibraryChecks {
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw CatalogError(message: message) }
    }

    @MainActor static func waitUntil(_ condition: () -> Bool, _ message: String, timeout: Double = 12) async throws {
        let start = Date()
        while !condition() {
            try require(Date().timeIntervalSince(start) < timeout, message)
            try await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    static func windowQueries(_ url: URL) throws {
        let db = try LibraryDatabase(path: url.path)
        let left = LibraryQuery(search: "trip", sort: .filename, ascending: true)
        let right = LibraryQuery(search: "trip", sort: .filename, ascending: false)
        // Distinct synthetic results on an empty catalog prove that alternating
        // windows reuse prepared lists rather than rescanning on every switch.
        let stamp = try db.revision()
        db.cache([1, 2], for: left, at: stamp)
        db.cache([2, 1], for: right, at: stamp)
        try require(try db.count(in: left) == 2 && db.count(in: right) == 2, "Window queries evicted each other")

        try db.exec("""
            INSERT INTO photos(path,filename,nameOrder,modified) VALUES
                ('/a.jpg','trip-a.jpg','a',1), ('/b.jpg','trip-b.jpg','b',2), ('/c.jpg','trip-c.jpg','c',3);
            """)
        try require(try db.count(in: left) == 3 && db.count(in: right) == 3, "Local writes left stale window results")
        try require(try db.page(in: left, offset: 0, limit: 1).first?.url.path == "/a.jpg" &&
                    db.index(of: "/a.jpg", in: right) == 2, "Window sort directions interfered")
        let writer = try LibraryDatabase(path: url.path, createSchema: false)
        try writer.exec("DELETE FROM photos WHERE path='/a.jpg'")
        try require(try db.count(in: right) == 2 && db.index(of: "/b.jpg", in: left) == 0,
                    "Background changes did not invalidate all window results")
    }

    static func largeCatalog(_ url: URL) throws {
        let db = try LibraryDatabase(path: url.path)
        let folder = UUID()
        let id = folder.uuidString
        try db.run("INSERT INTO folders(id,path,bookmark) VALUES(?, ?, ?)", [.text(id), .text("/test"), .data(Data([0]))])
        try db.exec("""
            WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i<99999)
            INSERT INTO entries(folder,path,modified)
            SELECT '\(id)',printf('/test/IMG_%06d.JPG',i),i/10*36000 FROM n;
            """)
        let start = Date()
        for scope in [nil, Optional(folder)] {
            try require(try db.count(in: scope) == 100_000, "Large catalog count")
            for offset in [0, 50_000, 99_992] {
                let page = try db.page(in: scope, offset: offset, limit: 128)
                try require(page.count == min(128, 100_000 - offset), "Page boundaries")
                try require(try db.index(of: page[0].url.path, in: scope) == offset, "Photo index does not match page")
            }
        }
        let elapsed = Date().timeIntervalSince(start)
        print(String(format: "100,000 rows: 6 pages and reverse lookups in %.3f s", elapsed))
        try require(elapsed < 2, "Large catalog paging exceeded two seconds.")
        try db.exec("UPDATE photos SET filename=lower(substr(path,7)), nameOrder=lower(substr(path,7))")
        let filter = LibraryQuery(search: "img_03", sort: .filename, ascending: true)
        let filtering = Date()
        try require(try db.count(in: filter) == 10_000, "Large search count")
        let last = try db.page(in: filter, offset: 9_999, limit: 1)
        try require(last.first?.url.lastPathComponent == "IMG_039999.JPG", "Search page bounds")
        try require(try db.index(of: "/test/IMG_039999.JPG", in: filter) == 9_999, "Search reverse lookup")
        print(String(format: "100,000 rows searched and paged in %.3f s", Date().timeIntervalSince(filtering)))

        let started = Date()
        for unit in [Calendar.Component.year, .month] {
            let groups = try db.periods(in: nil, by: unit, calendar: .current)
            try require(groups.reduce(0) { $0 + $1.count } == 100_000, "Grouped catalog lost photos.")
            try require(groups.first?.cover == db.page(in: nil, offset: 0, limit: 1).first, "Cover must match the grid.")
        }
        let groupingTime = Date().timeIntervalSince(started)
        print(String(format: "100,000 rows grouped into years and months in %.3f s", groupingTime))
        try require(groupingTime < 2, "Large catalog grouping exceeded two seconds.")

        let favorites = LibraryQuery(favoritesOnly: true)
        let urls = try db.urls(in: LibraryQuery(), at: IndexSet(0..<100_000))
        let startMarking = Date()
        try db.setFavorite(true, for: urls)
        try require(try db.allFavorites(urls) && db.count(in: favorites) == urls.count, "Bulk favorite selection")
        let tail = try db.page(in: favorites, offset: 99_998, limit: 8)
        try require(tail.map(\.url) == Array(urls.suffix(2)) && tail.allSatisfy(\.isFavorite), "Last page of favorites")
        try db.setFavorite(false, for: urls)
        try require(try db.count(in: favorites) == 0, "Clearing favorites left stale matches")
        print(String(format: "100,000 rows marked, checked, and unmarked in %.3f s", Date().timeIntervalSince(startMarking)))
        try largeAlbum(in: db, urls: urls)
    }

    @MainActor static func periodBoundaries(_ databaseURL: URL) async throws {
        let library = PhotoLibrary(databaseURL: databaseURL, watchChanges: false)
        let db = try LibraryDatabase(path: databaseURL.path)
        let root = UUID()
        let nested = UUID()
        for id in [root, nested] {
            try db.run("INSERT INTO folders(id,path,bookmark) VALUES(?,?,?)", [.text(id.uuidString), .text("/test"), .data(Data())])
        }
        var local = Calendar(identifier: .gregorian)
        local.timeZone = TimeZone(secondsFromGMT: 19_800)!
        let january = local.date(from: DateComponents(year: 2025, month: 1, day: 1))!
        let february = local.date(from: DateComponents(year: 2025, month: 2, day: 1))!
        func insert(_ name: String, _ date: Date, folder: UUID) throws {
            try db.run("INSERT INTO entries VALUES(?,?,?)", [
                .text(folder.uuidString), .text("/test/" + name), .number(date.timeIntervalSince1970)
            ])
        }
        try insert("December.jpg", january.addingTimeInterval(-0.25), folder: root)
        try insert("January.jpg", january, folder: root)
        try insert("January.jpg", january, folder: nested)
        try insert("B.jpg", february, folder: root)
        try insert("A.jpg", february, folder: root)
        let months = try await library.periods(in: nil, by: .month, calendar: local)
        let years = try await library.periods(in: nil, by: .year, calendar: local)
        try require(months.map(\.count) == [2, 1, 1], "Month boundaries or overlapping folders")
        try require(years.map(\.count) == [3, 1], "Year boundary at local midnight")
        try require(months[0].start == february && months[1].start == january && years[0].start == january,
                    "Wrong local date for a period")
        try require(years[0].cover == months[0].cover && months[0].cover.url.lastPathComponent == "A.jpg",
                    "The grid's first path must win ties.")
        let scoped = try await library.periods(in: nested, by: .month, calendar: local)
        try require(scoped == [months[1]], "Folder-specific periods")
        var utc = local
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let universal = try await library.periods(in: nil, by: .month, calendar: utc)
        try require(universal.map(\.count) == [2, 2], "Periods must use the requested time zone.")
        try db.run("DELETE FROM folders")
        let empty = try await library.periods(in: nil, by: .year)
        try require(empty.isEmpty, "An empty library must clear its periods.")
    }

    static func fixtureJPEG(at url: URL, taken: String? = nil, width: Int = 8) throws {
        let space = CGColorSpaceCreateDeviceGray()
        guard let context = CGContext(data: nil, width: width, height: 8, bitsPerComponent: 8,
                                      bytesPerRow: width, space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let image = context.makeImage(),
              let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CatalogError(message: "Couldn’t construct a JPEG for the archive test.")
        }
        let properties = taken.map { [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: $0]] as CFDictionary }
        CGImageDestinationAddImage(output, image, properties)
        try require(CGImageDestinationFinalize(output), "Couldn’t save the fixture JPEG.")
    }

    static func pathOnlyFavorites(_ base: URL) throws {
        // Simulate a volume with no stable file IDs using catalog rows whose
        // identity is NULL. A scanner would provide the destination row later.
        let db = try LibraryDatabase(path: base.appendingPathComponent("path-only.sqlite").path)
        let old = base.appendingPathComponent("Original.jpg")
        let new = base.appendingPathComponent("Renamed.jpg")
        try db.run("INSERT INTO folders(id,path,bookmark) VALUES('root',?,?)", [.text(base.path), .data(Data())])
        try db.run("INSERT INTO entries VALUES('root',?,100)", [.text(old.path)])
        try db.setFavorite(true, for: [old])
        let album = try db.createAlbum(named: "Archive", photos: [old])
        try db.recordMoves([old: new], roots: [], trashing: false)
        try db.run("INSERT INTO entries VALUES('root',?,100)", [.text(new.path)])
        try require(try db.favoriteStatus(at: new.path) == true, "Explicit rename lost a path-only mark")
        try require(try db.containsPhoto(new, in: album.id), "Explicit rename lost a path-only album membership")
        try db.run("UPDATE entries SET modified=200 WHERE path=?", [.text(new.path)])
        try require(try db.favoriteStatus(at: new.path) == false, "An unidentifiable replacement inherited a mark")
        try require(try !db.containsPhoto(new, in: album.id), "An unidentifiable replacement inherited an album membership")
    }

    @MainActor static func queryAndMoves(_ base: URL) async throws {
        let fm = FileManager.default
        let root = base.appendingPathComponent("Search", isDirectory: true)
        let nested = root.appendingPathComponent("Day", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        let two = root.appendingPathComponent("Photo 2.jpg")
        let ten = nested.appendingPathComponent("Photo 10.jpg")
        let accented = nested.appendingPathComponent("LÉAF_%10.jpg")
        try fixtureJPEG(at: ten, taken: "2019:12:31 23:59:59")
        try fixtureJPEG(at: two, taken: "2020:01:01 00:00:00")
        try Data([42]).write(to: accented)
        for (index, url) in [two,ten,accented].enumerated() {
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(100 + index))], ofItemAtPath: url.path)
        }
        let db = base.appendingPathComponent("query.sqlite")
        var library = PhotoLibrary(databaseURL: db, watchChanges: false)
        library.addFolders([root, nested])
        try await waitUntil({ !library.isIndexing }, "Query fixtures didn't finish indexing.")
        let parent = library.folders[0].id
        let child = library.folders[1].id
        try require(library.page(in: nil, offset: 0, limit: 3).map(\.url) == [two,ten,accented], "Date Taken fallback")
        let years = try await library.periods(in: nil, by: .year)
        try require(years.map { Calendar.current.component(.year, from: $0.start) } == [2020,2019,1970],
                    "Camera dates must use local calendar boundaries.")
        for folder in [nil, Optional(parent), Optional(child)] {
            for sort in LibrarySort.allCases {
                for ascending in [true, false] {
                    let query = LibraryQuery(folder: folder, sort: sort, ascending: ascending)
                    let page = library.page(in: query, offset: 0, limit: 3)
                    try require(page.count == (folder == child ? 2 : 3), "Sort scope")
                    for (index, photo) in page.enumerated() {
                        try require(library.index(of: photo.url, in: query) == index, "Sort reverse lookup")
                    }
                }
            }
        }
        let search = LibraryQuery(search: "pHoTo", sort: .filename, ascending: true)
        let result = try await library.selectedURLs(in: search, at: IndexSet(0..<2))
        try require(result == [two,ten], "Natural filename order")
        let locations = try await library.indexedURLs(of: [ten,accented], in: search)
        try require(locations.count == 1 && locations.first?.0 == 1 && locations.first?.1 == ten, "Filtered indexes")
        try require(library.count(in: LibraryQuery(folder: child, search: "photo")) == 1, "Subfolder search")
        try require(library.count(in: LibraryQuery(search: "leaf_%")) == 1, "Search normalization")
        try require(library.count(in: LibraryQuery(search: "%")) == 1, "Search punctuation must be literal")
        try require(library.count(in: LibraryQuery(search: "Day")) == 0, "Search filenames only")
        try require(library.page(in: LibraryQuery(sort: .fileSize, ascending: true), offset: 0, limit: 1).first?.url == accented,
                    "Smallest file should be first")
        try require(library.page(in: LibraryQuery(sort: .dateModified), offset: 0, limit: 1).first?.url == accented,
                    "Sort by modification date ignored")
        try require(library.writableAccessCovering(ten) != nil, "New folders should retain write access.")

        let favorites = LibraryQuery(favoritesOnly: true)
        try require(library.favoriteStatus(for: ten) == false && library.count(in: favorites) == 0, "New favorites")
        let outside = base.appendingPathComponent("Outside.jpg")
        try fixtureJPEG(at: outside)
        try require(library.favoriteStatus(for: outside) == nil, "An external photo should not be markable")
        var rejected = false
        do { try await library.setFavorite(true, for: [ten, outside]) }
        catch is CatalogError { rejected = true }
        try require(rejected, "A partially external selection should fail")
        try require(!library.isFavorite(ten), "A failed batch left a partial favorite")
        try await library.setFavorite(true, for: [ten])
        try require(try await !library.allFavorites([ten, two]), "A mixed selection must offer Add to Favorites")
        try await library.setFavorite(true, for: [ten, two, two])
        try require(try await library.allFavorites([ten, two]), "The entire selection should now be marked")
        try require(library.count(in: favorites) == 2, "Favorites duplicated an overlapping photo")
        try require(library.page(in: nil, offset: 0, limit: 3).map(\.isFavorite) == [true, true, false], "Grid hearts")
        let timeline = try await library.periods(in: nil, by: .year, favoritesOnly: true)
        try require(timeline.map(\.cover.url) == [two, ten] && timeline.allSatisfy { $0.cover.isFavorite && $0.count == 1 },
                    "Year covers must only show favorites")
        let scoped = LibraryQuery(folder: child, search: "PHOTO", sort: .filename, ascending: true, favoritesOnly: true)
        try require(library.urls(in: scoped, at: IndexSet(0..<2)) == [ten] && library.index(of: ten, in: scoped) == 0,
                    "Combined favorites, folder, and search filter")
        try await library.setFavorite(false, for: [two])
        try require(library.count(in: favorites) == 1 && !library.isFavorite(two), "Unmark invalidates the favorites cache")

        let recipe = PhotoEdit(exposure: 0.2)
        try library.saveEdit(recipe, for: ten)
        let renamed = nested.appendingPathComponent("Photo 3.jpg")
        try fm.moveItem(at: ten, to: renamed)
        try await library.recordMoves([ten: renamed])
        try require(library.isFavorite(renamed) && library.favoriteStatus(for: ten) == nil, "Rename lost favorite")
        try require(library.savedEdit(for: renamed) == recipe && library.savedEdit(for: ten) == PhotoEdit(), "Rename lost edits")
        try require(library.index(of: renamed, in: parent) != nil && library.index(of: renamed, in: child) != nil,
                    "Rename lost overlap membership")
        let trashed = base.appendingPathComponent("temporary-trash.jpg")
        try fm.moveItem(at: renamed, to: trashed)
        try await library.recordMoves([renamed: trashed], trashing: true)
        try require(library.count(in: favorites) == 0, "Trash left a visible favorite")
        try require(library.count(in: search) == 1 && library.count(in: child) == 1, "Trash didn't invalidate search and folder scope")
        try fm.moveItem(at: trashed, to: renamed)
        try await library.recordMoves([trashed: renamed])
        try require(library.isFavorite(renamed) && library.count(in: favorites) == 1, "Undo lost favorite")
        let recipes = try await library.savedEdits(for: [two,renamed,accented])
        try require(recipes == [renamed: recipe] && library.count(in: child) == 2, "Restoration lost the saved recipe")
        // After Finder empties Trash the same Trash path can be reused.
        let previous = root.appendingPathComponent("Previous.jpg")
        try fixtureJPEG(at: previous)
        try library.saveEdit(PhotoEdit(exposure: -0.5), for: previous)
        try fm.moveItem(at: previous, to: trashed)
        try await library.recordMoves([previous: trashed], trashing: true)
        try fm.removeItem(at: trashed)
        try fm.moveItem(at: renamed, to: trashed)
        try await library.recordMoves([renamed: trashed], trashing: true)
        try fm.moveItem(at: trashed, to: renamed)
        try await library.recordMoves([trashed: renamed])
        try require(library.savedEdit(for: renamed) == recipe, "An old Trash location eclipsed the current photo’s edits")
        let moved = root.appendingPathComponent("Moved.jpg")
        try fm.moveItem(at: renamed, to: moved)
        try fixtureJPEG(at: renamed)
        try require(library.savedEdit(for: renamed) == PhotoEdit(), "Path replacement inherited edits")
        library = PhotoLibrary(databaseURL: db, watchChanges: false)
        try await waitUntil({ !library.isIndexing }, "Rescan timed out.")
        try require(library.savedEdit(for: moved) == recipe && library.savedEdit(for: renamed) == PhotoEdit(),
                    "Finder move should retain edits across relaunch")
        try require(library.isFavorite(moved) && !library.isFavorite(renamed) && library.count(in: favorites) == 1,
                    "Favorites must follow the identified file, not its replacement")
        try require(library.writableAccessCovering(moved) != nil, "Write permission lost after relaunch")
        let linked = root.appendingPathComponent("Other.jpg")
        try fm.linkItem(at: moved, to: linked)
        library = PhotoLibrary(databaseURL: db, watchChanges: false)
        try await waitUntil({ !library.isIndexing }, "Hard links timed out.")
        try require(library.savedEdit(for: moved) == recipe && library.savedEdit(for: linked) == PhotoEdit(),
                    "Linked files incorrectly shared adjustments")
        try require(library.isFavorite(moved) && !library.isFavorite(linked), "A new hard link inherited favorite status")
        try await library.setFavorite(true, for: [linked])
        try await library.setFavorite(false, for: [moved])
        try require(library.isFavorite(linked) && !library.isFavorite(moved), "Hard links need independent favorite status")
        try await library.setFavorite(true, for: [renamed])
        library.removeFolder(parent)
        try require(library.favoriteStatus(for: linked) == nil && library.isFavorite(renamed) &&
                    library.count(in: favorites) == 1, "Removing a root should respect overlapping memberships")
    }

    @MainActor static func migration(_ base: URL) async throws {
        let fm = FileManager.default
        let root = base.appendingPathComponent("Legacy", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let photo = root.appendingPathComponent("Active.jpg")
        let recipe = PhotoEdit(exposure: 0.7)
        try fixtureJPEG(at: photo)
        let url = base.appendingPathComponent("legacy.sqlite")
        let id = UUID()
        let offline = UUID()
        let bookmark = try root.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess])
        do {
            let old = try LibraryDatabase(path: url.path, createSchema: false)
            try old.exec("""
                CREATE TABLE folders(id TEXT PRIMARY KEY, path TEXT NOT NULL, bookmark BLOB NOT NULL);
                CREATE TABLE entries(folder TEXT NOT NULL REFERENCES folders(id) ON DELETE CASCADE,
                    path TEXT NOT NULL, modified REAL NOT NULL, PRIMARY KEY(folder,path)) WITHOUT ROWID;
                CREATE TABLE photos(path TEXT PRIMARY KEY, modified REAL NOT NULL);
                CREATE TABLE edits(path TEXT PRIMARY KEY, recipe BLOB NOT NULL);
                """)
            try old.run("INSERT INTO folders VALUES(?,?,?)", [.text(id.uuidString), .text(root.path), .data(bookmark)])
            try old.run("INSERT INTO folders VALUES(?,?,?)", [.text(offline.uuidString), .text("/missing"), .data(Data([0]))])
            for (folder, path) in [(id, photo.path), (offline, "/missing/Offline.JPG")] {
                try old.run("INSERT INTO entries VALUES(?,?,1)", [.text(folder.uuidString), .text(path)])
                try old.run("INSERT INTO photos VALUES(?,1)", [.text(path)])
            }
            try old.run("INSERT INTO edits VALUES(?,?)", [.text(photo.path), .data(try JSONEncoder().encode(recipe))])
        }
        var library = PhotoLibrary(databaseURL: url, watchChanges: false)
        try require(library.count(in: nil) == 2, "Migration discarded the cached grid")
        try await waitUntil({ !library.isIndexing && library.count(in: LibraryQuery(search: "oFfLiNe")) == 1 },
                            "Disconnected files were missing from filename search after migration")
        try require(library.savedEdit(for: photo) == recipe, "Migration lost edits")
        try require(library.containsAuthorized(photo) && library.writableAccessCovering(photo) == nil,
                    "A read-only bookmark changed access during migration")
        try require((try? library.upgradeAccess(for: id, using: base)) == nil, "Upgrade accepted a different directory")
        try library.upgradeAccess(for: id, using: root)
        library = PhotoLibrary(databaseURL: url, watchChanges: false)
        try require(library.writableAccessCovering(photo) != nil, "Upgraded grant missing after relaunch")
        try await waitUntil({ !library.isIndexing }, "Upgrade rescan timed out.")
    }

    @MainActor static func archive(_ base: URL) async throws {
        let fm = FileManager.default
        let root = base.appendingPathComponent("Archive", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let master = base.appendingPathComponent("master.jpg")
        try fixtureJPEG(at: master)
        for n in 0..<100 {
            let sub = root.appendingPathComponent("Set-\(n)", isDirectory: true)
            try fm.createDirectory(at: sub, withIntermediateDirectories: true)
            let first = sub.appendingPathComponent("0.jpg")
            try fm.copyItem(at: master, to: first)
            for index in 1..<1000 {
                let path = sub.path + "/\(index).jpg"
                guard link(first.path, path) == 0 else {
                    throw CatalogError(message: "Couldn’t link archive fixture: " + String(cString: strerror(errno)))
                }
            }
        }

        let dbURL = base.appendingPathComponent("archive.sqlite")
        let start = ProcessInfo.processInfo.systemUptime
        var lib: PhotoLibrary? = PhotoLibrary(databaseURL: dbURL)
        lib!.addFolders([root])
        try await waitUntil({ !lib!.isIndexing }, "Full archive traversal timed out.", timeout: 240)
        try require(lib!.statusMessage == nil, lib!.statusMessage ?? "Archive scan failed.")
        try require(lib!.count(in: nil) == 100_000, "Archive scan did not find 100k entries.")
        let cold = ProcessInfo.processInfo.systemUptime - start
        lib = nil

        let reopen = ProcessInfo.processInfo.systemUptime
        lib = PhotoLibrary(databaseURL: dbURL)
        let page = lib!.page(in: nil, offset: 0, limit: 128)
        let warm = ProcessInfo.processInfo.systemUptime - reopen
        try require(page.count == 128 && lib!.count(in: nil) == 100_000, "Warm cache did not return its first page.")
        try require(lib!.isIndexing, "Background rescan finished before the warm page was sampled.")
        try await waitUntil({ !lib!.isIndexing }, "Warm archive traversal timed out.", timeout: 240)
        let warmScan = ProcessInfo.processInfo.systemUptime - reopen
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print(String(format: "100k on-disk JPEG paths: cold index %.3f s, warm reopen-to-first-page %.2f ms, warm reconcile %.3f s, process peak RSS %.1f MiB",
                     cold, warm * 1000, warmScan, Double(usage.ru_maxrss) / 1_048_576))
        lib = nil
    }

    static func diskImage(_ args: [String]) throws {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        command.arguments = args
        command.standardOutput = FileHandle.nullDevice
        try command.run()
        command.waitUntilExit()
        try require(command.terminationStatus == 0, "hdiutil " + (args.first ?? "") + " failed.")
    }

    @MainActor static func reconnectVolume(_ base: URL) async throws {
        let image = base.appendingPathComponent("Archive.dmg")
        let mount = base.appendingPathComponent("Mount", isDirectory: true)
        try diskImage(["create", "-size", "32m", "-fs", "HFS+", "-volname", "Focal-Test-Archive", image.path])
        func attach() throws { try diskImage(["attach", "-nobrowse", "-mountpoint", mount.path, image.path]) }
        try attach()
        var mounted = true
        defer { if mounted { try? diskImage(["detach", mount.path]) } }
        let folder = mount.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try fixtureJPEG(at: folder.appendingPathComponent("Photo.jpg"))
        let catalog = base.appendingPathComponent("volume.sqlite")
        let lib = PhotoLibrary(databaseURL: catalog)
        lib.addFolders([folder])
        try await waitUntil({ !lib.isIndexing && lib.count(in: nil) == 1 }, "Volume was not indexed.")
        let original = lib.folders.first!.id
        let item = lib.page(in: nil, offset: 0, limit: 1)[0]
        let photo = item.url
        let previews = base.appendingPathComponent("previews", isDirectory: true)
        let online = ImagePipeline(thumbnailDirectory: previews)
        _ = try await online.thumbnail(url: photo, modified: item.modified, edit: PhotoEdit(), pixels: 512)
        try await lib.setFavorite(true, for: [photo])
        let album = try await lib.createAlbum(named: "On disk", photos: [photo])
        try diskImage(["detach", mount.path])
        mounted = false
        try await waitUntil({ lib.folders.first?.isAvailable == false && lib.count(in: nil) == 1 }, "Disconnected volume lost its cached index or stayed available.")
        let db = try LibraryDatabase(path: catalog.path, createSchema: false)
        try db.exec("CREATE TABLE padding(data BLOB); INSERT INTO padding VALUES(zeroblob(33 * 1024 * 1024)); DROP TABLE padding;")
        let revision = lib.revision
        lib.startMaintenanceIfIdle()
        try await waitUntil({ lib.revision > revision }, "Offline library maintenance failed.")
        let offline = ImagePipeline(thumbnailDirectory: previews)
        await offline.maintainThumbnailCache()
        let tile = try await offline.thumbnail(url: photo, modified: item.modified, edit: PhotoEdit(), pixels: 192)
        try require(tile.width == tile.height && lib.count(in: original) == 1, "Disconnected preview or index lost")
        try require(lib.isFavorite(photo) && lib.count(in: LibraryQuery(favoritesOnly: true)) == 1, "A disconnected mark disappeared")
        try require(lib.count(in: LibraryQuery(album: album.id)) == 1, "Disconnected photo disappeared from its album")
        try attach()
        mounted = true
        try await waitUntil({ lib.folders.first?.isAvailable == true && lib.count(in: nil) == 1 }, "Volume failed to reconnect at its original mount path.")
        try require(lib.folders.first?.id == original, "Remount replaced the watched folder.")
        try require(lib.isFavorite(photo), "Reconnect lost a favorite")
        try require(lib.containsPhoto(photo, in: album.id), "Reconnect lost album membership")
        // Reuse the cached grid date to ensure a changed file invalidates the offline preview.
        try fixtureJPEG(at: photo, width: 16)
        let replacement = try await offline.thumbnail(url: photo, modified: item.modified, edit: PhotoEdit(), pixels: 192)
        try require(replacement.width == replacement.height * 2, "Reconnect reused a stale thumbnail")
        lib.removeFolder(original)
        print("Disk-image detach, offline compaction, preview reuse and same-path remount verified.")
    }

    @MainActor static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("Focal-LibraryChecks-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        if CommandLine.arguments.contains("--archive") {
            try await archive(base)
            try benchmarkStorage(base)
            return
        }
        if CommandLine.arguments.contains("--volume") {
            try await reconnectVolume(base)
            return
        }
        try checkCatalogMaintenance(base)
        try await checkLivePhotos(base)
        let root = base.appendingPathComponent("Photos", isDirectory: true)
        let sub = root.appendingPathComponent("Day", isDirectory: true)
        let hidden = root.appendingPathComponent(".hidden", isDirectory: true)
        let package = root.appendingPathComponent("Other.app", isDirectory: true)
        for folder in [sub, hidden, package] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let oldest = root.appendingPathComponent("1.jpg")
        let newest = sub.appendingPathComponent("2.PNG")
        for file in [oldest, newest, hidden.appendingPathComponent("hidden.jpg"), package.appendingPathComponent("skip.jpg"),
                     root.appendingPathComponent("notes.txt")] {
            try Data([1]).write(to: file)
        }
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: oldest.path)
        let dbURL = base.appendingPathComponent("test.sqlite")
        var library: PhotoLibrary? = PhotoLibrary(databaseURL: dbURL, watchChanges: false)
        library!.addFolders([root, sub, root])
        try await waitUntil({ !library!.isIndexing }, "Initial scan timed out.")
        try require(library!.statusMessage == nil, library!.statusMessage ?? "Initial scan")
        try require(library!.folders.count == 2, "Unique root and nested root.")
        let rootID = library!.folders[0].id
        let subID = library!.folders[1].id
        try require(library!.count(in: nil) == 2 && library!.count(in: subID) == 1, "Overlapping roots and skipped files")
        try require(library!.page(in: nil, offset: 0, limit: 2).first?.url.lastPathComponent == "2.PNG", "Date order")
        try require(library!.index(of: oldest, in: rootID) == 1, "Find index")
        try require(library!.containsAuthorized(newest) && !library!.containsAuthorized(base), "Authorization covers descendants only")
        var edit = PhotoEdit()
        edit.exposure = 0.5
        let alias = base.appendingPathComponent("Day-link", isDirectory: true)
        try fm.createSymbolicLink(at: alias, withDestinationURL: sub)
        let linked = alias.appendingPathComponent(newest.lastPathComponent)
        try library!.saveEdit(edit, for: linked)
        try require(library!.savedEdit(for: newest) == edit, "A linked path must identify the same photo.")
        library = nil
        library = PhotoLibrary(databaseURL: dbURL, watchChanges: false)
        try await waitUntil({ !library!.isIndexing }, "Restored library scan timed out.")
        try require(library!.folders.allSatisfy(\.isAvailable), library!.statusMessage ?? "Folders did not restore.")
        try require(library!.savedEdit(for: newest) == edit, "Edit did not persist.")
        try library!.saveEdit(PhotoEdit(), for: newest)
        try require(library!.savedEdit(for: newest) == PhotoEdit(), "Reset edit")
        library!.removeFolder(rootID)
        try require(library!.count(in: nil) == 1 && fm.fileExists(atPath: oldest.path), "Removing a folder touches only its membership.")
        let moved = base.appendingPathComponent("Moved", isDirectory: true)
        try fm.moveItem(at: sub, to: moved)
        library!.reconnect(subID, to: moved)
        try await waitUntil({ !library!.isIndexing }, "Reconnected scan timed out.")
        try require(library!.count(in: subID) == 1 && library!.index(of: moved.appendingPathComponent("2.PNG"), in: subID) == 0, "Reconnect")
        library = nil
        try fm.removeItem(at: moved)
        library = PhotoLibrary(databaseURL: dbURL, watchChanges: false)
        try require(library!.folders.count == 1 && !library!.folders[0].isAvailable, "Unavailable root must remain listed.")
        try require(library!.count(in: nil) == 1, "Disconnecting a root must keep its index.")
        library!.removeFolder(subID)
        try require(library!.count(in: nil) == 0 && library!.folders.isEmpty, "Last root removed.")
        try await migration(base)
        try pathOnlyFavorites(base)
        try await queryAndMoves(base)
        try await albums(base)
        try await periodBoundaries(base.appendingPathComponent("periods.sqlite"))
        try windowQueries(base.appendingPathComponent("window-queries.sqlite"))
        try largeCatalog(base.appendingPathComponent("large.sqlite"))
        if CommandLine.arguments.contains("--events") {
            let watched = PhotoLibrary(databaseURL: base.appendingPathComponent("watch.sqlite"))
            watched.addFolders([root])
            try await waitUntil({ !watched.isIndexing }, "Watched library timed out.")
            let extra = root.appendingPathComponent("watched.heic")
            try Data([1]).write(to: extra)
            try await waitUntil({ watched.count(in: nil) == 2 }, "Filesystem insertion wasn't observed.")
            try (extra as NSURL).setResourceValue(["Green", "Blue"], forKey: .tagNamesKey)
            let green = LibraryQuery(filters: .init(finderTag: "Green"))
            try await waitUntil({ watched.count(in: green) == 1 }, "Finder tags weren't indexed after an attribute-only change.")
            try (extra as NSURL).setResourceValue(["Blue"], forKey: .tagNamesKey)
            try await waitUntil({ watched.count(in: green) == 0 && watched.finderTags(for: extra) == ["Blue"] },
                                "Removing a Finder tag left stale results.")
            try fm.removeItem(at: extra)
            try await waitUntil({ watched.count(in: nil) == 1 }, "Filesystem deletion wasn't observed.")
            try require(watched.finderTags().isEmpty, "Deleting a file must remove its tags from the menu.")
            let nested = root.appendingPathComponent("Nested", isDirectory: true)
            try fm.createDirectory(at: nested, withIntermediateDirectories: true)
            let nestedPhoto = nested.appendingPathComponent("x.jpg")
            try Data([0]).write(to: nestedPhoto)
            try await waitUntil({ watched.count(in: nil) == 2 }, "New subdirectory wasn't indexed.")
            let packagePhoto = package.appendingPathComponent("new.jpg")
            try Data([0]).write(to: packagePhoto)
            try fm.removeItem(at: nested)
            try await waitUntil({ watched.count(in: nil) == 1 }, "Removed subdirectory or skipped package wasn't reconciled.")
            print("Recursive filesystem changes verified.")
        }
        print("Library checks passed.")
    }
}
