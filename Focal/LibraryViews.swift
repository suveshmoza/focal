import SwiftUI
import UniformTypeIdentifiers

private enum SidebarSource: Hashable {
    case all
    case folder(UUID)
}

struct LibrarySidebar: View {
    @ObservedObject var model: Workspace
    @ObservedObject var library: PhotoLibrary

    private var selected: Binding<SidebarSource?> {
        Binding(get: { model.folder.map(SidebarSource.folder) ?? .all }, set: { value in
            guard let value else { return }
            switch value {
            case .all: model.chooseLibraryFolder(nil)
            case .folder(let id): model.chooseLibraryFolder(id)
            }
        })
    }

    var body: some View {
        List(selection: selected) {
            Section("Library") {
                Label("All Photos", systemImage: "photo.on.rectangle.angled")
                    .tag(SidebarSource.all)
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
                        if !item.isAvailable {
                            Button("Reconnect Folder…") { model.reconnect(item) }
                        }
                        Button("Remove from Library") { model.removeFolder(item.id) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollControls {
            HStack {
                Button(action: model.chooseFolders) {
                    Label("Add Folder…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderless)
                Spacer()
            }
            .padding(.horizontal, 16)
            .frame(height: 45)
        }
        .frame(minWidth: 168)
    }
}

struct FocalContent: View {
    @ObservedObject var model: Workspace
    @ObservedObject var library: PhotoLibrary
    let photoTransition: PhotoTransition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dropTarget = false
    @State private var previewImage: CGImage?

    var body: some View {
        ZStack {
            if library.folders.isEmpty {
                if model.photo == nil { WelcomeView(model: model) }
            } else {
                libraryPage
                    .opacity(model.photo == nil ? 1 : 0)
                    .allowsHitTesting(model.photo == nil)
                    .accessibilityHidden(model.photo != nil)
            }
            if let url = model.photo { viewer(url) }
        }
        .onChange(of: model.photo) {
            previewImage = nil
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if dropTarget {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(5).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTarget) { providers in
            guard let first = providers.first else { return false }
            first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let bytes = item as? Data { url = URL(dataRepresentation: bytes, relativeTo: nil) }
                else { url = item as? URL }
                if let url { Task { @MainActor in model.openExternal(url) } }
            }
            return true
        }
        .alert("Photo Library", isPresented: Binding(get: { library.statusMessage != nil }, set: {
            if !$0 { library.statusMessage = nil }
        })) {
            Button("OK") { library.statusMessage = nil }
        } message: {
            Text(library.statusMessage ?? "")
        }
    }

    private var libraryPage: some View {
        VStack(spacing: 0) {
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
                if library.count(in: model.folder) > 0 {
                    if model.libraryView != .allPhotos {
                        PhotoTimeline(
                            library: library, folder: model.folder, view: model.libraryView,
                            yearToReveal: model.yearToReveal, cellSize: model.cellSize,
                            onSelect: model.openPeriod
                        )
                        .id(model.libraryView)
                        .id(model.folder)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
                    }
                } else {
                    VStack(spacing: 10) {
                        if library.isIndexing {
                            ProgressView().controlSize(.small)
                            Text("Finding photos…").foregroundStyle(.secondary)
                        } else {
                            Image(systemName: "photo.on.rectangle")
                                .font(.system(size: 32, weight: .light)).foregroundStyle(.secondary)
                            Text("No Photos").font(.title2.weight(.semibold))
                            Text("Photos in your included folders appear here.").foregroundStyle(.secondary)
                            Button("Add Folder…", action: model.chooseFolders).padding(.top, 6)
                        }
                    }
                    .padding(20)
                }
            }
            .animation(.timingCurve(0.23, 1, 0.32, 1, duration: reduceMotion ? 0.1 : 0.2), value: model.libraryView)
        }
        .scrollControls {
            HStack(spacing: 8) {
                if library.isIndexing {
                    ProgressView().controlSize(.mini)
                    Text("Indexing photos…")
                } else {
                    let count = library.count(in: model.folder)
                    Text("\(count.formatted()) \(count == 1 ? "photo" : "photos")")
                }
                Spacer()
                Image(systemName: "square.grid.3x3").accessibilityHidden(true)
                Slider(value: $model.cellSize, in: 100...256)
                    .frame(width: 88)
                    .accessibilityLabel("Thumbnail size")
                    .help("Thumbnail size")
                Image(systemName: "square.grid.2x2").accessibilityHidden(true)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .frame(height: 33)
        }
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
            library: library, folder: model.folder, cellSize: model.cellSize,
            overlap: overlap, selection: $model.selection, isPresented: model.photo == nil,
            isBrowsingDates: model.libraryView != .allPhotos,
            onRestoredTile: photoTransition.restored,
            onOpen: model.openFromGrid
        )
    }

    private func viewer(_ url: URL) -> some View {
        VStack(spacing: 0) {
            if model.needsFolderAccess && !model.isEditing {
                HStack(spacing: 10) {
                    Image(systemName: "folder")
                    Text("Choose the containing folder to browse nearby photos.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Browse This Folder…", action: model.browseParent)
                }
                .font(.callout)
                .padding(.horizontal, 18)
                .padding(.vertical, 9)
                Divider()
            }
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    PhotoCanvas(url: url, edit: model.previewEdit, zoom: $model.zoom,
                                isCropping: model.isCropping && !model.showingOriginal, isAdjusting: model.isAdjusting,
                                cropRect: model.crop?.rect ?? CropDraft.full,
                                cropAspect: model.crop?.ratio(for: model.sourceSize),
                                onCropEnded: model.endCropDrag, onPreview: { url, image in
                                    previewImage = image
                                    photoTransition.previewReady(url, image: image)
                                }, onCrop: model.moveCrop)
                        .padding(model.isEditing ? 16 : 0)
                        .overlay(alignment: .top) {
                            if model.showingOriginal {
                                Text("Original").font(.headline)
                                    .padding(.horizontal, 14).padding(.vertical, 6)
                                    .background(.regularMaterial, in: Capsule())
                                    .padding(.top, 12).allowsHitTesting(false)
                            }
                        }
                    if model.isEditing {
                        Divider()
                        EditorStatusBar(model: model)
                    }
                }
                if model.isEditing {
                    PhotoEditor(model: model, image: previewImage)
                        .frame(width: 272)
                        .overlay(alignment: .leading) { Divider() }
                        .transition(.move(edge: .trailing))
                }
            }
            .animation(reduceMotion ? nil : .timingCurve(0.32, 0.72, 0, 1, duration: 0.24), value: model.isEditing)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct WelcomeView: View {
    @ObservedObject var model: Workspace

    var body: some View {
        VStack(spacing: 0) {
            Image("FocalMark")
                .resizable().interpolation(.high).frame(width: 100, height: 100)
                .accessibilityHidden(true)
            Text("Welcome to Focal")
                .font(.system(size: 31, weight: .semibold))
                .padding(.top, 18)
            Text("Choose the folders you’d like to browse. Your photos stay right where they are.")
                .font(.body).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 315)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 9)
            Button(action: model.chooseFolders) {
                Label("Choose Folders…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
            .padding(.top, 23)
            Button("Open a Photo…", action: model.choosePhoto)
                .buttonStyle(.link)
                .padding(.top, 13)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
