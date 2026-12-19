import AppKit

/// Keep the selected file and its sandbox grant alive across navigation.
struct PhotoActionTarget: Sendable {
    let url: URL
    let source: ImageSourceVersion?
    let edit: PhotoEdit
    let access: [ScopedAccess]
    /// nil for a still. Pin the actual displayed frame before a menu or panel can outlive its animation.
    let frameIndex: Int?
    var transfersOriginal: Bool { frameIndex != nil || edit == PhotoEdit() }

    init(url: URL, edit: PhotoEdit, access: [ScopedAccess] = [], frameIndex: Int? = nil) {
        self.init(url: url, source: ImageSourceVersion(url), edit: edit, access: access, frameIndex: frameIndex)
    }

    init(url: URL, source: ImageSourceVersion?, edit: PhotoEdit, access: [ScopedAccess], frameIndex: Int? = nil) {
        self.url = url
        self.source = source
        self.edit = edit
        self.access = access
        self.frameIndex = frameIndex
    }

    // A file missing at selection time must stay unavailable to this action,
    // even if a different file appears while a panel is open.
    func requiredSource() throws -> ImageSourceVersion {
        guard let source else { throw ImagePipeline.Failure.unreadable }
        return source
    }

    func validateSource() throws {
        try requiredSource().validate(at: url)
    }
}

@MainActor
final class PhotoActions: NSObject, @MainActor NSSharingServicePickerDelegate, NSMenuItemValidation {
    private unowned let model: Workspace
    private let printing = PhotoPrinting()
    lazy var openWith = PhotoOpenWith(model: model)
    private var picker: NSSharingServicePicker?
    var isSharing: Bool { picker != nil }
    private struct Group {
        let selection: PhotoSelection
        let access: [ScopedAccess]
    }

    private(set) var preparing = false
    // A newer copy in any window must supersede an in-flight clipboard render.
    private static var copyTask: Task<Void, Error>?
    private var favoriteLookup: Task<Void, Never>?
    private var favoriteGroup: (urls: [URL], revision: Int, all: Bool)?
    private var favoritePhoto: (url: URL, revision: Int, status: Bool?)?
    // One-shot feedback belongs to the window that initiated this save.
    var didAddFavorite: ((URL) -> Void)?
    private(set) var isChangingFavorites = false {
        didSet { model.objectWillChange.send() }
    }

    init(model: Workspace) {
        self.model = model
    }

    // An offline photo still has a catalog record. Only file actions need
    // a live folder grant.
    private var catalogURL: URL? {
        guard !model.isEditing, model.viewerReadyForActions else { return nil }
        if let photo = model.photo { return photo }
        guard model.libraryView == .allPhotos, model.selectedPhotos.count == 1 else { return nil }
        return model.selection
    }

    var activeURL: URL? {
        guard let url = catalogURL, model.photo != nil || model.library.accessCovering(url) != nil else { return nil }
        return url
    }

    var hasImage: Bool { activeURL.map { !VideoFile.contains($0) } ?? false }

    func animationStatus(for url: URL) -> Bool? {
        if model.photo == url, model.playback.url == url, model.playback.isPrepared {
            return model.playback.isAnimated
        }
        return model.library.animationStatus(for: url)
    }

    var canEdit: Bool {
        guard let url = activeURL, !VideoFile.contains(url), canModifyFiles else { return false }
        guard let animated = animationStatus(for: url) else { return false }
        return !animated || !model.isExporting
    }

    func snapshot() -> PhotoActionTarget? {
        guard let url = activeURL else { return nil }
        let source = model.photo == nil ? ImageSourceVersion(url) : model.viewedSource
        let edit = model.photo == nil ? model.library.savedEdit(for: url) : (model.playingOriginal ? PhotoEdit() : model.edit)
        let animated = animationStatus(for: url)
        guard animated != nil || edit == PhotoEdit() else { return nil }
        let showingAnimation = model.photo == url && model.playback.url == url && edit == PhotoEdit()
        let index = showingAnimation ? model.playback.frameIndex : 0
        return PhotoActionTarget(url: url, source: source, edit: edit, access: model.accessForAction(at: url),
                                 frameIndex: animated == true ? index : nil)
    }

