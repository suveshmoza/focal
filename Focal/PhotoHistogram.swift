import SwiftUI

// The canvas owns the image. SwiftUI can retain previous state values
// and editor closures after the viewer has returned to the library.
struct HistogramSource {
    weak var image: CGImage?
}

struct PhotoHistogram: View {
    let preview: HistogramSource?
    @Environment(\.colorScheme) private var scheme
    @State private var sample: HistogramSample?

    var body: some View {
        Canvas { context, size in
            var guides = Path()
            for division in 1...3 {
                let x = size.width * CGFloat(division) / 4
                guides.move(to: CGPoint(x: x, y: 0))
                guides.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(guides, with: .color(.primary.opacity(0.12)), lineWidth: 0.75)

            guard let sample else { return }
            context.blendMode = scheme == .dark ? .screen : .multiply
            for (bins, color) in zip(sample.channels, [Color.red, .green, .blue]) {
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height))
                for (index, level) in bins.enumerated() {
                    let x = CGFloat(index) * size.width / CGFloat(bins.count - 1)
                    path.addLine(to: CGPoint(x: x, y: size.height * (1 - level)))
                }
                path.addLine(to: CGPoint(x: size.width, y: size.height))
                context.fill(path, with: .color(color.opacity(0.42)))
                context.stroke(path, with: .color(color.opacity(0.7)), lineWidth: 0.8)
            }
        }
        .padding(7)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel("RGB histogram")
        .accessibilityValue(sample.map { "Average brightness \($0.brightness) percent" } ?? "No sample")
        .help("Red, green, and blue levels in the preview. Shadows are on the left and highlights on the right.")
        .task(id: preview?.image.map(ObjectIdentifier.init)) {
            guard let image = preview?.image else { sample = nil; return }
            let result = await HistogramSampler.shared.measure(image)
            if !Task.isCancelled { sample = result }
        }
    }
}

private struct HistogramSample: Sendable {
    let channels: [[CGFloat]]
    let brightness: Int
}

/// Serialize sampling so quick slider drags never start parallel rasterizations.
private actor HistogramSampler {
    static let shared = HistogramSampler()

    func measure(_ image: CGImage) -> HistogramSample? {
        let side = 160
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard !Task.isCancelled, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: space, bitmapInfo: format),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        defer { withExtendedLifetime(context) {} }
        // Sample actual pixel colors without interpolating edges into midtones.
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard !Task.isCancelled else { return nil }
        var bins = Array(repeating: Array(repeating: 0, count: 128), count: 3)
        var totalAlpha = 0
        var luma = 0
        for i in stride(from: 0, to: side * side * 4, by: 4) {
            let alpha = Int(bytes[i + 3])
            guard alpha > 0 else { continue }
            for channel in 0..<3 {
                let value = min(255, (Int(bytes[i + channel]) * 255 + alpha / 2) / alpha)
                bins[channel][value / 2] += alpha
            }
            totalAlpha += alpha
            luma += 21 * Int(bytes[i]) + 72 * Int(bytes[i + 1]) + 7 * Int(bytes[i + 2])
        }
        guard totalAlpha > 0, let peak = bins.compactMap({ $0.max() }).max() else { return nil }
        let channels = bins.map { counts in counts.map { sqrt(CGFloat($0) / CGFloat(peak)) } }
        return HistogramSample(channels: channels, brightness: (luma + totalAlpha / 2) / totalAlpha)
    }
}
