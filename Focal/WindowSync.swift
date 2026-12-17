import AppKit

extension Workspace: LibraryObserver {
    var editingPhoto: URL? { isEditing ? photo : nil }

    // The shared index owns durable changes. Each window keeps its own
    // query, selection, editing draft and undo history.
    func libraryDidChange(_ change: PhotoLibrary.Change) {
        switch change {
        case let .edited(url, saved, sender):
            guard sender != ObjectIdentifier(self) else { return }
            fileOperations.discardRotations(for: url)
            receiveSavedEdit(saved, for: url)
        case let .renamed(old, new, access):
            didRenamePhoto(from: old, to: new, access: access)
        case .trashed(let urls):
            didTrashPhotos(urls)
        case .restored(let urls):
            didRestorePhotos(urls)
        case .removedFavorites(let urls):
            didRemoveFavorites(urls)
        case let .removedFromAlbum(id, urls):
            didRemoveFromAlbum(id, urls: urls)
        case .deletedAlbum(let id):
            fileOperations.discardAlbumRemovals(for: id)
            if album == id { returnToAllPhotos() }
        case let .removedFolder(id, access):
            didRemoveFolder(id, access: access)
        }
    }

    func confirmReplacingEdits() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Replace edits saved in another window?"
        alert.informativeText = "Choose Keep Editing to continue with your changes. Cancel in the editor to see the saved version."
        alert.addButton(withTitle: "Keep Editing").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Replace Edits").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