    private var hasGroup: Bool {
        model.photo == nil && model.libraryView == .allPhotos && model.selectedPhotos.count > 1
    }

    var hasSelection: Bool { hasGroup || activeURL != nil }
    var hasFavoriteTarget: Bool { hasGroup || catalogURL != nil }
    var canModifyFiles: Bool {
        !model.fileOperations.isBusy && !preparing && !model.isEditing && !isChangingFavorites && !model.albumActions.isUpdating
    }

    private func group() -> Group? {
        guard hasGroup else { return nil }
        // Pin leases once per root, even when the user selects an entire archive.
        let roots = model.library.folders.compactMap { model.library.accessCovering($0.url) }
        return Group(selection: model.selectedPhotos, access: roots)
    }

    enum Command: Int {
        case open, openInNewWindow, edit, info, favorite, rotateLeft, rotateRight, copyImage, share, export, printPhoto, reveal, rename, trash

        func supports(_ url: URL) -> Bool {
            switch self {
            case .edit, .rotateLeft, .rotateRight, .copyImage, .export, .printPhoto: return !VideoFile.contains(url)
            default: return true
            }
        }
    }

    // Avoid a catalog read on every toolbar refresh while zooming or resizing.
    func favoriteStatus(for url: URL) -> Bool? {
        let revision = model.library.revision
        if let cached = favoritePhoto, cached.url == url, cached.revision == revision { return cached.status }
        let status = model.library.favoriteStatus(for: libraryItem(for: url))
        favoritePhoto = (url, revision, status)
        return status
    }

    // An explicitly opened motion file still belongs to the Live Photo in
    // the grid. Keep album and favorite membership on that visible item.
    func libraryItem(for url: URL) -> URL {
        LivePhoto.isMotion(url) ? model.library.liveStill(for: url) ?? url : url
    }

    func prepareFavoriteSelection() {
        let urls = model.selectedPhotos.urls
        let library = model.library
        if let group = favoriteGroup, group.revision == library.revision, group.urls == urls { return }
        favoriteLookup?.cancel()
        favoriteGroup = nil
        guard urls.count > 8, !model.showingFavorites else { return }
        let revision = library.revision
        favoriteLookup = Task { [weak self] in
            guard let all = try? await library.allFavorites(urls), !Task.isCancelled else { return }
            self?.favoriteGroup = (urls, revision, all)
        }
    }

    private func allMarked(_ urls: [URL]) -> Bool? {
        guard !urls.isEmpty else { return nil }
        if urls.count == 1 { return favoriteStatus(for: urls[0]) }
        if model.showingFavorites { return true }
        if urls.count <= 8 { return urls.allSatisfy(model.library.isFavorite) }
        guard let group = favoriteGroup, group.revision == model.library.revision, group.urls == urls else { return nil }
        return group.all
    }

    private func toggleFavorites(_ urls: [URL]) {
        guard canModifyFiles, !urls.isEmpty else { return }
        let single = urls.count == 1 ? urls[0] : nil
        let viewer = model.photo
        let visit = model.photoVisit
        let urls = urls.count == 1 ? [libraryItem(for: urls[0])] : urls
        let status = allMarked(urls)
        if urls.count == 1 && status == nil { return }
        isChangingFavorites = true
        Task { [model] in
            defer { isChangingFavorites = false }
            do {
                let remove: Bool
                if let status { remove = status }
                else { remove = try await model.library.allFavorites(urls) }
                try await model.library.setFavorite(!remove, for: urls)
                prepareFavoriteSelection()
                if !remove, let single, model.photoVisit == visit, model.photo == viewer, catalogURL == single {
                    didAddFavorite?(single)
                }
            } catch {
                model.message("Couldn’t Update Favorites", error.localizedDescription)
            }
        }
    }

