import AppKit
import SwiftUI

/// Keep the controls inside the canvas, independent of the filmstrip and
/// toolbar. Observing the player here also keeps pointer activity local.
struct AnimationControls: ViewModifier {
    @ObservedObject var player: ImagePlaybackController
    let url: URL
    let hasEditedStill: Bool
    let playingOriginal: Bool
    let toggle: () -> Void
    let showStill: () -> Void
    var immersive = false
    var onFocusChange: (Bool) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @FocusState private var focused: Control?
    @State private var hovering = false
    @State private var visible = true
    @State private var hideTask: Task<Void, Never>?

    private enum Control { case playback, original, still }
    private var active: Bool { player.url == url && player.isPrepared && player.frame != nil }
    private var canHide: Bool {
        active && player.isPlaying && !hovering && focused == nil && !voiceOver
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if active && (!immersive || voiceOver) {
                    panel
                        .fixedSize()
                        .onHover { hovering = $0 }
                        .opacity(visible ? 1 : 0)
                        .allowsHitTesting(visible)
                        .animation(FocalMotion.control.animation(reduced: reduceMotion), value: visible)
                        .padding(.bottom, 16)
                }
            }
            .onContinuousHover { phase in
                if active && !immersive, case .active = phase { reveal() }
            }
            .onChange(of: canHide, initial: true) { reveal() }
            .onChange(of: immersive) { reveal() }
            .onChange(of: focused != nil) { _, value in onFocusChange(value) }
            .onChange(of: url) {
                hovering = false
                focused = nil
                reveal()
            }
            .onDisappear {
                hideTask?.cancel()
                onFocusChange(false)
            }
    }

    private func reveal() {
        hideTask?.cancel()
        if !visible { visible = true }
        guard canHide else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { visible = false }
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
            if hasEditedStill && !playingOriginal {
                Button(action: toggle) { Label("Play Original", systemImage: "play.fill") }
                    .focused($focused, equals: .original)
                    .padding(.horizontal, 10)
            } else {
                playbackButton
                if hasEditedStill {
                    Divider().frame(height: 16)
                    Button("Show Edited Still", action: showStill)
                        .focused($focused, equals: .still)
                        .padding(.trailing, 10)
                }
            }
        }
        .buttonStyle(.plain)
        .font(.body.weight(.medium))
        .frame(minHeight: 32)
        .padding(4)
    }

    private var playbackButton: some View {
        let title = player.finished ? "Replay Animation" : player.isPlaying ? "Pause Animation" : "Play Animation"
        return Button(action: toggle) {
            if player.finished {
                Image(systemName: "arrow.counterclockwise").font(.title3.weight(.medium))
            } else {
                PlayPauseGlyph(progress: player.isPlaying ? 1 : 0)
                    .fill(.primary)
                    .frame(width: 16, height: 16)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: player.isPlaying)
            }
        }
        .buttonStyle(SlideshowButtonStyle())
        .focused($focused, equals: .playback)
        .accessibilityLabel(title)
        .help(title + " (Space)")
    }
}
