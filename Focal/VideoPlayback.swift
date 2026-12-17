import AVKit
import Combine
import SwiftUI

/// One transport per window. A Live Photo holds its still on screen until
/// requested, so stepping through a folder never starts a movie or its audio.
@MainActor
final class VideoPlaybackController: ObservableObject {
    enum Phase { case idle, loading, ready, failed }
    @Published private(set) var phase: Phase = .idle
    private(set) var player: AVPlayer?
    private(set) var url: URL?
    private var visit: UUID?
    private var livePhoto = false
    private var validateSource: (@Sendable () async -> Bool)?
    private var access: [any Sendable] = []
    private var task: Task<Void, Never>?
    private var observers: Set<AnyCancellable> = []
    private var suspended = false
    private var playWhenReady = false

    deinit { task?.cancel() }

    func load(url: URL, visit: UUID = UUID(), livePhoto: Bool = false, access: [any Sendable] = [],
              validateSource: (@Sendable () async -> Bool)? = nil) {
        stop()
        self.visit = visit
        self.url = url
        self.access = access
        self.livePhoto = livePhoto
        self.validateSource = validateSource
        if !livePhoto { prepare(url) }
    }

    // Disappearance of an outgoing view can follow appearance of its
    // replacement, even when reopening the same URL.
    func stop(ifCurrent visit: UUID? = nil) {
        guard visit == nil || self.visit == visit else { return }
        reset()
        self.visit = nil
        url = nil
        validateSource = nil
        access = []
    }

    func togglePlayback() {
        guard let url else { return }
        if livePhoto {
            if phase == .loading || phase == .ready {
                reset()
            } else {
                playWhenReady = true
                prepare(url)
            }
        } else if phase == .loading || suspended {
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
        task = Task { [weak self, access, validateSource] in
            defer { withExtendedLifetime(access) {} }
            guard !Task.isCancelled else { return }
            guard let version = ImageSourceVersion(url) else { self?.reset(to: .failed); return }
            // Check the visit's movie or Live Photo pair before starting audio.
            if let validateSource {
                let matches = await validateSource()
                guard !Task.isCancelled else { return }
                guard matches else { self?.reset(to: .failed); return }
            }
            let asset = AVURLAsset(url: url)
            let videos = try? await asset.loadTracks(withMediaType: .video)
            guard !Task.isCancelled, let self else { return }
            guard videos?.isEmpty == false, version == ImageSourceVersion(url) else { reset(to: .failed); return }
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
        if livePhoto {
            center.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak item] _ in
                    guard let self, let item, player?.currentItem === item else { return }
                    reset()
                }.store(in: &observers)
        }
    }
}

struct VideoCanvas: View {
    @ObservedObject var player: VideoPlaybackController
    let url: URL
    let source: ImageSourceVersion?
    let onRetry: () -> Void
    let access: [any Sendable]
    let onReady: () -> Void
    let photoMenu: ((URL) -> NSMenu?)?
    var poster: CGImage?
    @State private var visit = UUID()

    var body: some View {
        ZStack {
            Color.black
            if player.url == url, player.phase == .ready, let movie = player.player {
                MovieSurface(player: movie, livePhoto: false, menu: { photoMenu?(url) })
                    .onAppear(perform: onReady)
            } else if player.url == url, player.phase == .failed {
                ContentUnavailableView {
                    Label("Can’t Play Video", systemImage: "video.slash")
                } description: {
                    Text("Check that the file is available and its format is supported by macOS.")
                } actions: {
                    Button("Try Again", action: onRetry)
                }
                .environment(\.colorScheme, .dark)
            } else {
                MediaLoadingView(poster: poster, background: .black, label: "Loading video")
            }
        }
        .onChange(of: url, initial: true, load)
        .onDisappear { player.stop(ifCurrent: visit) }
    }

    private func load() {
        player.load(url: url, visit: visit, access: access) { [url, source] in
            source != nil && ImageSourceVersion(url) == source
        }
    }
}

struct LivePhotoOverlay: View {
    @ObservedObject var player: VideoPlaybackController
    let url: URL
    var immersive = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    private var active: Bool { player.phase == .loading || player.phase == .ready }
    private var title: String { active ? "Stop Live Photo" : "Play Live Photo" }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if player.url == url, player.phase == .ready, let movie = player.player {
                MovieSurface(player: movie, livePhoto: true, menu: nil)
                    .background(.black)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if !immersive || voiceOver || player.phase == .failed {
                liveButton
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var liveButton: some View {
        Button(action: player.togglePlayback) {
            HStack(spacing: 5) {
                Image(systemName: "livephoto")
                Text("Live")
                if player.phase == .loading {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: active ? "stop.fill" : "play.fill").imageScale(.small)
                }
                if player.phase == .failed { Text("Motion unavailable. Retry") }
            }
            .font(.callout.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.phase == .failed ? "Motion unavailable. Retry Live Photo" : title)
        .help(title + " (Space)")
        .padding(14)
    }
}

private struct MovieSurface: NSViewRepresentable {
    let player: AVPlayer
    let livePhoto: Bool
    let menu: (() -> NSMenu?)?

    final class Surface: AVPlayerView {
        var photoMenu: (() -> NSMenu?)?
        override func menu(for event: NSEvent) -> NSMenu? { photoMenu?() }
    }

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.controlsStyle = livePhoto ? .none : .floating
        view.updatesNowPlayingInfoCenter = !livePhoto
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
