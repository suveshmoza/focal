import SwiftUI

/// Pin the selection while the user names the album. An empty selection creates
/// an empty album. A rename never changes the photos in the album.
struct AlbumRequest: Identifiable {
    let id = UUID()
    var renaming: LibraryAlbum?
    var photos: [URL] = []
}

@MainActor
final class AlbumActions: NSObject, NSMenuDelegate, NSMenuItemValidation {
    private unowned let model: Workspace
    private(set) var isUpdating = false {
        didSet { model.objectWillChange.send() }
    }
    private var noticeTask: Task<Void, Never>?
    var draggedPhotos: [URL] = []

    init(model: Workspace) { self.model = model }

    private var available: Bool {
        !isUpdating && !model.isEditing && !model.showingLibrarySheet && model.slideshow == nil
            && (!NSApp.isRunning || NSApp.mainWindow != nil)
            && !model.library.folders.isEmpty && !model.fileOperations.isBusy
            && !(NSApp.keyWindow?.windowController is SettingsWindow)
            && NSApp.keyWindow?.attachedSheet == nil && NSApp.modalWindow == nil
    }

    // A Finder-only grant cannot create permanent library membership.
    private var selection: [URL] {
        if let photo = model.photo {
            return model.photoActions.favoriteStatus(for: photo) == nil ? [] : [photo]
        }
        return model.libraryView == .allPhotos ? model.selectedPhotos.urls : []
    }

    private var currentAlbum: LibraryAlbum? {
        model.photo == nil || model.browsingGrid ? model.selectedAlbum : nil
    }

    func newAlbum(photos: [URL] = []) {
        guard available, model.photo != nil || !model.selectedPhotos.isResolving else { return }
        model.albumRequest = AlbumRequest(photos: photos)
    }

    func rename(_ album: LibraryAlbum) {
        guard available else { return }
        model.albumRequest = AlbumRequest(renaming: album)
    }

    func save(_ request: AlbumRequest, name: String) async throws {
        guard !isUpdating, model.albumRequest?.id == request.id else { return }
        isUpdating = true
        defer { isUpdating = false }
        if let album = request.renaming {
            try await model.library.renameAlbum(album.id, to: name)
        } else {
            let album = try await model.library.createAlbum(named: name, photos: request.photos)
            if model.photo == nil {
                model.search("")
                model.setFilters(LibraryFilters())
                model.changeLibraryView(.allPhotos)
                model.chooseAlbum(album.id)
            } else {
                notify("Added to “\(album.name)”")
            }
        }
        model.albumRequest = nil
    }

