import AppKit
import UniformTypeIdentifiers

extension Workspace {
    // Resolve the file when the drag starts. The user can navigate or remove a
    // library folder while another app is still requesting its promised files.
    func dragPhoto(_ url: URL) -> NSPasteboardWriting? {
        guard !isEditing else { return nil }
        let target: PhotoActionTarget
        if photo != nil {
            guard let current = photoActions.snapshot(), current.url == url else { return nil }
            target = current
        } else {
            guard libraryView == .allPhotos, let grant = library.accessCovering(url),
                  let source = ImageSourceVersion(url),
                  let edit = try? library.loadEdit(for: url) else { return nil }
            let animated = library.animationStatus(for: url)
            guard animated != nil || edit == PhotoEdit() else { return nil }
            target = PhotoActionTarget(url: url, source: source, edit: edit, access: [grant], frameIndex: animated == true ? 0 : nil)
        }
        let options = ExportOptions(
            includeCameraDetails: preferences.object(forKey: ExportPreferenceKey.camera) as? Bool ?? true,
            includeLocation: preferences.object(forKey: ExportPreferenceKey.location) as? Bool ?? true
        )
        guard let promise = PhotoPromise(target, options: options) else { return nil }
        let provider = NSFilePromiseProvider(fileType: promise.type.identifier, delegate: promise)
        provider.userInfo = promise // The provider's delegate is weak.
        return provider
    }
}

private final class PhotoPromise: NSObject, NSFilePromiseProviderDelegate {
    private let target: PhotoActionTarget
    private let source: PhotoFileSnapshot
    private let options: ExportOptions
    private var original: Bool { target.transfersOriginal }
    var type: UTType {
        original ? UTType(filenameExtension: target.url.pathExtension) ?? .image : .png
    }

    init?(_ target: PhotoActionTarget, options: ExportOptions) {
        guard let source = try? PhotoFileSnapshot(target) else { return nil }
        self.source = source
        self.target = target
        self.options = options
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        if original { return target.url.lastPathComponent }
        var base = target.url.deletingPathExtension().lastPathComponent
        let suffix = " – Edited.png"
        while base.utf8.count + suffix.utf8.count > NAME_MAX { base.removeLast() }
        return (base.isEmpty ? "Photo" : base) + suffix
    }

    private static let copies: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Focal file promises"
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { Self.copies }

    // No image data or temporary files are created if the drag is cancelled.
    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo destination: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        // A different photo may now occupy the same path.
        do { try source.validate(at: target.url) }
        catch { completionHandler(error); return }
        let access = ScopedAccess(destination)
        if original {
            defer { withExtendedLifetime((target, access)) {} }
            do {
                try ImagePipeline.writeStaged(to: destination, replaceExisting: false) { temp in
                    try FileManager.default.copyItem(at: target.url, to: temp)
                    try target.validateSource()
                }
                completionHandler(nil)
            } catch { completionHandler(error) }
            return
        }
        Task.detached(priority: .userInitiated) { [target, options] in
            defer { withExtendedLifetime((target, access)) {} }
            do {
                try await ImagePipeline.shared.export(url: target.url, edit: target.edit, to: destination,
                                                      options: options, replaceExisting: false, source: target.requiredSource())
                completionHandler(nil)
            } catch { completionHandler(error) }
        }
    }
}
