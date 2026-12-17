import AppKit
import ImageIO

// Generated from the same four-color 96 × 64 tile. The OS can read both
// formats on Macs where Image I/O doesn't provide corresponding encoders.
private let jpegXL = Data(base64Encoded: "/woPQSQIAAEAzABLKDZWH6wHdxIKCkYAXlAj7sagvUAQAIAkJgBeqPCMa7RwOcwCA03fBZH54/rS6T0MzAM=")!
private let avif = Data(base64Encoded: """
    AAAAIGZ0eXBhdmlmAAAAAGF2aWZtaWYxbWlhZk1BMUIAAADrbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAcGljdAAAAAAAAAAA
    AAAAAAAAAAAOcGl0bQAAAAAAAQAAAB5pbG9jAAAAAEQAAAEAAQAAAAEAAAETAAAAdgAAAChpaW5mAAAAAAABAAAAGmluZmUC
    AAAAAAEAAGF2MDFDb2xvcgAAAABqaXBycAAAAEtpcGNvAAAAFGlzcGUAAAAAAAAAYAAAAEAAAAAQcGl4aQAAAAADCAgIAAAA
    DGF2MUOBAAwAAAAAE2NvbHJuY2x4AAEADQAGgAAAABdpcG1hAAAAAAAAAAEAAQQBAoMEAAAAfm1kYXQSAAoJGBlv/tEBDQaE
    MmcSY8PDMoEEEE8oAAAEwhFozbu71GhlWEZdcbnwp/9LbDeLRhoQSpZQneDFBmP7IfHzoP4R9FskPe4+yqHSbULI5wuQjtZN
    2xp4Yen/qv+SZ+IJZWNXmd8svlfo/B4tS3dgCKRAG7fD
    """, options: .ignoreUnknownCharacters)!

