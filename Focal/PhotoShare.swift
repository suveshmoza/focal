import AppKit
import UniformTypeIdentifiers

enum PhotoShare {
    /// Register a file promise. No decoding, exporting, or file copies during menu tracking.
    static func provider(for target: PhotoActionTarget) -> NSItemProvider {
        let provider = NSItemProvider()
        let original = target.transfersOriginal
        // The exact type of an edited image depends on transparency after cropping.
        let type = original ? UTType(filenameExtension: target.url.pathExtension) ?? .image : UTType.image
        provider.suggestedName = original ? target.url.lastPathComponent : target.url.deletingPathExtension().lastPathComponent + " – Edited"
        provider.registerFileRepresentation(forTypeIdentifier: type.identifier, fileOptions: [], visibility: .all) { completion in
            let progress = Progress(totalUnitCount: 1)
            let task = Task.detached(priority: .userInitiated) {
                defer { withExtendedLifetime(target) {} }
                do {
                    try Task.checkCancellation()
                    let fm = FileManager.default
                    if original {
                        try target.validateSource()
                        guard fm.isReadableFile(atPath: target.url.path) else { throw ImagePipeline.Failure.unreadable }
                        completion(target.url, false, nil)
                    } else {
                        let folder = fm.temporaryDirectory.appendingPathComponent("Focal-Share-\(UUID())", isDirectory: true)
                        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
                        // Without openInPlace, NSItemProvider copies the file during the callback.
                        defer { try? fm.removeItem(at: folder) }
                        let output = try await ImagePipeline.shared.shareCopy(url: target.url, edit: target.edit, in: folder,
                                                                             source: target.requiredSource())
                        try Task.checkCancellation()
                        completion(output, false, nil)
                    }
                } catch { completion(nil, false, error) }
                progress.completedUnitCount = 1
            }
            progress.cancellationHandler = { task.cancel() }
            return progress
        }
        return provider
    }
}
