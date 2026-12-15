import AppKit
import SwiftUI

enum SlideshowSource {
    case library(LibraryQuery, count: Int, start: URL?)
    case files([URL], start: URL?)

    @MainActor func resolve(in library: PhotoLibrary) async throws -> [URL] {
        let urls: [URL]
        let start: URL?
        switch self {
        case let .files(items, first):
            urls = items
            start = first
        case let .library(query, count, first):
            urls = try await library.selectedURLs(in: query, at: IndexSet(integersIn: 0..<count))
            start = first
        }
        try Task.checkCancellation()
        // Starting near the end should still play the entire collection once.
        guard let start, let index = urls.firstIndex(of: start), index > 0 else { return urls }
        return Array(urls[index...] + urls[..<index])
    }
}

@MainActor
final class Slideshow: NSObject, ObservableObject, NSWindowDelegate {
    static let intervals = [2, 3, 5, 10, 15, 30]
    private unowned let model: Workspace
    private var window: SlideshowWindow?
    private var loading: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var prefetch: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var originalOrder: [URL] = []
    private var pixels = 1024
    private var ready = false

    @Published private(set) var order: [URL] = []
    @Published private(set) var index = 0
    @Published private(set) var image: CGImage?
    @Published private(set) var errorMessage: String?
    @Published private(set) var paused = false
    @Published private(set) var finished = false
    @Published private(set) var shuffled = false
    @Published private(set) var repeating = false
    @Published private(set) var seconds: Int
    @Published private(set) var controlsVisible = true
    var controlsHovered = false { didSet { showControls() } }
    var menuTrackingDepth = 0 { didSet { showControls() } }
    private var hideControls: Task<Void, Never>?

    var current: URL? { order.indices.contains(index) ? order[index] : nil }
    var canGoBack: Bool { index > 0 || (repeating && order.count > 1) }
    var canGoForward: Bool { index + 1 < order.count || (repeating && order.count > 1) }

    init(model: Workspace) {
        self.model = model
        let saved = model.preferences.integer(forKey: "slideshowSeconds")
        seconds = Self.intervals.contains(saved) ? saved : 5
    }

    func present(_ source: SlideshowSource, on screen: NSScreen) {
        let window = SlideshowWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.title = "Slideshow"
        window.isReleasedWhenClosed = false
        window.backgroundColor = .black
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.hidesOnDeactivate = true
        window.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        window.acceptsMouseMovedEvents = true
        window.player = self
        window.delegate = self
        window.contentView = NSHostingView(rootView: SlideshowScreen(player: self))
        window.setFrame(screen.frame, display: false)
        self.window = window
        pixels = ImagePipeline.fitPixelBudget(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor)
        window.makeKeyAndOrderFront(nil)
        // Space controls playback until the user explicitly focuses a button.
        window.makeFirstResponder(nil)
        showControls()
        loading = Task { [weak self, library = model.library] in
            do {
                let urls = try await source.resolve(in: library)
                guard !Task.isCancelled else { return }
                self?.begin(urls)
            } catch {
                guard !Task.isCancelled else { return }
                self?.errorMessage = error.localizedDescription
                self?.pause()
            }
        }
    }

    func begin(_ urls: [URL]) {
        guard !urls.isEmpty else {
            errorMessage = "No photos are available in this view."
            pause()
            return
        }
        originalOrder = urls
        order = urls
        index = 0
        display()
    }

    func windowWillClose(_ notification: Notification) { model.endSlideshow() }
    func windowDidResignKey(_ notification: Notification) { pause() }
    func close() { model.endSlideshow() }

    func stop() {
        loading?.cancel()
        prefetch?.cancel()
        timer?.cancel()
        hideControls?.cancel()
        preventSleep(false)
        window?.delegate = nil
        window?.contentView = nil
        window?.close()
        window = nil
        image = nil
        NSCursor.setHiddenUntilMouseMoves(false)
    }

