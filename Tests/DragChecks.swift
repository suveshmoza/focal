import AppKit
import UniformTypeIdentifiers

@MainActor
func checkPhotoDrag(_ base: URL) async throws {
    let fm = FileManager.default
    let folder = base.appendingPathComponent("Drag", isDirectory: true)
    let root = folder.appendingPathComponent("Library", isDirectory: true)
    let destination = folder.appendingPathComponent("Destination", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder) }
    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
    let suite = "Focal.Drag.\(UUID())"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let library = PhotoLibrary(databaseURL: folder.appendingPathComponent("Catalog.sqlite"), watchChanges: false)
    let model = Workspace(library: library, preferences: preferences)

    let context = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    let original = bitmap.representation(using: .png, properties: [:])!
    let jpeg = bitmap.representation(using: .jpeg, properties: [:])!
    let first = root.appendingPathComponent("First.png").resolvingSymlinksInPath()
    let second = root.appendingPathComponent("Second.jpg").resolvingSymlinksInPath()
    try original.write(to: first)
    try jpeg.write(to: second)

    func promise(_ url: URL) -> NSFilePromiseProvider {
        guard let provider = model.dragPhoto(url) as? NSFilePromiseProvider, provider.delegate != nil
        else { preconditionFailure("Expected a file promise with a retained delegate") }
        return provider
    }
    func filename(_ provider: NSFilePromiseProvider) -> String {
        provider.delegate!.filePromiseProvider(provider, fileNameForType: provider.fileType)
    }
    func receive(_ provider: NSFilePromiseProvider, at url: URL) async throws {
        let delegate = provider.delegate!
        let queue = delegate.operationQueue!(for: provider)
        precondition(queue !== OperationQueue.main)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            delegate.filePromiseProvider(provider, writePromiseTo: url) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }

    precondition(model.openExternal([second, first]))
    let viewer = promise(first)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    precondition(!viewer.writableTypes(for: board).contains(.fileURL), "A drag must not expose the original path")
    precondition(filename(viewer) == first.lastPathComponent)
    model.step(1)
    precondition(model.dragPhoto(first) == nil, "Stale previews cannot start a drag")
    model.beginEditing()
    precondition(model.dragPhoto(second) == nil)
    model.cancelEditing()
    model.backToLibrary()
    precondition(model.dragPhoto(first) == nil)
    library.addFolders([root])
    let deadline = ProcessInfo.processInfo.systemUptime + 10
    while library.isIndexing {
        precondition(ProcessInfo.processInfo.systemUptime < deadline)
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    try library.saveEdit(PhotoEdit(geometry: [.rotateRight]), for: first)
    model.selectedPhotos = PhotoSelection(urls: [first, second])
    let grid = model.selectedPhotos.urls.map(promise)
    precondition(grid.map(filename) == ["First – Edited.png", "Second.jpg"])
    precondition(grid.map(\.fileType) == [UTType.png.identifier, UTType.jpeg.identifier])
    precondition(board.writeObjects(grid))
    let receivers = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver]
    precondition(receivers?.count == grid.count)
    precondition(!board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]))
    model.changeLibraryView(.months)
    precondition(model.dragPhoto(first) == nil)
    try library.saveEdit(PhotoEdit(), for: first)
    library.removeFolder(library.folders[0].id)
    precondition((try? fm.contentsOfDirectory(atPath: destination.path)) == [], "An unreceived drag must be lazy")

    let unchanged = destination.appendingPathComponent(filename(viewer))
    try await receive(viewer, at: unchanged)
    precondition((try? Data(contentsOf: unchanged)) == original)
    for provider in grid {
        let url = destination.appendingPathComponent(filename(provider))
        try await receive(provider, at: url)
        let data = try Data(contentsOf: url)
        if provider === grid[0] {
            let image = NSBitmapImageRep(data: data)!
            precondition(image.pixelsWide == 32 && image.pixelsHigh == 64)
            precondition(abs(image.colorAt(x: 10, y: 10)!.alphaComponent - 0.5) < 0.01)
        } else {
            precondition(data == jpeg)
        }
        do {
            try await receive(provider, at: url)
            preconditionFailure("A drag replaced an existing file")
        } catch {}
        precondition((try? Data(contentsOf: url)) == data)
    }
    precondition((try? Data(contentsOf: first)) == original && (try? Data(contentsOf: second)) == jpeg)
    let stale = destination.appendingPathComponent("Stale.png")
    try fm.moveItem(at: first, to: root.appendingPathComponent("Moved.png"))
    try original.write(to: first)
    for provider in [viewer, grid[0]] {
        do {
            try await receive(provider, at: stale)
            preconditionFailure("A stale promise delivered a replacement photo")
        } catch is CatalogError {}
        precondition(!fm.fileExists(atPath: stale.path))
    }
    try fm.removeItem(at: first)
    try fm.createDirectory(at: first, withIntermediateDirectories: false)
    do {
        try await receive(viewer, at: stale)
        preconditionFailure("A stale promise copied a directory")
    } catch is CatalogError {}
    precondition(!fm.fileExists(atPath: stale.path))
    print("Photo drag promises, saved edits and source preservation passed.")
}
