import AppKit
import Combine
import SwiftUI

/// Both the toolbar and the View menu reflect the same ordering.
@MainActor
final class LibraryControls: NSObject, NSSearchFieldDelegate, NSMenuDelegate, NSMenuItemValidation {
    private unowned let model: Workspace
    private weak var searchItem: NSSearchToolbarItem?
    private weak var filterButton: NSMenuToolbarItem?
    private let focusGrid: () -> Void
    private var filterTask: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()
    private var pendingFilters: LibraryFilters? {
        didSet {
            model.isPreparingFilters = pendingFilters != nil
            refreshFilterButton()
        }
    }

    init(model: Workspace, focusGrid: @escaping () -> Void = {}) {
        self.model = model
        self.focusGrid = focusGrid
        super.init()
        // Invalidate even a brief trip to another view before the pending
        // catalog read finishes. Never apply the old menu choice there.
        func invalidateOnChange<Value: Equatable>(_ publisher: Published<Value>.Publisher) {
            publisher.removeDuplicates().dropFirst().sink { [weak self] _ in
                self?.cancelFilterPreparation()
            }.store(in: &subscriptions)
        }
        invalidateOnChange(model.$folder)
        invalidateOnChange(model.$album)
        invalidateOnChange(model.$favoritesOnly)
        invalidateOnChange(model.$libraryView)
        invalidateOnChange(model.$photo)
        invalidateOnChange(model.$sort)
        invalidateOnChange(model.$ascending)
        invalidateOnChange(model.$searchInput)
        invalidateOnChange(model.$searchText)
        invalidateOnChange(model.$filters)
    }

    var available: Bool { model.photo == nil && model.slideshow == nil && !model.library.folders.isEmpty }

    private enum FilterAction {
        case favorites, edits(LibraryFilters.Edits), format(LibraryFilters.Format)
        case finderTag(String)
        case orientation(LibraryFilters.Orientation), metadata, clearMetadata, clear
    }

    private struct FinderTagList: Equatable {
        var revision = -1
        var selected: String?
    }

