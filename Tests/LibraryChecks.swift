import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

@main
struct LibraryChecks {
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw CatalogError(message: message) }
    }

    @MainActor static func waitUntil(_ condition: () -> Bool, _ message: String, timeout: Double = 12) async throws {
        let start = Date()
        while !condition() {
            try require(Date().timeIntervalSince(start) < timeout, message)
            try await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    static func largeCatalog(_ url: URL) throws {
        let db = try LibraryDatabase(path: url.path)
        let folder = UUID()
        let id = folder.uuidString
        try db.run("INSERT INTO folders VALUES(?, ?, ?)", [.text(id), .text("/test"), .data(Data([0]))])
        try db.exec("""
            WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i<99999)
            INSERT INTO entries(folder,path,modified)
            SELECT '\(id)',printf('/test/IMG_%06d.JPG',i),i/10 FROM n;
            """)
        let start = Date()
        for scope in [nil, Optional(folder)] {
            try require(try db.count(in: scope) == 100_000, "Large catalog count")
            for offset in [0, 50_000, 99_992] {
                let page = try db.page(in: scope, offset: offset, limit: 128)
                try require(page.count == min(128, 100_000 - offset), "Page boundaries")
                try require(try db.index(of: page[0].url.path, in: scope) == offset, "Photo index does not match page")
            }
        }
        let elapsed = Date().timeIntervalSince(start)
        print(String(format: "100,000 rows: 6 pages and reverse lookups in %.3f s", elapsed))
        try require(elapsed < 2, "Large catalog paging exceeded two seconds.")
    }

    static func fixtureJPEG(at url: URL) throws {
        let space = CGColorSpaceCreateDeviceGray()
        guard let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
                                      bytesPerRow: 8, space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let image = context.makeImage(),
              let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CatalogError(message: "Couldn’t construct a JPEG for the archive test.")
        }
        CGImageDestinationAddImage(output, image, nil)
        try require(CGImageDestinationFinalize(output), "Couldn’t save the fixture JPEG.")
    }

    @MainActor static func archive(_ base: URL) async throws {
        let fm = FileManager.default
        let root = base.appendingPathComponent("Archive", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let master = base.appendingPathComponent("master.jpg")
        try fixtureJPEG(at: master)
        for n in 0..<100 {
            let sub = root.appendingPathComponent("Set-\(n)", isDirectory: true)
            try fm.createDirectory(at: sub, withIntermediateDirectories: true)
            let first = sub.appendingPathComponent("0.jpg")
            try fm.copyItem(at: master, to: first)
            for index in 1..<1000 {
                let path = sub.path + "/\(index).jpg"
                guard link(first.path, path) == 0 else {
                    throw CatalogError(message: "Couldn’t link archive fixture: " + String(cString: strerror(errno)))
                }
            }
        }

        let dbURL = base.appendingPathComponent("archive.sqlite")
        let start = ProcessInfo.processInfo.systemUptime
        var lib: PhotoLibrary? = PhotoLibrary(databaseURL: dbURL)
        lib!.addFolders([root])
        try await waitUntil({ !lib!.isIndexing }, "Full archive traversal timed out.", timeout: 240)
        try require(lib!.statusMessage == nil, lib!.statusMessage ?? "Archive scan failed.")
        try require(lib!.count(in: nil) == 100_000, "Archive scan did not find 100k entries.")
        let cold = ProcessInfo.processInfo.systemUptime - start
        lib = nil

        let reopen = ProcessInfo.processInfo.systemUptime
        lib = PhotoLibrary(databaseURL: dbURL)
        let page = lib!.page(in: nil, offset: 0, limit: 128)
        let warm = ProcessInfo.processInfo.systemUptime - reopen
        try require(page.count == 128 && lib!.count(in: nil) == 100_000, "Warm cache did not return its first page.")
        try require(lib!.isIndexing, "Background rescan finished before the warm page was sampled.")
        try await waitUntil({ !lib!.isIndexing }, "Warm archive traversal timed out.", timeout: 240)
        let warmScan = ProcessInfo.processInfo.systemUptime - reopen
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print(String(format: "100k on-disk JPEG paths: cold index %.3f s, warm reopen-to-first-page %.2f ms, warm reconcile %.3f s, process peak RSS %.1f MiB",
                     cold, warm * 1000, warmScan, Double(usage.ru_maxrss) / 1_048_576))
        lib = nil
    }

    static func diskImage(_ args: [String]) throws {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        command.arguments = args
        command.standardOutput = FileHandle.nullDevice
        try command.run()
        command.waitUntilExit()
        try require(command.terminationStatus == 0, "hdiutil " + (args.first ?? "") + " failed.")
    }

    @MainActor static func reconnectVolume(_ base: URL) async throws {
        let image = base.appendingPathComponent("Archive.dmg")
        let mount = base.appendingPathComponent("Mount", isDirectory: true)
        try diskImage(["create", "-size", "32m", "-fs", "HFS+", "-volname", "Focal-Test-Archive", image.path])
        func attach() throws { try diskImage(["attach", "-nobrowse", "-mountpoint", mount.path, image.path]) }
        try attach()
        var mounted = true
        defer { if mounted { try? diskImage(["detach", mount.path]) } }
        let folder = mount.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try fixtureJPEG(at: folder.appendingPathComponent("Photo.jpg"))
        let lib = PhotoLibrary(databaseURL: base.appendingPathComponent("volume.sqlite"))
        lib.addFolders([folder])
        try await waitUntil({ !lib.isIndexing && lib.count(in: nil) == 1 }, "Volume was not indexed.")
        let original = lib.folders.first!.id
        try diskImage(["detach", mount.path])
        mounted = false
        try await waitUntil({ lib.folders.first?.isAvailable == false && lib.count(in: nil) == 1 }, "Disconnected volume lost its cached index or stayed available.")
        try attach()
        mounted = true
        try await waitUntil({ lib.folders.first?.isAvailable == true && lib.count(in: nil) == 1 }, "Volume failed to reconnect at its original mount path.")
        try require(lib.folders.first?.id == original, "Remount replaced the watched folder.")
        lib.removeFolder(original)
        print("Disk-image detach and same-path remount verified.")
    }

    @MainActor static func main() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("Focal-LibraryChecks-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        if CommandLine.arguments.contains("--archive") {
            try await archive(base)
            return
        }
        if CommandLine.arguments.contains("--volume") {
            try await reconnectVolume(base)
            return
        }
        let root = base.appendingPathComponent("Photos", isDirectory: true)
        let sub = root.appendingPathComponent("Day", isDirectory: true)
        let hidden = root.appendingPathComponent(".hidden", isDirectory: true)
        let package = root.appendingPathComponent("Other.app", isDirectory: true)
        for folder in [sub, hidden, package] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let oldest = root.appendingPathComponent("1.jpg")
        let newest = sub.appendingPathComponent("2.PNG")
        for file in [oldest, newest, hidden.appendingPathComponent("hidden.jpg"), package.appendingPathComponent("skip.jpg"),
                     root.appendingPathComponent("notes.txt")] {
            try Data([1]).write(to: file)
        }
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 10)], ofItemAtPath: oldest.path)
        let dbURL = base.appendingPathComponent("test.sqlite")
        var library: PhotoLibrary? = PhotoLibrary(databaseURL: dbURL, watchChanges: false)
        library!.addFolders([root, sub, root])
        try await waitUntil({ !library!.isIndexing }, "Initial scan timed out.")
        try require(library!.statusMessage == nil, library!.statusMessage ?? "Initial scan")
        try require(library!.folders.count == 2, "Unique root and nested root.")
        let rootID = library!.folders[0].id
        let subID = library!.folders[1].id
        try require(library!.count(in: nil) == 2 && library!.count(in: subID) == 1, "Overlapping roots and skipped files")
        try require(library!.page(in: nil, offset: 0, limit: 2).first?.url.lastPathComponent == "2.PNG", "Date order")
        try require(library!.index(of: oldest, in: rootID) == 1, "Find index")
        try require(library!.containsAuthorized(newest) && !library!.containsAuthorized(base), "Authorization covers descendants only")
        var edit = PhotoEdit()
        edit.exposure = 0.5
        let alias = base.appendingPathComponent("Day-link", isDirectory: true)
        try fm.createSymbolicLink(at: alias, withDestinationURL: sub)
        let linked = alias.appendingPathComponent(newest.lastPathComponent)
        try library!.saveEdit(edit, for: linked)
        try require(library!.savedEdit(for: newest) == edit, "A linked path must identify the same photo.")
        library = nil
        library = PhotoLibrary(databaseURL: dbURL, watchChanges: false)
        try await waitUntil({ !library!.isIndexing }, "Restored library scan timed out.")
        try require(library!.folders.allSatisfy(\.isAvailable), library!.statusMessage ?? "Folders did not restore.")
        try require(library!.savedEdit(for: newest) == edit, "Edit did not persist.")
        try library!.saveEdit(PhotoEdit(), for: newest)
        try require(library!.savedEdit(for: newest) == PhotoEdit(), "Reset edit")
        library!.removeFolder(rootID)
        try require(library!.count(in: nil) == 1 && fm.fileExists(atPath: oldest.path), "Removing a folder touches only its membership.")
        let moved = base.appendingPathComponent("Moved", isDirectory: true)
        try fm.moveItem(at: sub, to: moved)
        library!.reconnect(subID, to: moved)
        try await waitUntil({ !library!.isIndexing }, "Reconnected scan timed out.")
        try require(library!.count(in: subID) == 1 && library!.index(of: moved.appendingPathComponent("2.PNG"), in: subID) == 0, "Reconnect")
        library = nil
        try fm.removeItem(at: moved)
        library = PhotoLibrary(databaseURL: dbURL, watchChanges: false)
        try require(library!.folders.count == 1 && !library!.folders[0].isAvailable, "Unavailable root must remain listed.")
        try require(library!.count(in: nil) == 1, "Disconnecting a root must keep its index.")
        library!.removeFolder(subID)
        try require(library!.count(in: nil) == 0 && library!.folders.isEmpty, "Last root removed.")
        try largeCatalog(base.appendingPathComponent("large.sqlite"))
        if CommandLine.arguments.contains("--events") {
            let watched = PhotoLibrary(databaseURL: base.appendingPathComponent("watch.sqlite"))
            watched.addFolders([root])
            try await waitUntil({ !watched.isIndexing }, "Watched library timed out.")
            let extra = root.appendingPathComponent("watched.heic")
            try Data([1]).write(to: extra)
            try await waitUntil({ watched.count(in: nil) == 2 }, "Filesystem insertion wasn't observed.")
            try fm.removeItem(at: extra)
            try await waitUntil({ watched.count(in: nil) == 1 }, "Filesystem deletion wasn't observed.")
            let nested = root.appendingPathComponent("Nested", isDirectory: true)
            try fm.createDirectory(at: nested, withIntermediateDirectories: true)
            let nestedPhoto = nested.appendingPathComponent("x.jpg")
            try Data([0]).write(to: nestedPhoto)
            try await waitUntil({ watched.count(in: nil) == 2 }, "New subdirectory wasn't indexed.")
            let packagePhoto = package.appendingPathComponent("new.jpg")
            try Data([0]).write(to: packagePhoto)
            try fm.removeItem(at: nested)
            try await waitUntil({ watched.count(in: nil) == 1 }, "Removed subdirectory or skipped package wasn't reconciled.")
            print("Recursive filesystem changes verified.")
        }
        print("Library checks passed.")
    }
}
