import Foundation
import ImageIO

extension ImageFile {
    static func openSource(_ url: URL) -> CGImageSource? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let source = CGImageSourceCreateWithURL(url as CFURL, options)
        // Some .dib files already contain a BMP header. Prefer the system
        // reader whenever it recognizes the original file.
        guard url.pathExtension.lowercased() == "dib", source.flatMap(CGImageSourceGetType) == nil,
              let provider = PackedBitmap.provider(for: url) else { return source }
        return CGImageSourceCreateWithDataProvider(provider, options)
    }
}

/// A packed DIB omits the 14-byte BITMAPFILEHEADER. Supply just that prefix
/// to Image I/O and leave the pixel data on disk for random-access reads.
private final class PackedBitmap {
    private let file: FileHandle
    private let prefix: Data
    private let length: Int

    private init?(_ url: URL) throws {
        let handle = try FileHandle(forReadingFrom: url)
        let size = try handle.seekToEnd()
        guard size <= UInt32.max - 14 else { return nil }
        try handle.seek(toOffset: 0)
        guard let info = try handle.read(upToCount: 40), info.count >= 12 else { return nil }
        func value(_ start: Int, _ count: Int) -> Int {
            info[start..<(start + count)].reversed().reduce(0) { ($0 << 8) | Int($1) }
        }
        let header = value(0, 4)
        let core = header == 12
        guard core || (info.count == 40 && [40, 52, 56, 108, 124].contains(header)) else { return nil }
        let bits = value(core ? 10 : 14, 2)
        guard value(core ? 8 : 12, 2) == 1, [1, 4, 8, 16, 24, 32].contains(bits) else { return nil }
        let width = value(4, core ? 2 : 4)
        // A negative Windows height means top-down storage.
        let height = core ? value(6, 2) : abs(Int(Int32(truncatingIfNeeded: value(8, 4))))
        guard width > 0, width <= Int32.max, height > 0, height <= Int32.max else { return nil }
        let compression = core ? 0 : value(16, 4)
        // BITMAPINFOHEADER stores channel masks after the header. Newer
        // versions include them in the header's declared size.
        let masks = header == 40 ? (compression == 3 ? 12 : compression == 6 ? 16 : 0) : 0
        let used = core ? 0 : value(32, 4)
        let colors = used == 0 && bits <= 8 ? 1 << bits : used
        let pixels = header + masks + colors * (core ? 3 : 4)
        guard pixels < size else { return nil }
        if compression == 0 || compression == 3 || compression == 6 {
            let rowBytes = (width * bits + 31) / 32 * 4
            guard height <= (Int(size) - pixels) / rowBytes else { return nil }
        }

        file = handle
        length = Int(size) + 14
        var bytes = Data("BM".utf8)
        for field in [length, 0, pixels + 14] {
            withUnsafeBytes(of: UInt32(field).littleEndian) { bytes.append(contentsOf: $0) }
        }
        prefix = bytes
    }

    static func provider(for url: URL) -> CGDataProvider? {
        guard let bitmap = try? PackedBitmap(url) else { return nil }
        var callbacks = CGDataProviderDirectCallbacks(version: 0, getBytePointer: nil, releaseBytePointer: nil,
            getBytesAtPosition: { info, buffer, position, count in
                let bitmap = Unmanaged<PackedBitmap>.fromOpaque(info!).takeUnretainedValue()
                return bitmap.read(buffer, at: position, count: count)
            }, releaseInfo: { Unmanaged<PackedBitmap>.fromOpaque($0!).release() })
        let owner = Unmanaged.passRetained(bitmap)
        let provider = CGDataProvider(directInfo: owner.toOpaque(), size: off_t(bitmap.length), callbacks: &callbacks)
        if provider == nil { owner.release() }
        return provider
    }

    private func read(_ buffer: UnsafeMutableRawPointer, at position: off_t, count: Int) -> Int {
        guard position >= 0, position < length, count > 0 else { return 0 }
        let start = Int(position)
        let size = min(count, length - start)
        let head = min(size, max(0, prefix.count - start))
        if head > 0 {
            prefix.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), from: start..<(start + head))
        }
        if head == size { return head }
        let offset = off_t(start + head - prefix.count)
        return head + max(0, pread(file.fileDescriptor, buffer + head, size - head, offset))
    }
}
