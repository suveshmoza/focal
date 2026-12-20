import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum LibraryView: Int, CaseIterable {
    case years, months, allPhotos

    var title: String {
        switch self {
        case .years: return "Years"
        case .months: return "Months"
        case .allPhotos: return "All Photos"
        }
    }
}

/// The window subtitle and the animated title expose the same localized counts.
struct LibrarySubtitle: Equatable {
    let total: Int
    let unit: String
    let selected: Int
    let suffix: String

    var text: String {
        let selection = selected > 0 ? " · \(selected.formatted()) selected" : ""
        return "\(total.formatted()) \(unit)" + selection + suffix
    }
}

// Shared display settings apply to all windows. Navigation and drafts belong to one workspace.
@MainActor
final class ViewingPreferences: ObservableObject {
    let preferences: UserDefaults
    @Published var showsMenuBarItem: Bool {
        didSet { preferences.set(showsMenuBarItem, forKey: "showsMenuBarItem") }
    }
    @Published var cellSize: Double {
        didSet { preferences.set(cellSize, forKey: "thumbnailSize") }
    }
    @Published var showsFilenames: Bool {
        didSet { preferences.set(showsFilenames, forKey: "showsFilenames") }
    }
    @Published var showsFilmstrip: Bool {
        didSet { preferences.set(showsFilmstrip, forKey: "showsFilmstrip") }
    }
    @Published var enlargeSmallPhotos: Bool {
        didSet { preferences.set(enlargeSmallPhotos, forKey: "enlargeSmallPhotos") }
    }
    @Published var viewerBackground: ViewerBackground {
        didSet { preferences.set(viewerBackground.rawValue, forKey: "viewerBackground") }
    }

    init(_ preferences: UserDefaults) {
        self.preferences = preferences
        showsMenuBarItem = preferences.bool(forKey: "showsMenuBarItem")
        let size = preferences.double(forKey: "thumbnailSize")
        cellSize = size > 0 ? min(256, max(100, size)) : 164
        showsFilenames = preferences.object(forKey: "showsFilenames") as? Bool ?? true
        showsFilmstrip = preferences.bool(forKey: "showsFilmstrip")
        enlargeSmallPhotos = preferences.bool(forKey: "enlargeSmallPhotos")
        viewerBackground = preferences.string(forKey: "viewerBackground").flatMap(ViewerBackground.init) ?? .system
    }
}

@MainActor
final class Workspace: ObservableObject {
    enum WindowRequest {
        case photos(PhotoSelection), folder(UUID?), favorites, album(UUID)
    }
    var openInNewWindow: ((WindowRequest) -> Void)?
    weak var window: NSWindow?
    var hostWindow: NSWindow? { window ?? (openInNewWindow == nil ? NSApp.mainWindow : nil) }

    let library: PhotoLibrary
    lazy var photoActions = PhotoActions(model: self)
    lazy var albumActions = AlbumActions(model: self)
    lazy var fileOperations = PhotoFileOperations(model: self)
    lazy var recents = RecentPhotos(model: self)
    let playback = ImagePlaybackController()
    let video = VideoPlaybackController()
    var viewingVideo: Bool { photo.map(VideoFile.contains) ?? false }
    @Published private(set) var liveMotion: URL?
    private var finderPairs: [URL: URL] = [:]
    private var motionLookup: Task<Void, Never>?
    var animationControlFocused = false
    private(set) var photoVisit = 0
    @Published var playingOriginal = false {
        didSet { if !playingOriginal { playback.pause() } }
    }
    private(set) var slideshow: Slideshow?
    @Published private var didRecordVisit = false
    @Published private(set) var folder: UUID?
    @Published private(set) var album: UUID?
    @Published var albumRequest: AlbumRequest?
    @Published var actionNotice: String?
    private var noticeTask: Task<Void, Never>?
    @Published private(set) var favoritesOnly = false
    @Published private(set) var filters = LibraryFilters()
    @Published var showingMetadataSearch = false
    var showingLibrarySheet: Bool { showingMetadataSearch || albumRequest != nil }
    var isPreparingFilters = false
    var showingFavorites: Bool { favoritesOnly || filters.favoritesOnly }
    @Published var selectedPhotos = PhotoSelection() {
        didSet {
            if oldValue.urls != selectedPhotos.urls { photoActions.prepareFavoriteSelection() }
        }
    }
    var selection: URL? {
        get { selectedPhotos.primary }
        set { selectedPhotos = PhotoSelection(newValue) }
    }

    @Published private(set) var sort: LibrarySort
    @Published private(set) var ascending: Bool
    @Published private(set) var searchInput = ""
    @Published private(set) var searchText = ""
    private var pendingSearch: Task<Void, Never>?
    let preferences: UserDefaults
    var query: LibraryQuery {
        LibraryQuery(folder: folder, album: album, search: searchText, sort: sort, ascending: ascending,
                     favoritesOnly: favoritesOnly, filters: filters)
    }
    @Published private(set) var libraryView: LibraryView = .allPhotos
    private var preferredLibraryView: LibraryView = .allPhotos
    private(set) var yearToReveal: Date?
    var showLibrarySidebar: Bool {
        didSet { preferences.set(!showLibrarySidebar, forKey: "hideSidebar") }
    }
    let viewing: ViewingPreferences
    private var viewingUpdates: AnyCancellable?
    var cellSize: Double {
        get { viewing.cellSize }
        set { viewing.cellSize = newValue }
    }
    var showsFilenames: Bool {
        get { viewing.showsFilenames }
        set { viewing.showsFilenames = newValue }
    }
    var showsFilmstrip: Bool {
        get { viewing.showsFilmstrip }
        set { viewing.showsFilmstrip = newValue }
    }
    var viewerBackground: ViewerBackground {
        get { viewing.viewerBackground }
        set { viewing.viewerBackground = newValue }
    }
    // Immersive mode hides the controls for this session without changing their preferences.
    @Published private(set) var isImmersive = false
    var filmstripVisible: Bool { showsFilmstrip && total > 1 && !isEditing && !isImmersive }
    var infoVisible: Bool { isShowingInfo && !isEditing && !isImmersive }
    var folderPromptVisible: Bool { needsFolderAccess && !isEditing && !isImmersive }
    @Published private(set) var photo: URL?
    @Published private(set) var position = 0
    @Published private(set) var total = 0
    @Published private(set) var needsFolderAccess = false
    @Published private(set) var isEditing = false
    @Published private(set) var edit = PhotoEdit()
    @Published private(set) var crop: CropDraft?
    private(set) var cropPresetRevision = 0
    @Published private(set) var sourceSize = CGSize.zero
    @Published private(set) var showingOriginal = false
    @Published private(set) var isAdjusting = false
    @Published var zoom: PhotoZoom = .fit
    @Published var photoUnderToolbar = false
    @Published private(set) var fitScale: CGFloat?
    @Published var isZooming = false
    @Published private(set) var isShowingInfo = false
    @Published private(set) var isExporting = false
    let exportFeedback = ExportFeedback()
    private(set) var batchTask: Task<BatchExport.Report, Never>?

    private enum Origin { case grid(LibraryQuery), selected, finder, externalSet }
    private var origin: Origin = .finder
    // Replacing a Finder set can leave the same first photo, index and count.
    private(set) var filmstripRevision = 0
    private var siblings = [URL]() {
        didSet { filmstripRevision += 1 }
    }
    private var removedFromSet = [URL: Int]()
    private var fileGrants = [URL: ScopedAccess]()
    private var folderGrant: ScopedAccess?
    private var sessionGrants = [URL: ScopedAccess]()
    private var listing: Task<Void, Never>?
    private var prefetch: Task<Void, Never>?
    private var libraryUpdates: AnyCancellable?
    private var cachedCount: (query: LibraryQuery, revision: Int, count: Int)?
    private var initialEdit = PhotoEdit()
    private(set) var viewedSource: ImageSourceVersion?
    private var history = EditHistory<PhotoEdit>()
    private var cropHistory = EditHistory<CropDraft>()

