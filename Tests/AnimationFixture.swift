import Foundation

/// Matching 24 × 16 animations with 50, 100 and 150 ms frames. A red canvas
/// gains a green strip, then the strip clears to transparent as blue appears
/// on the right. Both formats use partial frames to test native composition.
enum AnimationFixture {
    static func gif(loops: Int = 0) -> Data {
        let encoded = """
            R0lGODlhGAAQAIEAAAAAAP8AAAD/AAAA/yH/C05FVFNDQVBFMi4wAwEAAAAh+QQF
            BQAAACwAAAAAGAAQAAACEYyPqcvtD6OctNqLs968+68UACH5BAkKAAAALAgAAAAI
            ABAAAAIKlI+py+0Po5ysAAAh+QQFDwAAACwQAAAACAAQAAACCpyPqcvtD6OcrAAAOw==
            """
        return fixture(encoded, loops: loops, offset: 41)
    }

    static func webp(loops: Int = 0) -> Data {
        let encoded = """
            UklGRrQAAABXRUJQVlA4WAoAAAASAAAAFwAADwAAQU5JTQYAAAAAAAAAAABBTk1G
            KAAAAAAAAAAAABcAAA8AADIAAAJWUDhMDwAAAC8XwAMABxD9j/4HIqL/AQBBTk1G
            KAAAAAQAAAAAAAcAAA8AAGQAAAFWUDhMDwAAAC8HwAMAB9D/iP4HIqL/AQBBTk1G
            KAAAAAgAAAAAAAcAAA8AAJYAAABWUDhMDwAAAC8HwAMABxDR//4HIqL/AQA=
            """
        return fixture(encoded, loops: loops, offset: 42)
    }

    static func sidewaysWebP() -> Data {
        var data = webp()
        // Add one little-endian TIFF tag with EXIF orientation 6.
        data[20] |= 0x08
        data += Data("EXIF".utf8) + [26, 0, 0, 0]
        data += [73, 73, 42, 0, 8, 0, 0, 0, 1, 0, 18, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0]
        data[4] = UInt8(data.count - 8)
        return data
    }

    private static func fixture(_ encoded: String, loops: Int, offset: Int) -> Data {
        var data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters)!
        data[offset] = UInt8(truncatingIfNeeded: loops)
        data[offset + 1] = UInt8(loops >> 8)
        return data
    }
}
