import AppKit
import SwiftUI

private extension NSScrollView {
    // The clip view also shows content behind the toolbar and bottom controls.
    // Save positions and reveal tiles in the unobscured part of the grid.
    var gridViewport: NSRect {
        var rect = contentView.documentVisibleRect
        rect.origin.y += contentInsets.top
        rect.size.height = max(0, rect.height - contentInsets.top - contentInsets.bottom)
        return rect
    }

    func scrollGrid(to y: CGFloat) {
        contentView.scroll(to: NSPoint(x: 0, y: max(0, y) - contentInsets.top))
        reflectScrolledClipView(contentView)
    }
}

private final class PhotoCollectionView: NSCollectionView {
    var openAt: ((IndexPath, PhotoSelection?) -> Void)?
    var selectionAt: ((Int) -> PhotoSelection?)?
    var chooseAt: ((Int, NSEvent.ModifierFlags) -> Void)?
    var chooseAll: (() -> Void)?
    var clearSelection: (() -> Void)?
    var primaryIndex: Int?
    var menuAt: ((IndexPath) -> NSMenu?)?
    var didReflow: (() -> Void)?
    var didScrollManually: (() -> Void)?
    override func scrollWheel(with event: NSEvent) {
        didScrollManually?()
        super.scrollWheel(with: event)
    }
    private var beforeClick: PhotoSelection?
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
        if let path = indexPathForItem(at: recognizer.location(in: self)) { openAt?(path, beforeClick) }
        beforeClick = nil
    }

    override func mouseDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.clickCount == 1 { beforeClick = nil }
        if let path = indexPathForItem(at: convert(event.locationInWindow, from: nil)) {
            if flags == .shift || flags == .command || flags == [.command, .shift] {
                window?.makeFirstResponder(self)
                chooseAt?(path.item, flags)
                return
            }
            // AppKit collapses a group on the first unmodified click. A
            // double-click should still open the group the user clicked in.
            if flags.isEmpty && event.clickCount == 1 {
                beforeClick = selectionAt?(path.item)
                if beforeClick != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval) { [weak self] in
                        self?.beforeClick = nil
                    }
                }
            }
        }
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(point), let path = indexPathForItem(at: point) else { return nil }
        return menuAt?(path)
    }

    enum Reveal { case atTop, fully, ifHidden }

    func reveal(_ path: IndexPath, _ placement: Reveal) {
        guard let scroll = enclosingScrollView,
              let frame = collectionViewLayout?.layoutAttributesForItem(at: path)?.frame else { return }
        let viewport = scroll.gridViewport
        if placement == .ifHidden && frame.intersects(viewport) { return }
        if placement == .fully && viewport.contains(frame) { return }
        let alignTop = placement == .atTop || frame.minY < viewport.minY || frame.height > viewport.height
        scroll.scrollGrid(to: alignTop ? frame.minY : frame.maxY - viewport.height)
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard (modifiers.isEmpty || modifiers == .shift), numberOfSections > 0 else {
            super.keyDown(with: event)
            return
        }
        let count = numberOfItems(inSection: 0)
        let columns = (collectionViewLayout as? PhotoGridLayout)?.columns ?? 1
        let offset: Int
        switch event.keyCode {
        case 53 where modifiers.isEmpty:
            clearSelection?()
            return
        case 36, 76, 49:
            if let primaryIndex { openAt?(IndexPath(item: primaryIndex, section: 0), nil) }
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
        let destination = min(count - 1, max(0, primaryIndex.map { $0 + offset } ?? 0))
        chooseAt?(destination, modifiers)
        reveal(IndexPath(item: destination, section: 0), .fully)
    }

    override func selectAll(_ sender: Any?) { chooseAll?() }
}

// Resolve the URLs and media types together before publishing a bulk
// selection. Restoring an unchanged set can reuse its original snapshot.
private struct GridSelectionSnapshot: Sendable {
    let indexes: IndexSet
    let primary: Int?
    let anchor: Int?
    let selection: PhotoSelection

