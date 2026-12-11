import AppKit

/// A regular grid can locate any cell arithmetically, including the last cell
/// in a six-figure library. Keep layout work proportional to the viewport.
final class PhotoGridLayout: NSCollectionViewLayout {
    var preferredSide: CGFloat = 156 {
        didSet { if preferredSide != oldValue { invalidateLayout() } }
    }

    private let inset: CGFloat = 18
    private let spacing: CGFloat = 12
    private var count = 0
    private var width: CGFloat = 0
    private var side: CGFloat = 0
    private(set) var columns = 1
    private var strideY: CGFloat { side + 22 + spacing }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        width = collectionView.enclosingScrollView?.contentSize.width ?? collectionView.bounds.width
        let available = max(1, width - 2 * inset)
        columns = max(1, Int((available + spacing) / (max(64, preferredSide) + spacing)))
        side = floor(max(1, (available - CGFloat(columns - 1) * spacing) / CGFloat(columns)))
        count = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0
    }

    override var collectionViewContentSize: NSSize {
        let rows = (count + columns - 1) / columns
        let height = rows == 0 ? 0 : 2 * inset + CGFloat(rows) * strideY - spacing
        return NSSize(width: width, height: height)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.width != width
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard indexPath.section == 0, indexPath.item >= 0, indexPath.item < count else { return nil }
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = NSRect(
            x: inset + CGFloat(indexPath.item % columns) * (side + spacing),
            y: inset + CGFloat(indexPath.item / columns) * strideY,
            width: side,
            height: side + 22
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
