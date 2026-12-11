import Foundation

/// Group updates by the lifetime of a drag, including pauses in the gesture.
struct EditHistory<Value: Equatable> {
    private var previous: [Value] = []
    private var following: [Value] = []
    private var dragging = false

    var canUndo: Bool { !previous.isEmpty }
    var canRedo: Bool { !following.isEmpty }

    mutating func record(_ old: Value, continuous: Bool = false) {
        if !continuous || !dragging {
            previous.append(old)
            if previous.count > 200 { previous.removeFirst() }
        }
        dragging = continuous
        following.removeAll()
    }

    mutating func endDrag(at value: Value) {
        if dragging, previous.last == value { previous.removeLast() }
        dragging = false
    }

    mutating func undo(_ value: Value) -> Value? {
        dragging = false
        guard let result = previous.popLast() else { return nil }
        following.append(value)
        return result
    }

    mutating func redo(_ value: Value) -> Value? {
        dragging = false
        guard let result = following.popLast() else { return nil }
        previous.append(value)
        return result
    }
}

/// The canvas renders the full transformed image until the crop is applied.
/// Reopen the last frame so the user can also extend an existing crop.
struct CropDraft: Equatable {
    enum Aspect: String, CaseIterable {
        case free = "Freeform"
        case original = "Original"
        case square = "Square"
        case standard = "4:3"
        case photo = "3:2"
        case portrait = "5:4"
        case wide = "16:9"

        func label(portrait: Bool) -> String {
            guard portrait, ratio != nil else { return rawValue }
            return rawValue.split(separator: ":").reversed().joined(separator: ":")
        }

        var ratio: CGFloat? {
            switch self {
            case .free, .original: return nil
            case .square: return 1
            case .standard: return 4 / 3
            case .photo: return 3 / 2
            case .portrait: return 5 / 4
            case .wide: return 16 / 9
            }
        }
    }

    static let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    private(set) var base: PhotoEdit
    var rect = full
    private(set) var aspect = Aspect.free
    private(set) var portrait = false

    init(_ edit: PhotoEdit) {
        base = edit
        if case let .crop(x, y, w, h) = base.geometry.last {
            base.geometry.removeLast()
            rect = CGRect(x: x, y: y, width: w, height: h)
        }
    }

    var result: PhotoEdit {
        var output = base
        output.crop(to: rect)
        return output
    }

    func ratio(for source: CGSize) -> CGFloat? {
        let size = base.outputSize(for: source)
        guard size.width > 0, size.height > 0 else { return nil }
        if aspect == .original { return size.width / size.height }
        guard let ratio = aspect.ratio else { return nil }
        return portrait ? 1 / ratio : ratio
    }

    mutating func choose(_ preset: Aspect, source: CGSize, portrait: Bool? = nil) {
        let size = base.outputSize(for: source)
        aspect = preset
        self.portrait = portrait ?? (rect.height * size.height > rect.width * size.width)
        guard let ratio = ratio(for: source) else { return }
        let normalized = preset == .original ? 1 : ratio * size.height / size.width
        let w = min(1, normalized)
        let h = min(1, 1 / normalized)
        rect = CGRect(x: min(max(0, rect.midX - w / 2), 1 - w),
                      y: min(max(0, rect.midY - h / 2), 1 - h), width: w, height: h)
    }

    mutating func transform(_ step: PhotoEdit.Geometry) {
        let r = rect
        switch step {
        case .rotateLeft:
            rect = CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width)
            portrait.toggle()
        case .rotateRight:
            rect = CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
            portrait.toggle()
        case .flipHorizontal: rect.origin.x = 1 - r.maxX
        case .flipVertical: rect.origin.y = 1 - r.maxY
        case .crop: return
        }
        base.geometry.append(step)
    }

    mutating func resetFrame() {
        rect = Self.full
        aspect = .free
    }
}