    convenience init(library: PhotoLibrary, preferences: UserDefaults = .standard) {
        self.init(library: library, viewing: ViewingPreferences(preferences))
    }

    init(library: PhotoLibrary, viewing: ViewingPreferences) {
        self.library = library
        self.viewing = viewing
        let preferences = viewing.preferences
        self.preferences = preferences
        let order = preferences.string(forKey: "librarySort").flatMap(LibrarySort.init(rawValue:)) ?? .dateTaken
        sort = order
        ascending = preferences.object(forKey: "librarySortAscending") as? Bool ?? order.defaultAscending
        showLibrarySidebar = !preferences.bool(forKey: "hideSidebar")

        // A disconnected folder still has an entry in the cached catalog.
        let savedFolder = preferences.string(forKey: "libraryFolder")
        folder = library.folders.first { $0.id.uuidString == savedFolder }?.id
        album = library.albums.first { "album:" + $0.id.uuidString == savedFolder }?.id
        if library.folders.isEmpty || (savedFolder != nil && savedFolder != "favorites" && folder == nil && album == nil) {
            album = nil
            preferences.removeObject(forKey: "libraryFolder")
            preferences.removeObject(forKey: "libraryView")
        } else {
            favoritesOnly = savedFolder == "favorites"
            if let tab = preferences.object(forKey: "libraryView") as? Int {
                libraryView = LibraryView(rawValue: tab) ?? .allPhotos
            }
        }

        preferredLibraryView = libraryView
        libraryUpdates = library.$revision.dropFirst()
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.reconcileGridPosition()
                self?.refreshLivePhoto()
                self?.photoActions.prepareFavoriteSelection()
            }
        viewingUpdates = viewing.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        library.observe(self)
    }

    var selectedFolder: LibraryFolder? { library.folders.first { $0.id == folder } }
    var selectedAlbum: LibraryAlbum? { library.albums.first { $0.id == album } }
    var libraryTitle: String {
        favoritesOnly ? "Favorites" : selectedAlbum?.name ?? selectedFolder?.url.lastPathComponent ?? "All Photos"
    }

    // The grid and toolbar update continuously as the thumbnail slider moves.
    // Only recount when the user changes folders or the catalog changes.
    var libraryCount: Int {
        if let cachedCount, cachedCount.query == query, cachedCount.revision == library.revision {
            return cachedCount.count
        }
        let count = library.count(in: query)
        cachedCount = (query, library.revision, count)
        return count
    }

    var librarySubtitle: String { libraryCounts.text }

    var libraryCounts: LibrarySubtitle {
        let count = libraryCount
        let unit: String
        switch filters.format {
        case .video: unit = count == 1 ? "video" : "videos"
        case nil: unit = count == 1 ? "item" : "items"
        default: unit = count == 1 ? "photo" : "photos"
        }
        let selected = libraryView == .allPhotos ? selectedPhotos.count : 0
        var suffix = selected == 0 && library.isIndexing ? " · Indexing…" : ""
        if !filters.isEmpty { suffix += " · " + filters.summary }
        return LibrarySubtitle(total: count, unit: unit, selected: selected, suffix: suffix)
    }

    var browsingGrid: Bool {
        switch origin {
        case .grid, .selected: return true
        case .finder, .externalSet: return false
        }
    }
    var canPrevious: Bool { photo != nil && !isEditing && position > 0 && total > 0 }
    var canNext: Bool { photo != nil && !isEditing && position + 1 < total }
    var isCropping: Bool { crop != nil }
    var canUndo: Bool {
        isEditing ? (isCropping ? cropHistory.canUndo : history.canUndo) : fileOperations.canUndo
    }
    var canRedo: Bool { isEditing && (isCropping ? cropHistory.canRedo : history.canRedo) }
    var pendingEdit: PhotoEdit { crop?.result ?? edit }
    var previewEdit: PhotoEdit { showingOriginal ? PhotoEdit() : (crop?.base ?? edit) }
    var canCompare: Bool { isEditing && pendingEdit != PhotoEdit() }

    func toggleImagePlayback() {
        guard !isEditing, photo == playback.url, playback.isAnimated else { return }
        if edit != PhotoEdit() && !playingOriginal {
            playingOriginal = true
            playback.play()
        } else {
            playback.togglePlayback()
        }
    }

    // Actions can outlive the current viewer or even a folder's library membership.
    func accessForAction(at url: URL) -> [ScopedAccess] {
        [fileGrants[url], folderGrant, sessionGrants[url.deletingLastPathComponent()], library.accessCovering(url)].compactMap { $0 }
    }

    func toggleInfo() {
        guard photo != nil, !isEditing else { return }
        let show = !infoVisible
        if isImmersive { isImmersive = false }
        isShowingInfo = show
    }

    func toggleFilmstrip() {
        guard photo != nil, !isEditing else { return }
        if isImmersive {
            isImmersive = false
            showsFilmstrip = true
        } else {
            showsFilmstrip.toggle()
        }
    }

    func toggleImmersive() {
        guard photo != nil, !isEditing else { return }
        isImmersive.toggle()
    }

    var canPlaySlideshow: Bool {
        guard !isEditing, !isExporting, !fileOperations.isBusy else { return false }
        if photo != nil { return total > 1 }
        // An empty selection normally plays the whole grid. Do not fall back
        // to it while a narrower selection or query is still being resolved.
        guard !selectedPhotos.isResolving, !isPreparingFilters,
              searchInput.trimmingCharacters(in: .whitespacesAndNewlines) == searchText else { return false }
        return libraryCount > 1
    }

    // Snapshot the displayed order, leaving the grid selection, scroll position,
    // zoom and any temporary Finder grants untouched underneath the player.
    func slideshowSource(selection pinned: PhotoSelection? = nil) -> SlideshowSource {
        if let photo {
            if case .grid(let query) = origin { return .library(query, count: total, start: photo) }
            return .files(siblings, start: photo)
        }
        let selected = libraryView == .allPhotos ? (pinned ?? selectedPhotos) : PhotoSelection()
        if selected.count > 1 { return .files(selected.urls, start: nil) }
        return .library(query, count: libraryCount, start: selected.primary)
    }

    func startSlideshow(selection: PhotoSelection? = nil) {
        guard canPlaySlideshow, slideshow == nil, let screen = hostWindow?.screen ?? NSScreen.main else { return }
        let player = Slideshow(model: self)
        slideshow = player
        player.present(slideshowSource(selection: selection), on: screen)
    }

    func endSlideshow() {
        guard let player = slideshow else { return }
        slideshow = nil
        player.stop()
    }

    func updateFitScale(for url: URL, scale: CGFloat?) {
        guard photo == url, scale != fitScale else { return }
        fitScale = scale
    }

    var zoomLabel: String? {
        guard let fitScale else { return nil }
        if zoom.usesFit(at: fitScale) { return "Fit" }
        return Double(zoom.scale(fit: fitScale)).formatted(.percent.precision(.fractionLength(0)))
    }

    func stepZoom(increasing: Bool) {
        guard let fitScale, !isCropping else { return }
        zoom = zoom.stepped(increasing: increasing, fit: fitScale)
    }

    func setSort(_ field: LibrarySort, ascending direction: Bool? = nil) {
        let increasing = direction ?? field.defaultAscending
        guard field != sort || increasing != ascending else { return }
        sort = field
        ascending = increasing
        preferences.set(field.rawValue, forKey: "librarySort")
        preferences.set(increasing, forKey: "librarySortAscending")
    }

    // Keep the field responsive during a scan and discard superseded queries.
    func search(_ value: String, immediately: Bool = false) {
        pendingSearch?.cancel()
        searchInput = value
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { changeLibraryView(.allPhotos, remember: false) }
        if text.isEmpty || immediately {
            applySearch(text)
        } else {
            pendingSearch = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(140))
                guard !Task.isCancelled, let self, self.photo == nil else { return }
                var requested = self.query
                requested.search = text
                await self.library.prepare(requested)
                guard !Task.isCancelled, self.photo == nil else { return }
                self.applySearch(text)
            }
        }
    }

    private func applySearch(_ text: String) {
        guard searchText != text else { return }
        selection = nil
        searchText = text
    }

    func setFilters(_ value: LibraryFilters) {
        guard photo == nil, slideshow == nil else { return }
        var next = value
        if favoritesOnly { next.favoritesOnly = false }
        guard filters != next else { return }
        selection = nil
        yearToReveal = nil
        filters = next
    }

    func showNotice(_ message: String) {
        // A delayed copy may finish after its originating window has closed.
        guard openInNewWindow == nil || window?.isVisible == true else { return }
        noticeTask?.cancel()
        actionNotice = message
        if let window {
            NSAccessibility.post(element: window, notification: .announcementRequested,
                                 userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        noticeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.actionNotice = nil
        }
    }

    func chooseLibraryFolder(_ id: UUID?, favorites: Bool = false) {
        album = nil
        actionNotice = nil
        yearToReveal = nil
        selection = nil
        favoritesOnly = favorites
        if favorites && filters.favoritesOnly { filters.favoritesOnly = false }
        folder = favorites ? nil : id
        rememberScope()
    }

    func chooseAlbum(_ id: UUID) {
        guard photo == nil, library.albums.contains(where: { $0.id == id }) else { return }
        yearToReveal = nil
        selection = nil
        folder = nil
        favoritesOnly = false
        actionNotice = nil
        album = id
        rememberScope()
    }

    private func rememberScope() {
        let scope = album.map { "album:" + $0.uuidString } ?? folder?.uuidString
        preferences.set(favoritesOnly ? "favorites" : scope, forKey: "libraryFolder")
    }

    // Restore one coherent view on launch, even when the most recent changes
    // to sort order, folder and timeline came from different windows.
    func rememberLibraryState() {
        rememberScope()
        preferences.set(preferredLibraryView.rawValue, forKey: "libraryView")
        preferences.set(sort.rawValue, forKey: "librarySort")
        preferences.set(ascending, forKey: "librarySortAscending")
        preferences.set(!showLibrarySidebar, forKey: "hideSidebar")
    }

    func changeLibraryView(_ view: LibraryView, remember: Bool = true) {
        if remember {
            preferredLibraryView = view
            preferences.set(view.rawValue, forKey: "libraryView")
        }
        if view != .allPhotos { search("") }
        guard view != libraryView else { return }
        yearToReveal = nil
        libraryView = view
    }

    func openPeriod(_ period: PhotoPeriod) {
        switch libraryView {
        case .years:
            changeLibraryView(.months)
            yearToReveal = period.start
        case .months:
            selection = period.cover.url
            changeLibraryView(.allPhotos)
        case .allPhotos:
            break
        }
    }

    func chooseFolders() {
        let panel = NSOpenPanel()
        panel.title = "Choose Photo Folders"
        panel.prompt = "Add to Library"
        panel.message = "Focal includes photos and videos in subfolders and remembers your choices on this Mac."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        present(panel) { [weak self] in
            self?.library.addFolders(panel.urls)
        }
    }

    func reconnect(_ item: LibraryFolder) {
        let panel = NSOpenPanel()
        panel.title = "Reconnect \(item.url.lastPathComponent)"
        panel.prompt = "Reconnect"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if FileManager.default.fileExists(atPath: item.url.path) { panel.directoryURL = item.url }
        present(panel) { [weak self] in
            if let url = panel.url { self?.library.reconnect(item.id, to: url) }
        }
    }

    func removeFolder(_ id: UUID) {
        library.removeFolder(id)
    }

    func didRemoveFolder(_ id: UUID, access: ScopedAccess?) {
        // An open photo can still be edited or exported until this viewer
        // closes. A removed folder must not become a new browsing grant.
        if let photo, let access, pathIsWithin(photo.path, directory: access.url.path),
           library.accessCovering(photo) == nil {
            fileGrants[photo] = access
            if case .grid = origin {
                origin = .externalSet
                siblings = [photo]
                position = 0
                total = 1
                selection = nil
            }
        }
        guard folder == id || library.folders.isEmpty else { return }
        if library.folders.isEmpty { filters = LibraryFilters() }
        search("")
        changeLibraryView(.allPhotos)
        returnToAllPhotos()
    }

    func returnToAllPhotos() {
        chooseLibraryFolder(nil)
        if let photo, case .grid = origin {
            origin = .grid(query)
            selection = photo
            reconcileGridPosition()
        }
    }

    static func openPhotosPanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = "Open Photos and Videos"
        panel.allowsMultipleSelection = true
        panel.prompt = "Open"
        panel.allowedContentTypes = SupportedPhotoFiles.contentTypes
        return panel
    }

    func choosePhoto() {
        let panel = Self.openPhotosPanel()
        present(panel) { [weak self] in
            self?.openExternal(panel.urls)
        }
    }

    @discardableResult
    func handleDrop(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        let welcome = library.folders.isEmpty && photo == nil
        if urls.allSatisfy({ $0.isFileURL && SupportedPhotoFiles.contains($0) }) {
            return openExternal(urls)
        }
        // Never enroll part of a mixed file/folder drop.
        guard welcome, urls.allSatisfy({ url in
            guard url.isFileURL else { return false }
            return withExtendedLifetime(ScopedAccess(url)) {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                return values?.isDirectory == true && values?.isPackage != true
            }
        }) else {
            library.statusMessage = welcome ? "Drop folders together, or drop photos and videos to open them."
                : "Drop photos and videos together. Use Add Folder… to include a folder."
            return false
        }
        library.addFolders(urls)
        return !library.folders.isEmpty
    }

    func openExternal(_ url: URL) {
        openExternal([url])
    }

    @discardableResult
    func openExternal(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        var grants = [URL: ScopedAccess]()
        for url in urls {
            let grant = ScopedAccess(url)
            guard url.isFileURL, SupportedPhotoFiles.contains(url),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  FileManager.default.isReadableFile(atPath: url.path) else {
                library.statusMessage = "Couldn’t open “\(url.lastPathComponent)”. Check the file and its location."
                return false
            }
            let target = url.resolvingSymlinksInPath().standardizedFileURL
            if grants[target] == nil { grants[target] = grant }
        }
        guard finishEditingBeforeLeaving() else { return false }
        let items = grants.keys.sorted(by: Self.filenameOrder)
        let target = items[0]
        let parent = target.deletingLastPathComponent()
        let reusableFolder = folderGrant.flatMap { grant in
            grant.url.resolvingSymlinksInPath().standardizedFileURL.path == parent.path ? grant : nil
        }
        clearNavigation()
        fileGrants = grants
        siblings = items
        total = items.count
        origin = items.count > 1 ? .externalSet : .finder
        show(target)
        if items.count > 1 {
            groupExternalSet(items)
            prefetchNeighbors()
        } else if reusableFolder != nil || library.containsAuthorized(target) {
            folderGrant = reusableFolder
            listSiblings(of: target)
        } else {
            needsFolderAccess = true
        }
        return true
    }

    nonisolated private static func filenameOrder(_ left: URL, _ right: URL) -> Bool {
        let result = left.lastPathComponent.localizedStandardCompare(right.lastPathComponent)
        return result == .orderedSame ? left.path < right.path : result == .orderedAscending
    }

    // A window can still be showing the previous photo while the next frame
    // decodes. A selection in the grid or a workspace without a canvas has no
    // pending handoff.
    var viewerReadyForActions: Bool { photo == nil || window == nil || didRecordVisit }

    // The canvas also publishes previews for zoom and color adjustments.
    // Register just the first successful frame of each visit.
    func didDisplay(_ url: URL, visit: Int? = nil) {
        guard photo == url, visit == nil || visit == photoVisit, !didRecordVisit else { return }
        didRecordVisit = true
        recents.note(url)
    }

    func openFromGrid(_ url: URL) {
        guard finishEditingBeforeLeaving() else { return }
        clearNavigation()
        if selectedPhotos.count > 1, let index = selectedPhotos.urls.firstIndex(of: url) {
            origin = .selected
            siblings = selectedPhotos.urls
            position = index
            total = siblings.count
        } else {
            origin = .grid(query)
            selection = url
            position = library.index(of: url, in: query) ?? 0
            total = libraryCount
        }
        show(url)
        prefetchNeighbors()
    }

    // Called only on a fresh workspace. Share file leases but copy the navigation
    // state so closing or moving either window cannot redirect its neighbor.
    func configureWindow(from source: Workspace, request: WindowRequest?) {
        sort = source.sort
        ascending = source.ascending
        showLibrarySidebar = source.showLibrarySidebar
        folder = source.folder
        album = source.album
        favoritesOnly = source.favoritesOnly
        libraryView = source.libraryView
        preferredLibraryView = source.preferredLibraryView
        guard let request else { return }
        libraryView = .allPhotos
        preferredLibraryView = .allPhotos
        switch request {
        case .folder(let id): chooseLibraryFolder(id)
        case .favorites: chooseLibraryFolder(nil, favorites: true)
        case .album(let id): chooseAlbum(id)
        case .photos(let selection):
            guard let target = selection.primary else { return }
            searchInput = source.searchText
            searchText = source.searchText
            filters = source.filters
            if source.photo == target {
                origin = source.origin
                selectedPhotos = source.selectedPhotos
                siblings = source.siblings
                position = source.position
                total = source.total
                fileGrants = source.fileGrants
                folderGrant = source.folderGrant
                sessionGrants = source.sessionGrants
                finderPairs = source.finderPairs
                needsFolderAccess = source.needsFolderAccess
                show(target)
                if case .finder = origin, !needsFolderAccess, siblings.count == 1 {
                    listSiblings(of: target)
                } else {
                    if case .externalSet = origin, source.finderPairs.isEmpty { groupExternalSet(siblings) }
                    prefetchNeighbors()
                }
            } else {
                selectedPhotos = selection
                openFromGrid(target)
            }
        }
    }

    func browseParent() {
        guard let photo else { return }
        let parent = photo.deletingLastPathComponent()
        let panel = NSOpenPanel()
        panel.title = "Browse This Folder"
        panel.message = "Choose “\(parent.lastPathComponent)” to browse its photos and videos with the arrow keys."
        panel.prompt = "Browse Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = parent
        present(panel) { [weak self] in
            guard let self, self.photo == photo, let url = panel.url else { return }
            let chosen = url.standardizedFileURL.resolvingSymlinksInPath()
            let required = parent.standardizedFileURL.resolvingSymlinksInPath()
            guard chosen.path == required.path else {
                self.message("Choose the Containing Folder", "Select “\(parent.lastPathComponent)” to browse the photos next to this one.")
                return
            }
            self.folderGrant = ScopedAccess(url)
            self.listSiblings(of: photo)
        }
    }

    private func listSiblings(of target: URL) {
        listing?.cancel()
        let directory = target.deletingLastPathComponent()
        let access = accessForAction(at: target)
        let task = Task.detached(priority: .userInitiated) { [library] in
            defer { withExtendedLifetime(access) {} }
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
            let entries = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
            let urls = try entries.compactMap { url -> URL? in
                try Task.checkCancellation()
                guard SupportedPhotoFiles.contains(url),
                      let file = try? url.resourceValues(forKeys: keys),
                      file.isRegularFile == true, file.isSymbolicLink != true else { return nil }
                // Directory enumeration can return a /private alias for a
                // catalog path. Keep sibling actions on the same library key.
                return directory.appendingPathComponent(url.lastPathComponent, isDirectory: false)
            }.sorted(by: Self.filenameOrder)
            let pairs = await library.livePhotoPairs(in: urls)
            // Opening a MOV explicitly should still show that movie. Represent
            // the pair once in this session, using the component Finder opened.
            let hidden = Set(pairs.map { $0.value == target ? $0.key : $0.value })
            return (urls.filter { !hidden.contains($0) }, pairs)
        }
        listing = Task { [weak self] in
            do {
                let (urls, pairs) = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                guard !Task.isCancelled, let self, self.photo == target else { return }
                self.finderPairs = pairs
                let index = urls.firstIndex { $0.standardizedFileURL.path == target.path }
                self.siblings = index == nil ? [target] : urls
                self.position = index ?? 0
                self.total = self.siblings.count
                self.needsFolderAccess = false
                self.refreshLivePhoto()
                self.prefetchNeighbors()
            } catch {
                guard !Task.isCancelled, let self, self.photo == target else { return }
                self.needsFolderAccess = true
            }
        }
    }

    // Opening a Finder selection never enumerates its containing folders.
    // Keep both file grants, even when the motion file is hidden from the strip.
    private func groupExternalSet(_ items: [URL]) {
        guard items.contains(where: LivePhoto.isMotion), items.contains(where: LivePhoto.isStill) else { return }
        listing = Task { [weak self, grants = fileGrants] in
            defer { withExtendedLifetime(grants) {} }
            guard let library = self?.library else { return }
            let pairs = await library.livePhotoPairs(in: items)
            guard !Task.isCancelled, !pairs.isEmpty, let self,
                  siblings == items, let current = photo else { return }
            finderPairs = pairs
            let movies = Set(pairs.values)
            siblings.removeAll { movies.contains($0) }
            let active = pairs.first { $0.value == current }?.key ?? current
            position = siblings.firstIndex(of: active) ?? 0
            total = siblings.count
            if active != current { show(active) } else { refreshLivePhoto() }
            prefetchNeighbors()
        }
    }

    // The cached relationship may have changed since the last background
    // scan. Verify both files under the current grants before enabling Live.
    private func refreshLivePhoto() {
        guard !isEditing, let photo, LivePhoto.isStill(photo) else { return }
        let motion = finderPairs[photo] ?? library.liveMotion(for: photo)
        guard motion != liveMotion || motionLookup != nil else { return }
        motionLookup?.cancel()
        motionLookup = nil
        if liveMotion != nil {
            video.stop()
            liveMotion = nil
        }
        guard let motion, let viewedSource else { return }
        let grants = accessForAction(at: motion)
        guard !grants.isEmpty else { return }
        motionLookup = Task { [weak self, access = accessForAction(at: photo)] in
            defer { withExtendedLifetime((access, grants)) {} }
            let matches = await LivePhoto.matches(still: photo, motion: motion)
            guard !Task.isCancelled, let self, self.photo == photo else { return }
            motionLookup = nil
            if matches, ImageSourceVersion(photo) == viewedSource {
                // The workspace owns the motion grant. SwiftUI may reuse an
                // overlay if the editor was opened and closed in one transition.
                video.load(url: motion, livePhoto: true, access: access + grants) {
                    guard await LivePhoto.matches(still: photo, motion: motion) else { return false }
                    return ImageSourceVersion(photo) == viewedSource
                }
                liveMotion = motion
            }
        }
    }

    private func stopMotion() {
        motionLookup?.cancel()
        motionLookup = nil
        if liveMotion != nil { liveMotion = nil }
        video.stop()
    }

    private func clearNavigation() {
        endSlideshow()
        stopMotion()
        playback.stop()
        finderPairs.removeAll()
        if playingOriginal { playingOriginal = false }
        if isImmersive { isImmersive = false }
        pendingSearch?.cancel()
        if searchInput != searchText { searchInput = searchText }
        listing?.cancel()
        prefetch?.cancel()
        siblings.removeAll()
        removedFromSet.removeAll()
        fileGrants.removeAll()
        sessionGrants.removeAll()
        folderGrant = nil
        needsFolderAccess = false
        total = 0
        position = 0
    }

    // Retrying may open a replacement at the same path. Refresh the file
    // identity and its saved edits together, keeping the current browsing set.
    func retryViewing(_ url: URL, visit: Int) {
        guard photo == url, photoVisit == visit, !isEditing else { return }
        fitScale = nil
        show(url)
    }

    private func show(_ url: URL) {
        photoVisit &+= 1
        if photoUnderToolbar { photoUnderToolbar = false }
        animationControlFocused = false
        stopMotion()
        playback.stop()
        if playingOriginal { playingOriginal = false }
        actionNotice = nil
        didRecordVisit = false
        if photo != url { fitScale = nil }
        isZooming = false
        viewedSource = ImageSourceVersion(url)
        photo = url
        edit = library.savedEdit(for: url)
        initialEdit = edit
        isEditing = false
        sourceSize = .zero
        zoom = viewing.enlargeSmallPhotos || viewingVideo ? .fit : .fitOrActual
        resetHistory()
        refreshLivePhoto()
    }

    private func url(at index: Int) -> URL? {
        guard index >= 0, index < total else { return nil }
        switch origin {
        case .finder, .externalSet, .selected: return siblings.indices.contains(index) ? siblings[index] : nil
        case .grid(let query): return library.browsingPage(in: query, offset: index, limit: 1).first?.url
        }
    }

    func filmstripPage(offset: Int, limit: Int) async -> [PhotoItem] {
        guard offset >= 0, offset < total, limit > 0, !isEditing else { return [] }
        if case .grid(let query) = origin {
            return library.browsingPage(in: query, offset: offset, limit: limit)
        }
        // Selected sets and Finder have their own order. Keep grants alive
        // while reading timestamps for the thumbnail cache off the UI thread.
        let urls = Array(siblings.dropFirst(offset).prefix(limit))
        let grants = urls.flatMap(accessForAction)
        let task = Task.detached(priority: .userInitiated) {
            defer { withExtendedLifetime(grants) {} }
            var items = [PhotoItem]()
            for url in urls {
                guard !Task.isCancelled else { break }
                let stamp = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
                items.append(PhotoItem(url: url, modified: stamp ?? .distantPast))
            }
            return items
        }
        var items = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        for i in items.indices {
            let url = items[i].url
            items[i].isFavorite = library.isFavorite(url)
            items[i].isLivePhoto = finderPairs[url] != nil || (LivePhoto.isStill(url) && library.liveMotion(for: url) != nil)
        }
        return items
    }

    func step(_ delta: Int) {
        let interval = FocalInterval("Navigate")
        defer { interval.end() }
        jump(to: position + delta)
    }

    // A collection scan can reorder rows between drawing and clicking.
    func jump(to index: Int, matching expectedURL: URL? = nil) {
        guard photo != nil, !isEditing, index != position, let next = url(at: index),
              expectedURL == nil || expectedURL == next else { return }
        position = index
        if case .grid = origin { selection = next }
        show(next)
        prefetchNeighbors()
    }

    private func prefetchNeighbors() {
        prefetch?.cancel()
        let adjacent = [position + 1, position - 1].compactMap { url(at: $0) }
        let window = hostWindow
        let size = window?.contentView?.bounds.size ?? CGSize(width: 800, height: 600)
        let pixels = Int(max(size.width, size.height) * (window?.backingScaleFactor ?? 2))
        let requests = adjacent.filter { !VideoFile.contains($0) }.map { ($0, library.savedEdit(for: $0)) }
        prefetch = Task(priority: .utility) {
            for (url, edit) in requests {
                guard !Task.isCancelled else { return }
                await ImagePipeline.shared.prefetch(url: url, edit: edit, pixels: pixels)
            }
        }
    }

    private func reconcileGridPosition() {
        guard let photo, case .grid(let id) = origin else { return }
        if let index = library.index(of: photo, in: id) {
            position = index
            total = library.count(in: id)
        } else {
            position = 0
            total = 1
        }
    }

    func backToLibrary() {
        guard finishEditingBeforeLeaving() else { return }
        clearNavigation()
        isShowingInfo = false
        fitScale = nil
        isZooming = false
        photo = nil
    }

    func retainSessionGrants(_ grants: [ScopedAccess]) {
        guard photo != nil, !browsingGrid else { return }
        for grant in grants {
            let parent = grant.url.resolvingSymlinksInPath().standardizedFileURL
            sessionGrants[parent] = grant
        }
    }

    func didRenamePhoto(from old: URL, to new: URL, access: ScopedAccess?) {
        fileOperations.retargetRotations(from: old, to: new, access: access)
        if selectedPhotos.urls.contains(old) {
            let updated = selectedPhotos.urls.map { $0 == old ? new : $0 }
            selectedPhotos = PhotoSelection(urls: updated, primary: selection == old ? new : selection,
                                            anchor: selectedPhotos.anchor == old ? new : selectedPhotos.anchor)
        }
        guard let current = photo else { return }
        let active = current == old ? new : current
        if let movie = finderPairs.removeValue(forKey: old) { finderPairs[new] = movie }
        if let still = finderPairs.first(where: { $0.value == old })?.key {
            finderPairs[still] = new
            fileGrants[old] = nil
            if let access { fileGrants[new] = access }
            if current == still { refreshLivePhoto() }
        }
        if let index = siblings.firstIndex(of: old) {
            siblings[index] = new
            fileGrants[old] = nil
            if let access {
                fileGrants[new] = access
                retainSessionGrants([access])
            }
            switch origin {
            case .finder, .externalSet: siblings.sort(by: Self.filenameOrder)
            case .grid, .selected: break
            }
            position = siblings.firstIndex(of: active) ?? 0
        }
        if current == old {
            if isEditing { photo = new } else { show(new) }
            if case .finder = origin, let access {
                folderGrant = access
                listSiblings(of: new)
            }
        }
        reconcileGridPosition()
        prefetchNeighbors()
    }

    func didTrashPhotos(_ urls: Set<URL>) {
        if let liveMotion, urls.contains(liveMotion) { stopMotion() }
        removeFromBrowsingSet(urls, rememberForUndo: true)
    }

    func didRemoveFavorites(_ urls: Set<URL>) {
        guard showingFavorites else { return }
        // A Finder session opened above the collection has its own ordering.
        guard photo == nil || browsingGrid else { return }
        removeFromBrowsingSet(urls, rememberForUndo: false)
    }

    func didRemoveFromAlbum(_ id: UUID, urls: Set<URL>) {
        guard album == id, photo == nil || browsingGrid else { return }
        removeFromBrowsingSet(urls, rememberForUndo: false)
    }

    private func removeFromBrowsingSet(_ urls: Set<URL>, rememberForUndo: Bool) {
        // Removing a favorite or album member elsewhere must not dismiss a
        // live editing session. Recheck that photo when its editor closes.
        let draft = editingPhoto
        let remaining = selectedPhotos.urls.filter { $0 == draft || !urls.contains($0) }
        if remaining.count != selectedPhotos.count {
            selectedPhotos = PhotoSelection(urls: remaining, primary: selection.flatMap { urls.contains($0) ? nil : $0 })
        }
        guard let current = photo else { return }
        switch origin {
        case .grid(let query):
            total = library.count(in: query)
        case .finder, .externalSet, .selected:
            if rememberForUndo {
                for (i, url) in siblings.enumerated() where urls.contains(url) { removedFromSet[url] = i }
            }
            siblings.removeAll { $0 != draft && urls.contains($0) }
            total = siblings.count
        }
        guard current != draft && urls.contains(current) else {
            if let index = siblings.firstIndex(of: current) { position = index }
            reconcileGridPosition()
            return
        }
        position = min(position, total - 1)
        guard let next = url(at: position) else { backToLibrary(); return }
        if case .grid = origin { selection = next }
        show(next)
        prefetchNeighbors()
    }

    func didRestorePhotos(_ urls: [URL]) {
        guard let current = photo else { return }
        if let movie = finderPairs[current], urls.contains(movie) { refreshLivePhoto() }
        if case .grid = origin {
            reconcileGridPosition()
        } else {
            let restored = urls.compactMap { url in removedFromSet.removeValue(forKey: url).map { ($0, url) } }
            guard !restored.isEmpty else { return }
            for (index, url) in restored.sorted(by: { $0.0 < $1.0 }) {
                siblings.insert(url, at: min(index, siblings.count))
            }
            if case .selected = origin {
                selectedPhotos = PhotoSelection(urls: siblings, primary: current)
            }
            position = siblings.firstIndex(of: current) ?? 0
            total = siblings.count
        }
        prefetchNeighbors()
    }

    private func reconcileEditedPhoto(_ url: URL) {
        guard filters.edits != nil || filters.orientation != nil || showingFavorites || album != nil,
              photo == nil || browsingGrid, library.index(of: url, in: query) == nil else { return }
        removeFromBrowsingSet([url], rememberForUndo: false)
    }

    func receiveSavedEdit(_ saved: PhotoEdit, for url: URL) {
        guard editingPhoto != url else { return }
        if photo == url && edit != saved {
            if edit.geometry != saved.geometry { zoom = .fit }
            edit = saved
            initialEdit = saved
        }
        reconcileEditedPhoto(url)
    }

    func saveRotation(_ next: PhotoEdit, for url: URL, source: ImageSourceVersion? = nil) throws {
        try library.saveEdit(next, for: url, sender: ObjectIdentifier(self), expectedSource: source)
        reconcileEditedPhoto(url)
        guard photo == url else { return }
        edit = next
        initialEdit = next
        zoom = .fit
    }

    private func checkedSource(for photo: URL) throws -> ImageSourceVersion {
        guard let viewedSource else { throw ImagePipeline.Failure.unreadable }
        try viewedSource.validate(at: photo)
        return viewedSource
    }

    func beginEditing(target: PhotoActionTarget? = nil, cropImmediately: Bool = false) {
        guard let photo, !viewingVideo, photoActions.canModifyFiles else { return }
        do {
            let source = try checkedSource(for: photo)
            if let target, target.url != photo || target.source != source {
                throw ImagePipeline.Failure.sourceChanged
            }
        } catch {
            message("Couldn’t Edit Photo", error.localizedDescription)
            return
        }
        guard !library.isMoving(photo) else {
            message("Photo in Use", "Finish moving this photo in the other window first.")
            return
        }
        if target?.frameIndex != nil || photoActions.animationStatus(for: photo) != false {
            guard !isExporting else { return }
            guard let snapshot = target ?? photoActions.snapshot(), snapshot.url == photo else { return }
            if let index = snapshot.frameIndex {
                let panel = NSSavePanel()
                panel.title = "Edit Current Frame"
                panel.prompt = "Save and Edit"
                panel.message = "Save this frame as a PNG to edit it. The animation stays intact."
                panel.allowedContentTypes = [.png]
                panel.isExtensionHidden = false
                panel.canCreateDirectories = true
                panel.nameFieldStringValue = photo.deletingPathExtension().lastPathComponent + " – Frame \(index + 1).png"
                present(panel) { [weak self] in
                    guard let self, let destination = panel.url else { return }
                    Task {
                        do { try await self.editFrame(snapshot, to: destination, cropImmediately: cropImmediately) }
                        catch { self.message("Couldn’t Save Frame", error.localizedDescription) }
                    }
                }
                return
            }
            guard photoActions.animationStatus(for: photo) == false else { return }
        }
        if isImmersive { isImmersive = false }
        stopMotion()
        initialEdit = edit
        resetHistory()
        isEditing = true
        if cropImmediately { beginCrop() }
        Task { [weak self, viewedSource, photoVisit] in
            guard let size = try? await ImagePipeline.shared.dimensions(url: photo, edit: PhotoEdit(), source: viewedSource),
                  let self, self.photoVisit == photoVisit, self.photo == photo, self.isEditing else { return }
            self.sourceSize = size
        }
    }

    func editFrame(_ target: PhotoActionTarget, to destination: URL, cropImmediately: Bool = false) async throws {
        guard !isExporting, let index = target.frameIndex, target.url == photo else { return }
        let visit = photoVisit
        let outputAccess = ScopedAccess(destination)
        isExporting = true
        defer {
            isExporting = false
            withExtendedLifetime((target, outputAccess)) {}
        }
        let options = ExportOptions(includeCameraDetails: preferences.object(forKey: ExportPreferenceKey.camera) as? Bool ?? true,
                                    includeLocation: preferences.object(forKey: ExportPreferenceKey.location) as? Bool ?? true)
        try await ImagePipeline.shared.export(url: target.url, edit: target.edit, to: destination,
                                              options: options, frameIndex: index, source: target.requiredSource())
        // If navigation won the race, leave the completed copy in the chosen folder.
        guard photoVisit == visit, photo == target.url, !isEditing, openExternal([destination]) else { return }
        beginEditing(cropImmediately: cropImmediately)
    }

    func compare(_ visible: Bool) {
        showingOriginal = visible && canCompare
    }

    func updateEdit(_ next: PhotoEdit, continuous: Bool = false) {
        guard isEditing, !isCropping, next != edit else { return }
        showingOriginal = false
        if isAdjusting != continuous { isAdjusting = continuous }
        history.record(edit, continuous: continuous)
        edit = next
    }

    func endAdjustment() {
        history.endDrag(at: edit)
        isAdjusting = false
    }

    func beginCrop() {
        guard isEditing, !isCropping else { return }
        if isAdjusting { endAdjustment() }
        showingOriginal = false
        zoom = .fit
        crop = CropDraft(edit)
    }

    func updateCrop(_ next: CropDraft, continuous: Bool = false, animateFrame: Bool = false) {
        guard let current = crop, next != current else { return }
        showingOriginal = false
        cropHistory.record(current, continuous: continuous)
        if animateFrame && current.rect != next.rect { cropPresetRevision += 1 }
        crop = next
    }

    func moveCrop(to rect: CGRect) {
        guard var next = crop else { return }
        next.rect = rect
        updateCrop(next, continuous: true)
    }

    func endCropDrag() {
        if let crop { cropHistory.endDrag(at: crop) }
        objectWillChange.send()
    }

    func finishCrop(apply: Bool) {
        guard let draft = crop else { return }
        crop = nil
        cropHistory = EditHistory()
        showingOriginal = false
        if apply { updateEdit(draft.result) }
    }

    func undo() {
        guard isEditing else { fileOperations.undo(); return }
        if isAdjusting { endAdjustment() }
        showingOriginal = false
        if let crop {
            if let previous = cropHistory.undo(crop) { self.crop = previous }
        } else if let previous = history.undo(edit) {
            edit = previous
        }
    }

    func redo() {
        if isAdjusting { endAdjustment() }
        showingOriginal = false
        if let crop {
            if let next = cropHistory.redo(crop) { self.crop = next }
        } else if let next = history.redo(edit) {
            edit = next
        }
    }

    private func resetHistory() {
        crop = nil
        showingOriginal = false
        isAdjusting = false
        history = EditHistory()
        cropHistory = EditHistory()
    }

    @discardableResult
    func commit(confirmReplacement: (() -> Bool)? = nil) -> Bool {
        guard let photo else { return false }
        // An untouched editor should adopt any newer save, without publishing
        // a redundant edit that would invalidate a peer's rotation history.
        if pendingEdit == initialEdit {
            cancelEditing()
            return true
        }
        do {
            let source = try checkedSource(for: photo)
            let saved = try library.loadEdit(for: photo)
            if saved != initialEdit && saved != pendingEdit {
                guard confirmReplacement?() ?? confirmReplacingEdits() else { return false }
            }
            // Keep the draft, crop handles and Undo history intact on failure.
            if pendingEdit != saved {
                try library.saveEdit(pendingEdit, for: photo, sender: ObjectIdentifier(self), expectedSource: source)
            }
            finishCrop(apply: true)
            if edit != initialEdit { fileOperations.discardRotations(for: photo) }
            initialEdit = edit
            isEditing = false
            resetHistory()
            reconcileEditedPhoto(photo)
            refreshLivePhoto()
            return true
        } catch {
            message("Couldn’t Save Adjustments", error.localizedDescription)
            return false
        }
    }

    func cancelEditing() {
        if let photo, (try? checkedSource(for: photo)) != nil,
           let saved = try? library.loadEdit(for: photo) { initialEdit = saved }
        edit = initialEdit
        isEditing = false
        resetHistory()
        if let photo { reconcileEditedPhoto(photo) }
        refreshLivePhoto()
    }

    func revert() {
        guard let photo else { return }
        if isEditing {
            finishCrop(apply: true)
            updateEdit(PhotoEdit())
        } else {
            do {
                try library.saveEdit(PhotoEdit(), for: photo, sender: ObjectIdentifier(self),
                                     expectedSource: checkedSource(for: photo))
                fileOperations.discardRotations(for: photo)
                edit = PhotoEdit()
                initialEdit = edit
                reconcileEditedPhoto(photo)
            } catch { message("Couldn’t Revert Photo", error.localizedDescription) }
        }
    }

    func finishEditingBeforeLeaving() -> Bool {
        guard isEditing else { return true }
        guard pendingEdit != initialEdit else { cancelEditing(); return true }
        let alert = NSAlert()
        alert.messageText = "Save your adjustments?"
        alert.informativeText = "Focal can remember these edits for “\(photo?.lastPathComponent ?? "this photo")”."
        alert.addButton(withTitle: "Save Edits")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return commit()
        case .alertSecondButtonReturn: cancelEditing(); return true
        default: return false
        }
    }

    func exportCopies(_ targets: [PhotoActionTarget]) async {
        guard !isEditing, !isExporting, !targets.isEmpty, let window = hostWindow,
              let destination = await BatchExport.destination(for: targets, preferences: preferences, in: window)
        else { return }
        do {
            // Return as soon as the job owns the captured selection. This lets
            // PhotoActions release its preparation lock while rendering continues.
            _ = try await startBatch(targets, to: destination.folder, format: destination.format, options: destination.options)
        } catch {
            message("Couldn’t Export Photos", error.localizedDescription)
        }
    }

    // Each window owns its job. The renderer uses the original targets, edits and
    // security grants even if the user switches folders or opens a different photo.
    func startBatch(_ targets: [PhotoActionTarget], to folder: URL, format: ExportFormat, options: ExportOptions,
                    progress: @escaping @MainActor @Sendable (BatchExport.Event) -> Void = { _ in })
        async throws -> Task<BatchExport.Report, Never> {
        guard !isExporting, !targets.isEmpty else { throw CocoaError(.userCancelled) }
        isExporting = true
        let sources = await Task.detached(priority: .userInitiated) { Set(targets.map(\.url)) }.value
        let reservation: UUID
        do {
            reservation = try library.beginExporting(sources)
        } catch {
            isExporting = false
            throw error
        }
        exportFeedback.start(total: targets.count)
        let job = Task { [self] in
            defer {
                library.endExporting(reservation)
                batchTask = nil
                isExporting = false
            }
            let report = await BatchExport.run(targets, to: folder, format: format, options: options) { [library, exportFeedback] event in
                if case .finished(let url, let saved, let failed) = event {
                    library.finishedExporting(url, in: reservation)
                    exportFeedback.update(saved: saved, failed: failed)
                }
                progress(event)
            }
            exportFeedback.finish(report, in: window)
            return report
        }
        batchTask = job
        return job
    }

    func exportCopy(_ target: PhotoActionTarget) {
        guard !isEditing, !isExporting else { return }
        let photo = target.url
        let panel = NSSavePanel()
        let accessory = ExportAccessory(panel: panel, preferences: preferences)
        panel.title = target.frameIndex == nil ? "Export Edited Copy" : "Export Current Frame"
        panel.prompt = "Export"
        let suffix = target.frameIndex.map { " – Frame \($0 + 1)." } ?? " – Edited."
        panel.nameFieldStringValue = photo.deletingPathExtension().lastPathComponent + suffix + accessory.selectedFormat.rawValue
        panel.allowedContentTypes = [accessory.selectedFormat.type]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.accessoryView = accessory.view
        Task { [weak accessory] in
            let size = try? await ImagePipeline.shared.dimensions(url: photo, edit: target.edit, source: target.requiredSource())
            accessory?.showDimensions(size)
            withExtendedLifetime(target) {}
        }
        present(panel) { [weak self, accessory] in
            guard let self, let destination = panel.url, let options = accessory.acceptOptions() else { return }
            self.isExporting = true
            Task {
                let outputAccess = ScopedAccess(destination)
                do {
                    try await ImagePipeline.shared.export(url: photo, edit: target.edit, to: destination, options: options,
                                                          frameIndex: target.frameIndex, source: target.requiredSource())
                } catch { self.message("Couldn’t Export Photo", error.localizedDescription) }
                withExtendedLifetime((target, outputAccess)) {}
                self.isExporting = false
            }
        }
    }

    func message(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        if let window = hostWindow, window.attachedSheet == nil {
            alert.beginSheetModal(for: window)
        } else { alert.runModal() }
    }

    private func present(_ panel: NSSavePanel, onAccept: @escaping () -> Void) {
        if let window = hostWindow {
            panel.beginSheetModal(for: window) { if $0 == .OK { onAccept() } }
        } else if panel.runModal() == .OK { onAccept() }
    }
}

