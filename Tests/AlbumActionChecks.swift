import AppKit
import UniformTypeIdentifiers

@MainActor
func checkAlbumActions(_ base: URL, png: Data) async throws {
    let fm = FileManager.default
    let root = base.resolvingSymlinksInPath().appendingPathComponent("Album actions", isDirectory: true)
    let primary = root.appendingPathComponent("Camera", isDirectory: true)
    let secondary = root.appendingPathComponent("Phone", isDirectory: true)
    try fm.createDirectory(at: primary, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: secondary, withIntermediateDirectories: true)
    let first = primary.appendingPathComponent("1.DNG")
    let second = secondary.appendingPathComponent("2.png")
    let third = primary.appendingPathComponent("3.png")
    let outside = root.appendingPathComponent("External.dng")
    let original = bayerDNG()
    try original.write(to: first)
    try original.write(to: outside)
    try png.write(to: second)
    try png.write(to: third)

    let suite = "Focal.AlbumActions.\(UUID())"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let library = PhotoLibrary(databaseURL: root.appendingPathComponent("Albums.sqlite"), watchChanges: false)
    let model = Workspace(library: library, preferences: preferences)
    let actions = model.albumActions
    var opened: PhotoSelection?
    model.openInNewWindow = { request in
        if case .photos(let selection) = request { opened = selection }
    }
    func settle() async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        while library.isIndexing || actions.isUpdating || model.fileOperations.isBusy || (model.total == 1 && model.photo == first && !model.browsingGrid) {
            precondition(ProcessInfo.processInfo.systemUptime < deadline, "Album action did not finish")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    func destinations(_ menu: NSMenu) -> NSMenu {
        let submenu = menu.item(withTitle: "Add to Album")!.submenu!
        actions.menuNeedsUpdate(submenu)
        return submenu
    }
    let file = NSMenu(title: "File")
    actions.addCommands(to: file)
    func update() {
        actions.updateAvailability(in: file)
        file.update()
    }

    precondition(SupportedPhotoFiles.contentTypes.contains(.rawImage))
    precondition(model.handleDrop([outside]) && model.needsFolderAccess)
    precondition(model.photoActions.contextMenu(for: outside)?.item(withTitle: "Add to Album") == nil)
    model.backToLibrary()
    library.addFolders([primary, secondary])
    try await settle()
    precondition(model.libraryCount == 3 && model.openExternal([first]))
    try await settle()
    precondition(model.total == 2 && model.photo == first)
    model.step(1)
    precondition(model.photo == third && model.photoActions.contextMenu(for: third)?.item(withTitle: "Add to Album") != nil,
                 "Sibling navigation must retain album actions on catalog paths")
    model.backToLibrary()
    model.setSort(.filename)
    let controls = LibraryControls(model: model)
    precondition(controls.filterMenu().item(withTitle: "File Format")?.submenu?.item(withTitle: "RAW") != nil)
    model.setFilters(.init(format: .raw, orientation: .portrait, metadata: .init(camera: "Test Camera", width: 384)))
    precondition(model.libraryCount == 1 && library.page(in: model.query, offset: 0, limit: 1).first?.url == first)
    model.setFilters(LibraryFilters())
    model.selectedPhotos = .resolving
    actions.newAlbum()
    update()
    precondition(model.albumRequest == nil && file.item(withTitle: "New Album…")?.isEnabled == false,
                 "Don't create an empty album before a large selection resolves")
    model.selectedPhotos = PhotoSelection(urls: [first, second])
    let groupMenu = model.photoActions.contextMenu(for: first)!
    model.selection = third
    let add = destinations(groupMenu)
    add.performActionForItem(at: add.indexOfItem(withTitle: "New Album…"))
    precondition(model.albumRequest?.photos == [first, second], "Keep the clicked selection when the grid changes")
    let sheet = AlbumNameSheet(request: model.albumRequest!, actions: actions, library: library)
    precondition((try? sheet.validate("Coast")?.get()) == "Coast")
    try await actions.save(sheet.request, name: "Coast")
    precondition(sheet.validate("Coast") == nil,
                 "The closing sheet must not flag its own new album as a duplicate")
    let coast = model.selectedAlbum!
    precondition(model.libraryCount == 2 && model.libraryTitle == "Coast" && model.selection == nil)
    precondition(library.containsPhoto(first, in: coast.id) && !library.containsPhoto(third, in: coast.id))
    model.changeLibraryView(.years)
    let resumed = Workspace(library: library, preferences: preferences)
    precondition(resumed.album == coast.id && resumed.libraryView == .years && resumed.libraryCount == 2)
    model.search("3.png", immediately: true)
    precondition(model.libraryCount == 0, "Search must stay inside the album")
    model.search("")
    model.selection = first
    let selected = destinations(model.photoActions.contextMenu(for: first)!)
    let already = selected.item(withTitle: coast.name)!
    precondition(!already.isEnabled && already.state == .on)
    update()
    precondition(file.item(withTitle: "New Album…")?.keyEquivalent == "n")
    precondition(file.item(withTitle: "Remove from Album")?.isEnabled == true)
    model.openFromGrid(first)
    precondition(model.total == 2)
    let strip = await model.filmstripPage(offset: 0, limit: 8)
    precondition(strip.map(\.url) == [first, second])
    model.beginEditing()
    update()
    precondition(file.item(withTitle: "New Album…")?.isEnabled == false && file.item(withTitle: "Add to Album")?.isEnabled == false)
    model.cancelEditing()
    let viewer = model.photoActions.contextMenu(for: first)!
    viewer.performActionForItem(at: viewer.indexOfItem(withTitle: "Open in New Window"))
    precondition(opened == PhotoSelection(first) && model.selectedAlbum == coast && model.photo == first
                 && model.total == 2, "Opening an album photo in a separate window must leave the source intact")
    viewer.performActionForItem(at: viewer.indexOfItem(withTitle: "Remove from Album"))
    try await settle()
    precondition(model.photo == second && model.total == 1 && model.libraryCount == 1 && model.canUndo)
    model.undo()
    try await settle()
    precondition(model.libraryCount == 2 && library.containsPhoto(first, in: coast.id))
    model.backToLibrary()
    model.chooseLibraryFolder(nil)
    precondition(model.album == nil && model.libraryCount == 3)
    model.selection = third
    update()
    let choices = destinations(file)
    choices.performActionForItem(at: choices.indexOfItem(withTitle: coast.name))
    try await settle()
    precondition(library.containsPhoto(third, in: coast.id))
    actions.newAlbum()
    let next = AlbumNameSheet(request: model.albumRequest!, actions: actions, library: library)
    guard case .failure = next.validate(" coast ") else {
        preconditionFailure("A new sheet should still reject an existing album name")
    }
    precondition((try? next.validate("Spring")?.get()) == "Spring")
    try await actions.save(next.request, name: "Spring")
    let spring = model.selectedAlbum!
    precondition(model.libraryCount == 0)
    model.chooseAlbum(coast.id)
    precondition(!actions.drop(on: spring))
    actions.draggedPhotos = [first, second]
    precondition(!actions.drop(on: coast) && actions.drop(on: spring))
    actions.draggedPhotos = []
    try await settle()
    model.chooseAlbum(spring.id)
    precondition(model.libraryCount == 2 && library.count(in: LibraryQuery(album: coast.id)) == 3)
    actions.rename(spring)
    try await actions.save(model.albumRequest!, name: "April")
    precondition(model.libraryTitle == "April")
    model.selectedPhotos = PhotoSelection(urls: [first, second])
    update()
    file.performActionForItem(at: file.indexOfItem(withTitle: "Remove from Album"))
    try await settle()
    precondition(model.libraryCount == 0 && model.selection == nil)
    model.undo()
    try await settle()
    precondition(model.libraryCount == 2)
    actions.delete(model.selectedAlbum!)
    try await settle()
    precondition(model.album == nil && model.libraryCount == 3 && library.albums == [coast])
    precondition((try? Data(contentsOf: first)) == original && (try? Data(contentsOf: second)) == png)
    print("RAW browsing, filtering, album menus, drag targets, scoped navigation, restoration and Undo passed.")
}