    func contextMenu(for url: URL) -> NSMenu? {
        guard !model.isEditing else { return nil }
        let menu = NSMenu(title: url.lastPathComponent)
        let pinned: Any
        if let group = group(), group.selection.primary == url {
            pinned = group
            add(.open, "Open", "photo", "\r", to: menu, target: group)
            addOpenInNewWindow(to: menu, target: group)
            addSlideshow(to: menu, selection: group.selection)
            addFavorite(to: menu, target: group)
            model.albumActions.addCommands(to: menu, photos: group.selection.urls)
            menu.addItem(.separator())
            add(.share, "Share…", "square.and.arrow.up", "", to: menu, target: group)
            if !group.selection.containsVideo {
                add(.export, exportTitle(count: group.selection.count), "square.and.arrow.down", "e", to: menu, target: group)
            }
        } else if catalogURL == url, activeURL == nil, favoriteStatus(for: url) != nil {
            addFavorite(to: menu, target: url)
            model.albumActions.addCommands(to: menu, photos: [url])
            return menu
        } else {
            guard let target = snapshot(), target.url == url else { return nil }
            pinned = target
            let video = VideoFile.contains(url)
            if model.photo == nil { add(.open, "Open", video ? "video" : "photo", "\r", to: menu, target: target) }
            addOpenInNewWindow(to: menu, target: target)
            openWith.add(to: menu, target: target)
            if model.canPlaySlideshow { addSlideshow(to: menu, selection: PhotoSelection(url)) }
            if !video {
                add(.edit, target.frameIndex == nil ? "Edit" : "Edit Current Frame…",
                    "slider.horizontal.3", "e", to: menu, target: target)
            }
            add(.info, model.infoVisible ? "Hide Info" : "Show Info", "info.circle", "i", to: menu, target: target)
            addFavorite(to: menu, target: target)
            model.albumActions.addCommands(to: menu, photos: [libraryItem(for: url)])
            menu.addItem(.separator())
            if video {
                add(.share, "Share…", "square.and.arrow.up", "", to: menu, target: target)
            } else {
                addRotation(to: menu, target: target)
                menu.addItem(.separator())
                add(.copyImage, "Copy Image", "doc.on.doc", "c", to: menu, target: target)
                addSharing(to: menu, target: target)
                addPrint(to: menu, target: target)
            }
            menu.addItem(.separator())
            add(.rename, "Rename…", "pencil", "", to: menu, target: target)
        }
        add(.reveal, "Reveal in Finder", "folder", "r", to: menu, target: pinned)
        menu.addItem(.separator())
        add(.trash, "Move to Trash", "trash", "\u{8}", to: menu, target: pinned)
        return menu
    }

    func addFavorite(to menu: NSMenu, target: Any? = nil) {
        add(.favorite, "Add to Favorites", "heart", "f", to: menu, target: target)
    }

    func addOpenInNewWindow(to menu: NSMenu, target: Any? = nil) {
        add(.openInNewWindow, "Open in New Window", "macwindow.badge.plus", "\r", to: menu, target: target)
    }

