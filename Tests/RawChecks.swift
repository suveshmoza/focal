import Foundation
import ImageIO

extension ImageChecks {
    static func checkRAW(in dir: URL, pipeline: ImagePipeline) async throws {
        let extensions = Set(ImageFile.rawExtensions)
        try check(extensions.isSuperset(of: ["arw", "cr2", "cr3", "dng", "nef", "raf", "raw", "rw2"]),
                  "Missing camera RAW types")
        try check(extensions.isDisjoint(with: ["tiff", "tif", "jpg", "png", "heic"]), "RAW overlaps another format")

        let url = dir.appendingPathComponent("Portrait.DNG")
        let bytes = bayerDNG()
        try bytes.write(to: url)
        let file = try ImageFile(url)
        try check(file.isRAW && file.orientation == .right && file.uprightSize == CGSize(width: 384, height: 624),
                  "Use the DNG's active crop and orientation")
        let thumb = try await pipeline.thumbnail(url: url, modified: .distantPast, edit: PhotoEdit(), pixels: 156)
        try check(thumb.width == 96 && thumb.height == 156 && (try quadrantNames(thumb)) == "BRYG",
                  "Decode the rotated RAW sensor for the grid when no preview is embedded")
        let preview = try await pipeline.preview(url: url, edit: PhotoEdit(), pixels: 312)
        try check(preview.width == 192 && preview.height == 312 && (try quadrantNames(preview)) == "BRYG",
                  "The RAW viewer should respect the preview pixel budget and orientation")
        let full = try await pipeline.preview(url: url, edit: PhotoEdit(), pixels: 2048)
        try check(full.width == 384 && full.height == 624 && (try quadrantNames(full)) == "BRYG",
                  "Actual size must use full RAW detail")
        let edit = PhotoEdit(geometry: [.rotateLeft, .crop(x: 0, y: 0, width: 1, height: 0.5)])
        let editedThumb = try await pipeline.thumbnail(url: url, modified: .distantPast, edit: edit, pixels: 156)
        try check(editedThumb.width == 156 && editedThumb.height == 48 && (try quadrantNames(editedThumb)) == "RGRG",
                  "An edited RAW thumbnail must replace the original and match the export")
        let copy = dir.appendingPathComponent("Developed.png")
        try await pipeline.export(url: url, edit: edit, to: copy)
        let output = try await pipeline.preview(url: copy, edit: PhotoEdit(), pixels: 1024)
        try check(output.width == 624 && output.height == 192 && (try quadrantNames(output)) == "RGRG",
                  "Export should develop the RAW at full resolution before applying edits")
        let camera = CameraMetadata(try ImageFile(copy).properties)
        try check(camera.camera == "Focal Test Camera", "Missing camera details on the developed copy")
        try check(try Data(contentsOf: url) == bytes, "RAW original changed")

        let broken = dir.appendingPathComponent("Broken.NEF")
        try Data([0, 1, 2]).write(to: broken)
        do {
            _ = try await pipeline.preview(url: broken, edit: PhotoEdit(), pixels: 100)
            throw CheckError(message: "Accepted a corrupt RAW photo")
        } catch ImagePipeline.Failure.unsupportedRAW {}
        print("RAW camera types, sensor decoding, orientation, thumbnail, zoom, export and failure handling passed.")
    }
}
