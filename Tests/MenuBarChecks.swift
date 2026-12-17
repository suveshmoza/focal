import AppKit

@MainActor
private final class MenuBarHistory: RecentPhotoHistory {
    var maximumRecentDocumentCount = 10
    var recentDocumentURLs = [URL]()

    func noteNewRecentDocumentURL(_ url: URL) {
        recentDocumentURLs.removeAll { $0 == url }
        recentDocumentURLs.insert(url, at: 0)
    }

    func clearRecentDocuments(_ sender: Any?) { recentDocumentURLs.removeAll() }
}

@MainActor
func checkMenuBar(owner: WindowCoordinator, first: URL, second: URL) async throws {
    let history = MenuBarHistory()
    let recents = RecentPhotos(controller: history)
    let bar = FocalMenuBar(owner: owner, recents: recents)
    let viewing = owner.viewing
    defer {
        viewing.showsMenuBarItem = false
        for controller in owner.windows {
            if controller.model.isEditing { controller.model.cancelEditing() }
            controller.close()
        }
    }
    precondition(owner.windows.isEmpty && !viewing.showsMenuBarItem && bar.statusItem == nil)
    viewing.showsMenuBarItem = true
    guard let item = bar.statusItem, let menu = item.menu else {
        throw CatalogError(message: "Enabling the menu bar utility did not install its menu.")
    }
    precondition(item.isVisible && item.behavior.contains(.removalAllowed))
    precondition(item.button?.image?.isTemplate == true)
    precondition(menu.delegate === bar)
    viewing.showsMenuBarItem = true
    precondition(bar.statusItem === item)
    func refresh() -> [URL] {
        // Opening a menu calls its delegate first. update() alone only validates items.
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        return menu.items.compactMap { $0.representedObject as? URL }
    }
    func perform(_ command: String) {
        _ = refresh()
        let index = menu.indexOfItem(withTitle: command)
        precondition(index >= 0 && menu.items[index].isEnabled, "Unavailable menu bar action: \(command)")
        menu.performActionForItem(at: index)
    }

    precondition(refresh().isEmpty && menu.item(withTitle: "Recent Photos") == nil)
    for title in ["Open Photos…", "Settings…", "Quit Focal"] {
        precondition(menu.item(withTitle: title)?.action != nil)
    }
    perform("Settings…")
    guard let settings = NSApp.windows.first(where: { $0.windowController is SettingsWindow && $0.isVisible }) else {
        throw CatalogError(message: "Menu bar Settings should work with no photo windows.")
    }
    precondition(owner.windows.isEmpty)
    settings.close()
    perform("Show Focal")
    let library = owner.active!
    perform("Show Focal")
    precondition(owner.windows.count == 1 && owner.active === library)
    perform("New Window")
    precondition(owner.windows.count == 2 && owner.active !== library)
    for controller in owner.windows { controller.close() }

    let directory = first.deletingLastPathComponent()
    history.recentDocumentURLs = [first, second] + (1...4).map {
        directory.appendingPathComponent("Photo \($0).jpg", isDirectory: false)
    }
    precondition(refresh() == Array(history.recentDocumentURLs.prefix(5)))
    precondition(menu.item(withTitle: "Recent Photos") != nil && owner.windows.isEmpty)
    history.maximumRecentDocumentCount = 0
    precondition(refresh().isEmpty && menu.item(withTitle: "Recent Photos") == nil)
    history.maximumRecentDocumentCount = 2
    precondition(refresh() == [first, second])

    perform(first.lastPathComponent)
    let viewer = owner.active!
    viewer.model.recents = RecentPhotos(model: viewer.model, controller: history)
    precondition(viewer.model.photo == first)
    perform(first.lastPathComponent)
    precondition(owner.windows.count == 1 && owner.active === viewer)
    viewer.model.beginEditing()
    viewer.model.updateEdit(PhotoEdit(exposure: 0.25))
    perform(second.lastPathComponent)
    let other = owner.active!
    other.model.recents = RecentPhotos(model: other.model, controller: history)
    precondition(owner.windows.count == 2 && other.model.photo == second)
    precondition(viewer.model.isEditing && viewer.model.photo == first && viewer.model.pendingEdit.exposure == 0.25)
    viewer.model.cancelEditing()
    history.clearRecentDocuments(nil)
    precondition(refresh().isEmpty)

    // Simulate removing the status item with a Command-drag.
    item.isVisible = false
    let deadline = Date().addingTimeInterval(3)
    while (bar.statusItem != nil || viewing.showsMenuBarItem) && Date() < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    precondition(bar.statusItem == nil && !ViewingPreferences(viewing.preferences).showsMenuBarItem)
    viewing.showsMenuBarItem = true
    precondition(bar.statusItem?.isVisible == true && bar.statusItem?.menu != nil)
    viewing.showsMenuBarItem = false
    precondition(bar.statusItem == nil && owner.windows.count == 2)
    // A launch with the saved preference already enabled installs the item
    // immediately. Use a separate preferences suite so no app state leaks.
    let name = "Focal.MenuBar." + UUID().uuidString
    let saved = UserDefaults(suiteName: name)!
    defer { saved.removePersistentDomain(forName: name) }
    saved.set(true, forKey: "showsMenuBarItem")
    let restored = WindowCoordinator(library: viewer.model.library, preferences: saved)
    let startup = FocalMenuBar(owner: restored, recents: recents)
    precondition(startup.statusItem?.isVisible == true && restored.windows.isEmpty)
    restored.viewing.showsMenuBarItem = false
    precondition(startup.statusItem == nil)
    print("Menu bar visibility, recent photos, window reuse and draft preservation passed.")
}
