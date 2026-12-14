import AppKit

/// A regular grid can locate any cell arithmetically, including the last cell
/// in a six-figure library. Keep layout work proportional to the viewport.
final class PhotoGridLayout: NSCollectionViewLayout {
    var preferredSide: CGFloat = 156 {
        didSet { if preferredSide != oldValue { invalidateLayout() } }
    }
    var showsFilenames = true {
        didSet { if showsFilenames != oldValue { invalidateLayout() } }
    }

    private let inset: CGFloat = 18
    private let spacing: CGFloat = 12
    private var count = 0
    private var width: CGFloat = 0
    private var side: CGFloat = 0
    private var topRow: CGFloat = 0
    private(set) var columns = 1
    private(set) var thumbnailSide: CGFloat = 0
    private var rows: Int { (count + columns - 1) / columns }
    private var itemHeight: CGFloat { side + (showsFilenames ? GridPhotoTile.captionHeight : 0) }
    private var strideY: CGFloat { itemHeight + spacing }

    private func columnStride(for width: CGFloat) -> CGFloat {
        (width - 2 * inset + spacing) / CGFloat(columns)
    }

    private func tileSide(for width: CGFloat) -> CGFloat {
        max(1, columnStride(for: width).rounded() - spacing)
    }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        width = collectionView.enclosingScrollView?.contentSize.width ?? collectionView.bounds.width
        // The window determines row membership. Only the tile size changes
        // when the sidebar slides or the divider is dragged.
        let windowWidth = collectionView.window?.contentLayoutRect.width ?? width
        columns = max(1, Int((windowWidth - 2 * inset + spacing) / (max(64, preferredSide) + spacing)))
        side = tileSide(for: width)
        thumbnailSide = tileSide(for: windowWidth)
        count = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0
    }

    override var collectionViewContentSize: NSSize {
        let height = rows == 0 ? 0 : 2 * inset + CGFloat(rows) * strideY - spacing
        return NSSize(width: width, height: height)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != width
    }

    override func invalidationContext(forBoundsChange newBounds: NSRect) -> NSCollectionViewLayoutInvalidationContext {
        let context = super.invalidationContext(forBoundsChange: newBounds)
        guard side > 0, newBounds.width != width else { return context }
        let insets = collectionView?.enclosingScrollView?.contentInsets ?? NSEdgeInsets()
        let top = newBounds.minY + insets.top
        guard top > 0 else { return context }
        let delta = tileSide(for: newBounds.width) - side
        // "Reveal" can align the last tile with the viewport before the
        // bottom padding itself is visible. Pin the row in either case.
        if newBounds.maxY - insets.bottom >= collectionViewContentSize.height - inset {
            context.contentOffsetAdjustment.y = CGFloat(rows) * delta
        } else if top > inset {
            // Hold the fractional row across frames. AppKit rounds each scroll
            // position to pixels, so recalculating it every frame causes drift.
            if abs(top - (inset + topRow * strideY)) >= 1 {
                topRow = (top - inset) / strideY
            }
            let targetY = inset + topRow * (strideY + delta)
            context.contentOffsetAdjustment.y = targetY.rounded() - top
        }
        return context
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard indexPath.section == 0, indexPath.item >= 0, indexPath.item < count else { return nil }
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = NSRect(
            x: inset + (CGFloat(indexPath.item % columns) * columnStride(for: width)).rounded(),
            y: inset + CGFloat(indexPath.item / columns) * strideY,
            width: side,
            height: itemHeight
        )
        return attributes
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        let visible = rect.intersection(NSRect(origin: .zero, size: collectionViewContentSize))
        guard count > 0, !visible.isNull, !visible.isEmpty else { return [] }
        let first = max(0, Int(floor((visible.minY - inset) / strideY))) * columns
        let end = min(count, (max(0, Int(floor((visible.maxY - inset) / strideY))) + 1) * columns)
        guard first < end else { return [] }
        return (first..<end).compactMap {
            let attributes = layoutAttributesForItem(at: IndexPath(item: $0, section: 0))
            return attributes?.frame.intersects(visible) == true ? attributes : nil
        }
    }
}
