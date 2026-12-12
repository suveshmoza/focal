import AppKit
import Darwin

/// Pin the directory entry before asking the user. A replacement at the same
/// path must never inherit a pending Rename command.
struct PhotoFileSnapshot: Sendable {
    let url: URL
    private let device: dev_t
    private let inode: ino_t
    private let created: timespec

    init(_ url: URL) throws {
        var info = stat()
        guard url.isFileURL, lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw CatalogError(message: "The original photo is unavailable. Check the file or reconnect its drive.")
        }
        self.url = url
        device = info.st_dev
        inode = info.st_ino
        created = info.st_birthtimespec
    }

    func validate(at location: URL) throws {
        let current = try Self(location)
        guard device == current.device, inode == current.inode,
              created.tv_sec == current.created.tv_sec, created.tv_nsec == current.created.tv_nsec else {
            throw CatalogError(message: "The file at this location has changed.")
        }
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

    /// The file system checks for collisions atomically.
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

@MainActor
final class PhotoFileOperations {
    private unowned let model: Workspace
    private(set) var isBusy = false

    init(model: Workspace) {
        self.model = model
    }

    func rename(_ target: PhotoActionTarget) {
        guard !model.isEditing, !isBusy, let window = NSApp.mainWindow else { return }
        isBusy = true
        Task { [model] in
            defer {
                withExtendedLifetime(target) {}
                isBusy = false
            }
            do {
                let file = try await Task.detached { try PhotoFileSnapshot(target.url) }.value
                guard let name = await askForName(file.url, in: window) else { return }
                let destination = try file.destination(named: name)
                guard destination != file.url else { return }
                let grants = try await authorize([target], in: window)
                guard !model.isEditing else { return }
                try await Task.detached { try file.move(from: file.url, to: destination) }.value
                await record([file.url: destination])
                model.didRenamePhoto(from: file.url, to: destination, access: grants.first)
            } catch is CancellationError {
                return
            } catch {
                model.message("Couldn’t Rename Photo", error.localizedDescription)
            }
        }
    }

    private func record(_ changes: [URL: URL]) async {
        do { try await model.library.recordMoves(changes) }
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
            panel.message = "Choose “\(root.lastPathComponent)” to allow Focal to rename photos."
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

    private func askForName(_ url: URL, in window: NSWindow) async -> String? {
        let alert = NSAlert()
        alert.messageText = "Rename Photo"
        let field = NSTextField(string: url.deletingPathExtension().lastPathComponent)
        field.setAccessibilityLabel("Photo name")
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
}
