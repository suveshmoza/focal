import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct TestResult: Decodable {
    struct Attachment: Decodable {
        let suggestedHumanReadableName: String
        let exportedFileName: String
    }
    let attachments: [Attachment]
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

struct Frame {
    let width: Int
    let height: Int
    let context: CGContext
    var rgba: UnsafeMutablePointer<UInt8> { context.data!.assumingMemoryBound(to: UInt8.self) }

    init(_ url: URL, compact: Bool) {
        width = compact ? 660 : 1100
        height = compact ? 430 : 735
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              (image.width == width && image.height == height) || (image.width == 2 * width && image.height == 2 * height),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 4 * width, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { fail("Missing or incorrectly sized capture at \(url.path)") }
        context = bitmap
        bitmap.interpolationQuality = .high
        // Rounded corners can otherwise include a few pixels of the desktop.
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        bitmap.addPath(CGPath(roundedRect: bounds, cornerWidth: 26, cornerHeight: 26, transform: nil))
        bitmap.clip()
        bitmap.draw(image, in: bounds)
    }

    func save(_ url: URL) {
        guard let image = context.makeImage(),
              let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { fail("Cannot write \(url.path)") }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { fail("Could not finish \(url.path)") }
    }

    // Compare in sRGB at 1x. Tolerate antialiasing and small vibrancy
    // differences. Mark changed pixels in magenta on the diagnostic image.
    func compare(to expected: Frame) -> Double {
        var count = 0
        let actual = rgba, reference = expected.rgba
        for i in stride(from: 0, to: width * height * 4, by: 4) {
            for c in i...i + 2 where abs(Int(actual[c]) - Int(reference[c])) > 32 {
                count += 1
                actual[i] = 255
                actual[i + 1] = 0
                actual[i + 2] = 255
                break
            }
        }
        return Double(count) / Double(width * height)
    }
}

let recording = CommandLine.arguments[1] == "visual-record"
let output = URL(fileURLWithPath: CommandLine.arguments[2])
let captures = output.appendingPathComponent("captures")
let major = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
let baselines = URL(fileURLWithPath: "Tests/VisualBaselines/macOS-\(major)")
let results = try JSONDecoder().decode([TestResult].self, from: Data(contentsOf: captures.appendingPathComponent("manifest.json")))
let expected = ["light", "dark"].flatMap { appearance in
    ["welcome", "library", "viewer", "filmstrip", "editor", "crop"].map { "focal-\(appearance)-\($0)" }
}
var files = [String: URL]()
for attachment in results.flatMap(\.attachments) {
    let key = String(attachment.suggestedHumanReadableName.prefix { $0 != "_" })
    guard expected.contains(key) else { continue }
    guard files[key] == nil else { fail("Multiple captures of \(key)") }
    files[key] = captures.appendingPathComponent(attachment.exportedFileName)
}
guard files.count == expected.count else { fail("Missing captures: \(Set(expected).subtracting(files.keys))") }
let manager = FileManager.default
if recording { try manager.createDirectory(at: baselines, withIntermediateDirectories: true) }
let comparing = manager.fileExists(atPath: baselines.path)
var failures = 0
for key in expected {
    let compact = key.hasSuffix("welcome")
    let frame = Frame(files[key]!, compact: compact)
    let reference = baselines.appendingPathComponent("\(key).png")
    frame.save(output.appendingPathComponent("\(key).png"))
    if recording {
        frame.save(reference)
        print("Recorded \(key). Review before committing.")
    } else if comparing {
        let delta = frame.compare(to: Frame(reference, compact: compact))
        print("\(key): \(String(format: "%.3f", delta * 100))% changed")
        if delta > 0.005 {
            failures += 1
            frame.save(output.appendingPathComponent("\(key)-diff.png"))
        }
    }
}
if !comparing {
    print("warning: No macOS \(major) references. Only capture and geometry checks ran. Review \(output.path).")
}
if failures > 0 { fail("\(failures) visual changes exceeded 0.5%. Inspect \(output.path)") }
