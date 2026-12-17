import AppKit

@MainActor
func checkMenuBar(owner: WindowCoordinator) async throws {
    let bar = FocalMenuBar(owner: owner)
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
    func perform(_ command: String) {
        menu.update()
        let index = menu.indexOfItem(withTitle: command)
        precondition(index >= 0 && menu.items[index].isEnabled, "Unavailable menu bar action: \(command)")
        menu.performActionForItem(at: index)
    }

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
    let restored = WindowCoordinator(library: library.model.library, preferences: saved)
    let startup = FocalMenuBar(owner: restored)
    precondition(startup.statusItem?.isVisible == true && restored.windows.isEmpty)
    restored.viewing.showsMenuBarItem = false
    precondition(startup.statusItem == nil)
    print("Menu bar visibility and window controls passed.")
}
