import AppKit

@MainActor
final class PhotoPrinting: NSObject {
    private(set) var isBusy = false

    func printPhoto(_ target: PhotoActionTarget, model: Workspace) {
        guard !isBusy, !model.isEditing, let window = model.hostWindow, window.attachedSheet == nil else { return }
        isBusy = true
        Task {
            do {
                let operation = try await Self.operation(for: target)
                guard window.isVisible, window.attachedSheet == nil, !model.isEditing else {
                    isBusy = false
                    return
                }
                operation.runModal(for: window, delegate: self, didRun: #selector(finished(_:success:contextInfo:)),
                                   contextInfo: nil)
            } catch {
                isBusy = false
                if window.isVisible, !(error is CancellationError) {
                    model.message("Couldn’t Print Photo", error.localizedDescription)
                }
            }
        }
    }

    @objc private func finished(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        // AppKit reports printer errors. A cancelled panel also returns false.
        isBusy = false
    }

    static func operation(for target: PhotoActionTarget) async throws -> NSPrintOperation {
        defer { withExtendedLifetime(target) {} }
        let image = try await ImagePipeline.shared.printImage(url: target.url, edit: target.edit,
                                                             frameIndex: target.frameIndex, source: target.requiredSource())
        try Task.checkCancellation()
        let size = NSSize(width: image.width, height: image.height)
        let view = PhotoPrintView(frame: NSRect(origin: .zero, size: size))
        view.image = NSImage(cgImage: image, size: size)
        view.imageScaling = .scaleProportionallyUpOrDown

        let operation = NSPrintOperation(view: view)
        operation.jobTitle = target.url.lastPathComponent
        let info = operation.printInfo
        info.orientation = size.width > size.height ? .landscape : .portrait
        info.scalingFactor = 1
        operation.printPanel.options.formUnion([.showsPaperSize, .showsOrientation, .showsPreview])
        return operation
    }
}

// Recalculate the printable area as the user changes printer, paper or orientation.
private final class PhotoPrintView: NSImageView {
    private var paperOffset = NSPoint.zero

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: 1)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        if let info = NSPrintOperation.current?.printInfo {
            let sheet = NSRect(origin: .zero, size: info.paperSize)
            let printable = sheet.intersection(info.imageablePageBounds)
            let area = printable.isEmpty ? sheet : printable
            setFrameSize(area.size)
            paperOffset = area.origin
        }
        return bounds
    }

    override func locationOfPrintRect(_ rect: NSRect) -> NSPoint { paperOffset }
}
