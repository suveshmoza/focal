import AppKit
import SwiftUI

private final class PhotoCollectionView: NSCollectionView {
    var openAt: ((IndexPath) -> Void)?
    var choseAt: ((IndexPath) -> Void)?
    var didReflow: (() -> Void)?
    private var laidOutWidth: CGFloat = 0
    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        let width = enclosingScrollView?.contentSize.width ?? 0
        if width > 0, width != laidOutWidth {
            laidOutWidth = width
            didReflow?()
        }
    }

    @objc func doubleClick(_ recognizer: NSClickGestureRecognizer) {
        if let path = indexPathForItem(at: recognizer.location(in: self)) { openAt?(path) }
    }

    func reveal(_ path: IndexPath, alignToTop: Bool = false) {
        guard let scroll = enclosingScrollView,
              let frame = collectionViewLayout?.layoutAttributesForItem(at: path)?.frame else { return }
        let viewport = scroll.contentView.documentVisibleRect
        guard alignToTop || !frame.intersects(viewport) else { return }
        let target = alignToTop || frame.minY < viewport.minY ? frame.minY : frame.maxY - viewport.height
        let origin = NSPoint(x: viewport.minX, y: max(0, target))
        scroll.contentView.scroll(to: origin)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard modifiers.isEmpty, numberOfSections > 0 else {
            super.keyDown(with: event)
            return
        }
        let selected = selectionIndexPaths.first
        let count = numberOfItems(inSection: 0)
        let columns = (collectionViewLayout as? PhotoGridLayout)?.columns ?? 1
        let offset: Int
        switch event.keyCode {
        case 36, 76, 49:
            if let selected { openAt?(selected) }
            return
        case 123: offset = -1
        case 124: offset = 1
        case 125: offset = columns
        case 126: offset = -columns
        default:
            super.keyDown(with: event)
            return
        }
        guard count > 0 else { return }
        let destination = min(count - 1, max(0, selected.map { $0.item + offset } ?? 0))
        let path = IndexPath(item: destination, section: 0)
        selectionIndexPaths = [path]
        reveal(path)
        choseAt?(path)
    }
}

