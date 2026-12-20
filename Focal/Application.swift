import AppKit
import AVKit
import SwiftUI
import Combine

#if !FOCAL_WINDOW_CHECKS
@main
enum FocalApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.regular)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

#endif

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    #if FOCAL_UI_TESTS
    private lazy var windows = FocalUITestScene.makeCoordinator()
    #else
    private lazy var windows = WindowCoordinator(library: PhotoLibrary())
    #endif
    private let startup = FocalInterval("Launch to initial window")
    private var menuBar: FocalMenuBar?
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))

    func applicationWillFinishLaunching(_ notification: Notification) {
        pressure.setEventHandler { ImagePipeline.shared.releaseWorkingMemory(underPressure: true) }
        pressure.resume()
        windows.commands.install()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBar = FocalMenuBar(owner: windows)
        if windows.active == nil { windows.newWindow() }
        startup.end()
        // Let the first window draw before accounting for previews from past launches.
        Task(priority: .background) {
            try? await Task.sleep(for: .seconds(1))
            await ImagePipeline.shared.maintainThumbnailCache()
        }
        if !NSApp.isActive { windows.scheduleMaintenance() }
        #if FOCAL_UI_TESTS
        FocalUITestScene.present(windows)
        #endif
    }

    func applicationDidResignActive(_ notification: Notification) {
        windows.scheduleMaintenance()
    }

    func applicationWillBecomeActive(_ notification: Notification) {
        windows.cancelMaintenance()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        windows.openExternal(urls)
    }

    func application(_ sender: NSApplication, openFile filename: String) -> Bool {
        windows.openExternal([URL(fileURLWithPath: filename)])
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windows.presentLibrary()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        windows.requestTermination { sender.reply(toApplicationShouldTerminate: $0) }
    }
}

/// Windows share the catalog and app settings. The frontmost library owns
/// the menus, including while one of its sheets is the key window.
@MainActor
final class WindowCoordinator {
    private let library: PhotoLibrary
    let viewing: ViewingPreferences
    lazy var commands = FocalCommands(owner: self)
    private(set) var windows = [FocalWindow]()
    var active: FocalWindow? { windows.last }
    private var idleMaintenance: AnyCancellable?

    init(library: PhotoLibrary, preferences: UserDefaults = .standard) {
        self.library = library
        viewing = ViewingPreferences(preferences)
    }

    // One inactivity deadline shared by every window. A new scan resets the
    // deadline, so a busy library gets a full quiet interval after it finishes.
    func scheduleMaintenance(after delay: DispatchQueue.SchedulerTimeType.Stride = .seconds(60)) {
        idleMaintenance = library.$isIndexing.removeDuplicates()
            .debounce(for: delay, scheduler: DispatchQueue.main)
            .sink { [weak self] scanning in
                guard let self, !scanning, !self.windows.contains(where: { $0.preventsMaintenance }) else { return }
                self.library.startMaintenanceIfIdle()
            }
    }

    func cancelMaintenance() {
        idleMaintenance = nil
        library.cancelMaintenance()
    }

    @discardableResult
    func newWindow(from source: FocalWindow? = nil, request: Workspace.WindowRequest? = nil) -> FocalWindow {
        cancelMaintenance()
        let previous = source ?? active
        let model = Workspace(library: library, viewing: viewing)
        #if FOCAL_UI_TESTS
        model.recents = RecentPhotos(model: model, controller: FocalUITestScene.history)
        #endif
        if let previous { model.configureWindow(from: previous.model, request: request) }
        let controller = FocalWindow(model: model, relativeTo: previous?.window)
        controller.coordinator = self
        model.openInNewWindow = { [weak self, weak controller] request in
            guard let self, let controller, windows.contains(controller) else { return }
            newWindow(from: controller, request: request)
        }
        windows.append(controller)
        commands.bind(controller)
        controller.present()
        return controller
    }

    @discardableResult
    func presentLibrary() -> FocalWindow {
        cancelMaintenance()
        guard let active else { return newWindow() }
        active.present()
        return active
    }

    @discardableResult
    func openExternal(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        cancelMaintenance()
        if urls.count == 1, let existing = windows.last(where: { $0.model.photo == urls[0].standardizedFileURL }) {
            existing.present()
            return true
        }
        // Finder should never interrupt a draft, a sheet, or an existing viewing session.
        let destination: FocalWindow
        if let active, active.model.photo == nil, !active.model.showingLibrarySheet,
           active.window?.attachedSheet == nil, active.model.slideshow == nil, active.window?.isMiniaturized != true {
            destination = active
            active.present()
        } else {
            destination = newWindow()
        }
        return destination.model.openExternal(urls)
    }

