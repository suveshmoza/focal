import AppKit
import SwiftUI

final class PhotoZoomItem: SliderToolbarItem {

    init(model: Workspace, window: NSWindow?) {
        super.init(id: "zoom", title: "Zoom", window: window, control: PhotoZoomControl(model: model))
    }
}

/// Keep the thumb and its range together while the canvas replaces a photo.
struct ZoomSliderPosition: Equatable {
    let fit: CGFloat
    let scale: CGFloat
    var limits: ClosedRange<CGFloat> { PhotoZoom.limits(fit: fit) }

    init?(zoom: PhotoZoom, fit: CGFloat?, holding previous: Self?) {
        guard let fit else {
            guard let previous else { return nil }
            self = previous
            return
        }
        self.fit = fit
        scale = zoom.scale(fit: fit)
    }
}

private struct PhotoZoomControl: View {
    @ObservedObject var model: Workspace
    @State private var hovering = false
    @State private var lastPosition: ZoomSliderPosition?

    var body: some View {
        let position = ZoomSliderPosition(zoom: model.zoom, fit: model.fitScale, holding: lastPosition)
        HStack(spacing: 0) {
            zoomButton(increasing: false, disabled: position.map { $0.scale <= $0.limits.lowerBound } ?? true)
            Group {
                if let position {
                    slider(at: position)
                } else {
                    Capsule().fill(.quaternary).frame(height: 5).accessibilityHidden(true)
                }
            }
            .frame(minWidth: 68, maxWidth: 90)
            zoomButton(increasing: true, disabled: position.map { $0.scale >= $0.limits.upperBound } ?? true)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .disabled(model.fitScale == nil || model.isCropping)
        .onChange(of: position, initial: true) { _, value in lastPosition = value }
    }

    private func slider(at position: ZoomSliderPosition) -> some View {
        let limits = position.limits
        let zoomLabel = model.zoomLabel
        // Equal distances on the track double or halve the image scale.
        return Slider(value: Binding(
            get: { log2(min(limits.upperBound, max(limits.lowerBound, position.scale))) },
            set: { value in
                guard let fit = model.fitScale, !model.isCropping else { return }
                let next = min(limits.upperBound, max(limits.lowerBound, exp2(value)))
                model.zoom = value == log2(fit) ? .fit : .scale(next)
            }
        ), in: log2(limits.lowerBound)...log2(limits.upperBound),
               onEditingChanged: { model.isZooming = $0 })
            .onHover { hovering = $0 }
            .background {
                ZoomFeedback(photo: model.photo, zoom: model.zoom, text: zoomLabel,
                             dragging: model.isZooming, hovering: hovering)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .accessibilityLabel("Photo zoom")
            .accessibilityValue(zoomLabel ?? "")
    }

    private func zoomButton(increasing: Bool, disabled: Bool) -> some View {
        let title = increasing ? "Zoom In" : "Zoom Out"
        return Button {
            model.stepZoom(increasing: increasing)
        } label: {
            Image(systemName: increasing ? "plus" : "minus")
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .disabled(disabled)
        .accessibilityLabel(title)
        .help(title)
    }
}
