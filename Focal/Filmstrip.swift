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

// Each photo has a fixed scroll destination. Expanding the space between
// thumbnail boundaries keeps gaps and hit targets aligned at every scale.
private final class StripLayout: NSCollectionViewFlowLayout {
    static let pitch: CGFloat = 48
    private static let gap: CGFloat = 5
    private var count = 0
    private var viewport = CGSize.zero
    private var focus: CGFloat = 0
    // Only direct manipulation blends the two photos under the center.
    // Clicking across the strip should never light up intervening photos.
    var selectedIndex: Int? {
        didSet { if selectedIndex != oldValue { invalidateLayout() } }
    }

    override func prepare() {
        super.prepare()
        guard let collectionView, let scroll = collectionView.enclosingScrollView else { return }
        count = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : 0
        viewport = scroll.contentSize
        focus = scroll.contentView.bounds.minX / Self.pitch
    }

    override var collectionViewContentSize: NSSize {
        NSSize(width: viewport.width + CGFloat(max(0, count - 1)) * Self.pitch, height: viewport.height)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        newBounds.size != viewport || newBounds.minX / Self.pitch != focus
    }

    // A cosine falloff across two neighbors on each side. Outside this range
    // the offset is constant, so faraway thumbnails keep their normal size.
    private func spread(_ distance: CGFloat) -> CGFloat {
        let t = min(1, max(-1, distance / 2.5))
        return 26 * (t + sin(.pi * t) / .pi)
    }

    override func layoutAttributesForItem(at path: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard path.section == 0, path.item >= 0, path.item < count else { return nil }
        let distance = CGFloat(path.item) - focus
        let left = spread(distance - 0.5)
        let right = spread(distance + 0.5)
        let side = Self.pitch - Self.gap + right - left
        let center = viewport.width / 2 + CGFloat(path.item) * Self.pitch + (left + right) / 2
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: path)
        attributes.frame = CGRect(x: center - side / 2, y: (viewport.height - side) / 2, width: side, height: side)
        if let selectedIndex {
            attributes.alpha = path.item == selectedIndex ? 1 : 0.5
        } else {
            let t = max(0, 1 - abs(distance))
            attributes.alpha = 0.5 + 0.5 * t * t * (3 - 2 * t)
        }
        return attributes
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        let visible = rect.intersection(NSRect(origin: .zero, size: collectionViewContentSize))
        guard !visible.isEmpty else { return [] }
        let first = max(0, Int(floor((visible.minX - viewport.width / 2) / Self.pitch)) - 1)
        let end = min(count, Int(ceil((visible.maxX - viewport.width / 2) / Self.pitch)) + 2)
        guard first < end else { return [] }
        return (first..<end).compactMap { index in
            let attributes = layoutAttributesForItem(at: IndexPath(item: index, section: 0))
            return attributes?.frame.intersects(rect) == true ? attributes : nil
        }
    }
}

// Keep subpixel position and velocity between display frames. A new click can
// continue the current glide or change direction without overshooting its target.
struct FilmstripGlide {
    private(set) var x: CGFloat
    private(set) var velocity: CGFloat
    let target: CGFloat
    private let spring: Spring

    init(from x: CGFloat, to target: CGFloat, velocity: CGFloat = 0) {
        self.x = x
        self.target = target
        let distance = target - x
        let steps = abs(distance) / StripLayout.pitch
        let duration = min(0.26, 0.12 + 0.04 * sqrt(steps))
        spring = Spring(settlingDuration: duration, dampingRatio: 1)
        self.velocity = distance * velocity > 0 ? velocity : 0
    }

    mutating func advance(by interval: TimeInterval) {
        let remaining = target - x
        spring.update(value: &x, velocity: &velocity, target: target, deltaTime: interval)
        if abs(target - x) < 0.25 || (target - x) * remaining <= 0 {
            x = target
            velocity = 0
        }
    }
}

