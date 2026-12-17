import AppKit

@MainActor
protocol RecentPhotoHistory: AnyObject {
    var maximumRecentDocumentCount: Int { get }
    var recentDocumentURLs: [URL] { get }
    func noteNewRecentDocumentURL(_ url: URL)
    func clearRecentDocuments(_ sender: Any?)
}

extension NSDocumentController: RecentPhotoHistory {}

/// AppKit owns the history and its system-wide size limit. Focal has a
/// programmatic main menu and opens photos without creating NSDocuments.
@MainActor
final class RecentPhotos: NSObject, NSMenuDelegate, NSMenuItemValidation {
    private weak var model: Workspace?
    private var present: (() -> Workspace?)?
    private let controller: any RecentPhotoHistory

    init(model: Workspace? = nil, controller: (any RecentPhotoHistory)? = nil) {
        self.model = model
        self.controller = controller ?? NSDocumentController.shared
    }

    func note(_ url: URL) {
        guard controller.maximumRecentDocumentCount > 0 else { return }
        controller.noteNewRecentDocumentURL(url)
    }

    func menu(present: @escaping () -> Workspace?) -> NSMenu {
        self.present = present
        let menu = NSMenu(title: "Open Recent")
        menu.delegate = self
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let urls = controller.recentDocumentURLs.filter(SupportedPhotoFiles.contains).prefix(controller.maximumRecentDocumentCount)
        let counts = Dictionary(grouping: urls, by: \.lastPathComponent)
        for url in urls {
            let name = url.lastPathComponent
            let label = counts[name]?.count == 1 ? name : "\(name) — \(url.deletingLastPathComponent().path)"
            let item = menu.addItem(withTitle: label, action: #selector(open(_:)), keyEquivalent: "")
            item.toolTip = url.path
            item.target = self
            item.representedObject = url
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        let clear = menu.addItem(withTitle: "Clear Menu", action: #selector(clear(_:)), keyEquivalent: "")
        clear.target = self
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        model?.showingLibrarySheet != true && (item.action != #selector(clear(_:)) || !controller.recentDocumentURLs.isEmpty)
    }

    @objc private func open(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        guard let model = present?() ?? model else { return }
        if withExtendedLifetime(ScopedAccess(url), { FileManager.default.isReadableFile(atPath: url.path) }) {
            model.openExternal(url)
            return
        }
        guard let window = model.hostWindow, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Locate Photo"
        panel.message = "Select “\(url.lastPathComponent)” to reopen it, or reconnect its drive."
        panel.directoryURL = url.deletingLastPathComponent()
        panel.allowedContentTypes = SupportedPhotoFiles.contentTypes
        panel.beginSheetModal(for: window) { [weak model] response in
            if response == .OK, let chosen = panel.url { model?.openExternal(chosen) }
        }
    }

    @objc private func clear(_ sender: NSMenuItem) {
        controller.clearRecentDocuments(sender)
    }
}