    func showControls() {
        hideControls?.cancel()
        if !controlsVisible { controlsVisible = true }
        guard !paused, !controlsHovered, menuTrackingDepth == 0,
              !NSWorkspace.shared.isVoiceOverEnabled, !NSApp.isFullKeyboardAccessEnabled else { return }
        hideControls = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, let self else { return }
            controlsVisible = false
            if window?.isKeyWindow == true { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }

    func setInterval(_ duration: Int) {
        guard Self.intervals.contains(duration) else { return }
        seconds = duration
        model.preferences.set(duration, forKey: "slideshowSeconds")
        schedule()
    }

    func toggleShuffle() {
        guard let current, order.count > 1 else { return }
        shuffled.toggle()
        if shuffled {
            order = [current] + originalOrder.filter { $0 != current }.shuffled()
            index = 0
        } else {
            order = originalOrder
            index = order.firstIndex(of: current) ?? 0
        }
        finished = false
        schedule()
        prefetchNext()
    }

    func toggleRepeat() {
        repeating.toggle()
        if repeating { finished = false }
        prefetchNext()
    }

    func togglePlayback() {
        guard !order.isEmpty else { return }
        if !paused { pause(); return }
        paused = false
        showControls()
        if finished {
            index = 0
            display()
        } else {
            schedule()
        }
    }

    private func pause() {
        paused = true
        timer?.cancel()
        preventSleep(false)
        showControls()
    }

    func step(_ delta: Int) {
        guard order.count > 1, (delta == 1 && canGoForward) || (delta == -1 && canGoBack) else { return }
        index = (index + delta + order.count) % order.count
        display()
    }

    func advance() {
        guard !paused else { return }
        if canGoForward { step(1) }
        else {
            finished = true
            pause()
        }
    }

    private func display() {
        guard let url = current else { return }
        ready = false
        finished = false
        errorMessage = nil
        timer?.cancel()
        loading?.cancel()
        prefetch?.cancel()
        let access = model.accessForAction(at: url)
        let edit = model.library.savedEdit(for: url)
        loading = Task { [weak self, pixels] in
            defer { withExtendedLifetime(access) {} }
            do {
                let frame = try await ImagePipeline.shared.preview(url: url, edit: edit, pixels: pixels)
                guard !Task.isCancelled, let self else { return }
                image = frame
                if window?.isVisible == true { model.recents.note(url) }
            } catch {
                guard !Task.isCancelled, let self else { return }
                image = nil
                errorMessage = "Couldn’t open “\(url.lastPathComponent)”."
            }
            self?.ready = true
            self?.schedule()
            self?.prefetchNext()
        }
    }

    // Start a slide's display time only once its preview has finished loading.
    private func schedule() {
        timer?.cancel()
        guard ready, !paused else { return }
        preventSleep(window != nil)
        let duration = errorMessage == nil ? seconds : min(seconds, 2)
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            if !Task.isCancelled { self?.advance() }
        }
    }

    private func preventSleep(_ active: Bool) {
        if !active, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        } else if active, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Playing a slideshow")
        }
    }

    private func prefetchNext() {
        prefetch?.cancel()
        guard canGoForward else { return }
        let url = order[(index + 1) % order.count]
        let access = model.accessForAction(at: url)
        let edit = model.library.savedEdit(for: url)
        prefetch = Task(priority: .utility) { [pixels] in
            defer { withExtendedLifetime(access) {} }
            await ImagePipeline.shared.prefetch(url: url, edit: edit, pixels: pixels)
        }
    }
}

private final class SlideshowWindow: NSWindow {
    weak var player: Slideshow?
    override var canBecomeKey: Bool { true }
    override func performClose(_ sender: Any?) { player?.close() }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .mouseMoved { player?.showControls() }
        super.sendEvent(event)
    }

    // Let a focused button or menu handle the key before playback shortcuts.
    override func keyDown(with event: NSEvent) {
        guard let player, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 53: player.close(); return
        case 49: if !event.isARepeat { player.togglePlayback() }
        case 123: player.step(-1)
        case 124: player.step(1)
        default: super.keyDown(with: event); return
        }
        player.showControls()
    }
}

private struct SlideshowScreen: View {
    @ObservedObject var player: Slideshow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.black
            if let image = player.image {
                Image(image, scale: 1, label: Text(player.current?.lastPathComponent ?? "Photo"))
                    .resizable().scaledToFit()
            } else if let error = player.errorMessage {
                ContentUnavailableView(error, systemImage: "photo.badge.exclamationmark")
            } else {
                ProgressView().accessibilityLabel("Preparing slideshow")
            }
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { player.togglePlayback() }
        .overlay(alignment: .bottom) {
            // Keep the icon alive so Space can morph it as the controls reappear.
            SlideshowControls(player: player)
                .padding(.bottom, 32)
                .opacity(player.controlsVisible ? 1 : 0)
                .allowsHitTesting(player.controlsVisible)
                .accessibilityHidden(!player.controlsVisible)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: player.controlsVisible)
        .environment(\.colorScheme, .dark)
    }
}

