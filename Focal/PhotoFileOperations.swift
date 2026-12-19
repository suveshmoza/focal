import AppKit
import Darwin

/// Pin the directory entry before requesting access. A replacement at the same
/// path must never inherit a pending Rename, Move to Trash or Undo command.
struct PhotoFileSnapshot: Sendable {
    let url: URL
    let version: ImageSourceVersion

    init(_ url: URL) throws {
        guard let version = ImageSourceVersion(url) else {
            throw CatalogError(message: "The original photo is unavailable. Check the file or reconnect its drive.")
        }
        self.url = url
        self.version = version
    }

    init(_ target: PhotoActionTarget) throws {
        url = target.url
        version = try target.requiredSource()
        try version.validate(at: url)
    }

    func validate(at location: URL) throws {
        guard try matches(Self(location)) else {
            throw CatalogError(message: "The file at this location has changed.")
        }
    }

    func matches(_ current: Self) -> Bool {
        version.sameFile(as: current.version)
    }

    func destination(named name: String) throws -> URL {
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let filename = base + "." + url.pathExtension
        guard !base.isEmpty, !base.hasPrefix("."), !base.contains("/"), !base.contains(":"),
              base.rangeOfCharacter(from: .controlCharacters) == nil, filename.utf8.count <= NAME_MAX else {
            throw CatalogError(message: "Choose a shorter name without a leading period, slash or colon.")
        }
        return url.deletingLastPathComponent().appendingPathComponent(filename, isDirectory: false)
    }

    /// The file system checks for collisions atomically, including during Undo.
    func move(from source: URL, to destination: URL) throws {
        try validate(at: source)
        guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            if code == EEXIST {
                throw CatalogError(message: "“\(destination.lastPathComponent)” already exists in this folder.")
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }
}

struct PhotoTrashBatch: Sendable {
    struct Item: Sendable {
        let file: PhotoFileSnapshot
        let trash: ScopedAccess
    }

    let items: [Item]
    let grants: [ScopedAccess]

    var moves: [URL: URL] {
        Dictionary(uniqueKeysWithValues: items.map { ($0.file.url, $0.trash.url) })
    }

    func restore() -> (moves: [URL: URL], failures: [String]) {
        var restored = [URL: URL]()
        var failures = [String]()
        for item in items {
            do {
                try item.file.move(from: item.trash.url, to: item.file.url)
                restored[item.trash.url] = item.file.url
            } catch {
                failures.append("\(item.file.url.path) — \(error.localizedDescription)")
            }
        }
        return (restored, failures)
    }
}

@MainActor
final class PhotoFileOperations: ObservableObject {
    private struct Rotation {
        let file: PhotoFileSnapshot
        var target: PhotoActionTarget
        let direction: PhotoEdit.QuarterTurn
    }

    private enum UndoStep {
        case rotation(Rotation)
        case trash(PhotoTrashBatch)
        case albumRemoval(UUID, [AlbumMember])
    }

    private unowned let model: Workspace
    private var undoStack = [UndoStep]()
    @Published private(set) var trashProgress: (deleted: Int, total: Int)?
    private var dismissProgress: Task<Void, Never>?
    private(set) var isBusy = false
    var canUndo: Bool { !isBusy && !model.isEditing && !model.albumActions.isUpdating && !undoStack.isEmpty }
    var undoTitle: String {
        guard canUndo, let step = undoStack.last else { return "Undo" }
        switch step {
        case .trash: return "Undo Move to Trash"
        case .albumRemoval: return "Undo Remove from Album"
        case .rotation(let rotation): return rotation.direction == .left ? "Undo Rotate Left" : "Undo Rotate Right"
        }
    }

    init(model: Workspace) {
        self.model = model
    }

    func rotate(_ target: PhotoActionTarget, _ direction: PhotoEdit.QuarterTurn) {
        guard !model.isEditing, !isBusy else { return }
        do {
            let file = try PhotoFileSnapshot(target)
            guard try model.library.loadEdit(for: target.url) == target.edit else {
                throw CatalogError(message: "The adjustments have changed. Reopen the photo and try again.")
            }
            try model.saveRotation(target.edit.rotated(direction), for: target.url, source: file.version)
            undoStack.append(.rotation(Rotation(file: file, target: target, direction: direction)))
        } catch { model.message("Couldn’t Rotate Photo", error.localizedDescription) }
    }

    func retargetRotations(from old: URL, to new: URL, access: ScopedAccess?) {
        guard !undoStack.isEmpty, let renamed = try? PhotoFileSnapshot(new) else { return }
        for index in undoStack.indices {
            guard case .rotation(var rotation) = undoStack[index], rotation.target.url == old,
                  rotation.file.matches(renamed) else { continue }
            rotation.target = PhotoActionTarget(url: new, source: rotation.file.version, edit: rotation.target.edit,
                                                access: access.map { [$0] } ?? rotation.target.access)
            undoStack[index] = .rotation(rotation)
        }
    }

