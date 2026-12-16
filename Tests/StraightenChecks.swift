import AppKit

@MainActor
func checkStraighten() async throws {
    let name = "Focal-Straighten-" + UUID().uuidString
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name).resolvingSymlinksInPath()
    let preferences = UserDefaults(suiteName: name)!
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer {
        preferences.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: folder)
    }
    let source = folder.appendingPathComponent("Horizon.png")
    let size = CGSize(width: 360, height: 240)
    let context = CGContext(data: nil, width: 360, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(gray: 0, alpha: 1)
    context.fill(CGRect(origin: .zero, size: size))
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 120, width: 360, height: 120))
    let bytes = NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
    try bytes.write(to: source)

    let database = folder.appendingPathComponent("Catalog.sqlite")
    let library = PhotoLibrary(databaseURL: database, watchChanges: false)
    let model = Workspace(library: library, preferences: preferences)
    precondition(model.openExternal([source]))
    model.beginEditing()
    model.beginCrop()
    var draft = model.crop!
    for value in [1.0, 10.25, 15, 30] {
        draft.straightenAngle = value
        model.updateCrop(draft, continuous: true)
    }
    model.endCropDrag()
    let edit = model.pendingEdit
    precondition(edit.geometry == [.straighten(degrees: 30)] && model.previewEdit == edit)
    precondition(edit.outputSize(for: size) == CGSize(width: 222, height: 148))
    model.undo()
    precondition(model.pendingEdit == PhotoEdit() && !model.canUndo)
    model.redo()
    model.compare(true)
    precondition(model.previewEdit == PhotoEdit() && model.pendingEdit == edit)
    model.compare(false)
    model.finishCrop(apply: true)
    model.undo()
    precondition(model.edit == PhotoEdit())
    model.redo()
    precondition(model.commit())
    let saved = PhotoLibrary(databaseURL: database, watchChanges: false).savedEdit(for: source)
    precondition(saved == edit && CropDraft(saved).straightenAngle == 30)
    model.beginEditing()
    model.beginCrop()
    draft = model.crop!
    draft.straightenAngle = 0
    model.updateCrop(draft)
    precondition(model.pendingEdit == PhotoEdit())
    model.finishCrop(apply: false)
    precondition(model.edit == saved)
    model.cancelEditing()

    let pipeline = ImagePipeline()
    for angle in [-45.0, -30, 0.1, 30, 45] {
        var copy = saved
        copy.straightenAngle = angle
        let image = try await pipeline.preview(url: source, edit: copy, pixels: 512)
        let raster = NSBitmapImageRep(cgImage: image)
        precondition(CGSize(width: image.width, height: image.height) == copy.outputSize(for: size))
        for x in [0, image.width - 1] {
            for y in [0, image.height - 1] {
                precondition(raster.colorAt(x: x, y: y)!.alphaComponent == 1, "Straighten left a transparent corner")
            }
        }
        if abs(angle) >= 30 {
            let left = raster.colorAt(x: image.width / 4, y: image.height / 2)!.redComponent
            let right = raster.colorAt(x: image.width * 3 / 4, y: image.height / 2)!.redComponent
            precondition(angle > 0 ? left < right : left > right, "Positive angles should rotate clockwise")
        }
    }

    // Reopen a previously cropped, rotated and reflected image. The slider
    // follows screen coordinates and resetting preserves every other edit.
    var prior = PhotoEdit(exposure: 0.25)
    prior.crop(to: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.7))
    prior.geometry += [.rotateRight, .flipVertical]
    var crop = CropDraft(prior)
    crop.straightenAngle = 2.37
    precondition(crop.result.straightenAngle == 2.4 && crop.result.geometry.first == .straighten(degrees: -2.4))
    crop.straightenAngle = 0
    precondition(crop.result == prior)
    var nested = prior
    nested.crop(to: CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.4))
    var reopened = CropDraft(nested)
    reopened.straightenAngle = 4
    precondition(reopened.base.geometry == prior.geometry + [.straighten(degrees: 4)])
    precondition(reopened.result.geometry.dropLast() == reopened.base.geometry[...])
    crop.straightenAngle = 60
    precondition(crop.straightenAngle == 45)
    crop.transform(.flipHorizontal)
    precondition(crop.straightenAngle == -45 && CropDraft(crop.result).straightenAngle == -45)
    crop.choose(.square, source: size)
    let output = folder.appendingPathComponent("Adjusted.png")
    try await pipeline.export(url: source, edit: crop.result, to: output)
    let exported = try ImageFile(output)
    precondition(exported.uprightSize == crop.result.outputSize(for: size))
    precondition(abs(exported.uprightSize.width - exported.uprightSize.height) <= 1)
    precondition((try? Data(contentsOf: source)) == bytes)
    print("Straighten geometry, crop history, persistence, corner coverage and export passed.")
}
