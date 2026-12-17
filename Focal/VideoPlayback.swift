import AVKit
import Combine
import SwiftUI

/// One transport per window. Opening a movie never starts its audio.
@MainActor
final class VideoPlaybackController: ObservableObject {
    enum Phase { case idle, loading, ready, failed }
    @Published private(set) var phase: Phase = .idle
    private(set) var player: AVPlayer?
    private(set) var url: URL?
    private var visit: UUID?
    private var access: [any Sendable] = []
    private var task: Task<Void, Never>?
    private var observers: Set<AnyCancellable> = []
    private var suspended = false
    private var playWhenReady = false

    deinit { task?.cancel() }

    func load(url: URL, visit: UUID = UUID(), access: [any Sendable] = []) {
        stop()
        self.visit = visit
        self.url = url
        self.access = access
        prepare(url)
    }

    // Disappearance of an outgoing view can follow appearance of its
    // replacement, even when reopening the same URL.
    func stop(ifCurrent visit: UUID? = nil) {
        guard visit == nil || self.visit == visit else { return }
        reset()
        self.visit = nil
        url = nil
        access = []
    }

    func togglePlayback() {
        guard url != nil else { return }
        if phase == .loading || suspended {
            playWhenReady.toggle()
        } else if let player, let item = player.currentItem {
            if player.timeControlStatus == .paused {
                if item.currentTime() >= item.duration { player.seek(to: .zero) }
                player.play()
            } else {
                player.pause()
            }
        }
    }

    func setSuspended(_ suspended: Bool) {
        guard suspended != self.suspended else { return }
        self.suspended = suspended
        guard phase == .ready, let player else { return }
        if suspended {
            playWhenReady = player.timeControlStatus != .paused
            player.pause()
        } else if playWhenReady {
            playWhenReady = false
            player.play()
        }
    }

    private func reset(to phase: Phase = .idle) {
        task?.cancel()
        task = nil
        observers.removeAll()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        playWhenReady = false
        if self.phase != phase { self.phase = phase }
    }

    private func prepare(_ url: URL) {
        phase = .loading
        task = Task { [weak self, access] in
            defer { withExtendedLifetime(access) {} }
            guard url.isFileURL else { self?.reset(to: .failed); return }
            let asset = AVURLAsset(url: url)
            let videos = try? await asset.loadTracks(withMediaType: .video)
            guard !Task.isCancelled, let self else { return }
            guard videos?.isEmpty == false else { reset(to: .failed); return }
            let item = AVPlayerItem(asset: asset)
            player = AVPlayer(playerItem: item)
            observe(item)
        }
    }

    private func observe(_ item: AVPlayerItem) {
        item.publisher(for: \.status, options: [.initial, .new])
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] status in
                guard let self, let item, let player, player.currentItem === item else { return }
                if status == .failed {
                    reset(to: .failed)
                } else if status == .readyToPlay, phase == .loading {
                    phase = .ready
                    if playWhenReady && !suspended {
                        playWhenReady = false
                        player.play()
                    }
                }
            }.store(in: &observers)
        let center = NotificationCenter.default
        center.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak item] _ in
                guard let self, let item, player?.currentItem === item else { return }
                reset(to: .failed)
            }.store(in: &observers)
    }
}

struct VideoCanvas: View {
    @ObservedObject var player: VideoPlaybackController
    let url: URL
    let access: [any Sendable]
    let onReady: () -> Void
    let photoMenu: ((URL) -> NSMenu?)?
    @State private var visit = UUID()

    var body: some View {
        ZStack {
            Color.black
            if player.url == url, player.phase == .ready, let movie = player.player {
                MovieSurface(player: movie, menu: { photoMenu?(url) })
                    .onAppear(perform: onReady)
            } else if player.url == url, player.phase == .failed {
                ContentUnavailableView {
                    Label("Can’t Play Video", systemImage: "video.slash")
                } description: {
                    Text("Check that the file is available and its format is supported by macOS.")
                } actions: {
                    Button("Try Again", action: load)
                }
                .environment(\.colorScheme, .dark)
            } else {
                ProgressView().controlSize(.small).tint(.white).accessibilityLabel("Loading video")
            }
        }
        .onChange(of: url, initial: true, load)
        .onDisappear { player.stop(ifCurrent: visit) }
    }

    private func load() {
        player.load(url: url, visit: visit, access: access)
    }
}

private struct MovieSurface: NSViewRepresentable {
    let player: AVPlayer
    let menu: (() -> NSMenu?)?

    final class Surface: AVPlayerView {
        var photoMenu: (() -> NSMenu?)?
        override func menu(for event: NSEvent) -> NSMenu? { photoMenu?() }
    }

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.controlsStyle = .floating
        view.updatesNowPlayingInfoCenter = true
        view.allowsVideoFrameAnalysis = false
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.photoMenu = menu
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        view.photoMenu = nil
        view.player = nil
    }
}
