import AppKit

extension PhotoActionChecks {
    @MainActor static func checkFrameActions(_ base: URL) async throws {
        let root = base.appendingPathComponent("Animations", isDirectory: true).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let gif = root.appendingPathComponent("First.gif")
        let webp = root.appendingPathComponent("Second.WebP")
        try AnimationFixture.gif().write(to: gif)
        try AnimationFixture.webp().write(to: webp)
        let database = base.appendingPathComponent("Animation.sqlite")
        let name = "Focal.Frame." + UUID().uuidString
        let preferences = UserDefaults(suiteName: name)!
        defer { preferences.removePersistentDomain(forName: name) }
        let library = PhotoLibrary(databaseURL: database, watchChanges: false)
        let model = Workspace(library: library, preferences: preferences)
        let actions = model.photoActions
        library.addFolders([root])
        func wait(_ condition: () -> Bool) async throws {
            let until = Date().addingTimeInterval(5)
            while !condition() {
                guard Date() < until else { throw CatalogError(message: "Animation setup timed out") }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        try await wait { !library.isIndexing }
        let rows = library.page(in: LibraryQuery(), offset: 0, limit: 3)
        precondition(rows.count == 2 && rows.allSatisfy(\.isAnimated))
        model.selection = gif
        let menu = actions.contextMenu(for: gif)!
        menu.update()
        precondition(menu.item(withTitle: "Rotate Left")?.isEnabled == false)
        precondition(menu.item(withTitle: "Edit Current Frame…")?.isEnabled == true)
        precondition(menu.item(withTitle: "Export Current Frame…")?.isEnabled == true)
        actions.perform(.rotateRight)
        precondition(library.savedEdit(for: gif) == PhotoEdit() && actions.snapshot()?.frameIndex == 0)
        let targets = try await actions.targets(for: PhotoSelection(urls: [gif, webp]), access: model.accessForAction(at: gif))
        precondition(targets.map(\.frameIndex) == [0, 0])

        // Use small on-screen frames. All action outputs must use the full 24 × 16 canvas.
        func capture(_ url: URL) async throws -> PhotoActionTarget {
            model.openExternal(url)
            let current = model.photo!
            model.playback.load(url: current, pixels: 12, autoplay: true, access: model.accessForAction(at: current)) {
                _, index, _ in
                if index == 2 { model.playback.pause() }
            }
            try await wait { model.playback.frameIndex == 2 }
            precondition(model.playback.frame?.width == 12)
            let snapshot = actions.snapshot()!
            precondition(snapshot.frameIndex == 2)
            return snapshot
        }
        func verifyLast(_ data: Data) {
            let bitmap = NSBitmapImageRep(data: data)!
            precondition(bitmap.pixelsWide == 24 && bitmap.pixelsHigh == 16)
            precondition(bitmap.colorAt(x: 12, y: 8)!.alphaComponent < 0.05)
            precondition(bitmap.colorAt(x: 20, y: 8)!.usingColorSpace(.sRGB)!.blueComponent > 0.9)
        }
        let last = try await capture(gif)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let copying = actions.startCopy(last, to: board)
        model.openExternal(webp)
        try await copying.value
        precondition(model.actionNotice == "Copied First.gif")
        verifyLast(board.data(forType: .png)!)
        let printJob = try await PhotoPrinting.operation(for: last)
        let printed = (printJob.view as! NSImageView).image!
        verifyLast(printed.tiffRepresentation!)
        let frame = base.appendingPathComponent("Selected.png")
        try await ImagePipeline.shared.export(url: last.url, edit: last.edit, to: frame, frameIndex: last.frameIndex)
        verifyLast(try Data(contentsOf: frame))
        let report = await BatchExport.run([last], to: base, format: .png, options: ExportOptions())
        precondition(report.saved == 1)
        let first = NSBitmapImageRep(data: try Data(contentsOf: base.appendingPathComponent("First.png")))!
        precondition(first.colorAt(x: 12, y: 8)!.usingColorSpace(.sRGB)!.redComponent > 0.9)

        let webFrame = try await capture(webp)
        let copy = base.appendingPathComponent("Frame.png")
        try await model.editFrame(webFrame, to: copy, cropImmediately: true)
        precondition(model.isEditing && model.isCropping && model.photo == copy.resolvingSymlinksInPath())
        verifyLast(try Data(contentsOf: copy))
        model.cancelEditing()
        model.backToLibrary()

        let edit = PhotoEdit(geometry: [.rotateLeft])
        try library.saveEdit(edit, for: webp)
        model.selection = webp
        let db = try LibraryDatabase(path: database.path)
        try db.run("UPDATE photos SET animated=NULL WHERE path=?", [.text(webp.path)])
        precondition(actions.snapshot() == nil && model.dragPhoto(webp) == nil)
        let pending = try await actions.targets(for: PhotoSelection(urls: [gif, webp]), access: [])
        precondition(pending.allSatisfy { $0.frameIndex == 0 && $0.transfersOriginal })
        try db.run("UPDATE photos SET animated=1 WHERE path=?", [.text(webp.path)])
        let legacy = actions.snapshot()!
        precondition(legacy.frameIndex == 0 && legacy.edit == edit)
        let shared = try await sharedBytes(PhotoShare.provider(for: legacy))
        precondition(shared == AnimationFixture.webp())
        let drag = model.dragPhoto(webp) as! NSFilePromiseProvider
        precondition(drag.delegate!.filePromiseProvider(drag, fileNameForType: drag.fileType) == webp.lastPathComponent)
        model.openFromGrid(webp)
        model.playback.load(url: webp, pixels: 12, autoplay: false) { _, _, _ in }
        try await wait { model.playback.isPrepared }
        model.toggleImagePlayback()
        precondition(model.playingOriginal && actions.snapshot()?.edit == PhotoEdit())
        model.playingOriginal = false
        precondition(!model.playback.isPlaying && actions.snapshot()?.edit == edit)
        model.backToLibrary()
        precondition(library.savedEdit(for: webp) == edit)
        precondition((try? Data(contentsOf: gif)) == AnimationFixture.gif())
        precondition((try? Data(contentsOf: webp)) == AnimationFixture.webp())
        print("Animation badges, current-frame actions, batch export, legacy edits and original files passed.")
    }
}