struct PhotoGrid: NSViewRepresentable {
    @ObservedObject var library: PhotoLibrary
    let folder: UUID?
    let cellSize: CGFloat
    @Binding var selection: URL?
    var isPresented: Bool = true
    var isBrowsingDates: Bool = false
    var imagePipeline: ImagePipeline = .shared
    var onRestoredTile: ((GridPhotoTile) -> Void)?
    let onOpen: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        let collection = PhotoCollectionView(frame: scroll.contentView.bounds)
        collection.autoresizingMask = [.width]
        collection.backgroundColors = [.clear]
        collection.isSelectable = true
        collection.allowsEmptySelection = true
        collection.allowsMultipleSelection = false
        collection.setAccessibilityLabel("Photo library")
        let coordinator = context.coordinator
        collection.collectionViewLayout = coordinator.layout
        collection.register(GridPhotoTile.self, forItemWithIdentifier: GridPhotoTile.reuse)
        collection.dataSource = coordinator
        collection.delegate = coordinator
        let doubleClick = NSClickGestureRecognizer(target: collection, action: #selector(PhotoCollectionView.doubleClick(_:)))
        doubleClick.numberOfClicksRequired = 2
        doubleClick.delaysPrimaryMouseButtonEvents = false
        collection.addGestureRecognizer(doubleClick)
        collection.openAt = { [weak coordinator] in coordinator?.open($0) }
        collection.choseAt = { [weak coordinator] in coordinator?.select($0) }
        collection.didReflow = { [weak coordinator] in coordinator?.scheduleRestore() }
        scroll.documentView = collection
        coordinator.collection = collection
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        scroll.isHidden = isBrowsingDates
        scroll.setAccessibilityHidden(isBrowsingDates)
        context.coordinator.update(self)
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        fileprivate weak var collection: PhotoCollectionView?
        fileprivate let layout = PhotoGridLayout()
        private var parent: PhotoGrid
        private var appliedRevision: Int?
        private var count = 0
        private var selectedURL: URL?
        private var pages: [Int: [PhotoItem]] = [:]
        private var recentPages: [Int] = []
        private let pageSize = 128
        private var refreshTask: Task<Void, Never>?
        private var libraryViewport: CGRect?
        private var restoreScheduled = false

        init(_ parent: PhotoGrid) { self.parent = parent }

        fileprivate func update(_ next: PhotoGrid) {
            let fromDates = parent.isBrowsingDates && !next.isBrowsingDates
            let leaving = parent.isPresented && !next.isPresented
            let returning = !parent.isPresented && next.isPresented
            if leaving, libraryViewport == nil {
                libraryViewport = collection?.enclosingScrollView?.contentView.documentVisibleRect
            }
            let changedFolder = parent.folder != next.folder || parent.library !== next.library
            let changedSize = layout.preferredSide != next.cellSize
            let changedSelection = next.selection != selectedURL
            parent = next
            layout.preferredSide = next.cellSize
            if changedFolder || appliedRevision == nil {
                refresh(resetPosition: true)
            } else if appliedRevision != next.library.revision {
                if !next.library.isIndexing {
                    refresh(resetPosition: false)
                } else if refreshTask == nil {
                    // Publish progress during long scans while keeping typing and
                    // scrolling independent of how many batches the index emits.
                    refreshTask = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        guard !Task.isCancelled, let self else { return }
                        self.refreshTask = nil
                        self.refresh(resetPosition: false)
                    }
                }
            }
            if changedSize {
                collection?.layoutSubtreeIfNeeded()
                configureVisible()
            }
            if changedSelection && next.isPresented && !next.isBrowsingDates {
                if !returning { libraryViewport = nil }
                reconcileSelection(reveal: !returning, alignToTop: fromDates)
            }
            if returning { scheduleRestore() }
            if returning || fromDates {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.parent.isPresented, !self.parent.isBrowsingDates,
                          let collection = self.collection else { return }
                    collection.window?.makeFirstResponder(collection)
                }
            }
        }

        // The split view can restore the sidebar a layout pass after SwiftUI
        // reveals the grid. Restore its old scroll origin, then show the photo
        // selected in the viewer using the new column geometry.
        fileprivate func scheduleRestore() {
            guard parent.isPresented, libraryViewport != nil, !restoreScheduled else { return }
            restoreScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.restoreScheduled = false
                guard self.parent.isPresented, let viewport = self.libraryViewport,
                      let collection = self.collection, let scroll = collection.enclosingScrollView else { return }
                collection.window?.contentView?.layoutSubtreeIfNeeded()
                scroll.contentView.scroll(to: viewport.origin)
                scroll.reflectScrolledClipView(scroll.contentView)
                self.reconcileSelection(reveal: true)
                if abs(viewport.width - scroll.contentSize.width) < 1 {
                    self.libraryViewport = nil
                    if let onRestoredTile = self.parent.onRestoredTile,
                       let path = collection.selectionIndexPaths.first {
                        collection.layoutSubtreeIfNeeded()
                        if let tile = collection.item(at: path) as? GridPhotoTile, tile.url == self.selectedURL {
                            onRestoredTile(tile)
                        }
                    }
                }
            }
        }

        private func refresh(resetPosition: Bool) {
            guard let collection else { return }
            refreshTask?.cancel()
            refreshTask = nil
            let scroll = collection.enclosingScrollView
            let y = scroll?.contentView.bounds.minY ?? 0
            let anchor = resetPosition || y < 2 ? nil : collection.visibleItems()
                .compactMap { $0 as? GridPhotoTile }
                .filter { $0.view.frame.maxY > y }
                .min { $0.view.frame.minY < $1.view.frame.minY }
            let anchorURL = anchor?.url
            let offset = y - (anchor?.view.frame.minY ?? y)
            let previousCount = count
            count = parent.library.count(in: parent.folder)
            appliedRevision = parent.library.revision
            pages.removeAll(keepingCapacity: true)
            recentPages.removeAll(keepingCapacity: true)
            if resetPosition || count != previousCount {
                collection.reloadData()
                layout.invalidateLayout()
                collection.layoutSubtreeIfNeeded()
            } else {
                configureVisible()
            }
            if resetPosition {
                scroll?.contentView.scroll(to: .zero)
            } else if let anchorURL, let index = parent.library.index(of: anchorURL, in: parent.folder),
                      let frame = layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame,
                      abs(frame.minY + offset - y) >= 1 {
                scroll?.contentView.scroll(to: NSPoint(x: 0, y: frame.minY + offset))
            }
            if let scroll { scroll.reflectScrolledClipView(scroll.contentView) }
            reconcileSelection()
        }

        private func reconcileSelection(reveal: Bool = false, alignToTop: Bool = false) {
            guard let collection else { return }
            selectedURL = parent.selection
            var paths: Set<IndexPath> = []
            if let selectedURL, let index = parent.library.index(of: selectedURL, in: parent.folder), index < count {
                paths.insert(IndexPath(item: index, section: 0))
            }
            if collection.selectionIndexPaths != paths { collection.selectionIndexPaths = paths }
            if reveal, let path = paths.first { collection.reveal(path, alignToTop: alignToTop) }
        }

        private func photo(at index: Int) -> PhotoItem? {
            guard index >= 0, index < count else { return nil }
            let start = index / pageSize * pageSize
            if pages[start] == nil {
                pages[start] = parent.library.page(in: parent.folder, offset: start, limit: pageSize)
                if recentPages.count == 8 { pages.removeValue(forKey: recentPages.removeFirst()) }
                recentPages.append(start)
            }
            guard let page = pages[start], index - start < page.count else { return nil }
            return page[index - start]
        }

        fileprivate func select(_ path: IndexPath) {
            if parent.isPresented { libraryViewport = nil }
            let url = photo(at: path.item)?.url
            selectedURL = url
            if parent.selection != url { parent.selection = url }
        }

        fileprivate func open(_ path: IndexPath) {
            guard let url = photo(at: path.item)?.url else { return }
            select(path)
            libraryViewport = collection?.enclosingScrollView?.contentView.documentVisibleRect
            parent.onOpen(url)
        }

        private func configureVisible() {
            guard let collection else { return }
            for case let tile as GridPhotoTile in collection.visibleItems() {
                if let path = collection.indexPath(for: tile) { configure(tile, at: path) }
            }
        }

        private func configure(_ tile: GridPhotoTile, at path: IndexPath) {
            guard let item = photo(at: path.item) else { tile.clear(); return }
            let scale = collection?.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            let side = layout.layoutAttributesForItem(at: path)?.size.width ?? layout.preferredSide
            let pixels = max(128, Int(ceil(side * scale / 64)) * 64)
            tile.display(item, edit: parent.library.savedEdit(for: item.url), pixels: pixels, pipeline: parent.imagePipeline) { [weak self] in
                self?.open(path)
            }
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { count }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let tile = collectionView.makeItem(withIdentifier: GridPhotoTile.reuse, for: indexPath) as! GridPhotoTile
            configure(tile, at: indexPath)
            return tile
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            if let path = collectionView.selectionIndexPaths.first { select(path) }
        }

        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
            if collectionView.selectionIndexPaths.isEmpty {
                selectedURL = nil
                if parent.selection != nil { parent.selection = nil }
            }
        }

        fileprivate func stop() {
            refreshTask?.cancel()
            for case let tile as GridPhotoTile in collection?.visibleItems() ?? [] { tile.clear() }
        }
    }
}
