import AppKit

@MainActor
final class FocalCommands: NSObject, NSMenuItemValidation, NSMenuDelegate {
    private let model: Workspace
    private let window: FocalWindow

    private enum Action: Int {
        case open, add, remove, export, edit, crop, undo, redo, revert, previous, next, fit, actual, sidebar, library, browse
        case zoomIn, zoomOut, info, reveal
    }

    init(model: Workspace, window: FocalWindow) {
        self.model = model
        self.window = window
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
        app.addItem(withTitle: "Hide Focal", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h").keyEquivalentModifierMask = [.option, .command]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Focal", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = menu("File")
        add(.open, "Open Photo…", to: file, key: "o")
        add(.add, "Add Folder…", to: file, key: "o", modifiers: [.command,.shift])
        add(.browse, "Browse This Folder…", to: file)
        add(.remove, "Remove Folder from Library", to: file)
        file.addItem(.separator())
        add(.reveal, "Reveal in Finder", to: file, key: "r")
        add(.export, "Export Edited Copy…", to: file, key: "e", modifiers: [.command,.shift])
        file.addItem(.separator())
        file.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = menu("Edit")
        edit.delegate = self
        add(.undo, "Undo", to: edit, key: "z")
        add(.redo, "Redo", to: edit, key: "z", modifiers: [.command,.shift])
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        add(.edit, "Edit Photo", to: edit, key: "e")
        add(.crop, "Crop", to: edit, key: "k")
        add(.revert, "Revert to Original", to: edit)

        let view = menu("View")
        add(.sidebar, "Toggle Sidebar", to: view, key: "s", modifiers: [.control,.command])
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
        view.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f").keyEquivalentModifierMask = [.control,.command]

        let windows = menu("Window")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windows.addItem(.separator())
        windows.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = windows
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let copy = #selector(NSText.copy(_:))
        if let item = menu.items.first(where: { $0.action == copy }) {
            let image = NSApp.target(forAction: copy) is FocalWindow && model.photoActions.activeURL != nil
            item.title = image ? "Copy Image" : "Copy"
        }
    }

    private func add(_ action: Action, _ title: String, to menu: NSMenu, key: String = "", modifiers: NSEvent.ModifierFlags = [.command]) {
        let item = menu.addItem(withTitle: title, action: #selector(performCommand(_:)), keyEquivalent: key)
        item.target = self
        item.tag = action.rawValue
        item.keyEquivalentModifierMask = modifiers
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = Action(rawValue: item.tag) else { return true }
        switch action {
        case .open, .add: return true
        case .remove: return model.folder != nil && model.photo == nil
        case .browse: return model.needsFolderAccess
        case .reveal: return model.photoActions.activeURL != nil
        case .export: return model.photo != nil && !model.isExporting
        case .edit: return model.photo != nil && !model.isEditing
        case .crop: return model.photo != nil && !model.isCropping
        case .undo: return model.canUndo
        case .redo: return model.canRedo
        case .revert: return model.photo != nil && model.pendingEdit != PhotoEdit()
        case .previous: return model.canPrevious
        case .next: return model.canNext
        case .info:
            item.title = model.isShowingInfo && !model.isEditing ? "Hide Info" : "Show Info"
            return model.photo != nil && !model.isEditing
        case .zoomIn, .zoomOut:
            guard let fit = model.fitScale, !model.isCropping else { return false }
            return model.zoom.stepped(increasing: action == .zoomIn, fit: fit) != model.zoom
        case .fit, .actual: return model.photo != nil && !model.isCropping
        case .library: return model.photo != nil
        case .sidebar: return model.photo == nil && !model.library.folders.isEmpty
        }
    }

    @objc private func performCommand(_ item: NSMenuItem) {
        guard let action = Action(rawValue: item.tag) else { return }
        switch action {
        case .open: window.present(); model.choosePhoto()
        case .add: window.present(); model.chooseFolders()
        case .remove: if let id = model.folder { model.removeFolder(id) }
        case .browse: model.browseParent()
        case .reveal: model.photoActions.revealInFinder()
        case .export: model.exportCopy()
        case .edit: model.beginEditing()
        case .crop: model.beginEditing(); model.beginCrop()
        case .undo: model.undo()
        case .redo: model.redo()
        case .revert: model.revert()
        case .previous: model.step(-1)
        case .next: model.step(1)
        case .info: model.toggleInfo()
        case .zoomIn: model.stepZoom(increasing: true)
        case .zoomOut: model.stepZoom(increasing: false)
        case .fit: model.zoom = .fit
        case .actual: model.zoom = .actual
        case .sidebar: window.toggleSidebar()
        case .library: model.backToLibrary()
        }
    }
}