    // The View menu can start playback even when no photo is selected.
    func addSlideshow(to menu: NSMenu, selection: PhotoSelection? = nil) {
        let item = menu.addItem(withTitle: "Play Slideshow", action: #selector(toggleSlideshow(_:)), keyEquivalent: "p")
        item.target = self
        item.representedObject = selection
        item.keyEquivalentModifierMask = [.command, .option]
        item.image = NSImage(systemSymbolName: "play.rectangle", accessibilityDescription: nil)
    }

    @objc private func toggleSlideshow(_ item: NSMenuItem) {
        if model.slideshow != nil { model.endSlideshow() }
        else { model.startSlideshow(selection: item.representedObject as? PhotoSelection) }
    }

    private func exportTitle(count: Int) -> String {
        count > 1 ? "Export \(count.formatted()) Photos…" : "Export Edited Copy…"
    }

    func addRotation(to menu: NSMenu, target: PhotoActionTarget? = nil) {
        add(.rotateLeft, "Rotate Left", "rotate.left", "l", to: menu, target: target)
        add(.rotateRight, "Rotate Right", "rotate.right", "l", to: menu, target: target)
    }

    func addSharing(to menu: NSMenu, target: PhotoActionTarget? = nil) {
        add(.share, "Share…", "square.and.arrow.up", "", to: menu, target: target)
        add(.export, "Export Edited Copy…", "square.and.arrow.down", "e", to: menu, target: target)
    }

    func addPrint(to menu: NSMenu, target: PhotoActionTarget? = nil) {
        add(.printPhoto, "Print…", "printer", "p", to: menu, target: target)
    }

    func addFileManagement(to menu: NSMenu) {
        add(.rename, "Rename…", "pencil", "", to: menu, target: nil)
        add(.trash, "Move to Trash", "trash", "\u{8}", to: menu, target: nil)
    }

    private func add(_ command: Command, _ title: String, _ symbol: String, _ key: String,
                     to menu: NSMenu, target: Any?) {
        let item = menu.addItem(withTitle: title, action: #selector(runCommand(_:)), keyEquivalent: key)
        item.target = self
        item.tag = command.rawValue
        item.representedObject = target
        switch command {
        case .open, .share, .rename, .favorite: item.keyEquivalentModifierMask = []
        case .export, .rotateRight: item.keyEquivalentModifierMask = [.command, .shift]
        default: item.keyEquivalentModifierMask = .command
        }
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard !model.isEditing, !model.showingLibrarySheet, !NSApp.isRunning || model.window?.isVisible == true,
              !(NSApp.keyWindow?.windowController is SettingsWindow) else { return false }
        let window = model.hostWindow
        if item.action == #selector(toggleSlideshow(_:)) {
            item.title = model.slideshow == nil ? "Play Slideshow" : "End Slideshow"
            return model.slideshow != nil || (model.canPlaySlideshow && !preparing && window?.attachedSheet == nil)
        }
        guard model.slideshow == nil, let command = Command(rawValue: item.tag) else { return false }
        let target = item.representedObject as? PhotoActionTarget
        let single = target != nil || activeURL != nil
        let any = single || item.representedObject is Group || hasGroup
        if let url = target?.url ?? activeURL, !command.supports(url) {
            if command == .export { item.title = exportTitle(count: 1) }
            return false
        }
        switch command {
        case .favorite:
            let pinned = (item.representedObject as? PhotoActionTarget)?.url ?? item.representedObject as? URL
            let group = (item.representedObject as? Group)?.selection
            let urls = group?.urls ?? (pinned ?? catalogURL).map { [$0] } ?? (hasGroup ? model.selectedPhotos.urls : [])
            let status = allMarked(urls)
            let title = status == true ? "Remove from Favorites" :
                (urls.count > 1 && status == nil ? "Toggle Favorites" : "Add to Favorites")
            if item.title != title {
                item.title = title
                item.image = NSImage(systemSymbolName: status == true ? "heart.slash" : "heart", accessibilityDescription: nil)
            }
            return (urls.count > 1 || status != nil) && canModifyFiles && window?.attachedSheet == nil
                && !(window?.firstResponder is NSTextView)
        case .edit: return single && canEdit
        case .trash, .rename, .rotateLeft, .rotateRight:
            if command == .rotateLeft || command == .rotateRight {
                guard let url = target?.url ?? activeURL, animationStatus(for: url) == false else { return false }
            }
            guard window?.attachedSheet == nil,
                  !((window?.firstResponder as? NSTextView)?.isEditable ?? false) else { return false }
            return canModifyFiles && (command == .trash ? any : single)
        case .openInNewWindow: return any && model.openInNewWindow != nil && window?.attachedSheet == nil
        case .share, .reveal, .open: return any && !preparing
        case .export:
            let group = (item.representedObject as? Group)?.selection ?? (hasGroup ? model.selectedPhotos : nil)
            let count = group?.count ?? 1
            if group?.containsVideo == true {
                item.title = "Export Photos…"
                return false
            }
            let animated = target.map { $0.frameIndex != nil } ?? (activeURL.flatMap(animationStatus) == true)
            item.title = animated ? "Export Current Frame…" : exportTitle(count: count)
            return any && !model.isExporting && !preparing
        case .printPhoto: return single && !printing.isBusy && window?.attachedSheet == nil && NSApp.modalWindow == nil
        default: return single
        }
    }

    @objc private func runCommand(_ item: NSMenuItem) {
        guard let command = Command(rawValue: item.tag) else { return }
        // Advancing the viewer must not turn one held shortcut into several deletions.
        if command == .trash, let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
        if command == .favorite, let url = item.representedObject as? URL {
            toggleFavorites([url])
        } else if let pinned = item.representedObject as? Group {
            perform(command, on: pinned)
        } else {
            perform(command, target: item.representedObject as? PhotoActionTarget)
        }
    }

    func perform(_ command: Command, target: PhotoActionTarget? = nil) {
        guard !model.isEditing else { return }
        if command == .favorite, target == nil, let url = catalogURL {
            toggleFavorites([url])
            return
        }
        if target == nil, let group = group() {
            perform(command, on: group)
            return
        }
        guard let photo = target ?? snapshot(), command.supports(photo.url) else { return }
        switch command {
        case .openInNewWindow:
            model.openInNewWindow?(.photos(PhotoSelection(photo.url)))
        case .open, .edit, .info:
            if model.photo == nil { model.openFromGrid(photo.url) }
            guard model.photo == photo.url else { return }
            if command == .edit { model.beginEditing(target: photo) }
            if command == .info { model.toggleInfo() }
        case .rotateLeft, .rotateRight:
            guard canModifyFiles, animationStatus(for: photo.url) == false else { return }
            model.fileOperations.rotate(photo, command == .rotateLeft ? .left : .right)
        case .favorite: toggleFavorites([photo.url])
        case .copyImage: copyImage(photo)
        case .share: share([photo])
        case .export: model.exportCopy(photo)
        case .printPhoto: printing.printPhoto(photo, model: model)
        case .reveal: revealInFinder([photo])
        case .rename: model.fileOperations.rename(photo)
        case .trash: model.fileOperations.trash(photo)
        }
    }

    private func perform(_ command: Command, on group: Group) {
        guard !model.isEditing else { return }
        if command == .openInNewWindow {
            model.openInNewWindow?(.photos(group.selection))
            return
        }
        guard !preparing else { return }
        if command == .favorite {
            toggleFavorites(group.selection.urls)
            return
        }
        if command == .open, let primary = group.selection.primary {
            model.selectedPhotos = group.selection
            model.openFromGrid(primary)
            return
        }
        if command == .trash {
            model.fileOperations.trash(group.selection, access: group.access)
            return
        }
        guard [.share, .export, .reveal].contains(command) else { return }
        guard command != .export || !group.selection.containsVideo else { return }
        preparing = true
        Task { [model] in
            defer { preparing = false }
            do {
                let targets = try await targets(for: group.selection, access: group.access)
                guard !model.isEditing else { return }
                switch command {
                case .share: share(targets)
                case .export: await model.exportCopies(targets)
                case .reveal: revealInFinder(targets)
                default: break
                }
            } catch { model.message("Couldn’t Prepare Photos", error.localizedDescription) }
        }
    }

    func targets(for selection: PhotoSelection, access: [ScopedAccess]) async throws -> [PhotoActionTarget] {
        let sources = await Task.detached(priority: .userInitiated) {
            selection.urls.map(ImageSourceVersion.init)
        }.value
        let edits = try await model.library.savedEdits(for: selection.urls)
        let animated = try await model.library.animatedPhotos(in: selection.urls)
        return await Task.detached(priority: .userInitiated) {
            zip(selection.urls, sources).map { url, source in
                PhotoActionTarget(url: url, source: source, edit: edits[url] ?? PhotoEdit(), access: access,
                                  frameIndex: animated.contains(url) ? 0 : nil)
            }
        }.value
    }

    func shareAnchor(in window: NSWindow) -> (view: NSView, rect: NSRect)? {
        if let button = window.toolbar?.visibleItems?.first(where: { $0.itemIdentifier == ViewerToolbar.shareID })?.view,
           button.window === window, !button.visibleRect.isEmpty {
            return (button, button.bounds)
        }
        if model.photo == nil, let grid = window.firstResponder as? NSCollectionView,
           let url = model.selection, let index = model.library.index(of: url, in: model.query),
           let tile = grid.item(at: IndexPath(item: index, section: 0))?.view,
           !tile.visibleRect.isEmpty {
            return (tile, tile.visibleRect)
        }
        // The toolbar may be hidden or the selected thumbnail scrolled offscreen.
        guard let view = window.contentView else { return nil }
        let bounds = window.contentLayoutRect
        let top = NSRect(x: bounds.midX, y: bounds.maxY - 1, width: 1, height: 1)
        return (view, view.convert(top, from: nil))
    }

    private func share(_ targets: [PhotoActionTarget]) {
        guard let window = model.hostWindow, let anchor = shareAnchor(in: window) else { return }
        picker?.close()
        let picker = NSSharingServicePicker(items: targets.map(PhotoShare.provider(for:)))
        self.picker = picker
        picker.delegate = self
        picker.show(relativeTo: anchor.rect, of: anchor.view, preferredEdge: anchor.view.isFlipped ? .maxY : .minY)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        if picker === sharingServicePicker { picker = nil }
    }

    private func copyImage(_ target: PhotoActionTarget) {
        #if FOCAL_UI_TESTS
        let board = NSPasteboard.withUniqueName()
        #else
        let board = NSPasteboard.general
        #endif
        let operation = startCopy(target, to: board)
        Task { [model] in
            #if FOCAL_UI_TESTS
            defer { board.releaseGlobally() }
            #endif
            do { try await operation.value }
            catch is CancellationError { return }
            catch { model.message("Couldn’t Copy Image", error.localizedDescription) }
        }
    }

    // Another copy, even one made in another app, takes precedence over a slow render.
    func startCopy(_ target: PhotoActionTarget, to pasteboard: NSPasteboard) -> Task<Void, Error> {
        Self.copyTask?.cancel()
        let revision = pasteboard.changeCount
        let operation = Task { [weak model] in
            defer { withExtendedLifetime(target) {} }
            let png = try await ImagePipeline.shared.clipboardPNG(url: target.url, edit: target.edit,
                                                                 frameIndex: target.frameIndex, source: target.requiredSource())
            try Task.checkCancellation()
            guard pasteboard.changeCount == revision else { return }
            pasteboard.clearContents()
            guard pasteboard.setData(png, forType: .png) else {
                throw CatalogError(message: "The clipboard could not accept this image.")
            }
            guard let model else { return }
            let current = model.photo ?? (model.selectedPhotos.count == 1 ? model.selection : nil)
            model.showNotice(current == target.url ? "Image copied" : "Copied \(target.url.lastPathComponent)")
        }
        Self.copyTask = operation
        return operation
    }

    private func revealInFinder(_ targets: [PhotoActionTarget]) {
        Task { [model] in
            do {
                try await Self.reveal(targets) { NSWorkspace.shared.activateFileViewerSelecting($0) }
            } catch {
                model.message("Couldn’t Reveal Photo", error.localizedDescription)
            }
        }
    }

    static func reveal(_ target: PhotoActionTarget, select: (URL) -> Void) async throws {
        try await reveal([target]) { select($0[0]) }
    }

    static func reveal(_ targets: [PhotoActionTarget], select: ([URL]) -> Void) async throws {
        defer { withExtendedLifetime(targets) {} }
        let urls = try await Task.detached(priority: .userInitiated) {
            try targets.map { target in
                let url = target.url
                guard FileManager.default.isReadableFile(atPath: url.path) else {
                    throw CatalogError(message: "“\(url.lastPathComponent)” is unavailable. Check the file location or reconnect its drive.")
                }
                try target.validateSource()
                return url
            }
        }.value
        select(urls)
    }
}