private extension ExportFormat {
    var qualityKey: String? {
        switch self {
        case .jpeg: return ExportPreferenceKey.quality
        case .heic: return ExportPreferenceKey.heicQuality
        default: return nil
        }
    }
}

@MainActor
final class ExportAccessory: NSObject, NSOpenSavePanelDelegate, NSTextFieldDelegate {
    let view: NSGridView
    let format = NSPopUpButton()
    let quality = NSSlider(value: 94, minValue: 1, maxValue: 100, target: nil, action: nil)
    let sizePicker = NSPopUpButton()
    let longEdge = NSTextField(string: "2048")
    let dimensions = NSTextField(labelWithString: "Reading dimensions…")
    let camera = NSButton(checkboxWithTitle: "Include camera details", target: nil, action: nil)
    let location = NSButton(checkboxWithTitle: "Include location information", target: nil, action: nil)
    private let percentage = NSTextField(labelWithString: "")
    private let pixels = NSTextField(labelWithString: "px")
    private weak var panel: NSSavePanel?
    private let preferences: UserDefaults
    private var editedSize: CGSize?
    private(set) var selectedFormat = ExportFormat.jpeg
    private var draftQuality = [ExportFormat: Int]()

    init(panel: NSSavePanel, preferences: UserDefaults) {
        self.panel = panel
        self.preferences = preferences
        let qualityRow = NSStackView(views: [quality, percentage])
        let sizeRow = NSStackView(views: [sizePicker, longEdge, pixels])
        view = NSGridView(views: [
            [NSTextField(labelWithString: "Format"), format],
            [NSTextField(labelWithString: "Quality"), qualityRow],
            [NSTextField(labelWithString: "Size"), sizeRow],
            [NSGridCell.emptyContentView, dimensions],
            [NSGridCell.emptyContentView, camera],
            [NSGridCell.emptyContentView, location]
        ])
        super.init()
        panel.delegate = self
        view.yPlacement = .center
        view.columnSpacing = 12
        view.rowSpacing = 8
        view.column(at: 0).xPlacement = .trailing
        view.column(at: 0).leadingPadding = 16
        view.column(at: 1).trailingPadding = 16
        view.row(at: 0).topPadding = 8
        view.row(at: 5).bottomPadding = 8

        format.addItems(withTitles: ExportFormat.allCases.map(\.title))
        format.setAccessibilityLabel("Export format")
        format.target = self
        format.action = #selector(changeFormat)

        for type in ExportFormat.allCases {
            guard let key = type.qualityKey else { continue }
            let value = preferences.integer(forKey: key)
            draftQuality[type] = (1...100).contains(value) ? value : 94
        }
        quality.integerValue = draftQuality[.jpeg] ?? 94
        quality.widthAnchor.constraint(equalToConstant: 162).isActive = true
        quality.setAccessibilityLabel("JPEG quality")
        quality.isContinuous = true
        quality.target = self
        quality.action = #selector(changeQuality)
        percentage.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        percentage.widthAnchor.constraint(equalToConstant: 44).isActive = true
        percentage.alignment = .right
        changeQuality()

        sizePicker.addItems(withTitles: ["Original Size", "Long Edge"])
        sizePicker.setAccessibilityLabel("Export size")
        sizePicker.target = self
        sizePicker.action = #selector(changeSize)
        longEdge.setAccessibilityLabel("Maximum long edge in pixels")
        longEdge.toolTip = "Fit within this length without enlarging the photo."
        longEdge.widthAnchor.constraint(equalToConstant: 76).isActive = true
        longEdge.alignment = .right
        longEdge.delegate = self
        longEdge.isHidden = true
        pixels.isHidden = true
        dimensions.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        dimensions.textColor = .secondaryLabelColor
        dimensions.setAccessibilityLabel("Export dimensions")

        camera.toolTip = "Include the camera model, lens, exposure settings, and capture date when available."
        location.toolTip = "Include GPS coordinates recorded with the photo."
        camera.state = (preferences.object(forKey: ExportPreferenceKey.camera) as? Bool ?? true) ? .on : .off
        location.state = (preferences.object(forKey: ExportPreferenceKey.location) as? Bool ?? true) ? .on : .off
        if panel is NSOpenPanel { updateDimensions() }
        view.setFrameSize(view.fittingSize)
    }

