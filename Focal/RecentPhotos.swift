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

    // Build both menus from AppKit's current list. Keep the original URLs
    // for sandbox access and avoid touching disconnected drives during tracking.
    func entries(limit: Int) -> [(url: URL, title: String)] {
        let count = min(limit, controller.maximumRecentDocumentCount)
        guard count > 0 else { return [] }
        var seen = Set<String>()
        var urls = [URL]()
        for url in controller.recentDocumentURLs {
            guard url.isFileURL, !url.hasDirectoryPath, SupportedPhotoFiles.contains(url),
                  seen.insert(url.standardized.path).inserted else { continue }
            urls.append(url)
            if urls.count == count { break }
        }

        // Use the shortest folder suffix that distinguishes matching names.
        let groups = Dictionary(grouping: urls, by: \.lastPathComponent)
        return urls.map { url in
            let name = url.lastPathComponent
            guard let matches = groups[name], matches.count > 1 else { return (url, name) }
            let parent = url.deletingLastPathComponent()
            let parts = parent.pathComponents
            let others = matches.filter { $0 != url }.map { $0.deletingLastPathComponent().pathComponents }
            for depth in 1..<parts.count {
                let suffix = parts.suffix(depth)
                if !others.contains(where: { $0.suffix(depth) == suffix }) {
                    return (url, "\(name) — \(suffix.joined(separator: "/"))")
                }
            }
            return (url, "\(name) — \(parent.path)")
        }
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
        let photos = entries(limit: .max)
        for (url, title) in photos {
            let item = menu.addItem(withTitle: title, action: #selector(open(_:)), keyEquivalent: "")
            item.toolTip = url.path
            item.target = self
            item.representedObject = url
        }
        if !photos.isEmpty { menu.addItem(.separator()) }
        let clear = menu.addItem(withTitle: "Clear Menu", action: #selector(clear(_:)), keyEquivalent: "")
        clear.target = self
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        model?.showingLibrarySheet != true && (item.action != #selector(clear(_:)) || !controller.recentDocumentURLs.isEmpty)
    }

    @objc private func open(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        guard let model = present?() ?? model else { return }
        Self.reopen(url, present: { model.hostWindow }) { [weak model] in model?.openExternal($0) }
    }

    static func reopen(_ url: URL, present: () -> NSWindow?, open: @escaping (URL) -> Void) {
        guard url.isFileURL, !url.hasDirectoryPath, SupportedPhotoFiles.contains(url) else { return }
        let access = ScopedAccess(url)
        if FileManager.default.isReadableFile(atPath: url.path) {
            withExtendedLifetime(access) { open(url) }
            return
        }
        guard let window = present(), window.attachedSheet == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Locate Photo"
        panel.message = "Select “\(url.lastPathComponent)” to reopen it, or reconnect its drive."
        panel.directoryURL = url.deletingLastPathComponent()
        panel.allowedContentTypes = SupportedPhotoFiles.contentTypes
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let chosen = panel.url { open(chosen) }
        }
    }

    @objc private func clear(_ sender: NSMenuItem) {
        controller.clearRecentDocuments(sender)
    }
}
