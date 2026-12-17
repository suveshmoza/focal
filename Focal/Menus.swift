import AppKit

@MainActor
final class FocalCommands: NSObject, NSMenuItemValidation, NSMenuDelegate {
    private unowned let owner: WindowCoordinator
    private weak var window: FocalWindow?
    private lazy var settings = SettingsWindow(model: owner.viewing)
    private let recentWithoutWindow = RecentPhotos()
    private let file = NSMenu(title: "File")
    private let edit = NSMenu(title: "Edit")
    private let view = NSMenu(title: "View")

    private enum Action: Int {
        case newWindow, open, add, remove, edit, crop, undo, redo, revert, previous, next, fit, actual, sidebar, library, browse
        case zoomIn, zoomOut, info, reveal, find
        case filenames, filmstrip, background, immersive, settings
    }

    init(owner: WindowCoordinator) {
        self.owner = owner
    }

    func showSettings() {
        settings.present()
    }

    func install() {
        let bar = NSMenu()
        NSApp.mainMenu = bar
        func menu(_ name: String) -> NSMenu {
            let entry = bar.addItem(withTitle: name, action: nil, keyEquivalent: "")
            let child = NSMenu(title: name)
            entry.submenu = child
            return child
        }
        let app = menu("Focal")
        app.addItem(withTitle: "About Focal", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        add(.settings, "Settings…", to: app, key: ",")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Focal", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h").keyEquivalentModifierMask = [.option, .command]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Focal", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        for child in [file, edit, view] {
            bar.addItem(withTitle: child.title, action: nil, keyEquivalent: "").submenu = child
        }
        file.delegate = self
        edit.delegate = self
        let windows = menu("Window")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windows.addItem(.separator())
        windows.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windows
        buildCommands()
    }

    // Keep AppKit’s Window menu intact while retargeting every window-specific
    // command, including nested sort, filter, album and sharing menus.
    func bind(_ next: FocalWindow?) {
        guard next !== window else { return }
        window = next
        file.removeAllItems()
        edit.removeAllItems()
        // AppKit inserts its full-screen command lazily. Keep that same
        // responder-chain item when rebuilding the window-specific commands.
        let fullScreen = view.items.first { $0.action == #selector(NSWindow.toggleFullScreen(_:)) }
        view.removeAllItems()
        buildCommands()
        if let fullScreen { view.addItem(fullScreen) }
    }

    private func buildCommands() {
        let model = window?.model
        add(.newWindow, "New Window", to: file, key: "n", modifiers: [.command, .option])
        add(.open, "Open Files…", to: file, key: "o")
        let recent = file.addItem(withTitle: "Open Recent", action: nil, keyEquivalent: "")
        recent.submenu = (model?.recents ?? recentWithoutWindow).menu { [weak owner] in
            owner?.presentLibrary().model
        }
        model?.photoActions.addOpenInNewWindow(to: file)
        model?.photoActions.openWith.add(to: file)
        add(.add, "Add Folder…", to: file, key: "o", modifiers: [.command,.shift])
        if let model {
            add(.browse, "Browse This Folder…", to: file)
            add(.remove, "Remove Folder from Library", to: file)
            file.addItem(.separator())
            model.albumActions.addCommands(to: file)
            file.addItem(.separator())
            add(.reveal, "Reveal in Finder", to: file, key: "r")
            model.photoActions.addSharing(to: file)
            file.addItem(.separator())
            model.photoActions.addFileManagement(to: file)
            file.addItem(.separator())
            model.photoActions.addPrint(to: file)
            file.addItem(.separator())
        }
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        add(.undo, "Undo", to: edit, key: "z")
        add(.redo, "Redo", to: edit, key: "z", modifiers: [.command,.shift])
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        guard let window, let model else { return }
        add(.find, "Find…", to: edit, key: "f")
        let metadata = window.libraryControls.addMetadataSearch(to: edit)
        metadata.keyEquivalent = "f"
        metadata.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        add(.edit, "Edit Photo", to: edit, key: "e")
        model.photoActions.addFavorite(to: edit)
        add(.crop, "Crop", to: edit, key: "k")
        model.photoActions.addRotation(to: edit)
        add(.revert, "Revert to Original", to: edit)

        add(.sidebar, "Toggle Sidebar", to: view, key: "s", modifiers: [.control,.command])
        let sort = view.addItem(withTitle: "Sort By", action: nil, keyEquivalent: "")
        sort.submenu = window.libraryControls.sortMenu()
        view.addItem(withTitle: "Filter", action: nil, keyEquivalent: "").submenu = window.libraryControls.filterMenu()
        add(.filenames, "Show Filenames", to: view)
        view.addItem(.separator())
        add(.filmstrip, "Show Filmstrip", to: view, key: "s", modifiers: [.command, .option])
        let background = NSMenu(title: "Viewer Background")
        for choice in ViewerBackground.allCases {
            add(.background, choice.rawValue, to: background)
        }
        view.addItem(withTitle: background.title, action: nil, keyEquivalent: "").submenu = background
        add(.info, "Show Info", to: view, key: "i")
        add(.library, "Back to Library", to: view, key: "[")
        view.addItem(.separator())
        add(.previous, "Previous Photo", to: view, key: String(UnicodeScalar(NSLeftArrowFunctionKey)!), modifiers: [])
        add(.next, "Next Photo", to: view, key: String(UnicodeScalar(NSRightArrowFunctionKey)!), modifiers: [])
        view.addItem(.separator())
        add(.zoomIn, "Zoom In", to: view, key: "+")
        add(.zoomOut, "Zoom Out", to: view, key: "-")
        add(.fit, "Zoom to Fit", to: view, key: "0")
        add(.actual, "Actual Size", to: view, key: "1")
        view.addItem(.separator())
        add(.immersive, "Enter Immersive Mode", to: view, key: "\t", modifiers: [])
        model.photoActions.addSlideshow(to: view)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let window else { return }
        let model = window.model
        model.albumActions.updateAvailability(in: menu)
        model.photoActions.openWith.updateAvailability(in: menu, enabled: model.slideshow == nil &&
                                                       !model.showingLibrarySheet && window.window?.isKeyWindow == true)
        let copy = #selector(NSText.copy(_:))
        if let item = menu.items.first(where: { $0.action == copy }) {
            let image = NSApp.target(forAction: copy) is FocalWindow && model.photoActions.hasImage
            item.title = image ? "Copy Image" : "Copy"
        }
    }

    private func add(_ action: Action, _ title: String, to menu: NSMenu, key: String = "", modifiers: NSEvent.ModifierFlags = [.command]) {
        let item = menu.addItem(withTitle: title, action: #selector(performCommand(_:)), keyEquivalent: key)
        item.target = self
        item.tag = action.rawValue
        item.keyEquivalentModifierMask = modifiers
    }

    private var editingText: NSTextView? {
        guard let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.isEditable else { return nil }
        return text
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = Action(rawValue: item.tag) else { return true }
        if action == .newWindow { return NSApp.modalWindow == nil && window?.model.slideshow == nil }
        guard let window else {
            if action == .undo { return editingText?.undoManager?.canUndo == true }
            if action == .redo { return editingText?.undoManager?.canRedo == true }
            return action == .settings || action == .open || action == .add
        }
        let model = window.model
        guard model.slideshow == nil else { return false }
        if model.showingLibrarySheet && !([.undo, .redo].contains(action) && editingText != nil) { return false }
        if action == .settings { return NSApp.modalWindow == nil && window.window?.attachedSheet == nil }
        if NSApp.keyWindow?.windowController is SettingsWindow { return action == .open || action == .add }
        switch action {
        case .newWindow, .open, .add, .settings: return true
        case .find: return window.libraryControls.available
        case .filenames:
            item.state = model.showsFilenames ? .on : .off
            return window.libraryControls.available && model.libraryView == .allPhotos
        case .filmstrip:
            item.title = model.showsFilmstrip && !model.isImmersive ? "Hide Filmstrip" : "Show Filmstrip"
            return model.photo != nil && !model.isEditing && (model.total > 1 || (model.showsFilmstrip && !model.isImmersive))
        case .immersive:
            item.keyEquivalent = model.prefersPlaybackFocus ? "" : "\t"
            item.title = model.isImmersive ? "Exit Immersive Mode" : "Enter Immersive Mode"
            return model.photo != nil && !model.isEditing && window.window?.isKeyWindow == true
                && window.window?.attachedSheet == nil && !(window.window?.firstResponder is NSTextView)
                && !model.photoActions.isSharing && NSApp.modalWindow == nil
        case .background:
            item.state = item.title == model.viewerBackground.rawValue ? .on : .off
            return model.photo != nil && !model.isEditing && !model.viewingVideo
        case .remove: return model.folder != nil && model.photo == nil
        case .browse: return model.needsFolderAccess
        case .reveal: return model.photoActions.hasSelection
        case .edit:
            let animated = model.photoActions.activeURL.flatMap(model.photoActions.animationStatus) == true
            item.title = animated ? "Edit Current Frame…" : "Edit Photo"
            return model.photoActions.canEdit
        case .crop: return model.photo != nil && !model.isCropping && (model.isEditing || model.photoActions.canEdit)
        case .undo:
            if let text = editingText {
                item.title = "Undo"
                return text.undoManager?.canUndo == true
            }
            item.title = model.fileOperations.undoTitle
            return model.canUndo
        case .redo:
            if let text = editingText { return text.undoManager?.canRedo == true }
            return model.canRedo
        case .revert: return model.photo != nil && model.viewerReadyForActions && model.pendingEdit != PhotoEdit()
        case .previous: return model.canPrevious && !window.playerControlFocused
        case .next: return model.canNext && !window.playerControlFocused
        case .info:
            item.title = model.infoVisible ? "Hide Info" : "Show Info"
            return model.infoVisible || model.photoActions.activeURL != nil
        case .zoomIn, .zoomOut:
            guard let fit = model.fitScale, !model.isCropping else { return false }
            return model.zoom.stepped(increasing: action == .zoomIn, fit: fit) != model.zoom
        case .fit, .actual: return model.photo != nil && !model.isCropping && !model.viewingVideo
        case .library: return model.photo != nil
        case .sidebar: return model.photo == nil && !model.library.folders.isEmpty
        }
    }

    @objc private func performCommand(_ item: NSMenuItem) {
        guard let action = Action(rawValue: item.tag) else { return }
        switch action {
        case .newWindow: owner.newWindow()
        case .settings: showSettings()
        case .open: owner.presentLibrary().model.choosePhoto()
        case .add: owner.presentLibrary().model.chooseFolders()
        case .undo where editingText != nil: editingText?.undoManager?.undo()
        case .redo where editingText != nil: editingText?.undoManager?.redo()
        default:
            guard let window else { return }
            perform(action, item: item, in: window)
        }
    }

    private func perform(_ action: Action, item: NSMenuItem, in window: FocalWindow) {
        let model = window.model
        switch action {
        case .newWindow, .settings, .open, .add: break
        case .immersive: model.toggleImmersive()
        case .find: window.libraryControls.beginSearch()
        case .filenames: model.showsFilenames.toggle()
        case .filmstrip: model.toggleFilmstrip()
        case .background:
            if let choice = ViewerBackground(rawValue: item.title) { model.viewerBackground = choice }
        case .remove: if let id = model.folder { model.removeFolder(id) }
        case .browse: model.browseParent()
        case .reveal: model.photoActions.perform(.reveal)
        case .edit: model.photoActions.perform(.edit)
        case .crop:
            if model.isEditing { model.beginCrop() }
            else { model.beginEditing(cropImmediately: true) }
        case .undo: model.undo()
        case .redo: model.redo()
        case .revert: model.revert()
        case .previous: model.step(-1)
        case .next: model.step(1)
        case .info: model.photoActions.perform(.info)
        case .zoomIn: model.stepZoom(increasing: true)
        case .zoomOut: model.stepZoom(increasing: false)
        case .fit: model.zoom = .fit
        case .actual: model.zoom = .actual
        case .sidebar: window.toggleSidebar()
        case .library: model.backToLibrary()
        }
    }
}
