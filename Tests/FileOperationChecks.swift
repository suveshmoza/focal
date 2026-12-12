import AppKit

@MainActor
func checkFileOperations(_ base: URL) async throws {
    let fm = FileManager.default
    let directory = base.appendingPathComponent("File operations", isDirectory: true)
    try fm.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: directory) }
    try await checkCatalogMoves(directory)
    let first = directory.appendingPathComponent("Photo 1.JPG")
    let original = Data([1, 2, 3, 4])
    let replacement = Data([5, 6, 7])
    try original.write(to: first, options: .withoutOverwriting)
    let photo = try PhotoFileSnapshot(first)
    let renamed = try photo.destination(named: "Summit")
    precondition(renamed.lastPathComponent == "Summit.JPG")
    for invalid in ["", "   ", ".", "..", "../photo", "X:Y", ".hidden", "bad\0name", String(repeating: "X", count: 260)] {
        precondition((try? photo.destination(named: invalid)) == nil)
    }
    try replacement.write(to: renamed)
    do {
        try photo.move(from: first, to: renamed)
        preconditionFailure("Rename replaced another file")
    } catch is CatalogError {}
    precondition((try? Data(contentsOf: renamed)) == replacement)
    try fm.removeItem(at: renamed)
    try photo.move(from: first, to: renamed)
    precondition(!fm.fileExists(atPath: first.path))
    precondition((try? Data(contentsOf: renamed)) == original)

    let symlink = directory.appendingPathComponent("Alias.jpg")
    try fm.createSymbolicLink(at: symlink, withDestinationURL: renamed)
    precondition((try? PhotoFileSnapshot(symlink)) == nil)
}

@MainActor
private func checkCatalogMoves(_ directory: URL) async throws {
    let parent = directory.appendingPathComponent("Library", isDirectory: true).resolvingSymlinksInPath()
    let nested = parent.appendingPathComponent("Nested", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP438DwHwAGgAJ/EEwb4QAAAABJRU5ErkJggg==")!
    let first = nested.appendingPathComponent("Before.png")
    let second = nested.appendingPathComponent("Second.png")
    try png.write(to: first)
    try png.write(to: second)
    let library = PhotoLibrary(databaseURL: directory.appendingPathComponent("moves.sqlite"), watchChanges: false)
    library.addFolders([parent, nested])
    let deadline = ProcessInfo.processInfo.systemUptime + 10
    while library.isIndexing {
        precondition(ProcessInfo.processInfo.systemUptime < deadline)
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    precondition(library.folders.count == 2 && library.count(in: nil) == 2)
    let grants = library.folders.compactMap { library.writableAccessCovering($0.url) }
    precondition(grants.count == 2)
    let model = Workspace(library: library)
    let edit = PhotoEdit(exposure: 0.75)
    try library.saveEdit(edit, for: first)
    model.openFromGrid(first)
    let file = try PhotoFileSnapshot(first)
    let renamed = try file.destination(named: "After")
    try file.move(from: first, to: renamed)
    try await library.recordMoves([first: renamed])
    model.didRenamePhoto(from: first, to: renamed, access: grants.first)
    precondition(model.photo == renamed && model.edit == edit && model.selection == renamed)
    precondition(library.savedEdit(for: first) == PhotoEdit())
    for folder in library.folders {
        precondition(library.index(of: first, in: folder.id) == nil)
        precondition(library.index(of: renamed, in: folder.id) != nil)
    }

    precondition((try? Data(contentsOf: renamed)) == png)
}