    func filterItem(_ id: NSToolbarItem.Identifier) -> NSMenuToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: id)
        item.label = "Filter Photos"
        item.menu = filterMenu()
        item.showsIndicator = false
        item.isBordered = true
        item.autovalidates = false
        filterButton = item
        refreshFilterButton()
        return item
    }

    private func refreshFilterButton() {
        guard let item = filterButton else { return }
        let filters = pendingFilters ?? model.filters
        let title = filters.isEmpty ? "Filter Photos" : "Filter Photos — " + filters.summary
        guard item.toolTip != title else { return }
        let symbol = "line.3.horizontal.decrease.circle" + (filters.isEmpty ? "" : ".fill")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.toolTip = title
    }

    func filterMenu() -> NSMenu {
        let menu = NSMenu(title: "Filter Photos")
        menu.delegate = self
        func add(_ title: String, _ option: FilterAction, to destination: NSMenu? = nil) {
            let item = (destination ?? menu).addItem(withTitle: title, action: #selector(changeFilter(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option
        }
        menu.addItem(.sectionHeader(title: "Status"))
        add("Favorites", .favorites)
        for status in LibraryFilters.Edits.allCases { add(status.rawValue, .edits(status)) }
        menu.addItem(.separator())
        let formats = NSMenu(title: "File Format")
        for format in SupportedPhotoFiles.formats { add(format.rawValue, .format(format), to: formats) }
        menu.addItem(withTitle: formats.title, action: nil, keyEquivalent: "").submenu = formats
        let tags = menu.addItem(withTitle: "Finder Tag", action: nil, keyEquivalent: "")
        tags.representedObject = FinderTagList()
        tags.submenu = NSMenu(title: tags.title)
        menu.addItem(.sectionHeader(title: "Orientation"))
        for orientation in LibraryFilters.Orientation.allCases { add(orientation.rawValue, .orientation(orientation)) }
        menu.addItem(.separator())
        addMetadataSearch(to: menu)
        add("Clear Metadata Search", .clearMetadata)
        menu.addItem(.separator())
        add("Clear Filters", .clear)
        return menu
    }

    @discardableResult
    func addMetadataSearch(to menu: NSMenu) -> NSMenuItem {
        let item = menu.addItem(withTitle: "Search by Metadata…", action: #selector(changeFilter(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = FilterAction.metadata
        item.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        return item
    }

    @objc private func changeFilter(_ sender: NSMenuItem) {
        guard available, let action = sender.representedObject as? FilterAction else { return }
        // Checkmarks follow rapid choices immediately. The grid keeps its
        // current query until a background reader has prepared the new IDs.
        var filters = pendingFilters ?? model.filters
        switch action {
        case .favorites: filters.favoritesOnly.toggle()
        case .edits(let value): filters.edits = filters.edits == value ? nil : value
        case .format(let value): filters.format = filters.format == value ? nil : value
        case .finderTag(let tag): filters.finderTag = filters.finderTag == tag ? nil : tag
        case .orientation(let value): filters.orientation = filters.orientation == value ? nil : value
        case .metadata: model.showingMetadataSearch = true; return
        case .clearMetadata: filters.metadata = MetadataSearch()
        case .clear: filters = LibraryFilters()
        }
        guard filters != model.filters else { cancelFilterPreparation(); return }
        filterTask?.cancel()
        pendingFilters = filters
        var request = model.query
        request.filters = filters
        filterTask = Task { [weak self, library = model.library] in
            guard !Task.isCancelled else { return }
            await library.prepare(request)
            guard !Task.isCancelled, let self else { return }
            filterTask = nil
            if available { model.setFilters(request.filters) }
            pendingFilters = nil
        }
    }

    private func cancelFilterPreparation() {
        guard let filterTask else { return }
        filterTask.cancel()
        self.filterTask = nil
        pendingFilters = nil
    }

    func sortItem(_ id: NSToolbarItem.Identifier) -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: id)
        item.label = "Sort By"
        item.toolTip = "Sort Photos"
        item.image = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: "Sort Photos")
        item.menu = sortMenu()
        item.showsIndicator = false
        item.isBordered = true
        item.autovalidates = false
        return item
    }

    func sortMenu() -> NSMenu {
        let menu = NSMenu(title: "Sort By")
        menu.delegate = self
        for field in LibrarySort.allCases {
            let item = menu.addItem(withTitle: field.title, action: #selector(changeSort(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = field.rawValue
        }
        menu.addItem(.separator())
        for (index, title) in ["Ascending", "Descending"].enumerated() {
            let item = menu.addItem(withTitle: title, action: #selector(changeDirection(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
        }
        menuNeedsUpdate(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let filters = pendingFilters ?? model.filters
        for item in menu.items where !item.isSeparatorItem {
            if item.isSectionHeader { continue }
            if let submenu = item.submenu {
                item.isEnabled = available && !model.showingLibrarySheet && !(NSApp.keyWindow?.windowController is SettingsWindow)
                if let list = item.representedObject as? FinderTagList {
                    let next = FinderTagList(revision: model.library.revision, selected: filters.finderTag)
                    if item.isEnabled && list != next {
                        updateFinderTags(submenu, selected: filters.finderTag)
                        item.representedObject = next
                    }
                    item.state = filters.finderTag == nil ? .off : .on
                } else {
                    item.state = filters.format == nil ? .off : .on
                }
                continue
            }
            if let filter = item.representedObject as? FilterAction {
                if case .favorites = filter { item.isHidden = model.favoritesOnly }
                if case .clearMetadata = filter { item.isHidden = (pendingFilters ?? model.filters).metadata.isEmpty }
                continue
            }
            if let raw = item.representedObject as? String {
                item.state = raw == model.sort.rawValue ? .on : .off
            } else {
                let ascending = item.tag == 0
                switch model.sort {
                case .dateTaken, .dateModified: item.title = ascending ? "Oldest First" : "Newest First"
                case .filename: item.title = ascending ? "A to Z" : "Z to A"
                case .fileSize: item.title = ascending ? "Smallest First" : "Largest First"
                }
                item.state = model.ascending == ascending ? .on : .off
            }
        }
    }

    private func updateFinderTags(_ menu: NSMenu, selected: String?) {
        var tags = model.library.finderTags()
        // Keep a removed or renamed tag available for deselection.
        if let selected, !tags.contains(selected) { tags.insert(selected, at: 0) }
        menu.removeAllItems()
        if tags.isEmpty {
            menu.addItem(withTitle: "No Finder Tags", action: nil, keyEquivalent: "").isEnabled = false
        }
        for tag in tags {
            let item = menu.addItem(withTitle: tag, action: #selector(changeFilter(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = FilterAction.finderTag(tag)
            item.state = selected == tag ? .on : .off
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard available, !model.showingLibrarySheet, !(NSApp.keyWindow?.windowController is SettingsWindow) else { return false }
        guard let action = menuItem.representedObject as? FilterAction else { return model.libraryView == .allPhotos }
        let filters = pendingFilters ?? model.filters
        switch action {
        case .favorites: menuItem.state = filters.favoritesOnly ? .on : .off
        case .edits(let value): menuItem.state = filters.edits == value ? .on : .off
        case .format(let value): menuItem.state = filters.format == value ? .on : .off
        case .finderTag(let tag): menuItem.state = filters.finderTag == tag ? .on : .off
        case .orientation(let value): menuItem.state = filters.orientation == value ? .on : .off
        case .metadata: menuItem.state = filters.metadata.isEmpty ? .off : .on
        case .clearMetadata: return !filters.metadata.isEmpty
        case .clear: return !filters.isEmpty
        }
        return true
    }

    @objc private func changeSort(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let field = LibrarySort(rawValue: raw), field != model.sort else { return }
        model.setSort(field)
    }

    @objc private func changeDirection(_ sender: NSMenuItem) {
        model.setSort(model.sort, ascending: sender.tag == 0)
    }

    func searchItem(_ id: NSToolbarItem.Identifier) -> NSSearchToolbarItem {
        let item = NSSearchToolbarItem(itemIdentifier: id)
        item.label = "Search"
        item.toolTip = "Search Filenames (⌘F) or Metadata (⇧⌘F)"
        item.preferredWidthForSearchField = 190
        item.visibilityPriority = .user
        item.autovalidates = false
        let field = NSSearchField()
        field.placeholderString = "Search filenames"
        field.setAccessibilityLabel("Search photos by filename")
        let options = NSMenu()
        addMetadataSearch(to: options)
        field.searchMenuTemplate = options
        field.stringValue = model.searchInput
        field.delegate = self
        field.sendsSearchStringImmediately = true
        item.searchField = field
        let maximum = field.widthAnchor.constraint(lessThanOrEqualToConstant: 190)
        maximum.priority = .init(999)
        maximum.isActive = true
        searchItem = item
        return item
    }

    func beginSearch() {
        guard available else { return }
        model.changeLibraryView(.allPhotos, remember: false)
        searchItem?.beginSearchInteraction()
    }

    func refresh() {
        refreshFilterButton()
        guard let field = searchItem?.searchField, field.stringValue != model.searchInput else { return }
        field.stringValue = model.searchInput
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        model.search(field.stringValue)
    }

    func searchFieldDidEndSearching(_ sender: NSSearchField) {
        if sender.stringValue.isEmpty { model.search("") }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            model.search("")
            refresh()
        case #selector(NSResponder.insertNewline(_:)):
            model.search(control.stringValue, immediately: true)
        default: return false
        }
        searchItem?.endSearchInteraction()
        DispatchQueue.main.async { [weak self] in self?.focusGrid() }
        return true
    }
}

/// Keep the title width independent of the current selection. In compact
/// windows AppKit can truncate its native subtitle more gracefully.
@MainActor
final class LibraryTitleItem: NSToolbarItem {
    static let id = NSToolbarItem.Identifier("libraryTitle")
    private let host = NSHostingView(rootView: LibraryTitle())
    private lazy var width = host.widthAnchor.constraint(equalToConstant: 160)

    static func availableWidth(window: CGFloat, sidebar: CGFloat) -> CGFloat? {
        // Leave room for half of the centered tabs and the toolbar margins.
        let space = floor(window / 2) - max(140, sidebar) - 150
        return space >= 150 ? min(space, 256) : nil
    }

    // Grow the field in pairs of digits. This keeps the trailing text still at
    // 9 → 10 and 999 → 1,000 without padding a small selection to the library size.
    static func countPlaceholder(_ value: Int, limit: Int = .max) -> Int {
        var sample = 10
        while value / sample >= 10, sample <= Int.max / 100 { sample *= 100 }
        return max(value, min(sample, limit))
    }

    init() {
        super.init(itemIdentifier: Self.id)
        label = "Library Title"
        visibilityPriority = .high
        autovalidates = false
        isBordered = false
        host.sizingOptions = []
        width.isActive = true
        host.heightAnchor.constraint(equalToConstant: 32).isActive = true
        view = host
        // Hosting views cannot be archived into AppKit's overflow menu.
        menuFormRepresentation = NSMenuItem()
    }

    func update(title: String, counts: LibrarySubtitle, width available: CGFloat) {
        if width.constant != available { width.constant = available }
        guard title != host.rootView.name || counts != host.rootView.counts else { return }
        host.rootView = LibraryTitle(name: title, counts: counts)
        toolTip = title + "\n" + counts.text
        menuFormRepresentation?.title = title + " — " + counts.text
    }
}

private struct LibraryTitle: View {
    var name = ""
    var counts = LibrarySubtitle(total: 0, unit: "items", selected: 0, suffix: "")
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: name)
                .font(.system(size: NSFont.systemFontSize, weight: .semibold))
                .truncationMode(.middle)
            HStack(spacing: 0) {
                digits(counts.total)
                Text(verbatim: " " + counts.unit)
                if counts.selected > 0 {
                    Text(verbatim: " · ")
                    digits(counts.selected, limit: counts.total)
                    Text(verbatim: " selected")
                }
                if !counts.suffix.isEmpty {
                    Text(verbatim: counts.suffix).layoutPriority(-1)
                }
            }
            .font(.system(size: NSFont.smallSystemFontSize))
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(counts.text)
            .accessibilityIdentifier("library-counts")
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 16)
        .allowsHitTesting(false)
    }

    private func digits(_ value: Int, limit: Int = .max) -> some View {
        let sample = LibraryTitleItem.countPlaceholder(value, limit: limit)
        return Text(verbatim: sample.formatted())
            .hidden()
            .overlay(alignment: .trailing) {
                Text(verbatim: value.formatted())
                    .contentTransition(reduced ? .identity : .numericText(value: Double(value)))
                    .animation(FocalMotion.control.animation(reduced: reduced), value: value)
            }
            .monospacedDigit()
            .fixedSize()
    }
}