    init(_ rows: [(Int, URL)], matching target: PhotoSelection) {
        let lead = rows.first { $0.1 == target.primary } ?? rows.first
        let start = rows.first { $0.1 == target.anchor } ?? lead
        indexes = IndexSet(rows.map(\.0))
        primary = lead?.0
        anchor = start?.0
        let urls = rows.map(\.1)
        if !target.isResolving, target.primary == lead?.1, target.anchor == start?.1, urls == target.urls {
            selection = target
        } else {
            selection = PhotoSelection(urls: urls, primary: lead?.1, anchor: start?.1)
        }
    }
}

struct PhotoGrid: NSViewRepresentable {
    @ObservedObject var library: PhotoLibrary
    let query: LibraryQuery
    let cellSize: CGFloat
    let overlap: EdgeInsets
    @Binding var selection: PhotoSelection
    var isPresented: Bool = true
    var isBrowsingDates: Bool = false
    var showsFilenames: Bool = true
    var imagePipeline: ImagePipeline = .shared
    var onRestoredTile: ((GridPhotoTile) -> Void)?
    let onOpen: (URL) -> Void
    var photoMenu: ((URL) -> NSMenu?)? = nil
    var photoDrag: ((URL) -> NSPasteboardWriting?)? = nil
    var onDragChange: (([URL]) -> Void)? = nil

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
        collection.allowsMultipleSelection = true
        collection.setDraggingSourceOperationMask(.copy, forLocal: false)
        collection.setDraggingSourceOperationMask(onDragChange == nil ? [] : .copy, forLocal: true)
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
        collection.openAt = { [weak coordinator] in coordinator?.open($0, beforeClick: $1) }
        collection.selectionAt = { [weak coordinator] in coordinator?.group(at: $0) }
        collection.chooseAt = { [weak coordinator] in coordinator?.choose($0, modifiers: $1) }
        collection.chooseAll = { [weak coordinator] in coordinator?.selectAll() }
        collection.clearSelection = { [weak coordinator] in coordinator?.select([]) }
        collection.menuAt = { [weak coordinator] in coordinator?.menu(at: $0) }
        collection.didReflow = { [weak coordinator] in coordinator?.scheduleRestore() }
        collection.didScrollManually = { [weak coordinator] in coordinator?.cancelRestoration() }
        scroll.documentView = collection
        coordinator.collection = collection
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        // SwiftUI's footer isn't part of AppKit's automatic titlebar insets.
        if scroll.contentInsets.top != overlap.top || scroll.contentInsets.bottom != overlap.bottom {
            let y = scroll.gridViewport.minY
            scroll.contentInsets = NSEdgeInsets(top: overlap.top, left: 0, bottom: overlap.bottom, right: 0)
            scroll.scrollGrid(to: y)
        }
        // Hiding a focused grid lets AppKit advance focus to the sidebar toggle.
        if isBrowsingDates, !scroll.isHidden, let window = scroll.window,
           let focused = window.firstResponder as? NSView, focused.isDescendant(of: scroll) {
            window.makeFirstResponder(nil)
        }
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
        private var selected = PhotoSelection()
        private var indexes = IndexSet()
        private var anchor: Int?
        private var selectionTask: Task<Void, Never>?
        private var pendingOpen: IndexPath?
        private var pages: [Int: [PhotoItem]] = [:]
        private var recentPages: [Int] = []
        private let pageSize = 128
        private var refreshTask: Task<Void, Never>?
        private var orderTask: Task<Void, Never>?
        private var needsReset = false
        private var libraryViewport: CGRect?
        private var restoreScheduled = false
        private var settleTask: Task<Void, Never>?

        fileprivate func cancelRestoration() {
            settleTask?.cancel()
            settleTask = nil
            libraryViewport = nil
        }

        init(_ parent: PhotoGrid) { self.parent = parent }