    private var options: ExportOptions? {
        var edge: Int?
        if sizePicker.indexOfSelectedItem == 1 {
            let text = longEdge.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.allSatisfy(\.isNumber), let value = Int(text), value > 0 else { return nil }
            edge = value
        }
        return ExportOptions(includeCameraDetails: camera.state == .on, includeLocation: location.state == .on,
                             quality: Int(quality.doubleValue.rounded()), maxLongEdge: edge)
    }

    private func exceedsWebPLimit(_ options: ExportOptions) -> Bool {
        guard selectedFormat == .webP, let editedSize else { return false }
        let size = options.outputSize(for: editedSize)
        return max(size.width, size.height) > CGFloat(WebPEncoder.maximumDimension)
    }

    func acceptOptions() -> ExportOptions? {
        guard let options, !exceedsWebPLimit(options) else { return nil }
        preferences.set(options.includeCameraDetails, forKey: ExportPreferenceKey.camera)
        preferences.set(options.includeLocation, forKey: ExportPreferenceKey.location)
        if let key = selectedFormat.qualityKey { preferences.set(options.quality, forKey: key) }
        return options
    }

    func panel(_ sender: Any, validate url: URL) throws {
        guard let options else { throw ImagePipeline.Failure.invalidLongEdge }
        if exceedsWebPLimit(options) { throw ImagePipeline.Failure.webPSize }
    }