    func discardRotations(for url: URL) {
        guard !undoStack.isEmpty, let current = try? PhotoFileSnapshot(url) else { return }
        undoStack.removeAll {
            guard case .rotation(let rotation) = $0 else { return false }
            return rotation.target.url == url && rotation.file.matches(current)
        }
    }

    func recordAlbumRemoval(_ members: [AlbumMember], from album: UUID) {
        undoStack.append(.albumRemoval(album, members))
    }

    func discardAlbumRemovals(for album: UUID) {
        undoStack.removeAll { step in
            if case .albumRemoval(let id, _) = step { return id == album }
            return false
        }
    }

    func rename(_ target: PhotoActionTarget) {
        guard !model.isEditing, !isBusy, let window = model.hostWindow else { return }
        isBusy = true
        Task { [model] in
            defer {
                withExtendedLifetime(target) {}
                isBusy = false
            }
            do {
                let file = try await Task.detached { try PhotoFileSnapshot(target) }.value
                let reservation = try model.library.beginMoving([file.url])
                defer { model.library.endMoving(reservation) }
                guard let name = await askForName(file.url, in: window) else { return }
                let destination = try file.destination(named: name)
                guard destination != file.url else { return }
                let grants = try await authorize([target], in: window)
                guard !model.isEditing else { return }
                try await Task.detached { try file.move(from: file.url, to: destination) }.value
                await record([file.url: destination])
                model.library.notify(.renamed(file.url, destination, grants.first))
            } catch is CancellationError {
                return
            } catch {
                model.message("Couldn’t Rename Photo", error.localizedDescription)
            }
        }
    }

    func trash(_ target: PhotoActionTarget) {
        trash(count: 1) { _ in target }
    }

    // A grid selection only needs file identities and access, not saved edits
    // or animation metadata for every photo in the library.
    func trash(_ selection: PhotoSelection, access: [ScopedAccess]) {
        trash(count: selection.count) { PhotoActionTarget(url: selection.urls[$0], edit: PhotoEdit(), access: access) }
    }

    private func trash(count: Int, targetAt: @escaping @Sendable (Int) -> PhotoActionTarget) {
        guard !model.isEditing, !isBusy, count > 0, let window = model.hostWindow else { return }
        isBusy = true
        dismissProgress?.cancel()
        trashProgress = count > 1 ? (0, count) : nil
        Task { [model] in
            defer {
                withExtendedLifetime(targetAt) {}
                isBusy = false
                finishTrashProgress()
            }
            // Resolve one permission request per distinct parent off the main
            // thread. A Select All command can include an entire archive.
            let (files, parents, unavailable, requested) = await Task.detached {
                var files = [PhotoFileSnapshot]()
                var parents = [PhotoActionTarget]()
                var failures = [String]()
                var seen = Set<URL>()
                var directories = Set<URL>()
                for index in 0..<count {
                    let target = targetAt(index)
                    guard seen.insert(target.url).inserted else { continue }
                    do {
                        files.append(try PhotoFileSnapshot(target))
                        if directories.insert(target.url.deletingLastPathComponent()).inserted {
                            parents.append(target)
                        }
                    } catch { failures.append("\(target.url.path) — \(error.localizedDescription)") }
                }
                return (files, parents, failures, seen)
            }.value
            var failures = unavailable
            if !files.isEmpty {
                do {
                    let reservation = try model.library.beginMoving(requested)
                    defer { model.library.endMoving(reservation) }
                    guard !model.isEditing else { return }
                    let grants = try await authorize(parents, in: window)
                    guard !model.isEditing else { return }
                    let (batch, errors) = await Self.recycle(files, grants: grants, progress: { deleted in
                        if requested.count > 1 { self.trashProgress = (deleted, requested.count) }
                    })
                    failures.append(contentsOf: errors)
                    await didRecycle(batch)
                } catch is CancellationError {
                    return
                } catch {
                    failures.append(error.localizedDescription)
                }
            }
            report(failures, title: "Couldn’t Move \(failures.count == 1 ? "Photo" : "Photos") to Trash")
        }
    }

    private func finishTrashProgress() {
        guard let progress = trashProgress else { return }
        guard progress.deleted > 0 else { trashProgress = nil; return }
        // Let even very fast batches show their final count without blocking Undo.
        dismissProgress = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { self?.trashProgress = nil }
        }
    }

