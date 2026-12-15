import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
func checkFilters() async throws {
    let files = FileManager.default
    let name = "FocalFilters-\(UUID().uuidString)"
    let preferences = UserDefaults(suiteName: name)!
    let base = files.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
    let folder = base.appendingPathComponent("Library")
    let nested = folder.appendingPathComponent("Nested")
    try files.createDirectory(at: nested, withIntermediateDirectories: true)
    defer {
        preferences.removePersistentDomain(forName: name)
        try? files.removeItem(at: base)
    }
    func image(_ name: String, in directory: URL, orientation: Int = 1, square: Bool = false) -> URL {
        let url = directory.appendingPathComponent(name)
        let context = CGContext(data: nil, width: square ? 64 : 96, height: 64, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let type: UTType = square ? .png : .jpeg
        let output = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(output, context.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        precondition(CGImageDestinationFinalize(output))
        return url
    }

    let two = image("Trip 2.JPG", in: folder)
    let ten = image("Trip 10.jPeG", in: nested, orientation: 6)
    let twelve = image("Trip 12.JPE", in: nested)
    let square = image("Square.PNG", in: folder, square: true)
    let library = PhotoLibrary(databaseURL: base.appendingPathComponent("library.sqlite"), watchChanges: false)
    library.addFolders([folder, nested])
    let deadline = Date().addingTimeInterval(15)
    while library.isIndexing && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    precondition(!library.isIndexing && library.count(in: nil) == 4, library.statusMessage ?? "Missing photos")
    let root = library.folders.first { $0.url.path == folder.path }!.id
    let child = library.folders.first { $0.url.path == nested.path }!.id
    func matches(_ filters: LibraryFilters) -> [URL] {
        library.page(in: LibraryQuery(sort: .filename, ascending: true, filters: filters), offset: 0, limit: 64).map(\.url)
    }
    precondition(matches(.init(orientation: .portrait)) == [ten], "Honor EXIF orientation")
    precondition(matches(.init(format: .png, orientation: .square)) == [square])
    precondition(matches(.init(edits: .unedited, format: .jpeg)) == [two, ten, twelve])

    let rotation = PhotoEdit(geometry: [.rotateLeft])
    try library.saveEdit(rotation, for: two)
    try library.saveEdit(PhotoEdit(exposure: 0.5), for: ten)
    var crop = PhotoEdit()
    crop.crop(to: CGRect(x: 0, y: 0, width: 0.5, height: 1))
    try library.saveEdit(crop, for: twelve)
    precondition(matches(.init(edits: .edited, orientation: .portrait)) == [two, ten, twelve])
    try await library.setFavorite(true, for: [two, ten, square])
    let filters = LibraryFilters(favoritesOnly: true, edits: .edited, format: .jpeg, orientation: .portrait)
    var query = LibraryQuery(folder: root, search: "tRIP", sort: .filename, ascending: true, filters: filters)
    await library.prepare(query)
    precondition(library.count(in: query) == 2 && library.index(of: ten, in: query) == 1)
    precondition(library.page(in: query, offset: 1, limit: 1).map(\.url) == [ten])
    let selected = try await library.selectedURLs(in: query, at: IndexSet(0..<2))
    precondition(selected == [two, ten])
    query.folder = child
    precondition(library.count(in: query) == 1 && library.index(of: two, in: query) == nil)
    for unit: Calendar.Component in [.month, .year] {
        let periods = try await library.periods(in: child, by: unit, filters: filters)
        precondition(periods.count == 1 && periods[0].count == 1 && periods[0].cover.url == ten)
    }

    let model = Workspace(library: library, preferences: preferences)
    let controls = LibraryControls(model: model)
    let button = controls.filterItem(.init("Filter"))
    let menu = button.menu
    func pick(_ title: String) {
        controls.menuNeedsUpdate(menu)
        menu.update()
        let index = menu.indexOfItem(withTitle: title)
        precondition(index >= 0 && menu.items[index].isEnabled)
        menu.performActionForItem(at: index)
        controls.refresh()
        menu.update()
    }
    func waitForFilters() async throws {
        let deadline = Date().addingTimeInterval(5)
        while model.isPreparingFilters && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        precondition(!model.isPreparingFilters, "Filter preparation timed out")
        menu.update()
    }
    model.setSort(.filename, ascending: true)
    model.search("Trip", immediately: true)
    model.selection = twelve
    for option in ["Favorites", "Edited", "JPEG", "Portrait"] { pick(option) }
    precondition(model.filters.isEmpty && model.isPreparingFilters && !model.canPlaySlideshow)
    precondition(menu.item(withTitle: "Edited")?.state == .on && menu.item(withTitle: "Portrait")?.state == .on)
    try await waitForFilters()
    precondition(model.filters == filters && model.selection == nil && model.libraryCount == 2)
    precondition(menu.item(withTitle: "Edited")?.state == .on && button.toolTip?.contains(filters.summary) == true)
    model.openFromGrid(two)
    let strip = await model.filmstripPage(offset: 0, limit: 8)
    precondition(!controls.available && strip.map(\.url) == [two, ten])
    model.step(1)
    precondition(model.photo == ten)
    model.step(-1)
    try model.saveRotation(PhotoEdit(), for: two)
    precondition(model.photo == ten && model.libraryCount == 1, "Remove reverted photo from filtered browsing")
    model.backToLibrary()
    precondition(matches(.init(edits: .unedited, orientation: .landscape)) == [two])
    pick("Unedited")
    try await waitForFilters()
    precondition(model.libraryCount == 0 && menu.item(withTitle: "Edited")?.state == .off)
    pick("Unedited")
    try await waitForFilters()
    precondition(model.filters.edits == nil)
    model.chooseLibraryFolder(nil, favorites: true)
    controls.menuNeedsUpdate(menu)
    precondition(menu.item(withTitle: "Favorites")?.isHidden == true)
    pick("Clear Filters")
    try await waitForFilters()
    precondition(model.filters.isEmpty && model.favoritesOnly && model.searchText == "Trip")
    precondition(menu.item(withTitle: "Clear Filters")?.isEnabled == false)
    pick("JPEG")
    pick("JPEG")
    precondition(!model.isPreparingFilters && model.filters.isEmpty, "A second click cancels a pending toggle")
    pick("Portrait")
    model.chooseLibraryFolder(root)
    precondition(!model.isPreparingFilters)
    pick("Edited")
    model.search("Square", immediately: true)
    precondition(!model.isPreparingFilters)
    pick("JPEG")
    model.changeLibraryView(.months)
    precondition(!model.isPreparingFilters)
    pick("Portrait")
    model.changeLibraryView(.years)
    precondition(!model.isPreparingFilters)
    pick("PNG")
    try await waitForFilters()
    precondition(model.filters == LibraryFilters(format: .png) && model.libraryCount == 1)
    let moved = folder.appendingPathComponent("Moved.JPG")
    try files.moveItem(at: twelve, to: moved)
    try await library.recordMoves([twelve: moved])
    precondition(matches(.init(edits: .edited, orientation: .portrait)) == [moved, ten])
    try checkFilterMigration(in: base, photo: two, edit: rotation)
}

private func checkFilterMigration(in base: URL, photo: URL, edit: PhotoEdit) throws {
    let path = base.appendingPathComponent("version2.sqlite").path
    let file = CatalogFile(photo)!
    do {
        let old = try LibraryDatabase(path: path, createSchema: false)
        try old.exec("""
            CREATE TABLE photos(path TEXT PRIMARY KEY, modified REAL NOT NULL, identity TEXT, taken REAL,
                               bytes INTEGER NOT NULL DEFAULT 0, filename TEXT, nameOrder TEXT);
            CREATE TABLE edits(path TEXT PRIMARY KEY, recipe BLOB NOT NULL, identity TEXT, movable INTEGER NOT NULL DEFAULT 0);
            PRAGMA user_version=2;
            """)
        try old.run("INSERT INTO photos(path,modified,identity,bytes,filename) VALUES(?,?,?,?,?)",
                    [.text(file.path), .number(file.modified), file.identity.map(CatalogValue.text) ?? .null,
                     .integer(file.bytes), .text(photo.lastPathComponent.lowercased())])
        try old.run("INSERT INTO edits(path,recipe) VALUES(?,?)", [.text(file.path), .data(try JSONEncoder().encode(edit))])
    }
    let db = try LibraryDatabase(path: path)
    let existing = try db.count(in: LibraryQuery(filters: .init(edits: .edited, format: .jpeg)))
    precondition(existing == 1, "Keep cached results available before dimension backfill")
    let indexer = try CatalogIndexer(db)
    let metadata = try indexer.metadata(for: file)!
    try indexer.write(metadata, for: file)
    let count = try db.count(in: LibraryQuery(filters: .init(orientation: .portrait)))
    let unchanged = try indexer.metadata(for: file)
    precondition(count == 1 && unchanged == nil, "Backfill once using the saved rotation")
    try db.exec("UPDATE edits SET identity='different-file'")
    let replacements = try db.count(in: LibraryQuery(filters: .init(edits: .unedited)))
    precondition(replacements == 1, "A reused path must not inherit the previous edit status")
    for format in LibraryFilters.Format.allCases {
        for ext in format.extensions {
            try db.run("INSERT INTO photos(path,modified) VALUES(?,0)", [.text("/Other.\(ext.uppercased())")])
        }
        let matches = try db.count(in: LibraryQuery(filters: .init(format: format)))
        precondition(matches == format.extensions.count + (format == .jpeg ? 1 : 0))
    }

    try db.exec("""
        DELETE FROM photos;
        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<100000)
        INSERT INTO photos(path,modified,filename,orientation,identity)
        SELECT '/'||i,i,i||CASE WHEN i%2=0 THEN '.jpg' ELSE '.png' END,
               CASE WHEN i%4=0 THEN 'Portrait' ELSE 'Landscape' END,i FROM n;
        INSERT INTO favorites(path,identity,movable) SELECT path,identity,1 FROM photos WHERE modified%10=0;
        INSERT INTO edits(path,identity,recipe) SELECT path,identity,x'00' FROM photos WHERE modified%100=0;
        """)
    let query = LibraryQuery(filters: .init(favoritesOnly: true, edits: .unedited, format: .jpeg, orientation: .portrait))
    let total = try db.count(in: query)
    let last = try db.page(in: query, offset: total - 1, limit: 8)
    precondition(total == 4000 && last.map(\.url.path) == ["/20"])
}