private func sampleInput(_ ext: String) -> Data {
    let identifier: String
    switch ext {
    case "avif": return avif
    case "jxl": return jpegXL
    case "gif": identifier = "com.compuserve.gif"
    case "bmp", "dib": identifier = "com.microsoft.bmp"
    case "hif": identifier = "public.heic"
    default: identifier = "public.jpeg-2000"
    }
    let context = CGContext(data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(red: 0.1, green: 0.8, blue: 0.4, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 96, height: 64))
    let buffer = NSMutableData()
    let output = CGImageDestinationCreateWithData(buffer, identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(output, context.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(output))
    let data = buffer as Data
    if ext == "dib" { return data.dropFirst(14) }
    if ext == "j2c" || ext == "j2k" {
        // Exercise bare codestreams in addition to JP2 containers.
        let marker = data.range(of: Data("jp2c".utf8))!
        return data[marker.upperBound...]
    }
    return data
}

@MainActor
func checkInputFormats(in base: URL) async throws {
    let declared = LibraryFilters.Format.allCases.flatMap(\.types)
    let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Config/Info.plist")
    let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as! [String: Any]
    let documents = info["CFBundleDocumentTypes"] as! [[String: Any]]
    let finder = documents.flatMap { $0["LSItemContentTypes"] as! [String] }
    precondition(Set(finder) == Set(declared.map(\.identifier)), "Finder declarations out of sync")
    let active = Set(finder.filter(SupportedPhotoFiles.canRead))
    precondition(active == Set(SupportedPhotoFiles.contentTypes.map(\.identifier)), "Open panel out of sync")
    precondition(!SupportedPhotoFiles.canRead("app.focal.unknown-image"))

    let directory = base.appendingPathComponent("Formats", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let catalog = base.appendingPathComponent("Formats.sqlite")
    func waitForIndex(_ library: PhotoLibrary) async throws {
        let end = Date().addingTimeInterval(10)
        while library.isIndexing && Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        precondition(!library.isIndexing)
    }
    do {
        let original = PhotoLibrary(databaseURL: catalog, watchChanges: false)
        original.addFolders([directory])
        try await waitForIndex(original)
    }
    let pipeline = ImagePipeline()
    let extensions = ["avif", "jxl", "jp2", "jpf", "jpx", "j2k", "j2c", "gif", "bmp", "dib", "hif"]
    var files = [URL]()
    for (index, ext) in extensions.enumerated() {
        let url = directory.appendingPathComponent("Frame \(index).\(ext.uppercased())")
        let identifier = declared.first { $0.extensions.contains(ext) }!.identifier
        precondition(SupportedPhotoFiles.contains(url) == active.contains(identifier))
        guard active.contains(identifier) else { continue }
        let sample = sampleInput(ext)
        try sample.write(to: url)
        files.append(url)
        let source = try ImageFile(url)
        precondition(source.uprightSize == CGSize(width: 96, height: 64))
        let thumbnail = try await pipeline.thumbnail(url: url, modified: .distantPast, edit: PhotoEdit(), pixels: 48)
        precondition(thumbnail.width == 48 && thumbnail.height == 32, "Incorrect thumbnail for \(ext)")
        let rotation = PhotoEdit(geometry: [.rotateRight])
        let preview = try await pipeline.preview(url: url, edit: rotation, pixels: 96)
        precondition(preview.width == 64 && preview.height == 96)
        let copy = base.appendingPathComponent("Edited-\(ext).png")
        try await pipeline.export(url: url, edit: rotation, to: copy)
        let edited = try ImageFile(copy)
        let unchanged = try Data(contentsOf: url)
        precondition(edited.uprightSize == CGSize(width: 64, height: 96) && unchanged == sample)
    }
    let invalid = directory.appendingPathComponent("Unknown.txt")
    try Data().write(to: invalid)
    let library = PhotoLibrary(databaseURL: catalog, watchChanges: false)
    try await waitForIndex(library)
    let rows = library.page(in: LibraryQuery(sort: .filename, ascending: true), offset: 0, limit: 20)
    precondition(rows.map(\.url) == files, "Restored folders should discover all newly supported formats")
    let suite = "FocalFormatTests-\(UUID())"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let model = Workspace(library: library, preferences: preferences)
    precondition(model.handleDrop(files.reversed()) && model.total == files.count && model.photo == files[0])
    model.backToLibrary()
    precondition(model.openExternal([files[0]]))
    let end = Date().addingTimeInterval(5)
    while model.total != files.count && Date() < end { try await Task.sleep(for: .milliseconds(10)) }
    precondition(model.total == files.count)
    for url in files.dropFirst() {
        model.step(1)
        // FileManager may enumerate a temporary directory through its /private alias.
        precondition(model.photo?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path)
    }
    model.backToLibrary()

    let bitmap = Data(sampleInput("dib"))
    var invalidPalette = bitmap
    invalidPalette.replaceSubrange(32..<36, with: [255, 255, 255, 255])
    var invalidSize = bitmap
    invalidSize.replaceSubrange(4..<8, with: [255, 255, 255, 127])
    let corrupt = base.appendingPathComponent("Bad.dib")
    for data in [invalidPalette, invalidSize, Data(bitmap.prefix(12)), Data(bitmap.dropLast()), Data()] {
        try data.write(to: corrupt)
        precondition((try? ImageFile(corrupt)) == nil)
    }
    try checkAnimationMigration(in: base)
    print("Finder registration, \(files.count) input extensions, rescan, navigation and still exports passed.")
}

private func checkAnimationMigration(in base: URL) throws {
    let database = base.appendingPathComponent("AnimationMigration.sqlite")
    let webp = base.appendingPathComponent("Loop.WebP")
    let still = base.appendingPathComponent("Static.bmp")
    try AnimationFixture.webp().write(to: webp)
    try sampleInput("bmp").write(to: still)
    let files = [webp, still].map { CatalogFile($0)! }
    do {
        let old = try LibraryDatabase(path: database.path, createSchema: false)
        try old.exec("""
            CREATE TABLE photos(path TEXT PRIMARY KEY, modified REAL NOT NULL, identity TEXT, taken REAL,
                               bytes INTEGER NOT NULL DEFAULT 0, filename TEXT, nameOrder TEXT,
                               pixelWidth INTEGER, pixelHeight INTEGER, orientation TEXT,
                               camera TEXT, lens TEXT, iso INTEGER);
            CREATE TABLE edits(path TEXT PRIMARY KEY, recipe BLOB NOT NULL, identity TEXT, movable INTEGER NOT NULL DEFAULT 0);
            PRAGMA user_version=4;
            """)
        for file in files {
            try old.run("INSERT INTO photos(path,modified,identity,bytes,camera) VALUES(?,?,?,?,'')",
                        [.text(file.path), .number(file.modified), file.identity.map(CatalogValue.text) ?? .null,
                         .integer(file.bytes)])
        }
    }
    let db = try LibraryDatabase(path: database.path)
    let indexer = try CatalogIndexer(db)
    let cached = try db.count(in: LibraryQuery())
    precondition(cached == 2)
    guard case .tagsOnly? = try indexer.metadata(for: files[1]) else {
        preconditionFailure("An upgrade must not reopen unrelated images to backfill Finder tags")
    }
    guard let metadata = try indexer.metadata(for: files[0]) else { preconditionFailure("Missing WebP backfill") }
    try indexer.write(metadata, for: files[0])
    let complete = try indexer.metadata(for: files[0])
    let page = try db.page(in: LibraryQuery(), offset: 0, limit: 2)
    precondition(complete == nil && page.filter(\.isAnimated).map(\.url) == [webp])
}
