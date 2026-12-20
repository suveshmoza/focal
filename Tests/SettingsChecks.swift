import AppKit

@MainActor
func checkSettings() async throws {
    let name = "Focal-Settings-" + UUID().uuidString
    let preferences = UserDefaults(suiteName: name)!
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    defer {
        preferences.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }
    let library = PhotoLibrary(databaseURL: folder.appendingPathComponent("Catalog.sqlite"), watchChanges: false)
    let model = Workspace(library: library, preferences: preferences)
    let thumbnailFolder = folder.appendingPathComponent("Thumbnails")
    let pipeline = ImagePipeline(thumbnailDirectory: thumbnailFolder)
    let photo = folder.appendingPathComponent("Photo.png")
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 64, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    let original = bitmap.representation(using: .png, properties: [:])!
    try original.write(to: photo)
    let edit = PhotoEdit(geometry: [.rotateLeft])
    try library.saveEdit(edit, for: photo)
    _ = try await pipeline.thumbnail(url: photo, modified: .distantPast, edit: edit, pixels: 48)
    let files = try FileManager.default.contentsOfDirectory(at: thumbnailFolder, includingPropertiesForKeys: nil)
    precondition(files.count == 1)
    let usage = try files[0].resourceValues(forKeys: [.fileAllocatedSizeKey, .fileSizeKey])
    let size = usage.fileAllocatedSize ?? usage.fileSize ?? 0
    let settings = SettingsWindow(model: model, pipeline: pipeline)
    guard let window = settings.window, let root = window.contentView else {
        throw CatalogError(message: "Missing settings window")
    }
    defer { settings.close() }
    window.orderBack(nil)
    precondition(window.windowController === settings && window.styleMask.contains(.closable))
    precondition(window.collectionBehavior.contains(.fullScreenAuxiliary))

    // Exercise the actual form controls, even with no library folder enrolled.
    func switches(_ view: NSView) -> [NSSwitch] {
        if let control = view as? NSSwitch { return [control] }
        return view.subviews.flatMap(switches)
    }
    func controls() -> [NSSwitch] {
        switches(root).sorted {
            $0.convert($0.bounds, to: nil).midY > $1.convert($1.bounds, to: nil).midY
        }
    }
    func toggle(_ control: NSSwitch) {
        control.state = control.state == .on ? .off : .on
        precondition(control.sendAction(control.action, to: control.target))
    }
    func expectSwitches(_ states: [NSControl.StateValue]) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        repeat {
            root.layoutSubtreeIfNeeded()
            if controls().map(\.state) == states { return }
            try await Task.sleep(for: .milliseconds(10))
        } while ProcessInfo.processInfo.systemUptime < deadline
        let actual = controls().map(\.state.rawValue)
        throw CatalogError(message: "Expected settings \(states.map(\.rawValue)), got \(actual)")
    }
    try await expectSwitches([.off, .on, .off, .off, .on, .on])
    precondition(!model.viewing.enlargeSmallPhotos)
    // Opting in is local to this preferences suite.
    toggle(controls()[0])
    precondition(model.viewing.showsMenuBarItem && preferences.bool(forKey: "showsMenuBarItem"))
    let isolated = UserDefaults(suiteName: name + "-isolated")!
    precondition(!ViewingPreferences(isolated).showsMenuBarItem)
    let deadline = Date().addingTimeInterval(3)
    while settings.cache.state == .measuring && Date() < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    precondition(size > 0 && settings.cache.state == .ready(size))
    await settings.cache.clear()
    precondition(!settings.cache.clearFailed && settings.cache.state == .ready(0))
    let source = try Data(contentsOf: photo)
    precondition(original == source && library.savedEdit(for: photo) == edit)
    let rebuilt = try await pipeline.thumbnail(url: photo, modified: .distantPast, edit: edit, pixels: 48)
    await settings.cache.refresh()
    precondition(rebuilt.height == 48 && settings.cache.state == .ready(size))
    // Toggle the filmstrip, small photo enlargement and camera details in Settings.
    for control in controls()[2...4] { toggle(control) }
    precondition(model.showsFilmstrip && model.viewing.enlargeSmallPhotos)
    precondition(!ViewingPreferences(isolated).enlargeSmallPhotos)
    let panel = NSSavePanel()
    let export = ExportAccessory(panel: panel, preferences: preferences)
    precondition(export.camera.state == .off && export.location.state == .on && export.quality.integerValue == 94)

    // View menu changes and an accepted export must update an already open window.
    model.showsFilenames = false
    export.location.state = .off
    export.quality.integerValue = 81
    precondition(export.acceptOptions()?.quality == 81)
    try await expectSwitches([.on, .off, .on, .on, .off, .off])
    // Simulate a separate menu bar removal event once the form has
    // rendered its enabled state. The open Settings switch must follow it.
    model.viewing.showsMenuBarItem = false
    try await expectSwitches([.off, .off, .on, .on, .off, .off])
    precondition(!ViewingPreferences(preferences).showsMenuBarItem)
    toggle(controls()[0])
    settings.close()
    model.showsFilenames = true
    settings.window?.orderBack(nil)
    precondition(settings.window === window)
    try await expectSwitches([.on, .on, .on, .on, .off, .off])

    let restored = Workspace(library: library, preferences: preferences)
    precondition(restored.viewing.showsMenuBarItem && restored.showsFilenames && restored.showsFilmstrip)
    precondition(restored.viewing.enlargeSmallPhotos)
    toggle(controls()[3])
    precondition(!ViewingPreferences(preferences).enlargeSmallPhotos)
    let next = ExportAccessory(panel: panel, preferences: restored.preferences)
    precondition(next.quality.integerValue == 81 && next.camera.state == .off && next.location.state == .off)
    print("Settings window, live preferences, export defaults and relaunch checks passed.")
}
