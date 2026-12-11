import AppKit

/// A crop in the flipped canvas's point space. Only normalized coordinates
/// cross the view boundary, so resizing the window never changes the edit.
struct CropSelection {
    let image: CGRect
    let normalized: CGRect
    let aspect: CGFloat?

    var frame: CGRect {
        CGRect(x: image.minX + normalized.minX * image.width,
               y: image.minY + normalized.minY * image.height,
               width: normalized.width * image.width, height: normalized.height * image.height)
    }

    var movable: Bool { image.width - frame.width >= 0.5 || image.height - frame.height >= 0.5 }

    /// Each axis is -1 at its leading edge, +1 at its trailing edge, and
    /// zero if the user grabbed the middle of the perpendicular edge.
    struct Handle {
        let x: CGFloat
        let y: CGFloat
        let hitBox: CGRect

        @MainActor var cursor: NSCursor {
            if #available(macOS 15, *) {
                let position: NSCursor.FrameResizePosition
                switch (x, y) {
                case (-1, -1): position = .topLeft
                case (1, -1): position = .topRight
                case (-1, 1): position = .bottomLeft
                case (1, 1): position = .bottomRight
                case (-1, 0): position = .left
                case (1, 0): position = .right
                case (0, -1): position = .top
                default: position = .bottom
                }
                return .frameResize(position: position, directions: .all)
            }
            return x == 0 ? .resizeUpDown : y == 0 ? .resizeLeftRight : .crosshair
        }
    }

    var handles: [Handle] {
        let box = frame
        let dx = min(9, box.width / 4)
        let dy = min(9, box.height / 4)
        var result = [Handle]()
        for x: CGFloat in [-1, 0, 1] {
            for y: CGFloat in [-1, 0, 1] where x != 0 || y != 0 {
                let hitBox = CGRect(
                    x: x == 0 ? box.minX + dx : box.midX + x * box.width / 2 - dx,
                    y: y == 0 ? box.minY + dy : box.midY + y * box.height / 2 - dy,
                    width: x == 0 ? box.width - 2 * dx : 2 * dx,
                    height: y == 0 ? box.height - 2 * dy : 2 * dy
                )
                result.append(Handle(x: x, y: y, hitBox: hitBox))
            }
        }
        return result
    }

    /// Resolve every event against the initial selection and grab offset.
    /// This avoids cumulative rounding and keeps a clamped drag reversible.
    func dragged(from start: CGPoint, to end: CGPoint) -> CGRect? {
        guard !image.isEmpty else { return nil }
        let handle = handles.first { $0.hitBox.contains(start) }
        let dx = end.x - start.x
        let dy = end.y - start.y
        if handle == nil, movable, frame.contains(start) {
            var rect = normalized
            rect.origin.x = min(1 - rect.width, max(0, rect.minX + dx / image.width))
            rect.origin.y = min(1 - rect.height, max(0, rect.minY + dy / image.height))
            return rect
        }

        let creating = handle == nil
        if creating {
            guard image.contains(start) else { return nil }
            if max(abs(dx), abs(dy)) < 4 { return normalized }
        }
        let x = handle?.x ?? (dx < 0 ? -1 : 1)
        let y = handle?.y ?? (dy < 0 ? -1 : 1)
        let box = creating ? CGRect(origin: start, size: .zero) : frame
        let anchor = CGPoint(x: box.midX - x * box.width / 2, y: box.midY - y * box.height / 2)
        func limit(_ direction: CGFloat, before: CGFloat, after: CGFloat) -> CGFloat {
            if direction == 0 { return 2 * min(before, after) }
            return direction < 0 ? before : after
        }
        let maxWidth = limit(x, before: anchor.x - image.minX, after: image.maxX - anchor.x)
        let maxHeight = limit(y, before: anchor.y - image.minY, after: image.maxY - anchor.y)
        var width = box.width + x * dx
        var height = box.height + y * dy
        let minWidth = min(16, frame.width)
        let minHeight = min(16, frame.height)
        if let aspect, aspect > 0 {
            // Project corner drags onto the aspect diagonal. Edge drags
            // adjust the opposite axis symmetrically around its center.
            if y == 0 { height = width / aspect }
            else if x != 0 { height = (width * aspect + height) / (1 + aspect * aspect) }
            height = min(maxHeight, maxWidth / aspect, max(height, minHeight, minWidth / aspect))
            width = height * aspect
        } else {
            width = min(maxWidth, max(minWidth, width))
            height = min(maxHeight, max(minHeight, height))
        }
        guard width > 0, height > 0 else { return nil }
        let left = anchor.x + (x - 1) * width / 2
        let top = anchor.y + (y - 1) * height / 2
        return CGRect(x: (left - image.minX) / image.width, y: (top - image.minY) / image.height,
                      width: width / image.width, height: height / image.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}
