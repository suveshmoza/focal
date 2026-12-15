import AppKit

@MainActor
func checkPrinting(_ base: URL) async throws {
    let url = base.appendingPathComponent("Printed photo.png")
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let format = CGImageAlphaInfo.premultipliedLast.rawValue
    let bitmap = CGContext(data: nil, width: 1200, height: 900, bitsPerComponent: 8,
                           bytesPerRow: 0, space: space, bitmapInfo: format)!
    bitmap.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: 1200, height: 900))
    let original = NSBitmapImageRep(cgImage: bitmap.makeImage()!).representation(using: .png, properties: [:])!
    try original.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }

    let orientation = NSPrintInfo.shared.orientation
    let photo = PhotoActionTarget(url: url, edit: PhotoEdit())
    let landscape = try await PhotoPrinting.operation(for: photo)
    precondition(landscape.jobTitle == url.lastPathComponent && landscape.showsPrintPanel)
    precondition(landscape.printPanel.options.contains([.showsPaperSize, .showsOrientation, .showsPreview]))
    precondition(landscape.printInfo.orientation == .landscape)
    precondition(landscape.view?.bounds.size == NSSize(width: 1200, height: 900))

    var edit = PhotoEdit(geometry: [.rotateRight], saturation: 0)
    edit.crop(to: CGRect(x: 0, y: 0, width: 0.5, height: 1))
    let edited = try await PhotoPrinting.operation(for: PhotoActionTarget(url: url, edit: edit))
    let info = edited.printInfo
    precondition(info.orientation == .portrait && NSPrintInfo.shared.orientation == orientation)
    let view = edited.view as! NSImageView
    var range = NSRange()
    precondition(view.knowsPageRange(&range) && range == NSRange(location: 1, length: 1))
    precondition(view.imageScaling == .scaleProportionallyUpOrDown && view.imageAlignment == .alignCenter)
    precondition(view.bounds.size == NSSize(width: 450, height: 1200))

    // Exercise AppKit's drawing path entirely in memory, without running a printer job.
    let data = view.dataWithPDF(inside: view.bounds)
    let pdf = CGPDFDocument(CGDataProvider(data: data as CFData)!)!
    precondition(pdf.numberOfPages == 1)
    let sample = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                           bytesPerRow: 4, space: space, bitmapInfo: format)!
    sample.translateBy(x: -view.bounds.midX, y: -view.bounds.midY)
    sample.drawPDFPage(pdf.page(at: 1)!)
    let pixel = Data(bytes: sample.data!, count: 4)
    precondition(pixel[3] == 255 && pixel[0] > 0 && pixel[0] < 255 &&
                 abs(Int(pixel[0]) - Int(pixel[1])) <= 2 && abs(Int(pixel[1]) - Int(pixel[2])) <= 2,
                 "The print view must include saved color edits")
    precondition((try? Data(contentsOf: url)) == original)

    let cancelled = Task { try await PhotoPrinting.operation(for: photo) }
    cancelled.cancel()
    do {
        _ = try await cancelled.value
        preconditionFailure("Cancelled preparation produced a print job")
    } catch is CancellationError {}
    let missing = PhotoActionTarget(url: base.appendingPathComponent("Missing.png"), edit: PhotoEdit())
    do {
        _ = try await PhotoPrinting.operation(for: missing)
        preconditionFailure("Missing photo produced a print job")
    } catch ImagePipeline.Failure.unreadable {}
    print("Print layout, saved adjustments, cancellation and source preservation passed.")
}
