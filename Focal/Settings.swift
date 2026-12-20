import AppKit
import SwiftUI

enum ExportPreferenceKey {
    static let camera = "exportIncludeCameraDetails"
    static let location = "exportIncludeLocation"
    static let quality = "exportJPEGQuality"
    static let heicQuality = "exportHEICQuality"
}

@MainActor
final class SettingsWindow: NSWindowController {
    let cache: ThumbnailCacheSettings

    convenience init(model: Workspace, pipeline: ImagePipeline = .shared) {
        self.init(model: model.viewing, pipeline: pipeline)
    }

    init(model: ViewingPreferences, pipeline: ImagePipeline = .shared) {
        cache = ThumbnailCacheSettings(pipeline)
        let content = SettingsForm(model: model, cache: cache).defaultAppStorage(model.preferences)
        let host = NSHostingController(rootView: content)
        let window = NSWindow(contentViewController: host)
        window.title = "Settings"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        // The grouped form scrolls when the full set of controls won't fit.
        let available = NSScreen.main.map { window.contentRect(forFrameRect: $0.visibleFrame).height }
        window.setContentSize(NSSize(width: 448, height: min(724, available ?? 724)))
        window.center()
        super.init(window: window)
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsForm: View {
    @ObservedObject var model: ViewingPreferences
    let cache: ThumbnailCacheSettings
    // Keep an open Settings window in sync when an export changes these defaults.
    @AppStorage(ExportPreferenceKey.camera) private var camera = true
    @AppStorage(ExportPreferenceKey.location) private var location = true
    @AppStorage(ExportPreferenceKey.quality) private var jpegQuality = 94
    @AppStorage(ExportPreferenceKey.heicQuality) private var heicQuality = 94

    private func qualityRow(_ label: String, _ value: Binding<Int>) -> some View {
        let quality = (1...100).contains(value.wrappedValue) ? value.wrappedValue : 94
        return LabeledContent(label) {
            HStack {
                Slider(value: Binding(get: { Double(quality) }, set: { value.wrappedValue = Int($0.rounded()) }),
                       in: 1...100)
                    .accessibilityLabel(label)
                    .accessibilityValue("\(quality)%")
                Text("\(quality)%")
                    .monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .frame(width: 210)
        }
    }

    var body: some View {
        Form {
            Section("General") {
                Toggle("Show Focal in the menu bar", isOn: $model.showsMenuBarItem)
                    .help("Open recent files from the menu bar while Focal is running.")
            }
            Section {
                LabeledContent("Thumbnail size") {
                    HStack {
                        Image(systemName: "square.grid.3x3").accessibilityHidden(true)
                        Slider(value: $model.cellSize, in: 100...256)
                            .accessibilityLabel("Thumbnail size")
                            .accessibilityValue("\(Int(model.cellSize.rounded())) points")
                        Image(systemName: "square.grid.2x2").accessibilityHidden(true)
                    }
                    .frame(width: 210)
                }
                Toggle("Show filenames", isOn: $model.showsFilenames)
                ThumbnailCacheRow(cache: cache)
            } header: {
                Text("Library")
            } footer: {
                Text("Focal rebuilds thumbnails as you browse. Clearing the cache leaves your photos and edits intact.")
            }
            Section("Viewer") {
                Picker("Background", selection: $model.viewerBackground) {
                    ForEach(ViewerBackground.allCases, id: \.self) { background in
                        Text(background.rawValue)
                    }
                }
                Toggle("Show filmstrip", isOn: $model.showsFilmstrip)
                    .help("Show thumbnails below the photo when browsing multiple photos.")
                Toggle("Enlarge small photos to fit", isOn: $model.enlargeSmallPhotos)
                    .accessibilityIdentifier("viewer.enlargeSmallPhotos")
                    .help("When this is off, small photos open at 100% zoom.")
            }
            Section {
                qualityRow("JPEG quality", $jpegQuality)
                qualityRow("HEIC quality", $heicQuality)
                Toggle("Include camera details", isOn: $camera)
                Toggle("Include location information", isOn: $location)
            } header: {
                Text("Export")
            } footer: {
                Text("Metadata options apply to exports and edited copies. Shared photos and unedited files you drag out may still include location.")
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
    }
}

@MainActor
final class ThumbnailCacheSettings: ObservableObject {
    enum State: Equatable {
        case measuring, ready(Int), clearing, unavailable

        var usage: String {
            switch self {
            case .measuring: return "Calculating…"
            case .clearing: return "Clearing…"
            case .unavailable: return "Unavailable"
            case .ready(0): return "Empty"
            case .ready(let bytes): return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            }
        }
    }

    private let pipeline: ImagePipeline
    @Published private(set) var state: State = .measuring
    @Published var clearFailed = false

    init(_ pipeline: ImagePipeline) { self.pipeline = pipeline }

    func refresh() async {
        guard state != .clearing else { return }
        do {
            let bytes = try await pipeline.thumbnailCacheSize()
            if !Task.isCancelled && state != .clearing { state = .ready(bytes) }
        } catch {
            if !Task.isCancelled && state != .clearing { state = .unavailable }
        }
    }

    func clear() async {
        guard case .ready(let bytes) = state, bytes > 0 else { return }
        state = .clearing
        do { try await pipeline.clearThumbnailCache() }
        catch { clearFailed = true }
        state = .measuring
        await refresh()
    }
}

private struct ThumbnailCacheRow: View {
    @ObservedObject var cache: ThumbnailCacheSettings
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        LabeledContent("Thumbnail cache") {
            Text(cache.state.usage)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .accessibilityLabel("Thumbnail storage")
                .accessibilityValue(cache.state.usage)
            if cache.state == .unavailable {
                Button("Retry") { Task { await cache.refresh() } }
            } else {
                Button("Clear Cache") { Task { await cache.clear() } }
                    .disabled(cache.state == .clearing || cache.state == .measuring || cache.state == .ready(0))
            }
        }
        .task(id: activeState) {
            if activeState == .key || cache.state == .measuring { await cache.refresh() }
        }
        .alert("Couldn’t Clear Thumbnail Cache", isPresented: $cache.clearFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Some thumbnails couldn’t be removed. Try again later.")
        }
    }
}
