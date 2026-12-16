import Foundation

extension PhotoEdit {
    enum QuarterTurn: Int { case left = -1, right = 1 }

    /// Rotate the exact cropped pixels. Only combine adjacent turns, since
    /// moving a turn across a crop can change which edges round up.
    func rotated(_ direction: QuarterTurn) -> PhotoEdit {
        var result = self
        var turns = direction.rawValue
        while let step = result.geometry.last, step == .rotateRight || step == .rotateLeft {
            turns += step == .rotateRight ? 1 : -1
            result.geometry.removeLast()
        }
        switch turns % 4 {
        case 1, -3: result.geometry.append(.rotateRight)
        case -1, 3: result.geometry.append(.rotateLeft)
        case 2, -2: result.geometry += [.rotateRight, .rotateRight]
        default: break
        }
        return result
    }
}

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
    private var reopenedEdit: PhotoEdit?
    var rect = full {
        didSet { if rect != oldValue { reopenedEdit = nil } }
    }
    private(set) var aspect = Aspect.free
    private(set) var portrait = false

    init(_ edit: PhotoEdit) {
        base = edit
        guard let index = edit.lastCropIndex, case let .crop(x, y, w, h) = edit.geometry[index] else { return }
        base.geometry.removeSubrange(index...)
        rect = CGRect(x: x, y: y, width: w, height: h)
        // Reopen the frame in the current orientation, keeping the original
        // pixel bounds if the user applies it without changing anything.
        for step in edit.geometry.dropFirst(index + 1) { transform(step) }
        reopenedEdit = edit
    }

    var result: PhotoEdit {
        if let reopenedEdit { return reopenedEdit }
        var output = base
        output.crop(to: rect)
        return output
    }

    var straightenAngle: Double {
        get { base.straightenAngle }
        set {
            // The active crop has already been removed from the preview.
            base.setStraightenAngle(newValue, beforeLastCrop: false)
            reopenedEdit?.straightenAngle = newValue
        }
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
        let prior = reopenedEdit
        switch step {
        case .rotateLeft:
            rect = CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width)
            portrait.toggle()
        case .rotateRight:
            rect = CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
            portrait.toggle()
        case .flipHorizontal: rect.origin.x = 1 - r.maxX
        case .flipVertical: rect.origin.y = 1 - r.maxY
        case let .straighten(degrees):
            straightenAngle = degrees
            return
        case .crop: return
        }
        base.geometry.append(step)
        // Turning or flipping a saved frame does not trim any more pixels.
        // Preserve its exact geometry until the user moves an edge.
        if var prior {
            prior.geometry.append(step)
            reopenedEdit = prior
        }
    }

    mutating func resetFrame() {
        rect = Self.full
        aspect = .free
    }
}