    func didActivate(_ controller: FocalWindow) {
        guard let index = windows.firstIndex(of: controller), controller !== active else { return }
        windows.remove(at: index)
        windows.append(controller)
        commands.bind(controller)
    }

    private var reclaimTask: Task<Void, Never>?

    fileprivate func viewingChanged(opening: Bool) {
        reclaimTask?.cancel()
        guard !opening else { return }
        // Keep fit previews warm for quick returns. Leave other viewers alone.
        reclaimTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, !windows.contains(where: { $0.model.photo != nil || $0.model.slideshow != nil }) else { return }
            ImagePipeline.shared.releaseWorkingMemory(underPressure: false)
        }
    }

    func didClose(_ controller: FocalWindow) {
        viewingChanged(opening: false)
        windows.removeAll { $0 === controller }
        if windows.isEmpty { controller.model.rememberLibraryState() }
        commands.bind(active)
    }

    private var decidingAboutExports = false

    func requestTermination(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        cancelMaintenance()
        guard !decidingAboutExports else { return .terminateCancel }
        guard windows.contains(where: { $0.model.batchTask != nil }) else {
            return canQuit() ? .terminateNow : .terminateCancel
        }
        guard confirmStoppingExports(closing: nil, completion: { [weak self] stop in
            reply(stop && self?.canQuit() == true)
        }) else { return .terminateCancel }
        return .terminateLater
    }

    // Capture the jobs covered by the question. A job that finishes while the
    // sheet is up must never cause a subsequent export to be canceled.
    @discardableResult
    func confirmStoppingExports(closing controller: FocalWindow?, completion: @escaping (Bool) -> Void) -> Bool {
        let affected = controller.map { [$0] } ?? windows
        let jobs = affected.compactMap { $0.model.batchTask }
        guard !decidingAboutExports, !jobs.isEmpty,
              let host = affected.last(where: { $0.model.batchTask != nil }),
              let window = host.window else { return false }
        guard window.attachedSheet == nil else {
            host.showPendingWork()
            return false
        }
        decidingAboutExports = true
        let alert = NSAlert()
        alert.messageText = controller == nil ? "Stop exporting and quit Focal?" : "Stop exporting and close this window?"
        alert.informativeText = (jobs.count > 1 ? "Photos are being exported in \(jobs.count) windows. " : "")
            + "Copies already saved will stay in their destination folders."
        alert.addButton(withTitle: "Keep Exporting").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: controller == nil ? "Stop and Quit" : "Stop and Close")
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        alert.beginSheetModal(for: window) { response in
            Task { @MainActor in
                let stop = response == .alertSecondButtonReturn
                if stop {
                    for job in jobs { job.cancel() }
                    for job in jobs { _ = await job.value }
                }
                self.decidingAboutExports = false
                completion(stop)
            }
        }
        return true
    }

    func canQuit() -> Bool {
        // Check every window before prompting about drafts in any of them.
        if let pending = windows.last(where: { $0.hasPendingWork }) {
            pending.showPendingWork()
            return false
        }
        let frontmost = active
        for controller in windows.reversed() {
            controller.model.endSlideshow()
            if controller.model.isEditing {
                controller.present()
                guard controller.model.finishEditingBeforeLeaving() else { return false }
            }
        }
        frontmost?.model.rememberLibraryState()
        return true
    }
}

