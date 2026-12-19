import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
func checkBatchExport(_ base: URL) async throws {
    let fm = FileManager.default
    let folder = base.appendingPathComponent("Export", isDirectory: true)
    let other = folder.appendingPathComponent("Other", isDirectory: true)
    try fm.createDirectory(at: other, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder) }

    let suite = "Focal.BatchExport.\(UUID())"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    preferences.set(80, forKey: ExportPreferenceKey.quality)
    let panel = NSOpenPanel()
    let accessory = BatchExport.configure(panel, count: 3, preferences: preferences)
    precondition(panel.canChooseDirectories && !panel.canChooseFiles && !panel.allowsMultipleSelection)
    precondition(panel.accessoryView === accessory.view && panel.isAccessoryViewDisclosed)
    precondition(accessory.quality.integerValue == 80 && accessory.longEdge.isHidden)
    func choose(_ popup: NSPopUpButton, _ index: Int) {
        popup.selectItem(at: index)
        popup.sendAction(popup.action, to: popup.target)
    }
    choose(accessory.format, 1)
    precondition(accessory.view.row(at: 1).isHidden && panel.allowedContentTypes.isEmpty)
    choose(accessory.format, 0)
    choose(accessory.sizePicker, 1)
    accessory.longEdge.stringValue = "0"
    precondition(accessory.acceptOptions() == nil)
    do {
        try accessory.panel(panel, validate: folder)
        preconditionFailure("Invalid pixel limit was accepted")
    } catch ImagePipeline.Failure.invalidLongEdge {}
    accessory.longEdge.stringValue = "64"
    accessory.quality.integerValue = 72
    accessory.camera.state = .off
    accessory.location.state = .off
    let options = accessory.acceptOptions()!
    precondition(options == ExportOptions(includeCameraDetails: false, includeLocation: false,
                                          quality: 72, maxLongEdge: 64))
    precondition(preferences.integer(forKey: ExportPreferenceKey.quality) == 72)

    let first = folder.appendingPathComponent("Lake.jpg")
    let second = other.appendingPathComponent("Lake.jpg")
    let existing = folder.appendingPathComponent("Lake 2.jpg")
    let unavailable = folder.appendingPathComponent("Missing.jpg")
    let image = CGContext(data: nil, width: 128, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    image.setFillColor(red: 0, green: 0.5, blue: 1, alpha: 1)
    image.fill(CGRect(x: 0, y: 0, width: 128, height: 80))
    let output = CGImageDestinationCreateWithURL(first as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    let metadata: [CFString: Any] = [
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:12:16 01:15:00"],
        kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 12, kCGImagePropertyGPSLatitudeRef: "N",
                                        kCGImagePropertyGPSLongitude: 24, kCGImagePropertyGPSLongitudeRef: "E"] as [CFString: Any]
    ]
    CGImageDestinationAddImage(output, image.makeImage()!, metadata as CFDictionary)
    precondition(CGImageDestinationFinalize(output))
    let bytes = try Data(contentsOf: first)
    try bytes.write(to: second)
    let sentinel = Data("Already present".utf8)
    try sentinel.write(to: existing)
    var edit = PhotoEdit(geometry: [.rotateLeft])
    edit.crop(to: CGRect(x: 0, y: 0, width: 0.5, height: 1))
    let targets = [PhotoActionTarget(url: first, edit: edit), PhotoActionTarget(url: second, edit: PhotoEdit())]

    // A destination created during a render must never get replaced.
    do {
        try await ImagePipeline.shared.export(url: first, edit: edit, to: existing, replaceExisting: false)
        preconditionFailure("The exclusive write replaced an existing file")
    } catch CocoaError.fileWriteFileExists {}

    let missing = PhotoActionTarget(url: unavailable, edit: PhotoEdit())
    var finished = [BatchExport.Event]()
    let report = await BatchExport.run([targets[0], missing, targets[1]], to: folder, format: .jpeg, options: options) {
        if case .finished = $0 { finished.append($0) }
    }
    precondition(finished == [.finished(url: first, saved: 1, failed: 0),
                              .finished(url: unavailable, saved: 1, failed: 1),
                              .finished(url: second, saved: 2, failed: 1)])
    precondition(!report.cancelled && report.saved == 2 && report.failures.count == 1)
    precondition(report.failures[0].contains(unavailable.lastPathComponent))
    let cropped = try ImageFile(folder.appendingPathComponent("Lake 3.jpg"))
    let full = try ImageFile(folder.appendingPathComponent("Lake 4.jpg"))
    precondition(cropped.uprightSize == CGSize(width: 20, height: 64))
    precondition(full.uprightSize == CGSize(width: 64, height: 40))
    for file in [cropped, full] {
        precondition(file.properties[kCGImagePropertyGPSDictionary] == nil)
        let exif = file.properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        precondition(exif?[kCGImagePropertyExifDateTimeOriginal] == nil)
    }

    // Cancel on the second image. Completed files stay in place.
    let job = Task {
        await BatchExport.run(targets, to: folder, format: .png, options: ExportOptions()) { event in
            if case .starting(1, _) = event { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    let stopped = await job.value
    precondition(stopped.cancelled && stopped.saved == 1 && stopped.failures.isEmpty)
    let png = try ImageFile(folder.appendingPathComponent("Lake.png"))
    precondition(png.uprightSize == CGSize(width: 40, height: 128))
    precondition(png.properties[kCGImagePropertyGPSDictionary] != nil)
    precondition(!fm.fileExists(atPath: folder.appendingPathComponent("Lake 2.png").path))

    // A late click on Cancel cannot turn the last published file into a failed write.
    let last = await Task {
        await BatchExport.run([targets[1]], to: other, format: .png, options: options) { event in
            if case .finished = event { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }.value
    precondition(last.saved == 1 && !last.cancelled && fm.fileExists(atPath: other.appendingPathComponent("Lake.png").path))

    for format: ExportFormat in [.heic, .tiff, .webP] {
        choose(accessory.format, accessory.format.indexOfItem(withTitle: format.title))
        precondition(panel.allowedContentTypes.isEmpty && accessory.selectedFormat == format)
        let batch = await BatchExport.run(targets, to: folder, format: accessory.selectedFormat, options: options)
        precondition(batch.saved == 2 && batch.failed == 0)
        let firstCopy = try ImageFile(folder.appendingPathComponent("Lake." + format.rawValue))
        let secondCopy = try ImageFile(folder.appendingPathComponent("Lake 2." + format.rawValue))
        precondition(CGImageSourceGetType(firstCopy.source) as String? == format.type.identifier)
        precondition(firstCopy.uprightSize == CGSize(width: 20, height: 64))
        precondition(secondCopy.uprightSize == CGSize(width: 64, height: 40))
        precondition(firstCopy.properties[kCGImagePropertyGPSDictionary] == nil)
    }
    // A missing selection must not become a copy of another same-named photo.
    let empty = folder.appendingPathComponent("Empty", isDirectory: true)
    let reserved = empty.appendingPathComponent("Lake.jpg")
    let absent = PhotoActionTarget(url: reserved, edit: PhotoEdit())
    let offline = await BatchExport.run(targets, to: empty, format: .jpeg, options: options)
    precondition(offline.interrupted != nil && offline.saved == 0 && offline.failed == 1)
    try fm.createDirectory(at: empty, withIntermediateDirectories: true)
    let mixed = await BatchExport.run([targets[0], absent], to: empty, format: .jpeg, options: options)
    precondition(mixed.saved == 1 && mixed.failed == 1 && !fm.fileExists(atPath: reserved.path))
    precondition(fm.fileExists(atPath: empty.appendingPathComponent("Lake 2.jpg").path))
    let differentCase = empty.appendingPathComponent("LAKE.JPG")
    let otherCase = PhotoActionTarget(url: differentCase, edit: PhotoEdit())
    let folded = await BatchExport.run([targets[0], otherCase], to: empty, format: .jpeg, options: options)
    precondition(folded.saved == 1 && folded.failed == 1 && !fm.fileExists(atPath: differentCase.path))
    let failures = await BatchExport.run(Array(repeating: missing, count: 60), to: empty, format: .jpeg, options: options)
    precondition(failures.failed == 60 && failures.failures.count == 50)
    let diskFull = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
    let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                          userInfo: [NSUnderlyingErrorKey: diskFull])
    precondition(BatchExport.outOfSpace(CocoaError(.fileWriteOutOfSpace), at: folder))
    precondition(BatchExport.outOfSpace(wrapped, at: folder))
    precondition(!BatchExport.outOfSpace(ImagePipeline.Failure.unreadable, at: folder))

    let library = PhotoLibrary(databaseURL: base.appendingPathComponent("batch.sqlite"), watchChanges: false)
    let model = Workspace(library: library, preferences: preferences)
    let delivery = folder.appendingPathComponent("Delivery", isDirectory: true)
    try fm.createDirectory(at: delivery, withIntermediateDirectories: true)
    let locked = try library.beginMoving([first])
    do {
        _ = try await model.startBatch(targets, to: delivery, format: .png, options: options)
        preconditionFailure("A conflicting batch should have been refused")
    } catch is CatalogError {}
    precondition(!model.isExporting && model.batchTask == nil)
    library.endMoving(locked)

    let batch = try await model.startBatch(targets, to: delivery, format: .png, options: options) { event in
        precondition(model.isExporting)
        if case .finished(_, 1, 0) = event {
            model.selection = unavailable
            precondition((try? library.beginMoving([second])) == nil)
            precondition(model.exportFeedback.status?.label == "Exported 1 / 2")
            model.exportFeedback.stop(model.batchTask)
            precondition(model.exportFeedback.status?.stopping == true)
        }
    }
    let cancelled = await batch.value
    precondition(cancelled.cancelled && cancelled.saved == 1 && model.selection == unavailable)
    precondition(model.exportFeedback.status?.label == "Canceled · 1 saved")
    precondition(model.batchTask == nil && !model.isExporting)
    library.endMoving(try library.beginMoving([first, second]))
    let delivered = try ImageFile(delivery.appendingPathComponent("Lake.png"))
    precondition(delivered.uprightSize == cropped.uprightSize)
    precondition((try? fm.contentsOfDirectory(atPath: delivery.path).count) == 1)
    // A second batch can finish before the previous errors have been reviewed.
    let partial = try await model.startBatch([targets[0], missing, targets[1]], to: delivery,
                                             format: .jpeg, options: options)
    _ = await partial.value
    let feedback = model.exportFeedback
    precondition(feedback.status?.label == "Exported 2 / 3" && feedback.status?.failed == 1)
    let retry = try await model.startBatch(targets, to: delivery, format: .jpeg, options: options)
    _ = await retry.value
    precondition(feedback.status?.label == "Exported 2 photos")
    try await Task.sleep(for: .milliseconds(2_150))
    precondition(feedback.status?.report?.failures.first?.contains(unavailable.lastPathComponent) == true)
    let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
    feedback.reviewErrors(in: window)
    guard let details = window.attachedSheet else { preconditionFailure("Missing export error details") }
    window.endSheet(details)
    precondition(feedback.status == nil)
    precondition((try? Data(contentsOf: first)) == bytes && (try? Data(contentsOf: second)) == bytes)
    precondition((try? Data(contentsOf: existing)) == sentinel)
    print("Batch export preferences, collision handling, partial failures, cancellation and saved edits passed.")
}