struct SlideshowControls: View {
    @ObservedObject var player: Slideshow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        panel
            .fixedSize()
            .onHover { player.controlsHovered = $0 }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
                player.menuTrackingDepth += 1
            }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
                player.menuTrackingDepth = max(0, player.menuTrackingDepth - 1)
            }
    }

    @ViewBuilder private var panel: some View {
        if #available(macOS 26, *) {
            controls.glassEffect(.regular, in: .capsule)
        } else {
            controls.background(.regularMaterial, in: Capsule())
        }
    }

    private var controls: some View {
        HStack(spacing: 6) {
            side {
                HStack(spacing: 8) {
                    button("End Slideshow", "xmark", action: player.close)
                    if !player.order.isEmpty {
                        Text("\((player.index + 1).formatted()) of \(player.order.count.formatted())")
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Divider().frame(height: 20)
            mode("Shuffle", "shuffle", active: player.shuffled, action: player.toggleShuffle)
            button("Previous Photo", "backward.fill") { player.step(-1) }
                .disabled(!player.canGoBack)
            playbackButton
            button("Next Photo", "forward.fill") { player.step(1) }
                .disabled(!player.canGoForward)
            mode("Repeat", "repeat", active: player.repeating, action: player.toggleRepeat)
            Divider().frame(height: 20)
            side { interval }
        }
        .buttonStyle(SlideshowButtonStyle())
        .font(.title3)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private var playbackButton: some View {
        let title = player.finished ? "Replay" : player.paused ? "Play" : "Pause"
        return Button(action: player.togglePlayback) {
            if player.finished {
                Image(systemName: "arrow.counterclockwise")
            } else {
                PlayPauseGlyph(progress: player.paused ? 0 : 1)
                    .fill(.white)
                    .frame(width: 18, height: 18)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: player.paused)
            }
        }
        .font(.title.weight(.medium))
        .disabled(player.order.isEmpty)
        .accessibilityLabel(title)
        .help(title)
    }

    // Reserve equal space for the longest counter and the timing menu so
    // Play stays centered when either value gains a digit.
    private func side<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let total = player.order.count.formatted()
        return ZStack {
            Text("\(total) of \(total)")
                .font(.body.monospacedDigit())
                .padding(.leading, 40)
                .hidden()
            content()
        }
        .frame(minWidth: 84)
    }

    private var interval: some View {
        Menu {
            Picker("Time per photo", selection: Binding(get: { player.seconds }, set: player.setInterval)) {
                ForEach(Slideshow.intervals, id: \.self) { seconds in
                    Text("\(seconds) seconds").tag(seconds)
                }
            }.pickerStyle(.inline)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "timer")
                Text("\(player.seconds)s").monospacedDigit()
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }
            .accessibilityElement(children: .combine)
        }
        .font(.body)
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(SlideshowButtonStyle(isMenu: true))
        .fixedSize()
        .help("Time per photo")
        .accessibilityLabel("Time per photo")
        .accessibilityValue("\(player.seconds) seconds")
    }

    private func button(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
        }
        .accessibilityLabel(title)
        .help(title)
    }

    private func mode(_ title: String, _ symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { active }, set: { if $0 != active { action() } })) {
            Image(systemName: symbol)
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .symbolEffect(.bounce, options: .speed(1.5), value: !reduceMotion && active)
        }
        .toggleStyle(.button)
        .accessibilityLabel(title)
        .help(title)
    }
}

private struct SlideshowButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var isMenu = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .symbolEffect(.scale.down, isActive: !isMenu && configuration.isPressed && !reduceMotion)
            .frame(width: isMenu ? 76 : 32, height: 32)
            .contentShape(Capsule())
            .contentShape(.focusEffect, Capsule())
            .background {
                if configuration.isPressed {
                    if #available(macOS 26, *) {
                        Color.clear.glassEffect(.regular.tint(.white.opacity(0.15)).interactive(), in: .capsule)
                    } else {
                        Capsule().fill(.primary.opacity(0.18))
                    }
                }
            }
            .opacity(isEnabled ? 1 : 0.4)
            .animation(reduceMotion || configuration.isPressed ? nil : .easeOut(duration: 0.18),
                       value: configuration.isPressed)
    }
}

// SF Symbols replaces play.fill and pause.fill by scaling them. Two joined
// halves of the triangle can instead open directly into the pause bars.
struct PlayPauseGlyph: Shape {
    var progress: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let t = min(1, max(0, progress))
        let radius = rect.height / 15
        let rect = rect.insetBy(dx: radius, dy: radius)
        let half = rect.height / 2
        let gap = rect.width * 0.18 * t
        let center = rect.midX + (1 - t) * rect.width * 0.07
        let inner = half * (1 + t) / 2
        var path = Path()
        func bar(_ left: CGFloat, _ right: CGFloat, _ leftHeight: CGFloat, _ rightHeight: CGFloat) {
            path.move(to: CGPoint(x: left, y: rect.midY - leftHeight))
            path.addLine(to: CGPoint(x: right, y: rect.midY - rightHeight))
            path.addLine(to: CGPoint(x: right, y: rect.midY + rightHeight))
            path.addLine(to: CGPoint(x: left, y: rect.midY + leftHeight))
            path.closeSubpath()
        }
        bar(center - rect.width / 2, center - gap, half, inner)
        bar(center + gap, center + rect.width / 2, inner, half * t)
        let corners = path.strokedPath(StrokeStyle(lineWidth: radius * 2, lineJoin: .round))
        return path.union(corners)
    }
}
