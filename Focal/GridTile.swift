import AppKit

// Layer contents hold only the decoded thumbnail. AppKit can recycle the cell
// without constructing an NSImage or laying out a SwiftUI tree per photograph.
private final class ThumbnailSurface: NSView {
    var photo: CGImage? { didSet { needsDisplay = true } }
    var showsSelection = false { didSet { needsDisplay = true } }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.contents = photo
        layer?.contentsGravity = .resizeAspectFill
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = showsSelection ? 3 : 0
        layer?.borderColor = NSColor.controlAccentColor.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

private final class GridTileView: NSView {
    let surface = ThumbnailSurface()
    let caption = NSTextField(labelWithString: "")
    let unavailable = NSImageView()
    private var mediaBadge: NSImageView?
    private var mediaSymbol: String?
    private var heart: NSImageView?
    private var rawBadge: NSTextField?
    private(set) var isRAW = false
    var openPhoto: (() -> Void)?
    var photoMenu: (() -> NSMenu?)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        surface.wantsLayer = true
        surface.layerContentsRedrawPolicy = .onSetNeedsDisplay
        caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caption.textColor = .labelColor
        caption.lineBreakMode = .byTruncatingMiddle
        caption.maximumNumberOfLines = 1
        caption.alignment = .center
        unavailable.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        unavailable.contentTintColor = .secondaryLabelColor
        unavailable.isHidden = true
        addSubview(surface)
        addSubview(caption)
        addSubview(unavailable)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        surface.setAccessibilityElement(false)
        caption.setAccessibilityElement(false)
        unavailable.setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let offset = caption.isHidden ? 0 : GridPhotoTile.captionHeight
        surface.frame = NSRect(x: 0, y: offset, width: bounds.width, height: max(1, bounds.height - offset))
        heart?.frame = NSRect(x: 5, y: offset + 5, width: 20, height: 20)
        mediaBadge?.frame = NSRect(x: bounds.maxX - 25, y: bounds.maxY - 25, width: 20, height: 20)
        mediaBadge?.isHidden = mediaSymbol == nil || surface.frame.width < 64
        if let rawBadge {
            rawBadge.setFrameOrigin(NSPoint(x: bounds.maxX - rawBadge.frame.width - 5,
                                            y: bounds.maxY - rawBadge.frame.height - 5))
            // The same cells are used for the filmstrip's much smaller thumbnails.
            rawBadge.isHidden = !isRAW || surface.frame.width < 64
        }
        unavailable.frame = NSRect(x: surface.frame.midX - 10, y: surface.frame.midY - 10, width: 20, height: 20)
        caption.frame = NSRect(x: 2, y: 1, width: max(0, bounds.width - 4), height: 17)
    }

    private func makeBadge(_ symbol: String) -> NSImageView {
        let badge = NSImageView()
        badge.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        badge.symbolConfiguration = .init(pointSize: 11, weight: .medium)
        badge.contentTintColor = .white
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.46).cgColor
        badge.layer?.cornerRadius = 10
        badge.setAccessibilityElement(false)
        addSubview(badge)
        needsLayout = true
        return badge
    }

    func showMediaBadge(_ symbol: String?) {
        guard symbol != mediaSymbol else { return }
        mediaSymbol = symbol
        if let symbol {
            if let mediaBadge {
                mediaBadge.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            } else {
                mediaBadge = makeBadge(symbol)
            }
        }
        mediaBadge?.isHidden = symbol == nil || surface.frame.width < 64
    }

    func showFavorite(_ marked: Bool, bounce: Bool = false) {
        if marked && heart == nil { heart = makeBadge("heart.fill") }
        guard let heart else { return }
        if !marked { heart.removeAllSymbolEffects(animated: false) }
        heart.isHidden = !marked
        if marked && bounce {
            layoutSubtreeIfNeeded()
            heart.addSymbolEffect(.bounce, options: .speed(1.5))
        }
    }

    func showRAW(_ raw: Bool) {
        guard raw != isRAW else { return }
        isRAW = raw
        if raw && rawBadge == nil {
            let badge = NSTextField(labelWithString: "RAW")
            badge.font = .systemFont(ofSize: 10, weight: .semibold)
            badge.textColor = .white
            badge.alignment = .center
            badge.sizeToFit()
            badge.frame.size.width += 6
            badge.wantsLayer = true
            badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
            badge.layer?.cornerRadius = 4
            badge.setAccessibilityElement(false)
            addSubview(badge)
            rawBadge = badge
        }
        rawBadge?.isHidden = !raw
        needsLayout = true
    }

    override func accessibilityPerformPress() -> Bool {
        guard let openPhoto else { return false }
        openPhoto()
        return true
    }

    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if selector == #selector(accessibilityPerformShowMenu) { return photoMenu != nil }
        return super.isAccessibilitySelectorAllowed(selector)
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard !visibleRect.isEmpty, let menu = photoMenu?() else { return false }
        menu.popUp(positioning: nil, at: NSPoint(x: visibleRect.midX, y: visibleRect.midY), in: self)
        return true
    }
}

final class GridPhotoTile: NSCollectionViewItem {
    static let captionHeight: CGFloat = 22
    static let reuse = NSUserInterfaceItemIdentifier("PhotoThumbnail")
    private struct Request: Equatable {
        let url: URL
        let modified: Date
        let sourceIdentity: String?
        let edit: PhotoEdit
        let pixels: Int
    }