    func showDimensions(_ size: CGSize?) {
        editedSize = size
        updateDimensions()
    }

    func controlTextDidChange(_ notification: Notification) { updateDimensions() }

    private func updateDimensions() {
        guard let options else {
            dimensions.textColor = .systemRed
            dimensions.stringValue = "Enter a whole number above zero."
            return
        }
        dimensions.textColor = .secondaryLabelColor
        if exceedsWebPLimit(options) {
            dimensions.textColor = .systemRed
            dimensions.stringValue = "Limit the long edge to \(WebPEncoder.maximumDimension.formatted()) px for WebP."
            return
        }
        if panel is NSOpenPanel {
            if selectedFormat == .webP {
                dimensions.stringValue = "Lossless WebP · Up to \(WebPEncoder.maximumDimension.formatted()) px per edge"
                return
            }
            dimensions.stringValue = options.maxLongEdge == nil
                ? "Each photo includes its saved edits."
                : "Smaller photos keep their original size."
            return
        }
        guard let editedSize else {
            dimensions.stringValue = "Dimensions unavailable"
            return
        }
        let size = options.outputSize(for: editedSize)
        let suffix = selectedFormat.qualityKey == nil ? " · Lossless" : ""
        dimensions.stringValue = "\(Int(size.width)) × \(Int(size.height)) pixels" + suffix
    }

