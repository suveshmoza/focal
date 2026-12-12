import Foundation

/// The order is a snapshot of the grid, independent of AppKit's unordered
/// index paths. The primary photo drives keyboard navigation and menus.
struct PhotoSelection: Equatable, Sendable {
    let urls: [URL]
    let primary: URL?
    let anchor: URL?
    var count: Int { urls.count }

    init(_ url: URL? = nil) {
        self.init(urls: url.map { [$0] } ?? [])
    }

    init(urls: [URL], primary: URL? = nil, anchor: URL? = nil) {
        self.urls = urls
        self.primary = primary ?? urls.first
        self.anchor = anchor ?? self.primary
    }
}
