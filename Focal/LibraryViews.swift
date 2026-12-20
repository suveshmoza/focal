import SwiftUI

private enum SidebarSource: Hashable {
    case all
    case favorites
    case album(UUID)
    case folder(UUID)

    @MainActor init(_ model: Workspace) {
        if let album = model.album { self = .album(album) }
        else if model.favoritesOnly { self = .favorites }
        else { self = model.folder.map(Self.folder) ?? .all }
    }
}

private struct LibraryDestination: Hashable {
    let source: SidebarSource
    let view: LibraryView
}

private struct AlbumRow: View {
    let album: LibraryAlbum
    let actions: AlbumActions

    var body: some View {
        Label(album.name, systemImage: "rectangle.stack")
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .overlay {
                AlbumDropZone(actions: actions, album: album).padding(-4)
            }
            .help(album.name)
    }
}

struct LibrarySidebar: View {
    @ObservedObject var model: Workspace
    @ObservedObject var library: PhotoLibrary

    private var selected: Binding<SidebarSource?> {
        Binding(get: { SidebarSource(model) }, set: { value in
            guard let value else { return }
            // List can set its selection while updating the sidebar rows.
            // Finish that pass before publishing the new library scope.
            DispatchQueue.main.async {
                guard model.photo == nil, value != SidebarSource(model) else { return }
                switch value {
                case .all: model.chooseLibraryFolder(nil)
                case .favorites: model.chooseLibraryFolder(nil, favorites: true)
                case .album(let id): model.chooseAlbum(id)
                case .folder(let id): model.chooseLibraryFolder(id)
                }
            }
        })
    }