        fileprivate func update(_ next: PhotoGrid) {
            let initial = appliedRevision == nil
            let fromDates = parent.isBrowsingDates && !next.isBrowsingDates
            let leaving = parent.isPresented && !next.isPresented
            let returning = !parent.isPresented && next.isPresented
            if leaving {
                cancelRestoration()
                libraryViewport = collection?.enclosingScrollView?.gridViewport
            }
            let changedQuery = parent.query != next.query || parent.library !== next.library
            let changedSize = layout.preferredSide != next.cellSize
            let changedCaptions = layout.showsFilenames != next.showsFilenames
            let changedSelection = next.selection != selected
            parent = next
            layout.preferredSide = next.cellSize
            if changedCaptions { updateCaptions() }
            if !next.isPresented || next.isBrowsingDates {
                refreshTask?.cancel()
                refreshTask = nil
                needsReset = needsReset || changedQuery
                return
            }
            if changedQuery || initial || needsReset {
                needsReset = false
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
                reconcileSelection(reveal: returning ? nil : (fromDates ? .atTop : .fully))
            }
            if returning { scheduleRestore() }
            if initial || returning || fromDates {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.parent.isPresented, !self.parent.isBrowsingDates,
                          let collection = self.collection,
                          !(collection.window?.firstResponder is NSTextView) else { return }
                    collection.window?.makeFirstResponder(collection)
                }
            }
        }

        // Changing the height of every row can move a deep selection by
        // thousands of points. Keep a visible row fixed or pin the bottom.
        private func updateCaptions() {
            guard let collection, let scroll = collection.enclosingScrollView else { return }
            let viewport = scroll.gridViewport
            let bottom = viewport.maxY >= layout.collectionViewContentSize.height - 1
            let visible = layout.layoutAttributesForElements(in: viewport)
            let anchor = visible.first { $0.indexPath?.item == collection.primaryIndex } ?? visible.first
            let selected = anchor.flatMap { item -> IndexPath? in
                guard item.indexPath?.item == collection.primaryIndex, viewport.contains(item.frame) else { return nil }
                return item.indexPath
            }
            layout.showsFilenames = parent.showsFilenames
            collection.layoutSubtreeIfNeeded()
            if viewport.minY > 0 {
                if bottom {
                    scroll.scrollGrid(to: layout.collectionViewContentSize.height - viewport.height)
                } else if let anchor, let index = anchor.indexPath,
                          let newFrame = layout.layoutAttributesForItem(at: index)?.frame {
                    scroll.scrollGrid(to: viewport.minY + newFrame.minY - anchor.frame.minY)
                }
            }
            if let selected { collection.reveal(selected, .fully) }
            configureVisible()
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
                scroll.scrollGrid(to: viewport.minY)
                if self.parent.selection != self.selected {
                    self.reconcileSelection()
                }
                if self.selected.count == 1, let index = collection.primaryIndex {
                    collection.reveal(IndexPath(item: index, section: 0), .ifHidden)
                }
                // If the window itself changed width, the old viewport will
                // never return. Allow the split view one short settling period.
                if abs(viewport.width - scroll.contentSize.width) < 1 {
                    self.finishRestoration()
                } else if self.settleTask == nil {
                    self.settleTask = Task { [weak self] in
                        do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
                        self?.finishRestoration()
                    }
                }
            }
        }

        private func finishRestoration() {
            guard parent.isPresented, libraryViewport != nil else { return }
            cancelRestoration()
            guard let collection, let index = collection.primaryIndex,
                  let onRestoredTile = parent.onRestoredTile else { return }
            let path = IndexPath(item: index, section: 0)
            collection.layoutSubtreeIfNeeded()
            if let tile = collection.item(at: path) as? GridPhotoTile, tile.url == selected.primary {
                onRestoredTile(tile)
            }
        }

        private func refresh(resetPosition: Bool) {
            let interval = FocalInterval("Refresh grid")
            defer { interval.end() }
            if resetPosition { cancelRestoration() }
            guard let collection else { return }
            refreshTask?.cancel()
            refreshTask = nil
            let scroll = collection.enclosingScrollView
            let y = scroll?.gridViewport.minY ?? 0
            let anchor = resetPosition || y < 2 ? nil : collection.visibleItems()
                .compactMap { $0 as? GridPhotoTile }
                .filter { $0.view.frame.maxY > y }
                .min { $0.view.frame.minY < $1.view.frame.minY }
            let anchorURL = anchor?.url
            let offset = y - (anchor?.view.frame.minY ?? y)
            let previousCount = count
            count = parent.library.count(in: parent.query)
            appliedRevision = parent.library.revision
            orderTask?.cancel()
            if !parent.library.isIndexing {
                orderTask = Task { [library = parent.library, query = parent.query, count] in
                    await library.prepareBrowsingOrder(query, count: count)
                }
            }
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
                scroll?.scrollGrid(to: 0)
            } else if let anchorURL, let index = parent.library.index(of: anchorURL, in: parent.query),
                      let frame = layout.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame,
                      abs(frame.minY + offset - y) >= 1 {
                scroll?.scrollGrid(to: frame.minY + offset)
            }
            reconcileSelection()
        }

        private func reconcileSelection(reveal: PhotoCollectionView.Reveal? = nil) {
            selectionTask?.cancel()
            pendingOpen = nil
            let target = parent.selection
            selected = target
            let library = parent.library
            let query = parent.query
            if target.count < 8 {
                let rows = target.urls.compactMap { url in
                    library.index(of: url, in: query).map { ($0, url) }
                }.sorted { $0.0 < $1.0 }
                restore(GridSelectionSnapshot(rows, matching: target), matching: target, reveal: reveal)
                return
            }
            // Reordering or rescanning must not retarget a selection by row.
            // Bulk lookup avoids walking all preceding rows once per URL.
            selectionTask = Task { [weak self] in
                do {
                    let urls = await Task.detached { Set(target.urls) }.value
                    try Task.checkCancellation()
                    let rows = try await library.indexedURLs(of: urls, in: query)
                    try Task.checkCancellation()
                    let snapshot = await Task.detached { GridSelectionSnapshot(rows, matching: target) }.value
                    guard !Task.isCancelled, self?.parent.selection == target else { return }
                    self?.restore(snapshot, matching: target, reveal: reveal)
                } catch {
                    if !Task.isCancelled { library.statusMessage = error.localizedDescription }
                }
            }
        }

        private func restore(_ snapshot: GridSelectionSnapshot, matching target: PhotoSelection,
                             reveal: PhotoCollectionView.Reveal?) {
            guard let collection, (snapshot.indexes.last ?? -1) < count else { return }
            highlight(snapshot.indexes, primary: snapshot.primary, anchor: snapshot.anchor)
            if let reveal, let index = snapshot.primary {
                collection.reveal(IndexPath(item: index, section: 0), reveal)
            }
            let restored = snapshot.selection
            if restored != target {
                // A library refresh can happen inside updateNSView.
                DispatchQueue.main.async { [weak self, query = parent.query] in
                    guard let self, self.parent.query == query, self.parent.selection == target else { return }
                    self.publish(restored)
                }
            }
        }

        private func photo(at index: Int) -> PhotoItem? {
            guard index >= 0, index < count else { return nil }
            let start = index / pageSize * pageSize
            if pages[start] == nil {
                pages[start] = parent.library.browsingPage(in: parent.query, offset: start, limit: pageSize)
                if recentPages.count == 8 { pages.removeValue(forKey: recentPages.removeFirst()) }
                recentPages.append(start)
            }
            guard let page = pages[start], index - start < page.count else { return nil }
            return page[index - start]
        }

        private func highlight(_ next: IndexSet, primary: Int?, anchor: Int?) {
            guard let collection else { return }
            indexes = next
            collection.primaryIndex = primary
            self.anchor = anchor
            // The grid always has one section. Keep contiguous selections
            // compact rather than allocating a Swift IndexPath per photo.
            if collection.selectionIndexes != next { collection.selectionIndexes = next }
        }

        private func publish(_ selection: PhotoSelection) {
            selected = selection
            if parent.selection != selection { parent.selection = selection }
        }

        fileprivate func choose(_ index: Int, modifiers: NSEvent.ModifierFlags) {
            guard index >= 0, index < count else { return }
            guard (indexes.last ?? -1) < count else { select([index]); return }
            if modifiers.contains(.shift) {
                let start = anchor ?? index
                var range = modifiers.contains(.command) ? indexes : IndexSet()
                range.insert(integersIn: min(start, index)...max(start, index))
                select(range, primary: index, anchor: start)
            } else if modifiers.contains(.command) {
                var toggled = indexes
                if toggled.contains(index) {
                    toggled.remove(index)
                    let lead = toggled.integerLessThan(index) ?? toggled.first
                    select(toggled, primary: lead, anchor: lead)
                } else {
                    toggled.insert(index)
                    select(toggled, primary: index, anchor: index)
                }
            } else {
                select([index], primary: index)
            }
        }

        fileprivate func selectAll() {
            guard count > 0 else { return }
            let lead = min(count - 1, collection?.primaryIndex ?? 0)
            select(IndexSet(integersIn: 0..<count), primary: lead, anchor: lead)
        }

        fileprivate func select(_ next: IndexSet, primary: Int? = nil, anchor: Int? = nil) {
            guard parent.isPresented, !parent.isBrowsingDates else { return }
            selectionTask?.cancel()
            pendingOpen = nil
            libraryViewport = nil
            let lead = primary ?? next.first
            let start = anchor ?? lead
            highlight(next, primary: lead, anchor: start)
            guard let lead, let start else { publish(PhotoSelection()); return }
            let url = photo(at: lead)?.url
            let anchorURL = photo(at: start)?.url
            if next.count <= pageSize && next.rangeView.count <= 8 {
                let urls = next.compactMap { photo(at: $0)?.url }
                publish(PhotoSelection(urls: urls, primary: url, anchor: anchorURL))
                return
            }
            // Suppress actions against the previous selection until the new
            // URL snapshot is ready. Never issue one query per selected tile.
            publish(.resolving)
            let query = parent.query
            let library = parent.library
            selectionTask = Task { [weak self] in
                do {
                    let urls = try await library.selectedURLs(in: query, at: next)
                    try Task.checkCancellation()
                    let selection = await Task.detached {
                        PhotoSelection(urls: urls, primary: url, anchor: anchorURL)
                    }.value
                    guard !Task.isCancelled, let self, self.indexes == next else { return }
                    // A scan can alter the ordering while the snapshot loads.
                    // Never run a queued action if the clicked photo changed.
                    guard urls.count == next.count, urls[next.count(in: 0..<lead)] == url,
                          urls[next.count(in: 0..<start)] == anchorURL else {
                        self.select([])
                        return
                    }
                    self.publish(selection)
                    if let path = self.pendingOpen {
                        self.pendingOpen = nil
                        self.open(path)
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    library.statusMessage = error.localizedDescription
                    self?.select([])
                }
            }
        }

        fileprivate func group(at index: Int) -> PhotoSelection? {
            indexes.contains(index) && selected.count > 1 ? selected : nil
        }

        private func focus(_ path: IndexPath, url: URL, beforeClick: PhotoSelection? = nil) -> Bool {
            if let group = beforeClick ?? group(at: path.item), group.urls.contains(url) {
                collection?.primaryIndex = path.item
                publish(group.focusing(url))
                if beforeClick != nil { reconcileSelection() }
            } else if indexes.contains(path.item) && selected.count == 0 {
                return false
            } else {
                select([path.item], primary: path.item)
            }
            return true
        }

        fileprivate func open(_ path: IndexPath, beforeClick: PhotoSelection? = nil) {
            guard parent.isPresented, !parent.isBrowsingDates, let url = photo(at: path.item)?.url else { return }
            if selected.count == 0, indexes.contains(path.item) {
                pendingOpen = path
                return
            }
            guard focus(path, url: url, beforeClick: beforeClick) else { return }
            libraryViewport = collection?.enclosingScrollView?.gridViewport
            parent.onOpen(url)
        }

        fileprivate func menu(at path: IndexPath) -> NSMenu? {
            guard parent.isPresented, !parent.isBrowsingDates, let photoMenu = parent.photoMenu,
                  let collection, let tile = collection.item(at: path) as? GridPhotoTile,
                  let url = tile.url, url == photo(at: path.item)?.url else { return nil }
            collection.window?.makeFirstResponder(collection)
            guard focus(path, url: url) else { return nil }
            // A scan can reorder the grid while the menu is open. Keep the photo's identity.
            return photoMenu(url)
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
            let pixels = max(128, Int(ceil(layout.thumbnailSide * scale / 64)) * 64)
            let edit = item.mayHaveEdit ? parent.library.savedEdit(for: item.url) : PhotoEdit()
            tile.display(item, edit: edit, pixels: pixels, pipeline: parent.imagePipeline,
                         showsFilenames: parent.showsFilenames,
                         menu: { [weak self] in self?.menu(at: path) }) { [weak self] in
                self?.open(path)
            }
        }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { count }

        func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
            let tile = collectionView.makeItem(withIdentifier: GridPhotoTile.reuse, for: indexPath) as! GridPhotoTile
            configure(tile, at: indexPath)
            return tile
        }

        func collectionView(_ collectionView: NSCollectionView, canDragItemsAt paths: Set<IndexPath>,
                            with event: NSEvent) -> Bool {
            guard parent.isPresented, !parent.isBrowsingDates, parent.photoDrag != nil, !paths.isEmpty else { return false }
            // Don't let AppKit drag a previous selection while a bulk lookup is in flight.
            return paths.count == 1 || (paths.count == selected.count && indexes.count == selected.count)
        }

        func collectionView(_ collectionView: NSCollectionView,
                            pasteboardWriterForItemAt path: IndexPath) -> NSPasteboardWriting? {
            guard parent.isPresented, !parent.isBrowsingDates, let drag = parent.photoDrag else { return nil }
            let url: URL
            if indexes.contains(path.item) {
                // Selected URLs are already in grid order, including offscreen photos.
                guard indexes.count == selected.count else { return nil }
                url = selected.urls[indexes.count(in: 0..<path.item)]
            } else {
                guard let item = photo(at: path.item) else { return nil }
                url = item.url
            }
            if let tile = collectionView.item(at: path) as? GridPhotoTile, tile.url != url { return nil }
            return drag(url)
        }

        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                            willBeginAt screenPoint: NSPoint, forItemsAt paths: Set<IndexPath>) {
            if paths.count > 1 { session.draggingFormation = .stack }
            guard let change = parent.onDragChange else { return }
            if paths.count == selected.count && paths.allSatisfy({ indexes.contains($0.item) }) {
                change(selected.urls)
            } else if paths.count == 1, let path = paths.first, let item = photo(at: path.item) {
                change([item.url])
            }
        }

        func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                            endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
            parent.onDragChange?([])
        }

        func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
            let next = collectionView.selectionIndexes
            if next != indexes { select(next, primary: next.last) }
        }

        func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
            let next = collectionView.selectionIndexes
            if next != indexes { select(next, primary: next.last) }
        }

        fileprivate func stop() {
            cancelRestoration()
            parent.onDragChange?([])
            orderTask?.cancel()
            refreshTask?.cancel()
            selectionTask?.cancel()
            for case let tile as GridPhotoTile in collection?.visibleItems() ?? [] { tile.clear() }
        }
    }
}
