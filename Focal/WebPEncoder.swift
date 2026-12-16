import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Image I/O reads WebP but has no WebP writer. This encoder uses a single
/// lossless VP8L prefix group, with horizontal prediction and green subtraction.
/// https://developers.google.com/speed/webp/docs/webp_lossless_bitstream_specification
enum WebPEncoder {
    // libwebp and Image I/O reject the highest value representable by VP8L.
    static let maximumDimension = 16_383

    static func write(_ image: CGImage, metadata: [CFString: Any], to url: URL,
                      check: () throws -> Void) throws {
        let width = image.width, height = image.height
        guard max(width, height) <= maximumDimension else { throw ImagePipeline.Failure.webPSize }
        let profile = image.colorSpace?.copyICCData() as Data?
        let exif = try exifData(width: width, height: height, metadata: metadata)

        // Scan the same render twice in strips, so neither the residuals nor
        // the compressed output require a second full-resolution image buffer.
        var histogram = [Int](repeating: 0, count: 4 * 256)
        try scan(image, check: check, pixel: { g, r, b, a in
            histogram[g] += 1
            histogram[256 + r] += 1
            histogram[512 + b] += 1
            histogram[768 + a] += 1
        }, flush: {})
        let alpha = histogram[768] != width * height
        var header = Data("RIFF\0\0\0\0WEBP".utf8)
        if profile != nil || exif != nil {
            let flags = (profile != nil ? 32 : 0) | (alpha ? 16 : 0) | (exif != nil ? 8 : 0)
            var features = Data(littleEndian(flags))
            features += littleEndian(width - 1).prefix(3)
            features += littleEndian(height - 1).prefix(3)
            header += chunk("VP8X", features)
            if let profile { header += chunk("ICCP", profile) }
        }
        header += Data("VP8L\0\0\0\0".utf8)
        try header.write(to: url)
        let file = try FileHandle(forWritingTo: url)
        defer { try? file.close() }
        try file.seekToEnd()
        var stream = Bits()
        stream.put(0x2f, 8)
        stream.put(width - 1, 14)
        stream.put(height - 1, 14)
        stream.put(alpha ? 1 : 0, 4) // alpha flag and three version bits

        // Every block predicts from its left neighbor (mode 1). The mode
        // image is constant, so each of its five codes consumes zero bits.
        stream.put(1, 3) // predictor transform
        stream.put(7, 3) // 512 px blocks
        stream.put(0, 1) // no cache
        for symbol in [1, 0, 0, 0, 0] { stream.constant(symbol) }
        stream.put(5, 3) // subtract green
        stream.put(0, 3) // end transforms, no cache, one group
        let tables = (0..<4).map { channel in
            stream.prefixTable(Array(histogram[(channel * 256)..<(channel * 256 + 256)]), green: channel == 0)
        }
        stream.constant(0) // unused distance code
        let green = tables[0], red = tables[1], blue = tables[2], opacity = tables[3]
        try scan(image, check: check, pixel: { g, r, b, a in
            stream.write(green[g])
            stream.write(red[r])
            stream.write(blue[b])
            stream.write(opacity[a])
        }, flush: { try stream.flush(to: file) })
        stream.put(0, 7) // flush the final partial byte
        try stream.flush(to: file)
        let size = Int(try file.offset()) - header.count
        if size % 2 != 0 { try file.write(contentsOf: [UInt8(0)]) }
        if let exif { try file.write(contentsOf: chunk("EXIF", exif)) }
        let total = Int(try file.offset())
        try file.seek(toOffset: UInt64(header.count - 4))
        try file.write(contentsOf: littleEndian(size))
        try file.seek(toOffset: 4)
        try file.write(contentsOf: littleEndian(total - 8))
        try file.close()
    }

    private static func scan(_ image: CGImage, check: () throws -> Void,
                             pixel: (Int, Int, Int, Int) -> Void, flush: () throws -> Void) throws {
        let width = image.width, height = image.height, rows = min(height, 64)
        let flags = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let space = image.colorSpace,
              let context = CGContext(data: nil, width: width, height: rows, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space, bitmapInfo: flags),
              let bytes = context.data?.assumingMemoryBound(to: SIMD4<UInt8>.self) else {
            throw ImagePipeline.Failure.writing
        }
        context.setBlendMode(.copy)
        var above = SIMD4<UInt8>(0, 0, 0, 255)
        for offset in stride(from: 0, to: height, by: rows) {
            try check()
            context.draw(image, in: CGRect(x: 0, y: offset + rows - height, width: width, height: height))
            for y in 0..<min(rows, height - offset) {
                var left = above
                for x in 0..<width {
                    var color = bytes[y * width + x]
                    // VP8L stores straight alpha. Undo Quartz premultiplication.
                    let alpha = Int(color.w)
                    if alpha != 0 && alpha != 255 {
                        for c in 0..<3 { color[c] = UInt8(clamping: (Int(color[c]) * 255 + alpha / 2) / alpha) }
                    }
                    if x == 0 { above = color }
                    let delta = color &- left
                    pixel(Int(delta.y), Int(delta.x &- delta.y), Int(delta.z &- delta.y), Int(delta.w))
                    left = color
                }
            }
            try flush()
        }
    }

