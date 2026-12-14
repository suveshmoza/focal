import AppKit
import SwiftUI

struct Filmstrip: View {
    static let height: CGFloat = 76
    @ObservedObject var model: Workspace
    @ObservedObject var library: PhotoLibrary

    var body: some View {
        StripContent(model: model, position: model.position, count: model.total,
                     session: model.filmstripRevision, revision: library.revision)
            .frame(height: Self.height)
            .background(Color(nsColor: .windowBackgroundColor))
            .overlay(alignment: .top) { Divider() }
    }
}

private struct StripContent: NSViewRepresentable {
    let model: Workspace
    let position: Int
    let count: Int
    let session: Int
    let revision: Int

    func makeNSView(context: Context) -> StripScrollView { StripScrollView(model: model) }

    func updateNSView(_ scroll: StripScrollView, context: Context) {
        scroll.update(self)
    }

    static func dismantleNSView(_ scroll: StripScrollView, coordinator: ()) {
        scroll.stop()
    }
}

private final class StripScrollView: NSScrollView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private let model: Workspace
    private let strip = NSCollectionView()
    private let row = NSCollectionViewFlowLayout()
    private let side: CGFloat = 56
    private let gap: CGFloat = 6
    private var pitch: CGFloat { side + gap }
    private var source: StripContent?
    private var viewport = CGSize.zero
    private let pageSize = 32
    private var pages = [Int: [PhotoItem]]()
    private var requests = [Int: Task<Void, Never>]()

    init(model: Workspace) {
        self.model = model
        super.init(frame: .zero)
        hasHorizontalScroller = true
        autohidesScrollers = true
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        verticalScrollElasticity = .none
        strip.autoresizingMask = [.height]
        strip.backgroundColors = [.clear]
        strip.isSelectable = true
        strip.allowsEmptySelection = false
        strip.setAccessibilityLabel("Filmstrip")
        row.scrollDirection = .horizontal
        row.itemSize = CGSize(width: side, height: side)
        row.minimumLineSpacing = gap
        row.minimumInteritemSpacing = gap
        strip.collectionViewLayout = row
        strip.register(GridPhotoTile.self, forItemWithIdentifier: GridPhotoTile.reuse)
        strip.dataSource = self
        strip.delegate = self
        documentView = strip
    }

    required init?(coder: NSCoder) { nil }

    func update(_ next: StripContent) {
        let replace = source?.session != next.session || source?.count != next.count
        let refresh = replace || source?.revision != next.revision
        let reveal = replace || source?.position != next.position
        source = next
        if refresh {
            resetPages()
            if replace {
                strip.reloadData()
                updateInsets()
            } else {
                configureVisible()
            }
        }
        if reveal {
            strip.selectionIndexes = IndexSet(integer: next.position)
            strip.layoutSubtreeIfNeeded()
            revealSelection()
        }
    }

    override func layout() {
        super.layout()
        guard contentSize != viewport else { return }
        viewport = contentSize
        updateInsets()
        strip.layoutSubtreeIfNeeded()
        revealSelection()
    }

    // Fixed sizes let AppKit lay out a long sequence without asking us
    // to size individual items. Center sets that fit within the window.
    private func updateInsets() {
        let width = CGFloat(source?.count ?? 0) * pitch - gap
        let x = max(12, floor((viewport.width - width) / 2))
        let y = max(0, floor((viewport.height - side) / 2))
        row.sectionInset = NSEdgeInsets(top: y, left: x, bottom: y, right: x)
        row.invalidateLayout()
    }

    // A normal scroll explores the strip without changing the displayed
    // photo. Reveal only on navigation or a change in the available width.
    private func revealSelection() {
        guard let source, viewport.width > 0,
              let cell = row.layoutAttributesForItem(at: IndexPath(item: source.position, section: 0))?.frame
        else { return }
        let visible = contentView.documentVisibleRect
        let frame = cell.insetBy(dx: -10, dy: 0)
        guard !visible.contains(frame) else { return }
        let x = frame.minX < visible.minX ? frame.minX : frame.maxX - visible.width
        contentView.scroll(to: CGPoint(x: max(0, x), y: 0))
        reflectScrolledClipView(contentView)
    }

    override func scrollWheel(with event: NSEvent) {
        // Map a single-axis mouse wheel to the strip. Trackpad scrolling
        // remains native, including momentum and direction changes.
        guard !event.hasPreciseScrollingDeltas, event.scrollingDeltaX == 0 else {
            super.scrollWheel(with: event)
            return
        }
        let x = contentView.bounds.minX - event.scrollingDeltaY * pitch
        contentView.scroll(to: CGPoint(x: x, y: 0))
        reflectScrolledClipView(contentView)
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        source?.count ?? 0
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let tile = collectionView.makeItem(withIdentifier: GridPhotoTile.reuse, for: path) as! GridPhotoTile
        configure(tile, at: path.item)
        return tile
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                        forRepresentedObjectAt path: IndexPath) {
        (item as? GridPhotoTile)?.clear()
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) {
        guard let path = paths.first, path.item != model.position else { return }
        if let url = (collectionView.item(at: path) as? GridPhotoTile)?.url {
            model.jump(to: path.item, matching: url)
        }
        if model.position != path.item { strip.selectionIndexes = IndexSet(integer: model.position) }
    }

    private func configureVisible(page: Int? = nil) {
        for case let tile as GridPhotoTile in strip.visibleItems() {
            guard let index = strip.indexPath(for: tile)?.item,
                  page == nil || index / pageSize == page else { continue }
            configure(tile, at: index)
        }
    }

    private func configure(_ tile: GridPhotoTile, at index: Int) {
        let page = index / pageSize
        guard let items = pages[page] else { load(page); return }
        guard items.indices.contains(index % pageSize) else { tile.clear(); return }
        let item = items[index % pageSize]
        tile.display(item, edit: model.library.savedEdit(for: item.url), pixels: 128, pipeline: .shared,
                     showsFilenames: false) { [weak model] in
            model?.jump(to: index, matching: item.url)
        }
    }

    private func load(_ page: Int) {
        guard requests[page] == nil else { return }
        let radius = 1 + Int(ceil(viewport.width / (CGFloat(pageSize) * pitch)))
        for key in pages.keys where abs(key - page) > radius { pages[key] = nil }
        for key in requests.keys where abs(key - page) > radius {
            requests.removeValue(forKey: key)?.cancel()
        }
        requests[page] = Task { [weak self, model, pageSize] in
            guard !Task.isCancelled else { return }
            let items = await model.filmstripPage(offset: page * pageSize, limit: pageSize)
            guard !Task.isCancelled, let self else { return }
            self.requests[page] = nil
            self.pages[page] = items
            self.configureVisible(page: page)
        }
    }

    private func resetPages() {
        for request in requests.values { request.cancel() }
        requests.removeAll()
        pages.removeAll()
    }

    func stop() {
        resetPages()
        for case let tile as GridPhotoTile in strip.visibleItems() { tile.clear() }
    }
}