    private var request: Request?
    private var uprightSize = CGSize.zero
    private var task: Task<Void, Never>?
    private var tile: GridTileView { view as! GridTileView }
    var url: URL? { request?.url }
    var thumbnail: CGImage? { tile.surface.photo }
    var photoSize: CGSize? {
        guard let request, uprightSize.width > 0, uprightSize.height > 0 else { return nil }
        return request.edit.outputSize(for: uprightSize)
    }

    // This tile uses a layer for its thumbnail, so AppKit's default imageView
    // drag component would be empty.
    override var draggingImageComponents: [NSDraggingImageComponent] {
        let icon = NSDraggingImageComponent(key: .icon)
        let area = tile.surface.frame
        if let thumbnail {
            let size = CGSize(width: thumbnail.width, height: thumbnail.height)
            let scale = min(area.width / size.width, area.height / size.height)
            icon.frame = area.insetBy(dx: (area.width - size.width * scale) / 2,
                                      dy: (area.height - size.height * scale) / 2)
            icon.contents = NSImage(cgImage: thumbnail, size: icon.frame.size)
        } else {
            icon.frame = area.insetBy(dx: area.width / 3, dy: area.height / 3)
            icon.contents = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        }
        return [icon]
    }

    func thumbnailFrame(in container: NSView) -> CGRect {
        tile.surface.convert(tile.surface.bounds, to: container)
    }

    // Hide the duplicate thumbnail until the returning image reaches its cell.
    func reveal(after delay: TimeInterval) {
        let reveal = CABasicAnimation(keyPath: "opacity")
        reveal.fromValue = 0
        reveal.toValue = 1
        reveal.duration = 0.08
        reveal.beginTime = CACurrentMediaTime() + delay
        reveal.fillMode = .backwards
        tile.surface.layer?.add(reveal, forKey: "reveal")
    }

    func cancelReveal() { tile.surface.layer?.removeAnimation(forKey: "reveal") }

    func bounceFavorite() { tile.showFavorite(true, bounce: true) }

    override func loadView() { view = GridTileView() }

    override var isSelected: Bool {
        didSet {
            tile.surface.showsSelection = isSelected
            tile.setAccessibilitySelected(isSelected)
        }
    }

    func display(_ item: PhotoItem, edit: PhotoEdit, pixels: Int, pipeline: ImagePipeline,
                 showsFilenames: Bool = true, menu: (() -> NSMenu?)? = nil, open: @escaping () -> Void) {
        let next = Request(url: item.url, modified: item.modified, sourceIdentity: item.sourceIdentity, edit: edit, pixels: pixels)
        uprightSize = item.uprightSize
        tile.openPhoto = open
        tile.photoMenu = menu
        // Captions and favorite marks can change without a new image request.
        if tile.caption.isHidden == showsFilenames {
            tile.caption.isHidden = !showsFilenames
            tile.needsLayout = true
        }
        let name = item.url.lastPathComponent
        let samePhoto = request?.url == item.url && request?.sourceIdentity == item.sourceIdentity
        if !samePhoto {
            tile.showFavorite(false)
            tile.showRAW(ImageFile.rawExtensions.contains(item.url.pathExtension.lowercased()))
        }
        tile.showFavorite(item.isFavorite)
        let video = VideoFile.contains(item.url)
        let badge: (symbol: String, label: String)?
        if item.isLivePhoto { badge = ("livephoto", "Live Photo") }
        else if video { badge = ("video.fill", "Video") }
        else if item.isAnimated { badge = ("play.fill", "Animated") }
        else { badge = nil }
        tile.showMediaBadge(badge?.symbol)
        let label = tile.isRAW ? name + ", RAW" : name + (badge.map { ", " + $0.label } ?? "")
        tile.setAccessibilityLabel(item.isFavorite ? label + ", Favorite" : label)
        guard next != request else { return }
        task?.cancel()
        request = next
        if !samePhoto {
            cancelReveal()
            tile.surface.photo = nil
        }
        tile.caption.stringValue = name
        tile.toolTip = name
        tile.setAccessibilityHelp(video ? "Open video" : "Open photo")
        tile.unavailable.isHidden = true
        task = Task { [weak self] in
            do {
                let image = try await pipeline.thumbnail(
                    url: next.url, modified: next.modified, edit: next.edit, pixels: next.pixels
                )
                guard !Task.isCancelled, let self, self.request == next else { return }
                self.tile.surface.photo = image
            } catch {
                guard !Task.isCancelled, let self, self.request == next else { return }
                self.tile.surface.photo = nil
                self.tile.unavailable.isHidden = false
                self.tile.toolTip = "Preview unavailable: " + name
                self.tile.setAccessibilityHelp(video ? "Preview unavailable. Open video." : "Preview unavailable. Open photo.")
            }
        }
    }

    func clear() {
        cancelReveal()
        task?.cancel()
        task = nil
        request = nil
        tile.surface.photo = nil
        tile.openPhoto = nil
        tile.photoMenu = nil
        tile.showFavorite(false)
        tile.showMediaBadge(nil)
        tile.showRAW(false)
        tile.unavailable.isHidden = true
        tile.caption.stringValue = ""
        tile.toolTip = nil
        tile.setAccessibilityLabel(nil)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        clear()
    }
}
