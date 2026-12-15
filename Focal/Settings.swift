import AppKit
import SwiftUI

enum ExportPreferenceKey {
    static let camera = "exportIncludeCameraDetails"
    static let location = "exportIncludeLocation"
    static let quality = "exportJPEGQuality"
}

@MainActor
final class SettingsWindow: NSWindowController {
    init(model: Workspace) {
        let content = SettingsForm(model: model).defaultAppStorage(model.preferences)
        let host = NSHostingController(rootView: content)
        let window = NSWindow(contentViewController: host)
        window.title = "Settings"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.setContentSize(host.view.fittingSize)
        window.center()
        super.init(window: window)
    }

    required init?(coder: NSCoder) { nil }

    func present() {
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsForm: View {
    @ObservedObject var model: Workspace
    // Keep an open Settings window in sync when an export changes these defaults.
    @AppStorage(ExportPreferenceKey.camera) private var camera = true
    @AppStorage(ExportPreferenceKey.location) private var location = true
    @AppStorage(ExportPreferenceKey.quality) private var quality = 94

    private var jpegQuality: Int {
        (1...100).contains(quality) ? quality : 94
    }

    var body: some View {
        Form {
            Section("Library") {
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
            }
            Section("Viewer") {
                Picker("Background", selection: $model.viewerBackground) {
                    ForEach(ViewerBackground.allCases, id: \.self) { background in
                        Text(background.rawValue)
                    }
                }
                Toggle("Show filmstrip", isOn: $model.showsFilmstrip)
                    .help("Show thumbnails below the photo when browsing multiple photos.")
            }
            Section {
                LabeledContent("JPEG quality") {
                    HStack {
                        Slider(value: Binding(get: { Double(jpegQuality) }, set: { quality = Int($0.rounded()) }),
                               in: 1...100)
                            .accessibilityLabel("JPEG quality")
                            .accessibilityValue("\(jpegQuality)%")
                        Text("\(jpegQuality)%")
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                    .frame(width: 210)
                }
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
        .frame(width: 448, height: 480)
    }
}
