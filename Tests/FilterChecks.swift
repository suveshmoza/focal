import AppKit
import ImageIO
import UniformTypeIdentifiers
import SwiftUI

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
    func image(_ name: String, in directory: URL, orientation: Int = 1, square: Bool = false, iso: Int? = nil) -> URL {
        let url = directory.appendingPathComponent(name)
        let context = CGContext(data: nil, width: square ? 64 : 96, height: 64, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let type: UTType = square ? .png : .jpeg
        let output = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
        var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
        if let iso {
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFMake: "Canon",
                                                         kCGImagePropertyTIFFModel: "EOS R5"]
            properties[kCGImagePropertyExifDictionary] = [
                kCGImagePropertyExifDateTimeOriginal: iso == 100 ? "2023:12:31 23:59:59" : "2024:01:01 00:00:00",
                kCGImagePropertyExifLensModel: "RF 50mm", kCGImagePropertyExifISOSpeedRatings: [iso]
            ] as [CFString: Any]
        }
        CGImageDestinationAddImage(output, context.makeImage()!, properties as CFDictionary)
        precondition(CGImageDestinationFinalize(output))
        return url
    }

    let two = image("Trip 2.JPG", in: folder, iso: 100)
    let ten = image("Trip 10.jPeG", in: nested, orientation: 6, iso: 800)
    let twelve = image("Trip 12.JPE", in: nested)
    let square = image("Square.PNG", in: folder, square: true)
    let specialTag = "Café's 100%_"
    try (two as NSURL).setResourceValue(["Blue", specialTag], forKey: .tagNamesKey)
    try (ten as NSURL).setResourceValue(["Blue"], forKey: .tagNamesKey)
    try (twelve as NSURL).setResourceValue(["Red"], forKey: .tagNamesKey)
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
    precondition(matches(.init(finderTag: "Blue")) == [two, ten], "Overlapping roots must not duplicate a tagged photo")
    precondition(matches(.init(finderTag: specialTag.decomposedStringWithCanonicalMapping)) == [two])
    precondition(matches(.init(finderTag: "%_")).isEmpty, "Filter by an exact tag, including punctuation")
    precondition(library.finderTags(for: square) == [] && library.finderTags(for: base) == nil)
    let blue = LibraryFilters(finderTag: "Blue")
    let taggedMonth = try await library.periods(in: child, by: .month, filters: blue)
    precondition(taggedMonth.count == 1 && taggedMonth.first?.cover.url == ten)

    let rotation = PhotoEdit(geometry: [.rotateLeft])
    try library.saveEdit(rotation, for: two)
    try library.saveEdit(PhotoEdit(exposure: 0.5), for: ten)
    var crop = PhotoEdit()
    crop.crop(to: CGRect(x: 0, y: 0, width: 0.5, height: 1))
    try library.saveEdit(crop, for: twelve)
    precondition(matches(.init(edits: .edited, orientation: .portrait)) == [two, ten, twelve])
    try await library.setFavorite(true, for: [two, ten, square])
    let calendar = Calendar(identifier: .gregorian)
    let last = calendar.date(from: DateComponents(year: 2023, month: 12, day: 31))!
    let first = calendar.date(from: DateComponents(year: 2024, month: 1, day: 1))!
    func results(_ metadata: MetadataSearch) -> [URL] {
        matches(LibraryFilters(metadata: metadata))
    }
    precondition(results(.init(camera: "cANON eoS", lens: "50MM")) == [two, ten])
    precondition(results(.init(camera: "%")) == [] && results(.init(lens: "_")) == [])
    precondition(results(.init(iso: 800)) == [ten] && results(.init(iso: 400, isoComparison: .atMost)) == [two])
    precondition(results(.init(width: 64, height: 96)) == [ten], "Original size must use EXIF orientation")
    precondition(results(.init(width: 96, sizeComparison: .atLeast)) == [two, twelve], "Ignore saved crops and rotations")
    precondition(results(.init(height: 64, sizeComparison: .atMost)) == [square, two, twelve])
    precondition(results(.init(from: last, through: last)) == [two], "Include the last second of a local day")
    precondition(results(.init(from: first)) == [ten], "Capture search must exclude filesystem fallback dates")
    precondition(results(.init(through: first)) == [two, ten])
    let metadata = MetadataSearch(camera: "R5", lens: "RF", iso: 800, isoComparison: .atLeast,
                                  width: 64, height: 96, from: last, through: first)
    var draft = MetadataSearchDraft(metadata)
    precondition(draft.criteria == metadata && draft.dates == .between)
    draft.start = first
    draft.end = last
    precondition(draft.criteria == nil && draft.error != nil)
    draft.dates = .on
    draft.width = "0"
    precondition(draft.criteria == nil)
    draft.width = ""
    draft.iso = "-200"
    precondition(draft.criteria == nil)
    draft.iso = "  400 "
    draft.lens = "  "
    precondition(draft.criteria?.iso == 400 && draft.criteria?.lens == "" && draft.criteria?.through == first)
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
    let search = controls.searchItem(.init("search"))
    precondition(search.searchField.searchMenuTemplate?.item(withTitle: "Search by Metadata…") != nil)
    let button = controls.filterItem(.init("Filter"))
    let menu = button.menu
    let formats = menu.item(withTitle: "File Format")!.submenu!
    precondition(formats.items.map(\.title) == SupportedPhotoFiles.formats.map(\.rawValue))
    func pick(_ title: String) {
        controls.menuNeedsUpdate(menu)
        menu.update()
        let source = formats.item(withTitle: title) == nil ? menu : formats
        source.update()
        let index = source.indexOfItem(withTitle: title)
        precondition(index >= 0 && source.items[index].isEnabled)
        source.performActionForItem(at: index)
        controls.refresh()
        menu.update()
        formats.update()
    }
    func waitForFilters() async throws {
        let deadline = Date().addingTimeInterval(5)
        while model.isPreparingFilters && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        precondition(!model.isPreparingFilters, "Filter preparation timed out")
        menu.update()
    }
    model.setSort(.filename, ascending: true)
    model.search("Trip", immediately: true)
    controls.menuNeedsUpdate(menu)
    let tags = menu.item(withTitle: "Finder Tag")!.submenu!
    precondition(menu.item(withTitle: "Finder Tag")?.isEnabled == true)
    precondition(tags.items.map(\.title) == ["Blue", specialTag, "Red"])
    tags.performActionForItem(at: tags.indexOfItem(withTitle: "Blue"))
    try await waitForFilters()
    controls.menuNeedsUpdate(menu)
    precondition(tags.item(withTitle: "Blue")?.state == .on && menu.item(withTitle: "Finder Tag")?.state == .on)
    precondition(model.filters == blue && model.libraryCount == 2 && model.librarySubtitle.contains("Blue"))
    pick("Portrait")
    try await waitForFilters()
    precondition(model.libraryCount == 2 && model.filters.finderTag == "Blue")
    tags.performActionForItem(at: tags.indexOfItem(withTitle: "Blue"))
    try await waitForFilters()
    precondition(model.filters == .init(orientation: .portrait) && model.libraryCount == 3)
    pick("Clear Filters")
    try await waitForFilters()
    model.selection = twelve
    for option in ["Favorites", "Edited", "JPEG", "Portrait"] { pick(option) }
    precondition(formats.item(withTitle: "JPEG")?.state == .on)
    precondition(model.filters.isEmpty && model.isPreparingFilters && !model.canPlaySlideshow)
    precondition(menu.item(withTitle: "Edited")?.state == .on && menu.item(withTitle: "Portrait")?.state == .on)
    try await waitForFilters()
    precondition(model.filters == filters && model.selection == nil && model.libraryCount == 2)
    precondition(menu.item(withTitle: "Edited")?.state == .on && button.toolTip?.contains(filters.summary) == true)
    pick("Search by Metadata…")
    precondition(model.showingMetadataSearch)
    model.showingMetadataSearch = false
    var combined = filters
    combined.metadata = metadata
    model.setFilters(combined)
    let sheet = NSHostingView(rootView: MetadataSearchSheet(model: model))
    precondition(sheet.fittingSize.width <= 660 && sheet.fittingSize.height < 430)
    controls.refresh()
    precondition(model.librarySubtitle.contains("ISO") && button.toolTip?.contains("R5") == true)
    let count = await library.prepare(model.query)
    precondition(count == 1 && model.libraryCount == 1 && library.index(of: ten, in: model.query) == 0)
    precondition(library.urls(in: model.query, at: IndexSet(0...0)) == [ten])
    let months = try await library.periods(in: child, by: .month, filters: combined)
    precondition(months.count == 1 && months.first?.cover.url == ten)
    model.openFromGrid(ten)
    precondition(model.total == 1 && !model.canNext)
    model.backToLibrary()
    pick("Clear Metadata Search")
    try await waitForFilters()
    precondition(model.filters == filters && model.searchText == "Trip" && model.libraryCount == 2)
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
    precondition(formats.item(withTitle: "PNG")?.state == .on && formats.item(withTitle: "JPEG")?.state == .off)
    precondition(model.filters == LibraryFilters(format: .png) && model.libraryCount == 1)
    let moved = folder.appendingPathComponent("Moved.JPG")
    try files.moveItem(at: twelve, to: moved)
    try await library.recordMoves([twelve: moved])
    precondition(matches(.init(edits: .edited, orientation: .portrait)) == [moved, ten])
    precondition(matches(.init(finderTag: "Red")) == [moved], "A renamed photo keeps its Finder tags")
    model.setFilters(.init(finderTag: specialTag))
    library.removeFolder(root)
    controls.menuNeedsUpdate(menu)
    precondition(library.finderTags() == ["Blue"] && tags.item(withTitle: specialTag)?.state == .on,
                 "A removed tag must still be easy to clear")
    tags.performActionForItem(at: tags.indexOfItem(withTitle: specialTag))
    try await waitForFilters()
    controls.menuNeedsUpdate(menu)
    precondition(model.filters.isEmpty && tags.items.map(\.title) == ["Blue"])
    try checkFilterMigration(in: base, photo: two, edit: rotation)
    try checkMetadataMigration(in: base, photo: ten)
    try await checkInputFormats(in: base)
    print("Finder tags, metadata search, original dimensions, capture dates, combined filters and migration passed.")
}

