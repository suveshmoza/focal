import Foundation

/// The order is a snapshot of the grid, independent of AppKit's unordered
/// index paths. The primary photo drives keyboard navigation and menus.
struct PhotoSelection: Equatable, Sendable {
    let urls: [URL]
    private(set) var primary: URL?
    let anchor: URL?
    let containsVideo: Bool
    private(set) var isResolving = false
    var count: Int { urls.count }

    static let resolving: PhotoSelection = {
        var selection = PhotoSelection()
        selection.isResolving = true
        return selection
    }()

    init(_ url: URL? = nil) {
        self.init(urls: url.map { [$0] } ?? [])
    }

    init(urls: [URL], primary: URL? = nil, anchor: URL? = nil) {
        self.urls = urls
        self.primary = primary ?? urls.first
        self.anchor = anchor ?? self.primary
        containsVideo = urls.contains(where: VideoFile.contains)
    }

    func focusing(_ url: URL) -> Self {
        var copy = self
        copy.primary = url
        return copy
    }
}
