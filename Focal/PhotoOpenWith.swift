import AppKit
import UniformTypeIdentifiers

@MainActor
final class PhotoOpenWith: NSObject, NSMenuDelegate {
    private unowned let model: Workspace
    private(set) var isOpening = false
    private let chooseDestination: (NSSavePanel) async -> URL?
    private let launch: (URL, URL) async throws -> Void

    init(model: Workspace,
         chooseDestination: (@MainActor (NSSavePanel) async -> URL?)? = nil,
         launch: @escaping @MainActor (URL, URL) async throws -> Void = { file, app in
             _ = try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init())
         }) {
        self.model = model
        self.chooseDestination = chooseDestination ?? { [weak model] panel in
            guard let window = model?.hostWindow, window.attachedSheet == nil else { return nil }
            return await panel.beginSheetModal(for: window) == .OK ? panel.url : nil
        }
        self.launch = launch
    }

    func add(to menu: NSMenu, target: PhotoActionTarget? = nil) {
        let item = menu.addItem(withTitle: "Open With", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: nil)
        item.representedObject = target
        let submenu = NSMenu(title: item.title)
        submenu.delegate = self
        item.submenu = submenu
        item.isEnabled = !isOpening && (target != nil || model.photoActions.activeURL != nil)
    }

    // AppKit doesn't validate items that own a submenu. The File menu calls
    // this when it opens, before we need to look up compatible applications.
    func updateAvailability(in menu: NSMenu, enabled: Bool = true) {
        guard let item = menu.items.first(where: { $0.submenu?.delegate === self }) else { return }
        item.isEnabled = enabled && !isOpening && model.photoActions.activeURL != nil && model.hostWindow?.attachedSheet == nil
    }

    private func snapshot(in menu: NSMenu) -> PhotoActionTarget? {
        guard !isOpening, !model.isEditing,
              let parent = menu.supermenu?.items.first(where: { $0.submenu === menu }), parent.isEnabled else { return nil }
        return parent.representedObject as? PhotoActionTarget ?? model.photoActions.snapshot()
    }

    // Only context menus pin the photo. The long-lived File menu must not
    // keep a security-scoped grant alive after closing a folder or window.
    private struct Choice {
        let application: URL
        let source: URL
        let editedCopy: Bool
    }

    // Avoid asking Launch Services about every app on every key press.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent,
                              target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool { false }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let target = snapshot(in: menu) else { return }
        let workspace = NSWorkspace.shared
        if target.edit != PhotoEdit() {
            menu.addItem(.sectionHeader(title: "Edited Copy (PNG)"))
            addApplications(workspace.urlsForApplications(toOpen: UTType.png),
                            preferred: workspace.urlForApplication(toOpen: UTType.png),
                            source: target.url, editedCopy: true, to: menu)
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "Original"))
        }
        addApplications(workspace.urlsForApplications(toOpen: target.url),
                        preferred: workspace.urlForApplication(toOpen: target.url),
                        source: target.url, editedCopy: false, to: menu)
    }

    private func addApplications(_ urls: [URL], preferred: URL?, source: URL, editedCopy: Bool, to menu: NSMenu) {
        var seen = Set(["app.focal.viewer", Bundle.main.bundleIdentifier?.lowercased()].compactMap { $0 })
        // Launch Services returns the best copy of an application first.
        let applications = ((preferred.map { [$0] } ?? []) + urls).compactMap { url -> (URL, String)? in
            guard let id = Bundle(url: url)?.bundleIdentifier, seen.insert(id.lowercased()).inserted else { return nil }
            let name = FileManager.default.displayName(atPath: url.path)
            return (url, name.hasSuffix(".app") ? String(name.dropLast(4)) : name)
        }.sorted {
            if ($0.0 == preferred) != ($1.0 == preferred) { return $0.0 == preferred }
            return $0.1.localizedStandardCompare($1.1) == .orderedAscending
        }
        if applications.isEmpty {
            menu.addItem(withTitle: "No Compatible Apps", action: nil, keyEquivalent: "").isEnabled = false
        }
        for (url, name) in applications {
            let label = name + (url == preferred ? " (default)" : "") + (editedCopy ? "…" : "")
            let item = menu.addItem(withTitle: label, action: #selector(selectApplication(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = Choice(application: url, source: source, editedCopy: editedCopy)
            item.toolTip = editedCopy ? "Save an edited PNG and open it in \(name)." : "Open the original file in \(name)."
            let icon = NSWorkspace.shared.icon(forFile: url.path).copy() as? NSImage
            icon?.size = NSSize(width: 16, height: 16)
            item.image = icon
        }
    }

    @objc private func selectApplication(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? Choice, let menu = item.menu,
              let target = snapshot(in: menu), target.url == choice.source else { return }
        Task { [model] in
            do {
                try await open(target, in: choice.application, editedCopy: choice.editedCopy)
            } catch {
                model.message("Couldn’t Open Photo", error.localizedDescription)
            }
        }
    }

    func open(_ target: PhotoActionTarget, in application: URL, editedCopy: Bool) async throws {
        guard !isOpening else { throw CatalogError(message: "Wait for the previous photo to open.") }
        isOpening = true
        defer {
            isOpening = false
            withExtendedLifetime(target) {}
        }
        if !editedCopy {
            try await Task.detached(priority: .userInitiated) {
                try target.validateSource()
                guard FileManager.default.isReadableFile(atPath: target.url.path) else { throw ImagePipeline.Failure.unreadable }
            }.value
            try await launch(target.url, application)
            return
        }

        // The other app may save changes long after Focal quits. Give the
        // user a permanent, named copy instead of a disposable temporary file.
        let panel = NSSavePanel()
        panel.title = "Open Edited Copy"
        panel.prompt = "Save and Open"
        panel.message = "Save a copy to open in \(application.deletingPathExtension().lastPathComponent)."
        panel.allowedContentTypes = [.png]
        panel.isExtensionHidden = false
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = target.url.deletingPathExtension().lastPathComponent + " – Edited.png"
        guard let destination = await chooseDestination(panel) else { return }
        let access = ScopedAccess(destination)
        defer { withExtendedLifetime(access) {} }
        let options = ExportOptions(
            includeCameraDetails: model.preferences.object(forKey: ExportPreferenceKey.camera) as? Bool ?? true,
            includeLocation: model.preferences.object(forKey: ExportPreferenceKey.location) as? Bool ?? true
        )
        try await ImagePipeline.shared.export(url: target.url, edit: target.edit, to: destination,
                                              options: options, source: target.requiredSource())
        do {
            try await launch(destination, application)
        } catch {
            throw CatalogError(message: "Saved the copy at \(destination.path). \(error.localizedDescription)")
        }
    }
}
