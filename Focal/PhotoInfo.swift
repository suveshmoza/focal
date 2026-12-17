import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct PhotoMetadata: Sendable {
    let url: URL
    let type: UTType?
    let size: CGSize?
    let duration: TimeInterval?
    let bytes: Int?
    let created: Date?
    let modified: Date?
    let profile: String?
    let finderTags: [String]
    let camera: [(label: String, value: String)]
}

/// Serialize file reads off the main actor. Cancelled requests skip the file
/// entirely when a user steps through several photos while Info is open.
actor PhotoInfoReader {
    static let shared = PhotoInfoReader()

    func read(_ url: URL, motion: URL? = nil) throws -> PhotoMetadata {
        try Task.checkCancellation()
        var source = url
        source.removeCachedResourceValue(forKey: .tagNamesKey)
        let file = try? source.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey, .tagNamesKey])
        var tags = Set(file?.tagNames ?? [])
        if var motion {
            motion.removeCachedResourceValue(forKey: .tagNamesKey)
            tags.formUnion((try? motion.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? [])
        }
        try Task.checkCancellation()
        let isVideo = VideoFile.contains(url)
        let movie = isVideo ? VideoFile.metadata(url) : nil
        let image = isVideo ? nil : try? ImageFile(url)
        let type = isVideo ? UTType(filenameExtension: url.pathExtension) :
            image.flatMap { CGImageSourceGetType($0.source) }.flatMap { UTType($0 as String) }
        let properties = image?.properties ?? [:]
        return PhotoMetadata(url: url, type: type, size: movie?.uprightSize ?? image?.uprightSize,
                             duration: movie?.duration, bytes: file?.fileSize,
                             created: file?.creationDate, modified: file?.contentModificationDate,
                             profile: properties[kCGImagePropertyProfileName] as? String,
                             finderTags: tags.sorted { $0.localizedStandardCompare($1) == .orderedAscending },
                             camera: cameraDetails(properties))
    }

    private func cameraDetails(_ properties: [CFString: Any]) -> [(String, String)] {
        let metadata = CameraMetadata(properties)
        let exif = metadata.exif
        func number(_ key: CFString) -> Double? {
            guard let value = (exif[key] as? NSNumber)?.doubleValue, value.isFinite, value > 0 else { return nil }
            return value
        }
        let decimal = FloatingPointFormatStyle<Double>.number.grouping(.never).precision(.fractionLength(0...3))
        var rows: [(String, String)] = []
        if let rawDate = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            // EXIF records the camera's local clock, often without a time zone.
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.timeZone = .gmt
            parser.dateFormat = "yyyy:MM:dd HH:mm:ss"
            if let date = parser.date(from: rawDate) {
                rows.append(("Taken", date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: .gmt))))
            }
        }
        if !metadata.camera.isEmpty { rows.append(("Camera", metadata.camera)) }
        if !metadata.lens.isEmpty { rows.append(("Lens", metadata.lens)) }
        if let focal = number(kCGImagePropertyExifFocalLength) {
            rows.append(("Focal length", "\(focal.formatted(decimal)) mm"))
        }
        if let aperture = number(kCGImagePropertyExifFNumber) {
            rows.append(("Aperture", "ƒ/\(aperture.formatted(decimal))"))
        }
        if let seconds = number(kCGImagePropertyExifExposureTime) {
            let rate = 1 / seconds
            let shutter = rate >= 2 && abs(rate - rate.rounded()) < 0.01
                ? "1/\(rate.rounded().formatted(decimal))" : seconds.formatted(decimal)
            rows.append(("Shutter", "\(shutter) s"))
        }
        if let iso = metadata.iso {
            rows.append(("ISO", String(iso)))
        }
        return rows
    }
}

struct PhotoInfo: View {
    let url: URL
    var motion: URL?
    var indexedTags: [String]?
    let onClose: () -> Void
    @State private var metadata: PhotoMetadata?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Info").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .font(.title3)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Close Info")
                .help("Close Info")
            }
            .padding(.horizontal, 16)
            .frame(height: 42)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(verbatim: url.lastPathComponent)
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                    if let metadata, metadata.url == url {
                        details(metadata)
                    } else {
                        ProgressView().controlSize(.small).accessibilityLabel("Loading file details")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .textSelection(.enabled)
            }
            .id(url)
        }
        .task(id: [url, motion]) {
            guard let result = try? await PhotoInfoReader.shared.read(url, motion: motion), !Task.isCancelled else { return }
            metadata = result
        }
    }

    @ViewBuilder
    private func details(_ info: PhotoMetadata) -> some View {
        let tags = indexedTags ?? info.finderTags
        if !tags.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Finder Tags").foregroundStyle(.primary.opacity(0.82)).accessibilityAddTraits(.isHeader)
                ForEach(tags, id: \.self) { tag in
                    Label {
                        Text(verbatim: tag).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "tag").foregroundStyle(.secondary)
                    }
                }
            }
        }
        if info.size == nil {
            Text("Media details unavailable.").foregroundStyle(.primary.opacity(0.82))
        }
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
            if let format = info.type?.localizedDescription { row("Format", format) }
            if let motion { row("Live Photo", motion.lastPathComponent) }
            if let seconds = info.duration, seconds.isFinite, seconds > 0 {
                let duration = Duration.seconds(seconds)
                row("Duration", duration.formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond)))
            }
            if let size = info.size {
                row("Original size", "\(Int(size.width)) × \(Int(size.height)) px")
            }
            if let bytes = info.bytes {
                row("File size", ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
            }
            if let profile = info.profile { row("Profile", profile) }
            if let date = info.created { row("Created", date.formatted(date: .abbreviated, time: .shortened)) }
            if let date = info.modified { row("Modified", date.formatted(date: .abbreviated, time: .shortened)) }
        }
        if !info.camera.isEmpty {
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                ForEach(info.camera, id: \.label) { field in
                    row(field.label, field.value)
                }
            }
        }
        Divider()
        VStack(alignment: .leading, spacing: 6) {
            Text("File path").foregroundStyle(.primary.opacity(0.82)).accessibilityAddTraits(.isHeader)
            Text(verbatim: info.url.path).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.primary.opacity(0.82)).fixedSize()
            Text(verbatim: value).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