    func didRecycle(_ batch: PhotoTrashBatch) async {
        guard !batch.items.isEmpty else { return }
        let moves = await Task.detached { batch.moves }.value
        model.retainSessionGrants(batch.grants)
        undoStack.append(.trash(batch))
        await record(moves, trashing: true)
        model.library.notify(.trashed(Set(moves.keys)))
    }

    func undo() {
        do { try undoLastStep() }
        catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t Undo Rotation"
            alert.informativeText = error.localizedDescription + "\n\nKeep this step to try again later, or skip it to undo earlier actions."
            alert.addButton(withTitle: "Keep")
            alert.addButton(withTitle: "Skip Rotation")
            if alert.runModal() == .alertSecondButtonReturn { undoStack.removeLast() }
        }
    }

    func undoLastStep() throws {
        guard canUndo, let step = undoStack.last else { return }
        switch step {
        case .rotation(let rotation):
            let target = rotation.target
            try rotation.file.validate(at: target.url)
            guard try model.library.loadEdit(for: target.url) == target.edit.rotated(rotation.direction) else {
                throw CatalogError(message: "The photo’s adjustments have changed since the rotation.")
            }
            try model.saveRotation(target.edit, for: target.url, source: rotation.file.version)
        case .trash(let batch): restore(batch)
        case .albumRemoval(let album, let members):
            isBusy = true
            model.actionNotice = nil
            Task { [model] in
                defer { isBusy = false }
                do {
                    let restored = try await model.library.restorePhotos(members, to: album)
                    if restored != members.count {
                        model.message("Some Photos Were Skipped", "Focal could only restore photos it could still identify in the library.")
                    }
                } catch {
                    undoStack.append(step)
                    model.message("Couldn’t Restore Photos to Album", error.localizedDescription)
                }
            }
        }
        undoStack.removeLast()
    }

    private func restore(_ batch: PhotoTrashBatch) {
        dismissProgress?.cancel()
        trashProgress = nil
        isBusy = true
        Task { [model] in
            defer {
                withExtendedLifetime(batch) {}
                isBusy = false
            }
            let result = await Task.detached { batch.restore() }.value
            if !result.moves.isEmpty {
                await record(result.moves)
                model.library.notify(.restored(Array(result.moves.values)))
            }
            report(result.failures, title: "Couldn’t Restore All Photos",
                   hint: "Open Trash in Finder, select the remaining photos and choose File → Put Back.")
        }
    }

    private func record(_ changes: [URL: URL], trashing: Bool = false) async {
        do { try await model.library.recordMoves(changes, trashing: trashing) }
        catch { model.message("Files Moved, but Library Update Failed", error.localizedDescription) }
    }

    /// Request one grant per affected library root or external parent. Resolve
    /// every request before changing the first file, so Cancel has no file effects.
    private func authorize(_ targets: [PhotoActionTarget], in window: NSWindow) async throws -> [ScopedAccess] {
        let library = model.library
        var grants = [ScopedAccess]()
        var roots = Set<ObjectIdentifier>()
        for (index, target) in targets.enumerated() {
            if index.isMultiple(of: 256) { await Task.yield() }
            let parent = target.url.deletingLastPathComponent()
            if let grant = library.writableAccessCovering(target.url) {
                if roots.insert(ObjectIdentifier(grant)).inserted { grants.append(grant) }
                continue
            }
            let folder = library.folders.first { $0.isAvailable && pathIsWithin(target.url.path, directory: $0.url.path) }
            if folder == nil, let grant = target.access.first(where: { $0.url.standardizedFileURL.path == parent.path }),
               FileManager.default.isWritableFile(atPath: parent.path) {
                grants.append(grant)
                continue
            }
            let root = folder?.url ?? parent
            let panel = NSOpenPanel()
            panel.title = "Allow Changes to Photos"
            panel.message = "Choose “\(root.lastPathComponent)” to allow Focal to rename photos or move them to Trash."
            panel.prompt = "Allow Changes"
            panel.directoryURL = root
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = false
            guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { throw CancellationError() }
            let grant = ScopedAccess(url)
            guard url.resolvingSymlinksInPath().standardizedFileURL.path == root.path else {
                throw CatalogError(message: "Choose the folder “\(root.path)” to allow changes.")
            }
            guard FileManager.default.isWritableFile(atPath: root.path) else {
                throw CatalogError(message: "Focal can’t make changes in “\(root.path)”. Check the folder permissions.")
            }
            if let folder {
                let upgraded = try library.upgradeAccess(for: folder.id, using: url)
                roots.insert(ObjectIdentifier(upgraded))
                grants.append(upgraded)
            } else {
                grants.append(grant)
            }
        }
        return grants
    }

    // Aim for 16 updates on ordinary selections. Cap larger groups so a slow
    // volume doesn't hold up the first count for an entire archive.
    static func recycle(_ files: [PhotoFileSnapshot], grants: [ScopedAccess],
                        progress: @MainActor (Int) -> Void = { _ in },
                        using recycler: @MainActor ([URL]) async -> ([URL: URL], String?) = recycleURLs)
        async -> (PhotoTrashBatch, [String]) {
        let size = min(256, max(1, (files.count + 15) / 16))
        var items = [PhotoTrashBatch.Item]()
        var failures = [String]()
        for start in stride(from: 0, to: files.count, by: size) {
            let group = files[start..<min(start + size, files.count)]
            let (moved, errors) = await recycleGroup(group, using: recycler)
            items.append(contentsOf: moved)
            failures.append(contentsOf: errors)
            if !moved.isEmpty { progress(items.count) }
        }
        return (PhotoTrashBatch(items: items, grants: grants), failures)
    }

    // Validate each group just before its move. Keep Finder's actual Trash
    // destinations even when some files in the group failed.
    private static func recycleGroup(_ files: ArraySlice<PhotoFileSnapshot>,
                                     using recycler: @MainActor ([URL]) async -> ([URL: URL], String?))
        async -> ([PhotoTrashBatch.Item], [String]) {
        let (valid, urls, errors) = await Task.detached {
            var valid = [PhotoFileSnapshot]()
            var errors = [String]()
            for file in files {
                do {
                    try file.version.validate(at: file.url)
                    valid.append(file)
                } catch {
                    errors.append("\(file.url.path) — \(error.localizedDescription)")
                }
            }
            return (valid, valid.map(\.url), errors)
        }.value
        guard !valid.isEmpty else { return ([], errors) }
        let (moved, failure) = await recycler(urls)
        return await Task.detached {
            var failures = errors
            var items = [PhotoTrashBatch.Item]()
            // Finder can canonicalize the source (e.g. /tmp → /private/tmp).
            // Preserve the actual, potentially scoped Trash URL unmodified.
            var aliases: [URL: URL]?
            var directories = [URL: URL]()
            func canonical(_ source: URL) -> URL {
                // The source no longer exists. Resolve its parent separately.
                let parent = source.deletingLastPathComponent()
                let root = directories[parent] ?? parent.resolvingSymlinksInPath().standardizedFileURL
                directories[parent] = root
                return root.appendingPathComponent(source.lastPathComponent, isDirectory: false)
            }
            func destination(for url: URL) -> URL? {
                if let exact = moved[url] { return exact }
                if aliases == nil {
                    aliases = [:]
                    for (source, destination) in moved {
                        aliases?[canonical(source)] = destination
                    }
                }
                return aliases?[canonical(url)]
            }
            for file in valid {
                if let destination = destination(for: file.url) {
                    items.append(.init(file: file, trash: ScopedAccess(destination)))
                } else {
                    failures.append("\(file.url.path) — \(failure ?? "Couldn’t move this photo to Trash.")")
                }
            }
            return (items, failures)
        }.value
    }

    private static func recycleURLs(_ urls: [URL]) async -> ([URL: URL], String?) {
        #if FOCAL_UI_TESTS
        await FocalUITestScene.recycle(urls)
        #else
        await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle(urls) { moved, error in
                continuation.resume(returning: (moved, error?.localizedDescription))
            }
        }
        #endif
    }

    private func askForName(_ url: URL, in window: NSWindow) async -> String? {
        let alert = NSAlert()
        alert.messageText = VideoFile.contains(url) ? "Rename Video" : "Rename Photo"
        let field = NSTextField(string: url.deletingPathExtension().lastPathComponent)
        field.setAccessibilityLabel("File name")
        field.lineBreakMode = .byTruncatingMiddle
        // NSAlert fits an accessory stack to its minimum width. Reserve room
        // for entering a new name even if the current name is a single letter.
        field.widthAnchor.constraint(equalToConstant: 248).isActive = true
        let suffix = NSTextField(labelWithString: "." + url.pathExtension)
        suffix.textColor = .secondaryLabelColor
        let row = NSStackView(views: [field, suffix])
        row.orientation = .horizontal
        row.spacing = 4
        row.setFrameSize(row.fittingSize)
        alert.accessoryView = row
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard await alert.beginSheetModal(for: window) == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    private func report(_ failures: [String], title: String, hint: String? = nil) {
        guard !failures.isEmpty else { return }
        let details = failures.joined(separator: "\n")
        if failures.count <= 3 {
            model.message(title, [hint, details].compactMap { $0 }.joined(separator: "\n\n"))
            return
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = hint ?? "\(failures.count.formatted()) photos couldn’t be moved."
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 145))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.string = details
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: "OK")
        if let window = model.hostWindow { alert.beginSheetModal(for: window) }
        else { alert.runModal() }
    }
}
