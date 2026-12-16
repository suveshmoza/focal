import Foundation

// A little-endian DNG with one uncompressed RGGB strip. No embedded
// JPEG or RGB thumbnail can mask a broken native RAW decoder.
func bayerDNG() -> Data {
    func bytes<T: FixedWidthInteger>(_ values: T...) -> Data {
        values.withUnsafeBytes { Data($0) }
    }
    var tags = [(UInt16, UInt16, Data)]()
    func short(_ tag: UInt16, _ value: UInt16) { tags.append((tag, 3, bytes(value))) }
    func long(_ tag: UInt16, _ value: UInt32) { tags.append((tag, 4, bytes(value))) }
    func text(_ tag: UInt16, _ value: String) { tags.append((tag, 2, Data(value.utf8) + [0])) }
    let width: UInt32 = 640, height: UInt32 = 400
    let stripOffset = 1024
    long(254, 0)
    long(256, width)
    long(257, height)
    short(258, 16)
    short(259, 1)
    short(262, 32803) // Color filter array
    text(271, "Focal")
    text(272, "Test Camera")
    long(273, UInt32(stripOffset))
    short(274, 6)
    short(277, 1)
    long(278, height)
    long(279, width * height * 2)
    short(284, 1)
    tags.append((33421, 3, bytes(UInt16(2), 2)))
    tags.append((33422, 1, Data([0, 1, 1, 2])))
    tags.append((50706, 1, Data([1, 4, 0, 0])))
    tags.append((50707, 1, Data([1, 1, 0, 0])))
    text(50708, "Focal Test Camera")
    short(50714, 0)
    long(50717, 65535)
    tags.append((50719, 4, bytes(UInt32(8), 8)))
    tags.append((50720, 4, bytes(width - 16, height - 16)))
    tags.append((50721, 10, bytes(Int32(32406), 10000, -15372, 10000, -4986, 10000,
                                   -9689, 10000, 18758, 10000, 415, 10000, 557, 10000, -2040, 10000, 10570, 10000)))
    tags.append((50728, 5, bytes(UInt32(1), 1, 1, 1, 1, 1)))
    short(50778, 21)
    var header = Data([73, 73, 42, 0, 8, 0, 0, 0]) + bytes(UInt16(tags.count))
    var tail = Data()
    let base = 14 + tags.count * 12
    for (tag, type, data) in tags {
        let size = [1, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8][Int(type)]
        header += bytes(tag, type) + bytes(UInt32(data.count / size))
        if data.count > 4 {
            header += bytes(UInt32(base + tail.count))
            tail += data
            if tail.count % 2 == 1 { tail.append(0) }
        } else {
            header += data + Data(count: 4 - data.count)
        }
    }
    header += bytes(UInt32(0)) + tail
    header += Data(count: stripOffset - header.count)
    var pixels = [UInt16](repeating: 128, count: Int(width * height))
    for y in 0..<Int(height) {
        for x in 0..<Int(width) {
            let channel = x % 2 + y % 2
            let quadrant = (y >= Int(height / 2) ? 2 : 0) + (x >= Int(width / 2) ? 1 : 0)
            if channel == quadrant || (quadrant == 3 && channel != 2) {
                pixels[y * Int(width) + x] = 42000
            }
        }
    }
    return header + pixels.withUnsafeBytes { Data($0) }
}