private final class StripScrollView: NSScrollView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private let model: Workspace
    private let strip = NSCollectionView()
    private let row = StripLayout()
    private var movement: CADisplayLink?
    private var glide: FilmstripGlide?
    private var lastFrame: CFTimeInterval = 0
    private var wheelPosition: CGFloat?
    private var isScrubbing = false
    private var source: StripContent?
    private var viewport = CGSize.zero
    private let pageSize = 32
    private var pages = [Int: [PhotoItem]]()
    private var requests = [Int: Task<Void, Never>]()

    init(model: Workspace) {
        self.model = model
        super.init(frame: .zero)
        horizontalScrollElasticity = .none
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        verticalScrollElasticity = .none
        strip.autoresizingMask = [.height]
        strip.backgroundColors = [.clear]
        strip.isSelectable = true
        strip.allowsEmptySelection = false
        strip.setAccessibilityLabel("Filmstrip")
        // AppKit sizes the document for a vertical grid by default. The full
        // horizontal extent must be inside its bounds for native hit testing.
        row.scrollDirection = .horizontal
        strip.collectionViewLayout = row
        strip.register(GridPhotoTile.self, forItemWithIdentifier: GridPhotoTile.reuse)
        strip.dataSource = self
        strip.delegate = self
        documentView = strip
    }

    // A flow layout tries to install a scrollbar. The strip itself is the
    // scrubber, and a legacy scrollbar would take space from its thumbnails.
    override var hasHorizontalScroller: Bool {
        get { false }
        set {}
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
                row.invalidateLayout()
            } else {
                configureVisible()
            }
        }
        if reveal {
            let wheel = !replace && wheelPosition?.rounded() == CGFloat(next.position)
            if !wheel { resetWheel() }
            row.selectedIndex = isScrubbing ? nil : next.position
            strip.selectionIndexes = IndexSet(integer: next.position)
            strip.layoutSubtreeIfNeeded()
            if !isScrubbing {
                centerSelection(animated: !replace && (wheel || NSApp.currentEvent?.type != .keyDown))
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopMovement()
            resetWheel()
        } else {
            centerSelection(animated: false)
        }
    }

    override func layout() {
        super.layout()
        guard contentSize != viewport else { return }
        viewport = contentSize
        resetWheel()
        row.invalidateLayout()
        strip.layoutSubtreeIfNeeded()
        centerSelection(animated: false)
    }

    private func centerSelection(animated: Bool) {
        guard source != nil, viewport.width > 0 else { return }
        row.selectedIndex = model.position
        let target = CGFloat(model.position) * StripLayout.pitch
        let startX = contentView.bounds.minX
        let travel = abs(target - startX)
        guard animated, travel > 0, travel <= viewport.width / 2, window?.occlusionState.contains(.visible) == true,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            stopMovement()
            scrollStrip(to: target)
            return
        }
        // Retarget the current motion instead of queueing one per photo.
        if glide?.target == target { return }
        glide = FilmstripGlide(from: startX, to: target, velocity: glide?.velocity ?? 0)
        lastFrame = CACurrentMediaTime()
        guard movement == nil else { return }
        let link = displayLink(target: self, selector: #selector(advance(_:)))
        movement = link
        link.add(to: .main, forMode: .common)
    }

    @objc private func advance(_ link: CADisplayLink) {
        guard var glide, link === movement else { return }
        glide.advance(by: max(0, link.targetTimestamp - lastFrame))
        lastFrame = link.targetTimestamp
        if glide.x == glide.target || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            stopMovement()
            scrollStrip(to: glide.target)
        } else {
            self.glide = glide
            scrollStrip(to: glide.x)
        }
    }

    private func scrollStrip(to x: CGFloat) {
        contentView.scroll(to: NSPoint(x: x, y: 0))
        reflectScrolledClipView(contentView)
    }

    private func stopMovement() {
        movement?.invalidate()
        movement = nil
        glide = nil
    }

    private func resetWheel() {
        wheelPosition = nil
        isScrubbing = false
    }

    override func scrollWheel(with event: NSEvent) {
        guard model.filmstripVisible, source?.session == model.filmstripRevision,
              source?.count == model.total else { return }
        let momentum = !event.momentumPhase.isEmpty
        let phase = momentum ? event.momentumPhase : event.phase
        let ended = phase == .ended || phase == .cancelled
        if wheelPosition?.rounded() != CGFloat(model.position) || event.phase == .began { resetWheel() }
        // Don't let an old gesture continue after a click, key press or change of session.
        if (momentum || ended) && wheelPosition == nil { return }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let delta = abs(dx) >= abs(dy) ? dx : dy
        guard delta != 0 || ended else { return }
        let change = event.hasPreciseScrollingDeltas ? -delta / StripLayout.pitch : -delta
        let precise = event.hasPreciseScrollingDeltas && !phase.isEmpty
        let start = wheelPosition ?? (precise ? contentView.bounds.minX / StripLayout.pitch : CGFloat(model.position))
        let position = min(CGFloat(model.total - 1), max(0, start + change))
        let index = Int(position.rounded())
        wheelPosition = position
        // Track fingers and momentum directly. Only a change of nearest photo
        // should load a preview, even if a single event spans several items.
        isScrubbing = precise && !ended && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if index != model.position {
            model.jump(to: index)
            if model.position != index {
                resetWheel()
                centerSelection(animated: false)
                return
            }
        }
        if isScrubbing {
            stopMovement()
            row.selectedIndex = nil
            scrollStrip(to: position * StripLayout.pitch)
        } else if ended {
            centerSelection(animated: true)
            if momentum || phase == .cancelled { resetWheel() }
        }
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
        guard let path = paths.first else { return }
        if let url = (collectionView.item(at: path) as? GridPhotoTile)?.url {
            select(path.item, matching: url)
        }
        if model.position != path.item { strip.selectionIndexes = IndexSet(integer: model.position) }
    }

    private func select(_ index: Int, matching url: URL) {
        guard model.filmstripVisible, source?.session == model.filmstripRevision,
              source?.count == model.total else { return }
        resetWheel()
        let previous = model.position
        model.jump(to: index, matching: url)
        if model.position == previous { centerSelection(animated: true) }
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
        // Decode once for the largest, aspect-filled thumbnail, including on Retina.
        let edit = item.mayHaveEdit ? model.library.savedEdit(for: item.url) : PhotoEdit()
        tile.display(item, edit: edit, pixels: 192, pipeline: .shared,
                     showsFilenames: false) { [weak self] in
            self?.select(index, matching: item.url)
        }
    }

    private func load(_ page: Int) {
        guard requests[page] == nil else { return }
        let radius = 1 + Int(ceil(viewport.width / (CGFloat(pageSize) * StripLayout.pitch)))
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
        stopMovement()
        resetPages()
        for case let tile as GridPhotoTile in strip.visibleItems() { tile.clear() }
    }
}