private func checkMetadataMigration(in base: URL, photo: URL) throws {
    let path = base.appendingPathComponent("version3.sqlite").path
    let file = CatalogFile(photo)!
    do {
        let old = try LibraryDatabase(path: path, createSchema: false)
        try old.exec("""
            CREATE TABLE photos(path TEXT PRIMARY KEY, modified REAL NOT NULL, identity TEXT, taken REAL,
                               bytes INTEGER NOT NULL DEFAULT 0, filename TEXT, nameOrder TEXT,
                               pixelWidth INTEGER, pixelHeight INTEGER, orientation TEXT);
            CREATE TABLE edits(path TEXT PRIMARY KEY, recipe BLOB NOT NULL, identity TEXT, movable INTEGER NOT NULL DEFAULT 0);
            PRAGMA user_version=3;
            """)
        try old.run("INSERT INTO photos(path,modified,identity,bytes,filename,pixelWidth,pixelHeight) VALUES(?,?,?,?,?,64,96)",
                    [.text(file.path), .number(file.modified), file.identity.map(CatalogValue.text) ?? .null,
                     .integer(file.bytes), .text(photo.lastPathComponent.lowercased())])
    }
    let query = LibraryQuery(search: "trip", filters: .init(metadata: .init(camera: "canon", iso: 800)))
    do {
        let db = try LibraryDatabase(path: path)
        let cached = try db.count(in: LibraryQuery(filters: .init(metadata: .init(width: 64))))
        precondition(cached == 1, "Cached original dimensions are available before metadata backfill")
        let indexer = try CatalogIndexer(db)
        let capture = try indexer.metadata(for: file)!
        try indexer.write(capture, for: file)
        let unchanged = try indexer.metadata(for: file)
        precondition(unchanged == nil, "An unchanged source must not be read again")
    }
    let reopened = try LibraryDatabase(path: path)
    let matches = try reopened.page(in: query, offset: 0, limit: 1)
    precondition(matches.map(\.url) == [photo], "Reopening must search the index without rescanning")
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
        INSERT INTO photos(path,modified,filename,orientation,identity,camera,iso)
        SELECT '/'||i,i,i||CASE WHEN i%2=0 THEN '.jpg' ELSE '.png' END,
               CASE WHEN i%4=0 THEN 'Portrait' ELSE 'Landscape' END,i,'canon eos',i FROM n;
        INSERT INTO favorites(path,identity,movable) SELECT path,identity,1 FROM photos WHERE modified%10=0;
        INSERT INTO edits(path,identity,recipe) SELECT path,identity,x'00' FROM photos WHERE modified%100=0;
        """)
    let query = LibraryQuery(filters: .init(favoritesOnly: true, edits: .unedited, format: .jpeg, orientation: .portrait))
    let total = try db.count(in: query)
    let last = try db.page(in: query, offset: total - 1, limit: 8)
    precondition(total == 4000 && last.map(\.url.path) == ["/20"])
    var refined = query
    refined.filters.metadata = MetadataSearch(camera: "EOS", iso: 50_000, isoComparison: .atLeast)
    let highISO = try db.count(in: refined)
    let lastMatch = try db.index(of: "/50020", in: refined)
    precondition(highISO == 2000 && lastMatch == 1999)
}
