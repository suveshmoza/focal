import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
func checkOpenWith(_ base: URL) async throws {
    let folder = base.appendingPathComponent("Open With", isDirectory: true).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = folder.appendingPathComponent("Test.png")
    let edited = folder.appendingPathComponent("Test – Edited.png")
    let bitmap = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 0.5)
    bitmap.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
    let output = CGImageDestinationCreateWithURL(source as CFURL, UTType.png.identifier as CFString, 1, nil)!
    let metadata: [CFString: Any] = [
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:16 01:15:00"],
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12, kCGImagePropertyGPSLatitudeRef: "N",
                                        kCGImagePropertyGPSLongitude: 24, kCGImagePropertyGPSLongitudeRef: "E"] as [CFString: Any]
    ]
    CGImageDestinationAddImage(output, bitmap.makeImage()!, metadata as CFDictionary)
    precondition(CGImageDestinationFinalize(output))
    let bytes = try Data(contentsOf: source)
    let suite = "Focal.OpenWith.\(UUID())"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    preferences.set(false, forKey: ExportPreferenceKey.location)
    preferences.set(false, forKey: ExportPreferenceKey.camera)
    let library = PhotoLibrary(databaseURL: folder.appendingPathComponent("Catalog.sqlite"), watchChanges: false)
    let model = Workspace(library: library, preferences: preferences)
    var destination: URL? = edited
    var launches = [(file: URL, app: URL)]()
    let actions = PhotoOpenWith(model: model, chooseDestination: { panel in
        precondition(panel.nameFieldStringValue == edited.lastPathComponent && panel.allowedContentTypes == [.png])
        return destination
    }, launch: { [unowned model] file, app in
        try await Task.sleep(for: .milliseconds(10))
        precondition(model.photoActions.openWith.isOpening, "Keep the window until the destination app accepts the file")
        launches.append((file, app))
    })
    model.photoActions.openWith = actions
    let target = PhotoActionTarget(url: source, edit: PhotoEdit(geometry: [.rotateRight]))
    let context = NSMenu()
    defer { withExtendedLifetime(context) {} }
    actions.add(to: context, target: target)
    let submenu = context.item(withTitle: "Open With")!.submenu!
    actions.menuNeedsUpdate(submenu)
    submenu.update()
    precondition(submenu.items.filter(\.isSectionHeader).map(\.title) == ["Edited Copy (PNG)", "Original"])
    let entries = submenu.items.filter { $0.target === actions }
    precondition(!entries.isEmpty && entries.allSatisfy { $0.image != nil && $0.isEnabled })
    let originals = entries.filter { !$0.title.hasSuffix("…") }
    let copies = entries.filter { $0.title.hasSuffix("…") }
    precondition(!originals.isEmpty && !copies.isEmpty)
    let preferred = NSWorkspace.shared.urlForApplication(toOpen: source)
    if let preferred, Bundle(url: preferred)?.bundleIdentifier?.lowercased() != "app.focal.viewer" {
        precondition(originals[0].title.hasSuffix("(default)"))
    }

    // Drive real menu actions against the stub launcher. No files leave the fixture.
    func select(_ entry: NSMenuItem, expecting file: URL) async throws {
        let count = launches.count
        submenu.performActionForItem(at: submenu.index(of: entry))
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while launches.count == count {
            precondition(ProcessInfo.processInfo.systemUptime < deadline, "The Open With action didn't finish")
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        precondition(launches.last?.file == file)
        precondition(Bundle(url: launches.last!.app)?.bundleIdentifier?.lowercased() != "app.focal.viewer")
    }
    try await select(originals[0], expecting: source)
    try await select(copies[0], expecting: edited)
    let copy = try ImageFile(edited)
    precondition(copy.uprightSize == CGSize(width: 32, height: 64))
    precondition(copy.properties[kCGImagePropertyGPSDictionary] == nil)
    let exif = copy.properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
    precondition(exif?[kCGImagePropertyExifDateTimeOriginal] == nil)
    let pixel = NSBitmapImageRep(data: try Data(contentsOf: edited))!.colorAt(x: 0, y: 0)!
    precondition(abs(pixel.alphaComponent - 0.5) < 0.01)

    let fileMenu = NSMenu()
    defer { withExtendedLifetime(fileMenu) {} }
    model.openExternal(source)
    actions.add(to: fileMenu)
    actions.updateAvailability(in: fileMenu, enabled: false)
    precondition(fileMenu.items[0].isEnabled == false)
    actions.updateAvailability(in: fileMenu)
    let originalOnly = fileMenu.items[0].submenu!
    actions.menuNeedsUpdate(originalOnly)
    originalOnly.update()
    precondition(originalOnly.items.map(\.title) == originals.map(\.title))

    let app = launches[0].app
    destination = nil
    try await actions.open(target, in: app, editedCopy: true)
    destination = source
    do {
        try await actions.open(target, in: app, editedCopy: true)
        preconditionFailure("An edited copy cannot overwrite its original")
    } catch ImagePipeline.Failure.originalDestination {}
    let missing = PhotoActionTarget(url: folder.appendingPathComponent("Missing.png"), edit: PhotoEdit())
    do {
        try await actions.open(missing, in: app, editedCopy: false)
        preconditionFailure("An unavailable original must not be launched")
    } catch ImagePipeline.Failure.unreadable {}
    precondition(!actions.isOpening, "Cancellation or failure left the window busy")
    precondition(launches.count == 2 && (try? Data(contentsOf: source)) == bytes)
    print("Open With menu, file handoff, edited copy, cancellation and source preservation passed.")
}