@MainActor
final class FocalWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    let model: Workspace
    weak var coordinator: WindowCoordinator?
    lazy var libraryControls = LibraryControls(model: model) { [weak self] in
        guard let self, self.model.photo == nil, self.model.libraryView == .allPhotos,
              let grid = self.window?.contentView?.descendant(NSCollectionView.self) else { return }
        self.window?.makeFirstResponder(grid)
    }
    private let split = NSSplitViewController()
    private let sidebar: NSSplitViewItem
    private let timelineLayout = TimelineLayout()
    private let libraryTransition = LibraryTransition()
    private let photoTransition = PhotoTransition()
    private var subscriptions = Set<AnyCancellable>()
    private var monitor: Any?
    private var menuTrackingDepth = 0
    private var comparingByKey = false
    private var mode = ""
    private var immersive = false
    private var pendingRefresh = false

    init(model: Workspace, relativeTo previous: NSWindow? = nil) {
        self.model = model
        let source = NSHostingController(rootView: LibrarySidebar(model: model, library: model.library))
        source.view.setAccessibilityLabel("Library sidebar")
        sidebar = NSSplitViewItem(sidebarWithViewController: source)
        sidebar.minimumThickness = 168
        sidebar.maximumThickness = 320
        sidebar.preferredThicknessFraction = 0.2
        sidebar.canCollapse = true
        sidebar.allowsFullHeightLayout = true
        // The split item supplies its own timing instead of inheriting the
        // surrounding animation group's duration.
        let slide = CABasicAnimation()
        slide.duration = FocalMotion.control.rawValue
        slide.timingFunction = FocalMotion.timing
        sidebar.animations = ["collapsed": slide]

        let content = NSHostingController(rootView: FocalContent(model: model, library: model.library,
                                                                 libraryTransition: libraryTransition,
                                                                 photoTransition: photoTransition)
            .environment(timelineLayout))
        let contentItem = NSSplitViewItem(contentListWithViewController: content)
        contentItem.minimumThickness = 420
        contentItem.canCollapse = false

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 735),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        super.init(window: window)
        model.window = window
        shouldCascadeWindows = false
        split.splitView.isVertical = true
        split.splitView.wantsLayer = true
        split.addSplitViewItem(sidebar)
        split.addSplitViewItem(contentItem)
        window.contentViewController = split
        libraryTransition.host = content.view
        window.minSize = NSSize(width: 660, height: 430)
        window.setContentSize(NSSize(width: 1100, height: 735))
        if let previous {
            let frame: NSRect
            if #available(macOS 15, *) {
                frame = previous.cascadingReferenceFrame
            } else {
                frame = previous.frame
            }
            if !previous.styleMask.contains(.fullScreen) { window.setFrame(frame, display: false) }
            // AppKit returns the origin for the following window. Calculate
            // that point on the new, still-hidden window to avoid moving the original.
            let next = window.cascadeTopLeft(from: NSPoint(x: frame.minX, y: frame.maxY))
            window.cascadeTopLeft(from: next)
        } else {
            window.center()
            if model.preferences === UserDefaults.standard {
                window.setFrameAutosaveName("Focal Main Window")
            }
        }
        timelineLayout.windowWidth = window.contentLayoutRect.width
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.toolbarStyle = .unified
        window.delegate = self
        // Sharing a toolbar identifier synchronizes items across windows.
        // Each window can be in a different mode, including an active edit.
        let toolbarID = NSToolbar.Identifier("FocalWindowToolbar-\(UUID().uuidString)")
        let toolbar = NSToolbar(identifier: toolbarID)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [.init("libraryView"), .init("photoTitle"), .init("editMode")]
        window.toolbar = toolbar
        model.photoActions.didAddFavorite = { [weak self] url in
            guard let self, let window = self.window, window.isVisible,
                  !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
            if self.model.photo == nil {
                let grid = window.contentView?.descendant(NSCollectionView.self)
                let tiles = grid?.visibleItems().compactMap { $0 as? GridPhotoTile }
                tiles?.first { $0.url == url }?.bounceFavorite()
            } else if let toolbar = window.toolbar, toolbar.isVisible,
                      let button = toolbar.visibleItems?.first(where: { $0.itemIdentifier.rawValue == "favorite" })?.view as? FavoriteButton {
                button.update(url: url, marked: true, bounce: true)
            }
        }
        refresh()
        // A divider drag can collapse the sidebar without using the toolbar.
        // Hiding it for the viewer or onboarding is temporary.
        sidebar.publisher(for: \.isCollapsed, options: .new).sink { [weak self] collapsed in
            guard let self, self.mode == "library", self.model.showLibrarySidebar == collapsed else { return }
            self.model.showLibrarySidebar = !collapsed
        }.store(in: &subscriptions)
        if #unavailable(macOS 27) {
            NotificationCenter.default.publisher(for: NSSplitView.didResizeSubviewsNotification, object: split.splitView)
                .sink { [weak self] _ in
                    if self?.mode == "library" { self?.scheduleRefresh() }
                }.store(in: &subscriptions)
        }
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    self?.libraryTransition.cancel()
                    self?.photoTransition.cancel()
                }
            }.store(in: &subscriptions)
        model.$photo.dropFirst().sink { [weak self] next in
            guard let self else { return }
            if self.model.photo == nil { self.libraryTransition.cancel() }
            self.coordinator?.viewingChanged(opening: next != nil)
            self.photoTransition.change(from: self.model.photo, to: next, in: self.window, fromGrid: self.model.browsingGrid,
                                        background: self.model.viewerBackground.color,
                                        bottomInset: self.model.filmstripVisible ? Filmstrip.height : 0,
                                        enlargeSmallPhotos: self.model.viewing.enlargeSmallPhotos)
        }.store(in: &subscriptions)
        model.$isEditing.filter { $0 }.sink { [weak self] _ in self?.photoTransition.cancel() }.store(in: &subscriptions)
        model.$isShowingInfo.filter { $0 }.sink { [weak self] _ in self?.photoTransition.cancel() }.store(in: &subscriptions)
        model.viewing.$showsFilmstrip.dropFirst().sink { [weak self] _ in self?.photoTransition.cancel() }.store(in: &subscriptions)
        model.$isImmersive.dropFirst().sink { [weak self] _ in self?.photoTransition.cancel() }.store(in: &subscriptions)
        model.viewing.$viewerBackground.dropFirst().sink { [weak self] _ in self?.photoTransition.cancel() }.store(in: &subscriptions)
        model.$zoom.filter { !$0.followsViewport }.sink { [weak self] _ in self?.photoTransition.cancel() }.store(in: &subscriptions)
        model.objectWillChange.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
        model.playback.$isPrepared.removeDuplicates().sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
        model.library.objectWillChange.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
        // Leave Escape, Return and arrow keys to the menu or share picker while it is open.
        NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)
            .sink { [weak self] _ in self?.menuTrackingDepth += 1 }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)
            .sink { [weak self] _ in guard let self else { return }; self.menuTrackingDepth = max(0, self.menuTrackingDepth - 1) }.store(in: &subscriptions)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            if event.type == .keyUp {
                guard self.comparingByKey, event.charactersIgnoringModifiers?.lowercased() == "m" else { return event }
                self.stopComparing()
                return nil
            }
            guard self.menuTrackingDepth == 0, !self.model.photoActions.isSharing,
                  self.window?.attachedSheet == nil, NSApp.modalWindow == nil,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return event }
            if event.charactersIgnoringModifiers?.lowercased() == "f",
               !(self.window?.firstResponder is NSTextView), self.model.photoActions.hasFavoriteTarget,
               !self.model.isEditing {
                if !event.isARepeat { self.model.photoActions.perform(.favorite) }
                return nil
            }
            if self.model.photo == nil, event.keyCode == 53, !self.model.searchInput.isEmpty,
               !(self.window?.firstResponder is NSTextView) {
                self.model.search("")
                return nil
            }
            guard self.model.photo != nil, !(self.window?.firstResponder is NSTextView) else { return event }
            if self.model.isEditing, event.charactersIgnoringModifiers == "m", self.model.canCompare {
                if !event.isARepeat, !self.model.showingOriginal {
                    self.comparingByKey = true
                    self.model.compare(true)
                }
                return nil
            }
            switch event.keyCode {
            case 49 where !self.model.isEditing && (self.model.liveMotion != nil ||
                                                    (self.model.viewingVideo && self.model.video.phase != .failed)):
                guard !(self.window?.firstResponder is NSControl) else { return event }
                if !event.isARepeat { self.model.video.togglePlayback() }
            case 49 where !self.model.isEditing && self.model.playback.isAnimated:
                guard !self.model.animationControlFocused, !(self.window?.firstResponder is NSControl) else { return event }
                if !event.isARepeat { self.model.toggleImagePlayback() }
            case 48 where !self.model.isEditing:
                if self.tabMovesFocus { return event }
                if !event.isARepeat { self.model.toggleImmersive() }
            case 53:
                if event.isARepeat { return nil }
                if self.model.showingOriginal { self.model.compare(false) }
                else if self.model.isCropping { self.model.finishCrop(apply: false) }
                else if self.model.isEditing { self.model.cancelEditing() }
                else if self.model.liveMotion != nil, [.loading, .ready].contains(self.model.video.phase) {
                    self.model.video.togglePlayback()
                }
                else if self.model.isImmersive { self.model.toggleImmersive() }
                else if self.model.isShowingInfo { self.model.toggleInfo() }
                else { self.model.backToLibrary() }
            case 36, 76:
                guard self.model.isEditing else { return event }
                if event.isARepeat { return nil }
                if self.model.isCropping { self.model.finishCrop(apply: true) }
                else { self.model.commit() }
            case 123, 124:
                guard !self.model.isEditing, !self.controlOwnsArrows else { return event }
                self.model.step(event.keyCode == 123 ? -1 : 1)
            default: return event
            }
            return nil
        }
    }

    required init?(coder: NSCoder) { fatalError("Use init(model:)") }

    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    // Give focused controls the same key handling in both the event monitor
    // and menu validation. Tab is reserved for traversal with keyboard access.
    var tabMovesFocus: Bool {
        NSApp.isFullKeyboardAccessEnabled || NSWorkspace.shared.isVoiceOverEnabled ||
            window?.firstResponder is NSControl || controlOwnsArrows
    }

    var controlOwnsArrows: Bool {
        guard let focus = window?.firstResponder as? NSView else { return false }
        if focus is NSTextView || focus is NSSlider || focus is NSSegmentedControl { return true }
        if let slider = window?.toolbar?.items.first(where: { $0 is PhotoZoomItem })?.view,
           focus === slider || focus.isDescendant(of: slider) { return true }
        guard model.viewingVideo, let player = window?.contentView?.descendant(AVPlayerView.self) else { return false }
        return focus === player || focus.isDescendant(of: player)
    }

    func present() {
        model.endSlideshow()
        refresh()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    fileprivate var hasPendingWork: Bool {
        model.isExporting || model.fileOperations.isBusy || model.photoActions.preparing ||
            model.photoActions.openWith.isOpening || model.photoActions.isChangingFavorites ||
            model.albumActions.isUpdating
    }

    fileprivate var preventsMaintenance: Bool {
        hasPendingWork || model.isEditing || model.showingLibrarySheet || window?.attachedSheet != nil ||
            model.slideshow != nil || model.playback.isPlaying || model.video.phase == .loading ||
            (model.video.player?.rate ?? 0) != 0
    }

    fileprivate func showPendingWork() {
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        if let sheet = window?.attachedSheet {
            sheet.makeKeyAndOrderFront(nil)
        } else {
            // Do not start a second sheet while a file operation is preparing one.
            NSSound.beep()
            if let window {
                NSAccessibility.post(element: window, notification: .announcementRequested,
                                     userInfo: [.announcement: "Wait for the current operation to finish before closing.",
                                                .priority: NSAccessibilityPriorityLevel.high.rawValue])
            }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if model.batchTask != nil, let coordinator {
            coordinator.confirmStoppingExports(closing: self) { [weak self] stop in
                if stop { self?.window?.performClose(nil) }
            }
            return false
        }
        guard !hasPendingWork else { showPendingWork(); return false }
        return model.finishEditingBeforeLeaving()
    }

    func windowWillClose(_ notification: Notification) {
        libraryTransition.cancel()
        photoTransition.cancel()
        subscriptions.removeAll()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        model.backToLibrary()
        coordinator?.didClose(self)
    }

    func windowDidBecomeMain(_ notification: Notification) {
        coordinator?.didActivate(self)
    }

    private func stopComparing() {
        guard comparingByKey else { return }
        comparingByKey = false
        model.compare(false)
    }

    func windowDidResignKey(_ notification: Notification) {
        stopComparing()
        model.playback.setSuspended(true)
        model.video.setSuspended(true)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        coordinator?.didActivate(self)
        model.playback.setSuspended(false)
        model.video.setSuspended(false)
    }

    func windowWillStartLiveResize(_ notification: Notification) {
        libraryTransition.cancel()
        photoTransition.cancel()
    }

    func windowDidResize(_ notification: Notification) {
        if let window {
            photoTransition.cancelIfResized(in: window)
            timelineLayout.windowWidth = window.contentLayoutRect.width
        }
        if mode == "viewer" || mode == "video", let window, let toolbar = window.toolbar {
            ViewerToolbar.resize(toolbar.items, windowWidth: window.frame.width)
        }
    }

    // The normal copy: responder chain gives selected text and field editors first refusal.
    @objc func copy(_ sender: Any?) {
        model.photoActions.perform(.copyImage)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(NSText.copy(_:)) { return !model.showingLibrarySheet && model.photoActions.hasImage }
        return true
    }

    func toggleSidebar() {
        guard model.photo == nil, !model.library.folders.isEmpty else { return }
        libraryTransition.cancel()
        model.showLibrarySidebar = sidebar.isCollapsed
        // Resign sidebar focus before AppKit moves it to the toolbar toggle.
        if !model.showLibrarySidebar, let focused = window?.firstResponder as? NSView,
           focused.isDescendant(of: sidebar.viewController.view) {
            window?.makeFirstResponder(nil)
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || NSApp.currentEvent?.type == .keyDown {
            sidebar.isCollapsed = !model.showLibrarySidebar
        } else {
            sidebar.animator().isCollapsed = !model.showLibrarySidebar
        }
    }

    private func scheduleRefresh() {
        guard !pendingRefresh else { return }
        pendingRefresh = true
        DispatchQueue.main.async { [weak self] in
            self?.pendingRefresh = false
            self?.refresh()
        }
    }

    private func refresh() {
        guard let window, let toolbar = window.toolbar else { return }
        let current: String
        var counts: LibrarySubtitle?
        if let url = model.photo {
            current = model.isEditing ? "editor" : model.viewingVideo ? "video" : "viewer"
            window.title = url.lastPathComponent
            window.subtitle = model.isEditing ? "Editing" : (model.total > 1 ? "\((model.position + 1).formatted()) of \(model.total.formatted())" : "")
            window.representedURL = url
        } else {
            current = model.library.folders.isEmpty ? "welcome" : "library"
            window.title = current == "welcome" ? "Focal" : model.libraryTitle
            if current == "library" { counts = model.libraryCounts }
            window.subtitle = counts?.text ?? ""
            window.representedURL = nil
        }
        if immersive != model.isImmersive {
            immersive = model.isImmersive
            window.makeFirstResponder(nil)
            toolbar.isVisible = !immersive
            window.titlebarSeparatorStyle = immersive ? .none : .automatic
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                window.standardWindowButton(button)?.isHidden = immersive
            }
        }
        // A fitted photo shares the window background. Bring back the native
        // toolbar material only when the photo pans underneath the title.
        var transparent = immersive
        if #available(macOS 26, *), current == "viewer" && !model.photoUnderToolbar {
            transparent = true
        }
        if window.titlebarAppearsTransparent != transparent {
            window.titlebarAppearsTransparent = transparent
        }
        if mode != current {
            mode = current
            split.splitViewItems.last?.viewController.view.setAccessibilityLabel(current.capitalized)
            window.titleVisibility = current == "welcome" || current == "viewer" || current == "video" ? .hidden : .visible
            sidebar.isCollapsed = current != "library" || !model.showLibrarySidebar
            let ids: [String]
            switch current {
            case "library":
                // Keep the toggle against the sidebar divider as it moves.
                ids = ["space", "sidebar", "separator", "space", "libraryView", "space", "thumbnailSize", "gap", "sort", "filter", "search"]
            case "viewer":
                ids = ["back", "zoom", "space", "photoTitle", "space", "previous", "next", "favorite", "edit", "share", "info"]
            case "video":
                ids = ["back", "space", "photoTitle", "space", "previous", "next", "favorite", "share", "info"]
            case "editor": ids = ["undo","redo","space","editMode","space","cancel","done"]
            default: ids = []
            }
            while !toolbar.items.isEmpty { toolbar.removeItem(at: 0) }
            for (i, id) in ids.enumerated() {
                let identifier: NSToolbarItem.Identifier
                switch id {
                case "space": identifier = .flexibleSpace
                case "gap": identifier = .space
                case "separator": identifier = .sidebarTrackingSeparator
                default: identifier = NSToolbarItem.Identifier(id)
                }
                toolbar.insertItem(withItemIdentifier: identifier, at: i)
            }
            if current == "viewer" || current == "video" { ViewerToolbar.resize(toolbar.items, windowWidth: window.frame.width) }
            if current != "library" { window.makeFirstResponder(nil) }
        }
        if let counts {
            // macOS 27 uses the visible window title to keep the scroll edge behind
            // the toolbar. Replacing it with a custom item loses that protection.
            if #unavailable(macOS 27) {
                updateLibraryTitle(window, toolbar, counts: counts)
            }
            libraryControls.refresh()
        }
        for item in toolbar.items {
            item.isEnabled = enabled(item.itemIdentifier.rawValue)
            if let title = item as? PhotoTitleItem {
                title.update(filename: window.title, count: window.subtitle)
            }
            if item.itemIdentifier.rawValue == "edit" {
                let label = model.playback.isAnimated ? "Edit Current Frame…" : "Edit"
                item.toolTip = label
                item.view?.setAccessibilityLabel(label)
            }
            if item.itemIdentifier.rawValue == "favorite", let url = model.photo {
                let status = model.photoActions.favoriteStatus(for: url)
                let label = status == true ? "Remove from Favorites" : "Add to Favorites"
                item.isEnabled = model.viewerReadyForActions && status != nil && model.photoActions.canModifyFiles
                item.toolTip = status == nil ? "Add this photo’s folder to the library to use Favorites" : label + " (F)"
                if item.label != label {
                    item.label = label
                }
                if let overflow = item.menuFormRepresentation {
                    overflow.isEnabled = item.isEnabled
                    if overflow.title != label {
                        overflow.title = label
                        overflow.image = NSImage(systemSymbolName: status == true ? "heart.slash" : "heart",
                                                 accessibilityDescription: nil)
                    }
                }
                item.view?.setAccessibilityLabel(label)
                (item.view as? FavoriteButton)?.update(url: url, marked: status == true)
            }
            if item.itemIdentifier.rawValue == "info" {
                let title = model.isShowingInfo ? "Hide Info" : "Show Info"
                if item.label != title {
                    item.label = title
                    item.toolTip = title
                    item.image = NSImage(systemSymbolName: model.isShowingInfo ? "info.circle.fill" : "info.circle",
                                         accessibilityDescription: title)
                }
            }
            if let button = item.view as? NSButton { button.isEnabled = item.isEnabled }
            if let tabs = item.view as? NSSegmentedControl {
                tabs.selectedSegment = item.itemIdentifier.rawValue == "editMode"
                    ? (model.isCropping ? 1 : 0) : model.libraryView.rawValue
            }
        }
    }

    private func updateLibraryTitle(_ window: NSWindow, _ toolbar: NSToolbar, counts: LibrarySubtitle) {
        let index = toolbar.items.firstIndex { $0.itemIdentifier == LibraryTitleItem.id }
        let sidebarWidth = sidebar.isCollapsed ? 0 : sidebar.viewController.view.frame.width
        guard let width = LibraryTitleItem.availableWidth(window: window.frame.width, sidebar: sidebarWidth) else {
            if let index {
                toolbar.removeItem(at: index)
                window.titleVisibility = .visible
            }
            return
        }
        // Keep the rest of the toolbar in place so Search and the grid retain focus.
        if index == nil, let separator = toolbar.items.firstIndex(where: { $0.itemIdentifier == .sidebarTrackingSeparator }) {
            window.titleVisibility = .hidden
            toolbar.insertItem(withItemIdentifier: LibraryTitleItem.id, at: separator + 1)
        }
        let title = toolbar.items.first { $0.itemIdentifier == LibraryTitleItem.id } as? LibraryTitleItem
        title?.update(title: window.title, counts: counts, width: width)
    }

    private func enabled(_ id: String) -> Bool {
        switch id {
        case "sort": return model.libraryView == .allPhotos
        case "previous": return model.canPrevious
        case "next": return model.canNext
        case "edit": return model.photoActions.canEdit
        case "undo": return model.canUndo
        case "redo": return model.canRedo
        case "share": return model.photoActions.activeURL != nil
        case "info": return model.viewerReadyForActions || model.infoVisible
        default: return true
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        ["sidebar","libraryTitle","libraryView","thumbnailSize","sort","filter","search","editMode","back","zoom","photoTitle","previous","next","favorite","edit","share","info","cancel","done","undo","redo"]
            .map { NSToolbarItem.Identifier($0) } + [.flexibleSpace, .space, .sidebarTrackingSeparator]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == ViewerToolbar.shareID, !model.viewingVideo {
            return ViewerToolbar.shareItem(actions: model.photoActions)
        }
        if id == LibraryTitleItem.id { return LibraryTitleItem() }
        if id.rawValue == "sort" { return libraryControls.sortItem(id) }
        if id.rawValue == "filter" { return libraryControls.filterItem(id) }
        if id.rawValue == "search" { return libraryControls.searchItem(id) }
        if id.rawValue == "thumbnailSize" {
            return ThumbnailSizeItem(model: model, window: window)
        }
        if id.rawValue == "zoom" {
            return PhotoZoomItem(model: model, window: window)
        }
        if id.rawValue == "photoTitle" {
            return PhotoTitleItem(itemIdentifier: id)
        }
        if id.rawValue == "libraryView" || id.rawValue == "editMode" {
            let editing = id.rawValue == "editMode"
            let tabs = NSSegmentedControl(labels: editing ? ["Adjust", "Crop"] : LibraryView.allCases.map(\.title),
                                          trackingMode: .selectOne, target: self,
                                          action: editing ? #selector(switchEditor(_:)) : #selector(switchLibraryView(_:)))
            tabs.selectedSegment = editing ? (model.isCropping ? 1 : 0) : model.libraryView.rawValue
            tabs.setAccessibilityLabel(editing ? "Editing tool" : "Library view")
            tabs.setContentCompressionResistancePriority(.required, for: .horizontal)
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = editing ? "Editing Tool" : "Library View"
            item.visibilityPriority = .high
            item.autovalidates = false
            item.view = tabs
            return item
        }
        let spec: (String, String)
        switch id.rawValue {
        case "sidebar": spec = ("Toggle Sidebar","sidebar.left")
        case "back": spec = ("Back to Library","chevron.backward")
        case "previous": spec = ("Previous Photo","chevron.left")
        case "next": spec = ("Next Photo","chevron.right")
        case "favorite": spec = ("Add to Favorites","heart")
        case "info": spec = ("Show Info","info.circle")
        case "share": spec = ("Share…","square.and.arrow.up")
        case "edit": spec = ("Edit","slider.horizontal.3")
        case "cancel": spec = ("Cancel","xmark")
        case "done": spec = ("Done","checkmark")
        case "undo": spec = ("Undo","arrow.uturn.backward")
        case "redo": spec = ("Redo","arrow.uturn.forward")
        default: return nil
        }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = spec.0
        item.paletteLabel = spec.0
        item.toolTip = spec.0
        item.autovalidates = false
        item.target = self
        item.action = #selector(useToolbar(_:))
        item.isBordered = true
        item.isNavigational = id.rawValue == "back"
        if item.isNavigational || id.rawValue == "sidebar" || id.rawValue == "info" { item.visibilityPriority = .high }
        if id.rawValue == "favorite" {
            item.view = FavoriteButton(target: self, action: #selector(useToolbar(_:)))
            // AppKit would otherwise archive the custom button for the overflow menu.
            let menu = NSMenu()
            model.photoActions.addFavorite(to: menu)
            item.menuFormRepresentation = menu.items.first?.copy() as? NSMenuItem
            return item
        }
        item.image = NSImage(systemSymbolName: spec.1, accessibilityDescription: spec.0)
        if id == ViewerToolbar.shareID, let image = item.image {
            // A concrete button gives the sharing picker the same anchor as for photos.
            let button = NSButton(image: image, target: self, action: #selector(useToolbar(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(id.rawValue)
            button.bezelStyle = .texturedRounded
            button.setAccessibilityLabel(spec.0)
            item.view = button
        }
        if ["edit", "cancel", "done"].contains(id.rawValue) {
            let button = NSButton(title: spec.0, target: self, action: #selector(useToolbar(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(id.rawValue)
            button.bezelStyle = .texturedRounded
            if id.rawValue == "done" { button.bezelColor = .controlAccentColor }
            if id.rawValue == "edit" { button.image = item.image; button.imagePosition = .imageLeading }
            item.view = button
        }
        return item
    }

    @objc private func switchEditor(_ sender: NSSegmentedControl) {
        window?.makeFirstResponder(nil)
        if sender.selectedSegment == 1 { model.beginCrop() }
        else { model.finishCrop(apply: true) }
    }

    @objc private func switchLibraryView(_ sender: NSSegmentedControl) {
        guard let view = LibraryView(rawValue: sender.selectedSegment) else { return }
        model.changeLibraryView(view)
    }

    @objc private func useToolbar(_ sender: AnyObject) {
        let id = (sender as? NSToolbarItem)?.itemIdentifier.rawValue ?? (sender as? NSButton)?.identifier?.rawValue
        if model.isEditing { window?.makeFirstResponder(nil) }
        switch id {
        case "sidebar": toggleSidebar()
        case "back": model.backToLibrary()
        case "previous": model.step(-1)
        case "next": model.step(1)
        case "favorite": model.photoActions.perform(.favorite)
        case "info": model.toggleInfo()
        case "share": model.photoActions.perform(.share)
        case "edit": if model.photoActions.canEdit { model.beginEditing() }
        case "undo": model.undo()
        case "redo": model.redo()
        case "cancel": model.cancelEditing()
        case "done": model.commit()
        default: break
        }
    }
}
