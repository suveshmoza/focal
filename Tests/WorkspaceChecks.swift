import AppKit
import Foundation

/// Exercises document and library navigation without showing a window or selecting a real folder.
@main
@MainActor
struct WorkspaceChecks {
    private static func require(_ condition: Bool, _ detail: String) throws {
        if !condition { throw CatalogError(message: detail) }
    }

    private static func eventually(_ detail: String, _ predicate: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while !predicate() {
            try require(ProcessInfo.processInfo.systemUptime < deadline, detail)
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    static func main() async throws {
        _ = NSApplication.shared
        let fm = FileManager.default
        let name = "Focal-WorkspaceChecks-" + UUID().uuidString
        let base = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appendingPathComponent(name)
        let root = base.appendingPathComponent("Photos")
        let nested = root.appendingPathComponent("Nested")
        let other = base.appendingPathComponent("Other")
        let db = base.appendingPathComponent("Library.sqlite")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        try fm.createDirectory(at: other, withIntermediateDirectories: true)

        // Every file is a real image so the viewer's neighbor prefetch uses its production path.
        let pixels = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP438DwHwAGgAJ/EEwb4QAAAABJRU5ErkJggg==")!
        func image(_ folder: URL, _ filename: String, _ modified: TimeInterval) throws -> URL {
            let file = folder.appendingPathComponent(filename)
            try pixels.write(to: file)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: modified)], ofItemAtPath: file.path)
            return file
        }
        let two = try image(root, "Photo 2.png", 100)
        let ten = try image(root, "Photo 10.png", 300)
        _ = try image(root, "Photo 32.png", 200)
        let nestedPhoto = try image(nested, "Nested.png", 400)
        _ = try image(root, ".hidden.png", 600)
        let outside = try image(base, "Outside.png", 500)
        let otherPhoto = try image(other, "Other.png", 350)
        try Data().write(to: root.appendingPathComponent("notes.txt"))
        let alias = URL(fileURLWithPath: "/tmp/" + name + "/Photos/Photo 2.png")

        let library = PhotoLibrary(databaseURL: db, watchChanges: false)
        let work = Workspace(library: library)
        work.openExternal(outside)
        try require(work.photo?.lastPathComponent == "Outside.png" && work.needsFolderAccess &&
                    work.total == 1 && library.folders.isEmpty, "External open should precede onboarding.")
        work.step(1)
        try require(!work.canNext && !work.canPrevious && work.position == 0, "Single-file bounds")

        library.addFolders([root, other])
        try await eventually("Library indexing timed out.") { !library.isIndexing }
        try require(library.statusMessage == nil, library.statusMessage ?? "Bookmark creation failed.")
        try require(library.count(in: nil) == 5, "Expected five indexed photos.")
        guard let rootID = library.folders.first(where: { $0.url.lastPathComponent == "Photos" })?.id else {
            throw CatalogError(message: "Missing root.")
        }

        for path in [two, alias] {
            work.openExternal(path)
            try await eventually("Finder siblings missing for " + path.path) { work.total == 3 }
            try require(!work.needsFolderAccess && work.position == 0, "A library ancestor supplies folder access.")
            work.step(-1)
            try require(work.position == 0 && !work.canPrevious, "Previous at start")
            work.step(1)
            try require(work.photo?.lastPathComponent == ten.lastPathComponent && work.position == 1, "Natural filename order")
            for _ in 0..<12 { work.step(1) }
            try require(work.photo?.lastPathComponent == "Photo 32.png" && work.position == 2 && !work.canNext, "Next at end")
            for _ in 0..<12 { work.step(-1) }
            try require(work.photo?.lastPathComponent == two.lastPathComponent, "Rapid previous navigation")
        }

        // Interrupt an in-flight folder listing by opening a different, unapproved file.
        work.openExternal(two)
        work.openExternal(outside)
        try await Task.sleep(nanoseconds: 120_000_000)
        try require(work.photo?.lastPathComponent == "Outside.png" && work.needsFolderAccess &&
                    work.total == 1 && work.position == 0, "Stale listing replaced the new viewer context.")

        work.chooseLibraryFolder(rootID)
        try require(work.libraryView == .allPhotos, "Library opens with the full grid")
        work.changeLibraryView(.years)
        let years = try await library.periods(in: rootID, by: .year)
        try require(years.count == 1 && years[0].count == 4, "Year covers respect the selected folder")
        work.openPeriod(years[0])
        try require(work.libraryView == .months && work.yearToReveal == years[0].start, "Reveal the selected year")
        let months = try await library.periods(in: rootID, by: .month)
        work.openPeriod(months[0])
        try require(work.libraryView == .allPhotos && work.selection == months[0].cover.url &&
                    work.folder == rootID && work.yearToReveal == nil, "Month jump keeps the active folder")
        work.openFromGrid(nestedPhoto)
        try require(work.total == 4 && work.position == 0, "Filtered grid includes its subdirectories.")
        work.step(1)
        try require(work.photo?.lastPathComponent == ten.lastPathComponent && work.selection == work.photo, "Folder grid order and selection")
        work.backToLibrary()
        try require(work.photo == nil && work.folder == rootID && work.selection?.lastPathComponent == ten.lastPathComponent, "Return to library selection")

        work.chooseLibraryFolder(nil)
        work.openFromGrid(nestedPhoto)
        work.step(1)
        try require(work.photo?.lastPathComponent == otherPhoto.lastPathComponent && work.total == 5, "All Photos crosses library folders.")
        work.openExternal(alias)
        try await eventually("Alias siblings did not load before editing.") { work.total == 3 }
        work.beginEditing()
        var recipe = work.edit
        recipe.exposure = 0.25
        work.updateEdit(recipe)
        recipe.exposure = 0.50
        work.updateEdit(recipe)
        recipe.geometry.append(.rotateRight)
        work.updateEdit(recipe)
        work.undo()
        try require(work.edit.geometry.isEmpty && work.edit.exposure == 0.5, "Undo rotation")
        work.undo()
        try require(work.edit == PhotoEdit() && !work.canUndo, "Continuous slider undo")
        work.redo()
        work.redo()
        try require(work.edit == recipe && !work.canRedo, "Redo restores all edits")
        work.step(1)
        try require(work.photo?.lastPathComponent == two.lastPathComponent, "Navigation during editing")
        try require(work.commit() && !work.isEditing, "Commit edits")

        let reopenedLibrary = PhotoLibrary(databaseURL: db, watchChanges: false)
        let reopened = Workspace(library: reopenedLibrary)
        reopened.openExternal(two)
        try require(reopened.edit == recipe, "Edited photo should restore across launch and equivalent /tmp paths.")
        reopened.beginEditing()
        var replacement = reopened.edit
        replacement.saturation = 1.5
        reopened.updateEdit(replacement)
        reopened.cancelEditing()
        try require(reopened.edit == recipe && !reopened.isEditing, "Cancel restores saved adjustments")
        reopened.revert()
        try require(reopened.edit == PhotoEdit() && library.savedEdit(for: alias) == PhotoEdit(), "Revert across aliases")
        try require(try Data(contentsOf: two) == pixels, "Source file changed.")
        try await eventually("Reopened library indexing timed out.") { !reopenedLibrary.isIndexing }
        print("Workspace navigation and editing checks passed.")
    }
}
