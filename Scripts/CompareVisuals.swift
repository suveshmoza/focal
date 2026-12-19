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
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            fail("Cannot open capture at \(url.path)")
        }
        guard (image.width == width && image.height == height) || (image.width == 2 * width && image.height == 2 * height) else {
            fail("Capture at \(url.path) is \(image.width) × \(image.height) pixels. Expected \(width) × \(height) points at 1× or 2×.")
        }
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 4 * width, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { fail("Cannot allocate a bitmap for \(url.path)") }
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

    // Across macOS versions, compare regions rather than exact glyph pixels.
    // Also flag controls that vanish into the background, even when they
    // cover too little of the window to change its overall color distribution.
    func compareLayout(to expected: Frame) -> (fraction: Double, lostDetails: Int) {
        let side = 12
        var changed = [CGRect]()
        var lostDetails = 0
        for y in stride(from: 0, through: height - side, by: side) {
            for x in stride(from: 0, through: width - side, by: side) {
                let a = sample(x, y, side)
                let b = expected.sample(x, y, side)
                // Give symbols and labels eight points of positioning slack.
                let lost = b.range >= 96 && a.range < 48 && sample(x - 8, y - 8, side + 16).range < 48
                if lost { lostDetails += 1 }
                if lost || max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) > 48 {
                    changed.append(CGRect(x: x, y: height - y - side, width: side, height: side))
                }
            }
        }
        context.setStrokeColor(red: 1, green: 0, blue: 1, alpha: 1)
        for region in changed { context.stroke(region) }
        return (Double(changed.count) / Double((width / side) * (height / side)), lostDetails)
    }

    private func sample(_ x: Int, _ y: Int, _ side: Int) -> (r: Int, g: Int, b: Int, range: Int) {
        var r = 0, g = 0, b = 0, low = 255, high = 0, count = 0
        let pixels = rgba
        for row in max(0, y)..<min(height, y + side) {
            for column in max(0, x)..<min(width, x + side) {
                let i = (row * width + column) * 4
                if pixels[i + 3] < 255 { continue }
                let red = Int(pixels[i]), green = Int(pixels[i + 1]), blue = Int(pixels[i + 2])
                r += red
                g += green
                b += blue
                let brightness = (red + 2 * green + blue) / 4
                low = min(low, brightness)
                high = max(high, brightness)
                count += 1
            }
        }
        guard count > 0 else { return (0, 0, 0, 0) }
        return (r / count, g / count, b / count, high - low)
    }
}

let recording = CommandLine.arguments[1] == "visual-record"
let output = URL(fileURLWithPath: CommandLine.arguments[2])
let captures = output.appendingPathComponent("captures")
let process = ProcessInfo.processInfo
let manager = FileManager.default
let major = process.operatingSystemVersion.majorVersion
let baselineRoot = URL(fileURLWithPath: "Tests/VisualBaselines")
let localBaselines = baselineRoot.appendingPathComponent("macOS-\(major)")
let hostedBaselines = baselineRoot.appendingPathComponent("github-actions/macOS-\(major)")
// The hosted desktop uses different native focus and material rendering.
let useHostedBaselines = process.environment["GITHUB_ACTIONS"] == "true"
    && (recording || manager.fileExists(atPath: hostedBaselines.path))
let baselines = useHostedBaselines ? hostedBaselines : localBaselines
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
if recording { try manager.createDirectory(at: baselines, withIntermediateDirectories: true) }
let fallback = !recording && !manager.fileExists(atPath: baselines.path)
let references = fallback ? baselineRoot.appendingPathComponent("macOS-27") : baselines
guard manager.fileExists(atPath: references.path) else { fail("No reviewed baselines at \(references.path)") }
print("Visual references: \(references.path)")
if fallback {
    print("::warning::No reviewed macOS \(major) references. Checking layout against macOS 27. Review \(output.path).")
}
var failures = 0
for key in expected {
    let compact = key.hasSuffix("welcome")
    let frame = Frame(files[key]!, compact: compact)
    let reference = references.appendingPathComponent("\(key).png")
    frame.save(output.appendingPathComponent("\(key).png"))
    if recording {
        frame.save(reference)
        print("Recorded \(key). Review before committing.")
    } else if fallback {
        let result = frame.compareLayout(to: Frame(reference, compact: compact))
        print("\(key): \(String(format: "%.3f", result.fraction * 100))% changed blocks, \(result.lostDetails) lost detail blocks")
        if result.fraction > 0.04 || result.lostDetails >= 3 {
            failures += 1
            frame.save(output.appendingPathComponent("\(key)-diff.png"))
        }
    } else {
        let delta = frame.compare(to: Frame(reference, compact: compact))
        print("\(key): \(String(format: "%.3f", delta * 100))% changed")
        if delta > 0.005 {
            failures += 1
            frame.save(output.appendingPathComponent("\(key)-diff.png"))
        }
    }
}
if failures > 0 {
    let threshold = fallback ? "over 4% changed blocks or at least 3 lost detail blocks" : "over 0.5% changed pixels"
    fail("\(failures) visual checks failed (\(threshold)). Inspect \(output.path)")
}