    private struct Code {
        var bits = 0
        var length = 0
    }

    private struct Bits {
        var bytes = [UInt8]()
        private var pending = 0
        private var count = 0

        mutating func put(_ value: Int, _ length: Int) {
            pending |= value << count
            count += length
            while count >= 8 {
                bytes.append(UInt8(truncatingIfNeeded: pending))
                pending >>= 8
                count -= 8
            }
        }

        mutating func write(_ code: Code) { put(code.bits, code.length) }

        mutating func flush(to file: FileHandle) throws {
            try file.write(contentsOf: bytes)
            bytes.removeAll(keepingCapacity: true)
        }

        mutating func constant(_ symbol: Int) {
            put(5, 3) // simple code with one eight-bit symbol
            put(symbol, 8)
        }

        // A frequency-balanced tree keeps frequent differences short. Cap
        // each branch's capacity so a leaf never requires more than 15 bits.
        mutating func prefixTable(_ weights: [Int], green: Bool) -> [Code] {
            var codes = [Code](repeating: Code(), count: 256)
            let symbols = weights.indices.filter { weights[$0] != 0 }.sorted { weights[$0] > weights[$1] }
            if symbols.count == 1 {
                constant(symbols[0])
                return codes
            }
            func split(_ range: Range<Int>, depth: Int) {
                if range.count == 1 { codes[symbols[range.lowerBound]].length = depth; return }
                let capacity = 1 << (14 - depth)
                var half = range.reduce(0) { $0 + weights[symbols[$1]] } / 2
                var middle = range.lowerBound
                while middle < range.upperBound - 1 && half > 0 {
                    half -= weights[symbols[middle]]
                    middle += 1
                }
                middle = max(range.upperBound - capacity, min(range.lowerBound + capacity, middle))
                split(range.lowerBound..<middle, depth: depth + 1)
                split(middle..<range.upperBound, depth: depth + 1)
            }
            split(symbols.indices, depth: 0)
            // Use a fixed four-bit code for lengths 0...15 in VP8L order.
            put(0, 1)
            put(15, 4)
            for i in 0..<19 { put(i == 0 || i == 1 || i == 8 ? 0 : 4, 3) }
            put(0, 1)
            func reverse(_ value: Int, _ length: Int) -> Int {
                (0..<length).reduce(0) { ($0 << 1) | ((value >> $1) & 1) }
            }
            for code in codes { put(reverse(code.length, 4), 4) }
            if green { for _ in 0..<24 { put(0, 4) } } // unused length codes
            var next = 0
            for length in 1...15 {
                next <<= 1
                for symbol in codes.indices where codes[symbol].length == length {
                    codes[symbol].bits = reverse(next, length)
                    next += 1
                }
            }
            return codes
        }
    }

    private static func littleEndian(_ value: Int) -> [UInt8] {
        withUnsafeBytes(of: UInt32(value).littleEndian) { Array($0) }
    }

    private static func chunk(_ name: String, _ payload: Data) -> Data {
        var data = Data(name.utf8)
        data += littleEndian(payload.count)
        data += payload
        if payload.count % 2 != 0 { data.append(0) }
        return data
    }

    // PNG's eXIf chunk contains the same TIFF payload WebP expects. Use
    // Image I/O to serialize only the selected metadata on a blank one-bit
    // image of the same size, since it rewrites EXIF dimensions on output.
    private static func exifData(width: Int, height: Int, metadata: [CFString: Any]) throws -> Data? {
        guard metadata[kCGImagePropertyExifDictionary] != nil || metadata[kCGImagePropertyGPSDictionary] != nil ||
              metadata[kCGImagePropertyTIFFDictionary] != nil else { return nil }
        let row = (width + 7) / 8
        let png = NSMutableData()
        guard let provider = CGDataProvider(data: Data(count: row * height) as CFData),
              let blank = CGImage(width: width, height: height, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: row,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)
        else { throw ImagePipeline.Failure.writing }
        CGImageDestinationAddImage(destination, blank, metadata as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ImagePipeline.Failure.writing }
        let data = png as Data
        var cursor = 8
        while cursor + 12 <= data.count {
            let count = data[cursor..<cursor + 4].reduce(0) { ($0 << 8) | Int($1) }
            guard cursor + count + 12 <= data.count else { break }
            if data[cursor + 4..<cursor + 8].elementsEqual("eXIf".utf8) {
                return data.subdata(in: cursor + 8..<cursor + 8 + count)
            }
            cursor += count + 12
        }
        throw ImagePipeline.Failure.writing
    }
}