    func confirmDelete(_ album: LibraryAlbum) {
        guard available, let window = NSApp.mainWindow else { return }
        let alert = NSAlert()
        alert.messageText = "Delete “\(album.name)”?"
        alert.informativeText = "Your photos will stay in the library and in any other albums."
        alert.addButton(withTitle: "Delete Album").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.delete(album)
        }
    }

    func delete(_ album: LibraryAlbum) {
        update {
            try await self.model.library.deleteAlbum(album.id)
            self.model.fileOperations.discardAlbumRemovals(for: album.id)
            if self.model.album == album.id { self.model.chooseLibraryFolder(nil) }
        }
    }

    private func update(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !isUpdating else { return }
        isUpdating = true
        Task { [model] in
            defer { isUpdating = false }
            do { try await operation() }
            catch { model.message("Couldn’t Update Album", error.localizedDescription) }
        }
    }

    private func notify(_ message: String) {
        noticeTask?.cancel()
        model.albumNotice = message
        if let window = NSApp.mainWindow {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        noticeTask = Task { [weak model] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { model?.albumNotice = nil }
        }
    }

    private func add(_ urls: [URL], to album: LibraryAlbum) {
        guard available, !urls.isEmpty else { return }
        update {
            try await self.model.library.addPhotos(urls, to: album.id)
            self.notify("Added to “\(album.name)”")
        }
    }

    func canDrop(on album: LibraryAlbum) -> Bool {
        !draggedPhotos.isEmpty && available && model.photo == nil && model.album != album.id
    }

    func drop(on album: LibraryAlbum) -> Bool {
        guard canDrop(on: album) else { return false }
        add(draggedPhotos, to: album)
        return true
    }

    private struct Target {
        let album: LibraryAlbum
        let photos: [URL]
    }

    func addCommands(to menu: NSMenu, photos: [URL]? = nil) {
        if let photos {
            guard photos.count > 1 || photos.first.flatMap(model.photoActions.favoriteStatus(for:)) != nil else { return }
        } else {
            let create = menu.addItem(withTitle: "New Album…", action: #selector(create(_:)), keyEquivalent: "n")
            create.target = self
        }
        let item = menu.addItem(withTitle: "Add to Album", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "rectangle.stack.badge.plus", accessibilityDescription: nil)
        item.representedObject = photos
        let submenu = NSMenu(title: item.title)
        submenu.delegate = self
        submenu.autoenablesItems = false
        item.submenu = submenu
        item.isEnabled = available && (photos != nil || !selection.isEmpty)
        if photos == nil || currentAlbum != nil {
            let remove = menu.addItem(withTitle: "Remove from Album", action: #selector(remove(_:)), keyEquivalent: "\u{8}")
            remove.image = NSImage(systemSymbolName: "rectangle.stack.badge.minus", accessibilityDescription: nil)
            remove.keyEquivalentModifierMask = []
            remove.allowsKeyEquivalentWhenHidden = true
            remove.target = self
            if let photos, let album = currentAlbum {
                remove.representedObject = Target(album: album, photos: photos)
            }
        }
    }

    func updateAvailability(in menu: NSMenu) {
        let parent = menu.items.first { $0.submenu?.delegate === self }
        parent?.isEnabled = available && !selection.isEmpty
        menu.items.first { $0.action == #selector(remove(_:)) }?.isHidden = currentAlbum == nil
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard available else { return false }
        if item.action == #selector(create(_:)) {
            return model.photo == nil ? !model.selectedPhotos.isResolving : !selection.isEmpty
        }
        guard currentAlbum != nil, !(NSApp.keyWindow?.firstResponder is NSTextView),
              !(NSApp.keyWindow?.firstResponder is NSTableView) else { return false }
        return item.representedObject is Target || !selection.isEmpty
    }

    // Populate only when opened. Keyboard shortcut dispatch shouldn't look up
    // album membership, especially for a large selection.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent,
                              target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool { false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard available, let parent = menu.supermenu?.items.first(where: { $0.submenu === menu }) else { return }
        let urls = parent.representedObject as? [URL] ?? selection
        guard !urls.isEmpty else { return }
        let create = menu.addItem(withTitle: "New Album…", action: #selector(create(_:)), keyEquivalent: "")
        create.target = self
        create.representedObject = urls
        create.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        if !model.library.albums.isEmpty { menu.addItem(.separator()) }
        for album in model.library.albums {
            let item = menu.addItem(withTitle: album.name, action: #selector(addToAlbum(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = Target(album: album, photos: urls)
            if currentAlbum == album || (urls.count == 1 && model.library.containsPhoto(urls[0], in: album.id)) {
                item.state = .on
                item.isEnabled = false
            }
        }
    }

    @objc private func create(_ sender: NSMenuItem) {
        newAlbum(photos: sender.representedObject as? [URL] ?? selection)
    }

    @objc private func addToAlbum(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? Target else { return }
        add(target.photos, to: target.album)
    }

    @objc private func remove(_ sender: NSMenuItem) {
        guard available, let album = currentAlbum else { return }
        if let event = NSApp.currentEvent, event.type == .keyDown && event.isARepeat { return }
        let target = sender.representedObject as? Target ?? Target(album: album, photos: selection)
        guard target.album.id == album.id, !target.photos.isEmpty else { return }
        update {
            let removed = try await self.model.library.removePhotos(target.photos, from: album.id)
            guard !removed.isEmpty else { return }
            self.model.fileOperations.recordAlbumRemoval(removed, from: album.id)
            let urls = await Task.detached { Set(removed.map(\.url)) }.value
            self.model.didRemoveFromAlbum(album.id, urls: urls)
            self.notify("Removed from “\(album.name)”")
        }
    }
}

/// Accept the grid's native file promises without asking for files. URLs are
/// held inside the workspace and never written to the drag pasteboard.
struct AlbumDropZone: NSViewRepresentable {
    let actions: AlbumActions
    let album: LibraryAlbum

    func makeNSView(context: Context) -> Destination {
        let view = Destination()
        view.registerForDraggedTypes(NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) })
        view.setAccessibilityElement(false)
        view.wantsLayer = true
        view.layer?.cornerRadius = 6
        return view
    }

    func updateNSView(_ view: Destination, context: Context) {
        view.zone = self
    }

    final class Destination: NSView {
        var zone: AlbumDropZone?
        private var acceptsDrag: Bool {
            guard let zone else { return false }
            return zone.actions.canDrop(on: zone.album)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            acceptsDrag ? super.hitTest(point) : nil
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard sender.draggingSource != nil, acceptsDrag else { return [] }
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.borderWidth = 2
            return .copy
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { layer?.borderWidth = 0 }
        override func draggingEnded(_ sender: NSDraggingInfo) { layer?.borderWidth = 0 }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            layer?.borderWidth = 0
            guard let zone, sender.draggingSource != nil else { return false }
            return zone.actions.drop(on: zone.album)
        }
    }
}

struct AlbumNameSheet: View {
    let request: AlbumRequest
    let actions: AlbumActions
    @ObservedObject var library: PhotoLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focused: Bool

    private var validation: Result<String, Error> {
        Result { try LibraryAlbum.validatedName(name, among: library.albums, excluding: request.renaming?.id) }
    }

    private var explanation: String {
        if request.renaming != nil { return "Photos and folder names will stay the same." }
        switch request.photos.count {
        case 0: return "Add photos from any folder in your library."
        case 1: return "The selected photo will stay in its original folder."
        default: return "The \(request.photos.count.formatted()) selected photos will stay in their original folders."
        }
    }

    var body: some View {
        let validated = try? validation.get()
        VStack(alignment: .leading, spacing: 12) {
            Text(request.renaming == nil ? "New Album" : "Rename Album").font(.headline)
            TextField("Album name", text: $name)
                .focused($focused)
                .accessibilityLabel("Album name")
                .disabled(saving)
            Group {
                if let error {
                    Text(error).foregroundStyle(.red)
                } else if !name.isEmpty, case .failure(let problem) = validation {
                    Text(problem.localizedDescription).foregroundStyle(.red)
                } else {
                    Text(explanation).foregroundStyle(.secondary)
                }
            }
            .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button(request.renaming == nil ? "Create" : "Rename") {
                    guard let validated, !saving else { return }
                    saving = true
                    Task {
                        do { try await actions.save(request, name: validated) }
                        catch { self.error = error.localizedDescription }
                        saving = false
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(saving || validated == nil || validated == request.renaming?.name)
            }
        }
        .padding(20)
        .frame(width: 360)
        .interactiveDismissDisabled(saving)
        .onChange(of: name) { error = nil }
        .onAppear {
            name = request.renaming?.name ?? ""
            focused = true
        }
    }
}