    @objc private func changeQuality() {
        percentage.stringValue = "\(Int(quality.doubleValue.rounded()))%"
        quality.setAccessibilityValueDescription(percentage.stringValue)
    }

    @objc private func changeSize() {
        let original = sizePicker.indexOfSelectedItem == 0
        longEdge.isHidden = original
        pixels.isHidden = original
        updateDimensions()
        view.setFrameSize(view.fittingSize)
        if !original { longEdge.selectText(nil) }
    }

    @objc private func changeFormat() {
        guard let panel, ExportFormat.allCases.indices.contains(format.indexOfSelectedItem) else { return }
        if selectedFormat.qualityKey != nil { draftQuality[selectedFormat] = Int(quality.doubleValue.rounded()) }
        selectedFormat = ExportFormat.allCases[format.indexOfSelectedItem]
        view.row(at: 1).isHidden = selectedFormat.qualityKey == nil
        if let value = draftQuality[selectedFormat] {
            quality.integerValue = value
            quality.setAccessibilityLabel(selectedFormat.title + " quality")
            changeQuality()
        }
        updateDimensions()
        view.setFrameSize(view.fittingSize)
        guard !(panel is NSOpenPanel) else { return }
        let name = panel.nameFieldStringValue as NSString
        let recognized = ExportFormat.allCases.contains { $0.type == UTType(filenameExtension: name.pathExtension) }
        let stem = recognized ? name.deletingPathExtension : name as String
        panel.allowedContentTypes = [selectedFormat.type]
        panel.nameFieldStringValue = stem + "." + selectedFormat.rawValue
    }
}
