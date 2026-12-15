import AppKit

/// Both the toolbar and the View menu reflect the same ordering.
@MainActor
final class LibraryControls: NSObject, NSSearchFieldDelegate, NSMenuDelegate, NSMenuItemValidation {
    private unowned let model: Workspace
    private weak var searchItem: NSSearchToolbarItem?
    private let focusGrid: () -> Void

    init(model: Workspace, focusGrid: @escaping () -> Void = {}) {
        self.model = model
        self.focusGrid = focusGrid
    }

    var available: Bool { model.photo == nil && !model.library.folders.isEmpty }

    func sortItem(_ id: NSToolbarItem.Identifier) -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: id)
        item.label = "Sort By"
        item.toolTip = "Sort Photos"
        item.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: "Sort Photos")
        item.menu = sortMenu()
        item.showsIndicator = false
        item.isBordered = true
        item.autovalidates = false
        return item
    }

    func sortMenu() -> NSMenu {
        let menu = NSMenu(title: "Sort By")
        menu.delegate = self
        for field in LibrarySort.allCases {
            let item = menu.addItem(withTitle: field.title, action: #selector(changeSort(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = field.rawValue
        }
        menu.addItem(.separator())
        for (index, title) in ["Ascending", "Descending"].enumerated() {
            let item = menu.addItem(withTitle: title, action: #selector(changeDirection(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
        }
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items where !item.isSeparatorItem {
            if let raw = item.representedObject as? String {
                item.state = raw == model.sort.rawValue ? .on : .off
            } else {
                let ascending = item.tag == 0
                switch model.sort {
                case .dateTaken, .dateModified: item.title = ascending ? "Oldest First" : "Newest First"
                case .filename: item.title = ascending ? "A to Z" : "Z to A"
                case .fileSize: item.title = ascending ? "Smallest First" : "Largest First"
                }
                item.state = model.ascending == ascending ? .on : .off
            }
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        available && model.libraryView == .allPhotos && !(NSApp.keyWindow?.windowController is SettingsWindow)
    }

    @objc private func changeSort(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let field = LibrarySort(rawValue: raw), field != model.sort else { return }
        model.setSort(field)
    }

    @objc private func changeDirection(_ sender: NSMenuItem) {
        model.setSort(model.sort, ascending: sender.tag == 0)
    }

    func searchItem(_ id: NSToolbarItem.Identifier) -> NSSearchToolbarItem {
        let item = NSSearchToolbarItem(itemIdentifier: id)
        item.label = "Search"
        item.toolTip = "Search Photos (⌘F)"
        item.preferredWidthForSearchField = 190
        item.visibilityPriority = .user
        item.autovalidates = false
        let field = NSSearchField()
        field.placeholderString = "Search filenames"
        field.setAccessibilityLabel("Search photos by filename")
        field.stringValue = model.searchInput
        field.delegate = self
        field.sendsSearchStringImmediately = true
        item.searchField = field
        let maximum = field.widthAnchor.constraint(lessThanOrEqualToConstant: 190)
        maximum.priority = .init(999)
        maximum.isActive = true
        searchItem = item
        return item
    }

    func beginSearch() {
        guard available else { return }
        model.changeLibraryView(.allPhotos, remember: false)
        searchItem?.beginSearchInteraction()
    }

    func refresh() {
        guard let field = searchItem?.searchField, field.stringValue != model.searchInput else { return }
        field.stringValue = model.searchInput
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        model.search(field.stringValue)
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        if sender.stringValue.isEmpty { model.search("") }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            model.search("")
            refresh()
        case #selector(NSResponder.insertNewline(_:)):
            model.search(control.stringValue, immediately: true)
        default: return false
        }
        searchItem?.endSearchInteraction()
        DispatchQueue.main.async { [weak self] in self?.focusGrid() }
        return true
    }
}