    var body: some View {
        List(selection: selected) {
            Section("Library") {
                Label("All Photos", systemImage: "photo.on.rectangle.angled")
                    .tag(SidebarSource.all)
                    .contextMenu { openInNewWindow(.folder(nil)) }
                Label("Favorites", systemImage: "heart")
                    .tag(SidebarSource.favorites)
                    .contextMenu { openInNewWindow(.favorites) }
            }
            Section {
                ForEach(library.albums) { album in
                    AlbumRow(album: album, actions: model.albumActions)
                        .tag(SidebarSource.album(album.id))
                        .contextMenu {
                            openInNewWindow(.album(album.id))
                            Button("Rename Album…", systemImage: "pencil") { model.albumActions.rename(album) }
                            Divider()
                            Button("Delete Album…", systemImage: "trash", role: .destructive) {
                                model.albumActions.confirmDelete(album)
                            }
                        }
                }
                if library.albums.isEmpty {
                    Button("New Album…", systemImage: "plus", action: createAlbum)
                        .buttonStyle(.plain)
                        .disabled(model.selectedPhotos.isResolving || model.albumActions.isUpdating)
                }
            } header: {
                HStack {
                    Text("Albums")
                    Spacer()
                    if !library.albums.isEmpty {
                        Button(action: createAlbum) {
                            Image(systemName: "plus").frame(width: 20, height: 20)
                        }
                        .buttonStyle(.borderless)
                        .disabled(model.selectedPhotos.isResolving || model.albumActions.isUpdating)
                        .help("New Album (⌘N)")
                        .accessibilityLabel("New Album")
                    }
                }
            }
            Section("Folders") {
                ForEach(library.folders) { item in
                    HStack {
                        Label(item.url.lastPathComponent, systemImage: item.isAvailable ? "folder" : "externaldrive.badge.exclamationmark")
                            .lineLimit(1)
                        if !item.isAvailable {
                            Spacer()
                            Image(systemName: "exclamationmark.circle")
                                .accessibilityLabel("Offline")
                        }
                    }
                    .tag(SidebarSource.folder(item.id))
                    .help(item.url.path)
                    .contextMenu {
                        openInNewWindow(.folder(item.id))
                        if !item.isAvailable {
                            Button("Reconnect Folder…") { model.reconnect(item) }
                        }
                        Divider()
                        Button("Remove from Library") { model.removeFolder(item.id) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollControls {
            VStack(alignment: .leading, spacing: 0) {
                sidebarAction("Add Folder…", systemImage: "folder.badge.plus", action: model.chooseFolders)
                sidebarAction("Open Files…", systemImage: "photo.badge.plus", action: model.choosePhoto)
            }
            .buttonStyle(.borderless)
            .padding(.vertical, 7)
        }
        .frame(minWidth: 168)
    }

    private func createAlbum() {
        model.albumActions.newAlbum(photos: model.libraryView == .allPhotos ? model.selectedPhotos.urls : [])
    }

    private func openInNewWindow(_ request: Workspace.WindowRequest) -> some View {
        Button("Open in New Window", systemImage: "macwindow.badge.plus") {
            model.openInNewWindow?(request)
        }
        .disabled(model.isEditing || model.showingLibrarySheet)
    }

    private func sidebarAction(_ title: LocalizedStringKey, systemImage: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .contentShape(Rectangle())
        }
    }
}

private struct FileProgressLabel: View {
    let verb: String
    let count: Int
    let total: Int
    var failed = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fraction = CGFloat(count + failed) / CGFloat(total)
        let ring = StrokeStyle(lineWidth: 3, lineCap: .round)
        let motion = FocalMotion.control.animation(reduced: reduceMotion)
        HStack(spacing: 9) {
            Circle()
                .stroke(.primary.opacity(0.16), style: ring)
                .overlay {
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(.primary, style: ring)
                        .rotationEffect(.degrees(-90))
                        .animation(motion, value: fraction)
                }
                .frame(width: 16, height: 16)
            HStack(spacing: 4) {
                Text(verb)
                // Reserve the widest count so the pill stays still at 9 → 10.
                Text(total.formatted()).hidden().overlay(alignment: .trailing) {
                    Text(count.formatted())
                        .contentTransition(reduceMotion ? .identity : .numericText(value: Double(count)))
                        .animation(motion, value: count)
                }
                Text("/ \(total.formatted())")
            }
        }
    }
}

private extension View {
    @ViewBuilder func fileProgressPill(hasButton: Bool = false) -> some View {
        let content = self
            .font(.body.weight(.medium).monospacedDigit())
            .padding(.leading, 14)
            .padding(.trailing, hasButton ? 8 : 14)
            .padding(.vertical, hasButton ? 7 : 10)
            .fixedSize()
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}

private struct FileProgressOverlay: View {
    let model: Workspace
    @ObservedObject var operations: PhotoFileOperations
    @ObservedObject var export: ExportFeedback
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let motion = FocalMotion.control.animation(reduced: reduceMotion)
        VStack(alignment: .trailing, spacing: 8) {
            if let progress = operations.trashProgress {
                FileProgressLabel(verb: "Deleted", count: progress.deleted, total: progress.total)
                    .fileProgressPill()
                    .accessibilityRepresentation { Text(verbatim: "Deleted \(progress.deleted.formatted()) / \(progress.total.formatted())") }
                    .accessibilityIdentifier("trash-progress")
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if let status = export.status {
                HStack(spacing: 9) {
                    Group {
                        if let report = status.report {
                            let symbol = report.failed > 0 ? "exclamationmark.triangle" :
                                (report.cancelled ? "stop.circle" : "checkmark.circle.fill")
                            Label(status.label, systemImage: symbol)
                        } else if status.stopping {
                            Text(status.label)
                        } else {
                            FileProgressLabel(verb: "Exported", count: status.saved, total: status.total, failed: status.failed)
                        }
                    }
                    .accessibilityRepresentation { Text(verbatim: status.label) }
                    .accessibilityIdentifier("export-progress")
                    if status.report == nil {
                        Button {
                            export.stop(model.batchTask)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.primary.opacity(0.8))
                                .frame(width: 24, height: 24)
                                .background(Color.primary.opacity(0.08), in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(status.stopping)
                        .accessibilityLabel("Cancel Export")
                        .help("Cancel Export")
                    } else if status.failed > 0 {
                        Button("Details…") { export.reviewErrors(in: model.window) }
                            .controlSize(.small)
                            .accessibilityLabel("Review Export Errors")
                    }
                }
                .fileProgressPill(hasButton: status.report == nil || status.failed > 0)
                .animation(motion, value: status.report != nil)
                .transition(.opacity)
            }
        }
        .animation(motion, value: operations.trashProgress != nil)
        .animation(motion, value: export.status != nil)
        .padding(16)
    }
}

struct FocalContent: View {
    @ObservedObject var model: Workspace
    @ObservedObject var library: PhotoLibrary
    let libraryTransition: LibraryTransition
    let photoTransition: PhotoTransition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dropTarget = false
    @State private var preview: HistogramSource?
    @State private var libraryMessage: String?

    var body: some View {
        ZStack {
            if library.folders.isEmpty {
                if model.photo == nil { WelcomeView(model: model, isTargeted: dropTarget) }
            } else {
                libraryPage
                    .opacity(model.photo == nil ? 1 : 0)
                    .allowsHitTesting(model.photo == nil)
                    .accessibilityHidden(model.photo != nil)
            }
            if let url = model.photo { viewer(url) }
        }
        .onChange(of: model.photo) {
            preview = nil
            if model.photo != nil { model.showingMetadataSearch = false }
            model.albumRequest = nil
        }
        .sheet(isPresented: $model.showingMetadataSearch) {
            MetadataSearchSheet(model: model)
        }
        .sheet(item: $model.albumRequest) { request in
            AlbumNameSheet(request: request, actions: model.albumActions, library: library)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
            if model.photo == nil { fileProgress }
        }
        .overlay(alignment: .top) {
            ZStack {
                if let notice = model.actionNotice {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .lineLimit(1).truncationMode(.middle).font(.callout.weight(.medium))
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .padding().allowsHitTesting(false)
                        .accessibilityRepresentation { Text(verbatim: notice) }
                        .accessibilityIdentifier("action-notice")
                        .transition(.opacity)
                }
            }
            .animation(FocalMotion.control.animation(reduced: reduceMotion), value: model.actionNotice)
        }
        .contentShape(Rectangle())
        .overlay {
            if dropTarget {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(5)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.handleDrop(urls)
        } isTargeted: { targeted in
            dropTarget = targeted
        }
        .task(id: library.statusMessage) { showLibraryMessage() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeMainNotification)) { _ in
            showLibraryMessage()
        }
        .alert("Photo Library", isPresented: Binding(get: { libraryMessage != nil }, set: {
            if !$0 { libraryMessage = nil }
        })) {
            Button("OK") { libraryMessage = nil }
        } message: {
            Text(libraryMessage ?? "")
        }
    }

    // A scan can finish before the first window appears. Let only the main
    // window consume the shared status, even if others show the same folder.
    private func showLibraryMessage() {
        guard model.window?.isMainWindow == true, let message = library.statusMessage else { return }
        library.statusMessage = nil
        libraryMessage = message
    }

    private var libraryPage: some View {
        let destination = LibraryDestination(source: SidebarSource(model), view: model.libraryView)
        return VStack(spacing: 0) {
            if let folder = model.selectedFolder, !folder.isAvailable {
                HStack {
                    Label("Folder offline", systemImage: "externaldrive.badge.exclamationmark")
                    Spacer()
                    Button("Reconnect…") { model.reconnect(folder) }
                }.padding(12)
                Divider()
            }
            ZStack {
                photoGrid
                    .opacity(model.libraryView == .allPhotos ? 1 : 0)
                    .allowsHitTesting(model.libraryView == .allPhotos)
                    .accessibilityHidden(model.libraryView != .allPhotos)
                if model.libraryCount > 0 {
                    if model.libraryView != .allPhotos {
                        PhotoTimeline(
                            library: library, folder: model.folder, album: model.album, favoritesOnly: model.favoritesOnly,
                            filters: model.filters, view: model.libraryView,
                            yearToReveal: model.yearToReveal, cellSize: model.cellSize,
                            onSelect: model.openPeriod
                        )
                        .id(destination)
                        .id(model.filters)
                    }
                } else {
                    VStack(spacing: 10) {
                        if !model.filters.isEmpty {
                            ContentUnavailableView {
                                Label("No Matching Items", systemImage: "line.3.horizontal.decrease.circle")
                            } description: {
                                Text(model.filters.summary)
                            } actions: {
                                if !model.filters.metadata.isEmpty {
                                    Button("Edit Metadata Search…") { model.showingMetadataSearch = true }
                                }
                                Button("Clear Filters") { model.setFilters(LibraryFilters()) }
                                if !model.searchText.isEmpty {
                                    Button("Clear Search") { model.search("") }
                                }
                            }
                        } else if !model.searchText.isEmpty {
                            ContentUnavailableView {
                                Label("No Results", systemImage: "magnifyingglass")
                            } description: {
                                Text("No filenames match “\(model.searchText)”.")
                            } actions: {
                                Button("Clear Search") { model.search("") }
                            }
                        } else if library.isIndexing {
                            ProgressView().controlSize(.small)
                            Text("Finding photos and videos…").foregroundStyle(.secondary)
                        } else if model.album != nil {
                            ContentUnavailableView {
                                Label("Empty Album", systemImage: "rectangle.stack")
                            } description: {
                                Text("Drag photos or videos onto this album in the sidebar, or choose File → Add to Album.")
                            } actions: {
                                Button("Browse All Photos") {
                                    model.chooseLibraryFolder(nil)
                                    model.changeLibraryView(.allPhotos)
                                }
                            }
                        } else if model.favoritesOnly {
                            ContentUnavailableView {
                                Label("No Favorites Yet", systemImage: "heart")
                            } description: {
                                Text("Select a photo or video and press F, or click the heart in the viewer.")
                            } actions: {
                                Button("Browse All Photos") {
                                    model.chooseLibraryFolder(nil)
                                    model.changeLibraryView(.allPhotos)
                                }
                            }
                        } else {
                            ContentUnavailableView {
                                Label("No Photos or Videos", systemImage: "photo.on.rectangle")
                            } description: {
                                Text("Add a folder to see its photos and videos here.")
                            } actions: {
                                Button("Add Folder…", action: model.chooseFolders)
                            }
                        }
                    }
                    .padding(20)
                }
            }
        }
        .softScrollEdges()
        .onChange(of: model.photo == nil ? destination : nil) { previous, next in
            guard let previous, let next else { return }
            photoTransition.cancel()
            libraryTransition.change(from: previous.view, to: next.view, reduced: reduceMotion)
        }
        .onDisappear { libraryTransition.cancel() }
    }

    @ViewBuilder
    private var photoGrid: some View {
        if #available(macOS 26, *) {
            GeometryReader { geometry in
                grid(overlap: geometry.safeAreaInsets)
                    .ignoresSafeArea(.container, edges: .vertical)
            }
        } else {
            grid(overlap: EdgeInsets())
        }
    }

    private func grid(overlap: EdgeInsets) -> some View {
        PhotoGrid(
            library: library, query: model.query, cellSize: model.cellSize,
            overlap: overlap, selection: $model.selectedPhotos, isPresented: model.photo == nil,
            isBrowsingDates: model.libraryView != .allPhotos,
            showsFilenames: model.showsFilenames,
            onRestoredTile: photoTransition.restored,
            onOpen: model.openFromGrid, photoMenu: model.photoActions.contextMenu(for:),
            photoDrag: model.dragPhoto, onDragChange: { model.albumActions.draggedPhotos = $0 }
        )
    }

    private var viewerMenu: ((URL) -> NSMenu?)? {
        guard !model.isEditing else { return nil }
        return model.photoActions.contextMenu(for:)
    }

    private var viewerDrag: ((URL) -> NSPasteboardWriting?)? {
        guard !model.isEditing else { return nil }
        return model.dragPhoto
    }

    @ViewBuilder
    private func mediaCanvas(_ url: URL) -> some View {
        let visit = model.photoVisit
        let retry = { model.retryViewing(url, visit: visit) }
        if VideoFile.contains(url) {
            VideoCanvas(player: model.video, url: url, source: model.viewedSource, onRetry: retry,
                        access: model.accessForAction(at: url),
                        onReady: { [weak model] in model?.didDisplay(url, visit: visit) }, photoMenu: viewerMenu,
                        poster: photoTransition.poster)
                .id(visit)
        } else {
            PhotoCanvas(url: url, source: model.viewedSource, onRetry: retry,
                        edit: model.playingOriginal ? PhotoEdit() : model.previewEdit, zoom: $model.zoom,
                        isCropping: model.isCropping && !model.showingOriginal,
                        backdrop: model.isEditing ? .system : model.viewerBackground,
                        isZooming: model.isZooming, onFitScale: model.updateFitScale,
                        onTopOverflow: { overflow in
                            guard model.photoVisit == visit, model.photo == url, model.photoUnderToolbar != overflow else { return }
                            model.photoUnderToolbar = overflow
                        },
                        isAdjusting: model.isAdjusting,
                        cropRect: model.crop?.rect ?? CropDraft.full,
                        cropAspect: model.crop?.ratio(for: model.sourceSize),
                        cropPresetRevision: model.cropPresetRevision,
                        onCropEnded: model.endCropDrag, onPreview: { url, image in
                            guard url == model.photo, visit == model.photoVisit else { return }
                            model.didDisplay(url, visit: visit)
                            preview = HistogramSource(image: image)
                            photoTransition.previewReady(url, image: image)
                        }, onCrop: model.moveCrop,
                        photoMenu: viewerMenu, photoDrag: viewerDrag,
                        playback: model.playback, playbackAccess: { model.accessForAction(at: url) },
                        visit: visit, isEditing: model.isEditing, poster: photoTransition.poster,
                        posterLimit: photoTransition.posterLimit)
                .modifier(AnimationControls(player: model.playback, url: url,
                                            hasEditedStill: model.edit != PhotoEdit(),
                                            playingOriginal: model.playingOriginal,
                                            toggle: model.toggleImagePlayback,
                                            showStill: { model.playingOriginal = false },
                                            immersive: model.isImmersive,
                                            onFocusChange: { model.animationControlFocused = $0 }))
                .padding(model.isEditing ? 16 : 0)
                .overlay(alignment: .top) {
                    if model.showingOriginal {
                        Text("Original").font(.headline)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.top, 12).allowsHitTesting(false)
                    }
                }
                .overlay {
                    if let motion = model.liveMotion, !model.isEditing {
                        LivePhotoOverlay(player: model.video, url: motion, immersive: model.isImmersive)
                    }
                }
        }
    }

    private var fileProgress: some View {
        FileProgressOverlay(model: model, operations: model.fileOperations, export: model.exportFeedback)
    }

    private func viewer(_ url: URL) -> some View {
        VStack(spacing: 0) {
            if model.folderPromptVisible {
                HStack(spacing: 10) {
                    Image(systemName: "folder").accessibilityHidden(true)
                    Text("Browse “\(url.deletingLastPathComponent().lastPathComponent)” with the arrow keys without adding it to your library.")
                        .foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Button("Browse This Folder…", action: model.browseParent).fixedSize()
                }
                .font(.callout)
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                Divider()
            }
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    mediaCanvas(url)
                        .overlay(alignment: .bottomTrailing) {
                            fileProgress.padding(.bottom, model.viewingVideo ? 52 : 0)
                        }
                    if model.isEditing {
                        Divider()
                        EditorStatusBar(model: model)
                    } else if model.filmstripVisible {
                        Filmstrip(model: model, library: library)
                    }
                }
                if model.isEditing {
                    PhotoEditor(model: model, preview: preview)
                        .frame(width: 272)
                        .overlay(alignment: .leading) { Divider() }
                        .transition(.move(edge: .trailing))
                } else if model.infoVisible {
                    PhotoInfo(url: url, motion: model.liveMotion, indexedTags: library.finderTags(for: url),
                              onClose: model.toggleInfo)
                        .id(model.photoVisit)
                        .frame(width: 280)
                        .overlay(alignment: .leading) { Divider() }
                        .transition(.move(edge: .trailing))
                }
            }
            .animation(FocalMotion.panel.animation(reduced: reduceMotion), value: model.isEditing)
            .animation(FocalMotion.panel.animation(reduced: reduceMotion), value: model.isShowingInfo)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea(.container, edges: model.isImmersive ? .top : [])
    }
}
