import AppKit
import Combine

/// A single optional status item survives closing the last library window.
@MainActor
final class FocalMenuBar: NSObject, NSMenuDelegate, NSMenuItemValidation {
    private unowned let owner: WindowCoordinator
    private let recents: RecentPhotos
    private var preference: AnyCancellable?
    private var visibility: AnyCancellable?
    private(set) var statusItem: NSStatusItem?

    init(owner: WindowCoordinator, recents: RecentPhotos? = nil) {
        self.owner = owner
        self.recents = recents ?? RecentPhotos()
        super.init()
        preference = owner.viewing.$showsMenuBarItem.removeDuplicates().sink { [weak self] enabled in
            self?.setEnabled(enabled)
        }
    }

    private func setEnabled(_ enabled: Bool) {
        guard enabled else {
            visibility = nil
            if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
            statusItem = nil
            return
        }
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem = item
        item.autosaveName = "Focal"
        item.behavior = .removalAllowed
        let image = NSImage(named: "FocalMenuMark") ?? NSImage(systemSymbolName: "camera.aperture", accessibilityDescription: "Focal")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "Focal"
        item.button?.setAccessibilityLabel("Focal")
        let menu = NSMenu(title: "Focal")
        menu.delegate = self
        menuNeedsUpdate(menu)
        item.menu = menu
        item.isVisible = true

        // A Command-drag off the menu bar should also turn off the switch.
        // Wait for AppKit to finish removal before releasing the item.
        visibility = item.publisher(for: \.isVisible, options: [.new])
            .filter { !$0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, self.statusItem === item, !item.isVisible else { return }
                self.owner.viewing.showsMenuBarItem = false
            }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ symbol: String, _ action: Selector) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        add("Show Focal", "macwindow", #selector(showFocal))
        add("Open Photos…", "photo.badge.plus", #selector(openPhotos))
        add("New Window", "macwindow.badge.plus", #selector(newWindow))

        // Use the same history as File → Open Recent. Don't open files or
        // decode thumbnails while the user tracks the menu.
        let photos = recents.entries(limit: 5)
        if !photos.isEmpty {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "Recent Photos"))
            for (url, title) in photos {
                let label = title.count > 48 ? "\(title.prefix(25))…\(title.suffix(20))" : title
                let item = menu.addItem(withTitle: label, action: #selector(openRecent(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = url
                item.toolTip = url.path
                item.setAccessibilityLabel(title)
            }
        }
        menu.addItem(.separator())
        add("Settings…", "gearshape", #selector(settings))
        add("Quit Focal", "power", #selector(quit))
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(showFocal) { return true }
        guard NSApp.modalWindow == nil else { return false }
        return item.action == #selector(quit) || owner.active?.model.slideshow == nil
    }

    private func activate() {
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate()
    }

    @objc private func showFocal() {
        activate()
        guard NSApp.modalWindow == nil, owner.active?.model.slideshow == nil else { return }
        owner.presentLibrary()
    }

    @objc private func openPhotos() {
        activate()
        // Opening a standalone panel avoids creating an empty window on Cancel.
        let panel = Workspace.openPhotosPanel()
        panel.begin { [weak owner] response in
            if response == .OK { owner?.openExternal(panel.urls) }
        }
    }

    @objc private func newWindow() {
        activate()
        owner.newWindow()
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        activate()
        RecentPhotos.reopen(url, present: {
            if owner.active?.window?.attachedSheet != nil || owner.active?.model.showingLibrarySheet == true {
                return owner.newWindow().window
            }
            return owner.presentLibrary().window
        }, open: { [weak owner] url in
            owner?.openExternal([url])
        })
    }

    @objc private func settings() {
        activate()
        owner.commands.showSettings()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
