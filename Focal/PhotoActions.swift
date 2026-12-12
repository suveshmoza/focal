import AppKit

/// Capture the photo and its sandbox access before AppKit starts tracking a menu.
struct PhotoActionTarget: Sendable {
    let url: URL
    let edit: PhotoEdit
    private let access: [ScopedAccess]

    init(url: URL, edit: PhotoEdit, access: [ScopedAccess] = []) {
        self.url = url
        self.edit = edit
        self.access = access
    }
}

@MainActor
final class PhotoActions {
    private unowned let model: Workspace
    private var copyTask: Task<Void, Error>?

    init(model: Workspace) {
        self.model = model
    }

    var activeURL: URL? {
        guard !model.isEditing else { return nil }
        if let photo = model.photo { return photo }
        guard model.libraryView == .allPhotos, let url = model.selection,
              model.library.accessCovering(url) != nil else { return nil }
        return url
    }

    func snapshot() -> PhotoActionTarget? {
        guard let url = activeURL else { return nil }
        let edit = model.photo == nil ? model.library.savedEdit(for: url) : model.edit
        return PhotoActionTarget(url: url, edit: edit, access: model.accessForAction(at: url))
    }

    func copyImage(_ target: PhotoActionTarget) {
        let operation = startCopy(target, to: .general)
        Task { [model] in
            do { try await operation.value }
            catch is CancellationError { return }
            catch { model.message("Couldn’t Copy Image", error.localizedDescription) }
        }
    }

    // Another copy, even one made in another app, takes precedence over a slow render.
    func startCopy(_ target: PhotoActionTarget, to pasteboard: NSPasteboard) -> Task<Void, Error> {
        copyTask?.cancel()
        let revision = pasteboard.changeCount
        let operation = Task {
            defer { withExtendedLifetime(target) {} }
            let png = try await ImagePipeline.shared.clipboardPNG(url: target.url, edit: target.edit)
            try Task.checkCancellation()
            guard pasteboard.changeCount == revision else { return }
            pasteboard.clearContents()
            guard pasteboard.setData(png, forType: .png) else {
                throw CatalogError(message: "The clipboard could not accept this image.")
            }
        }
        copyTask = operation
        return operation
    }

    func revealInFinder() {
        guard let target = snapshot() else { return }
        Task { [model] in
            do {
                try await Self.reveal(target) { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
            } catch {
                model.message("Couldn’t Reveal Photo", error.localizedDescription)
            }
        }
    }

    static func reveal(_ target: PhotoActionTarget, select: (URL) -> Void) async throws {
        defer { withExtendedLifetime(target) {} }
        let url = target.url
        let available = await Task.detached {
            FileManager.default.isReadableFile(atPath: url.path)
        }.value
        guard available else {
            throw CatalogError(message: "“\(url.lastPathComponent)” is unavailable. Check the file location or reconnect its drive.")
        }
        select(url)
    }
}
