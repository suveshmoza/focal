import SwiftUI

struct EditorStatusBar: View {
    @ObservedObject var model: Workspace

    private var zoomLabel: String {
        switch model.zoom {
        case .fit: return "Fit"
        case .actual: return "100%"
        case .scale(let value): return Double(value).formatted(.percent.precision(.fractionLength(0)))
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Button("Zoom to Fit") { model.zoom = .fit }
                ForEach([25, 50, 100, 200, 400], id: \.self) { percent in
                    Button("\(percent)%") {
                        model.zoom = percent == 100 ? .actual : .scale(CGFloat(percent) / 100)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    Text(zoomLabel)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(model.isCropping)
            .accessibilityLabel("Zoom")
            .accessibilityValue(zoomLabel)
            .accessibilityAction(named: "Zoom In") { model.stepZoom(increasing: true) }
            .accessibilityAction(named: "Zoom Out") { model.stepZoom(increasing: false) }
            Spacer()
            if model.sourceSize != .zero {
                let size = (model.showingOriginal ? PhotoEdit() : model.pendingEdit).outputSize(for: model.sourceSize)
                Text("\(Int(size.width)) × \(Int(size.height)) px")
                    .font(.callout.monospacedDigit()).lineLimit(1)
            }
            Spacer()
            Toggle(isOn: Binding(get: { model.showingOriginal }, set: model.compare)) {
                Label("Compare", systemImage: "rectangle.lefthalf.inset.filled")
            }
            .toggleStyle(.button)
            .disabled(!model.canCompare)
            .help("Show the original photo, or hold M to compare")
            .accessibilityLabel("Show original photo")
        }
        .controlSize(.small)
        .padding(.horizontal, 14)
        .frame(height: 42)
    }
}

struct PhotoEditor: View {
    @ObservedObject var model: Workspace
    let image: CGImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { viewport in
                let compact = viewport.size.height < 560
                if #available(macOS 26, *) {
                    controls(compact: compact).scrollEdgeEffectHidden(true, for: .vertical)
                } else {
                    controls(compact: compact)
                }
            }
            Divider()
            HStack {
                if model.isCropping {
                    Button("Discard Crop") { model.finishCrop(apply: false) }
                        .help("Discard crop and transform changes (Esc)")
                    Spacer()
                    Button("Apply Crop") { model.finishCrop(apply: true) }
                        .buttonStyle(.borderedProminent)
                        .help("Apply and return to Adjust (Return)")
                } else {
                    Button("Revert to Original", action: model.revert)
                        .disabled(model.edit == PhotoEdit())
                        .help("Remove all edits, including saved adjustments")
                    Spacer()
                }
            }
            .controlSize(.small)
            .padding(.horizontal, 16)
            .frame(height: 42)
        }
        .animation(FocalMotion.control.animation(reduced: reduceMotion), value: model.isCropping)
    }

    private func controls(compact: Bool) -> some View {
        ScrollView {
            Group {
                if let draft = model.crop {
                    CropControls(model: model, draft: draft)
                } else {
                    adjustments(compact: compact)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, compact ? 12 : 18)
        }
        .clipped()
        .id(model.isCropping)
    }

    private func adjustments(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            PhotoHistogram(image: image).frame(height: compact ? 52 : 78)
            Label("Light", systemImage: "sun.max").font(.headline).accessibilityAddTraits(.isHeader)
            adjustment("Exposure", \.exposure, -2...2)
            adjustment("Highlights", \.highlights)
                .help("Adjust the brightest areas of the photo.")
            adjustment("Shadows", \.shadows)
                .help("Adjust the darkest areas of the photo.")
            adjustment("Contrast", \.contrast, -0.5...0.5)
            Divider()
            Label("Color", systemImage: "camera.filters").font(.headline).accessibilityAddTraits(.isHeader)
            adjustment("Saturation", \.saturation)
            adjustment("Temperature", \.warmth, ends: ("Cooler", "Warmer"))
            adjustment("Tint", \.tint, ends: ("Green", "Magenta"))
        }
    }

    private func adjustment(_ title: String, _ key: WritableKeyPath<PhotoEdit, Double>,
                            _ range: ClosedRange<Double> = -1...1,
                            ends: (String, String)? = nil) -> some View {
        let neutral = PhotoEdit()[keyPath: key]
        let delta = model.edit[keyPath: key] - neutral
        func change(_ value: Double, continuous: Bool) {
            var next = model.edit
            let clamped = min(range.upperBound, max(range.lowerBound, value))
            next[keyPath: key] = neutral + (clamped * 100).rounded() / 100
            model.updateEdit(next, continuous: continuous)
        }
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(2))
            .sign(strategy: .always(includingZero: false))
        return VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text(title)
                Spacer()
                if delta != 0 {
                    Button { change(0, continuous: false) } label: {
                        Image(systemName: "arrow.counterclockwise").frame(width: 20, height: 20)
                    }
                    .buttonStyle(.borderless)
                    .help("Reset " + title)
                    .accessibilityLabel("Reset " + title)
                }
                TextField(title, value: Binding(get: { delta }, set: { change($0, continuous: false) }), format: format)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .controlSize(.small)
                    .font(.callout.monospacedDigit())
                    .multilineTextAlignment(.trailing)
                    .frame(width: 58)
                    .accessibilityLabel(title + " value")
            }
            .frame(height: 20)
            Slider(value: Binding(get: { delta }, set: { change($0, continuous: true) }),
                   in: range, onEditingChanged: { active in if !active { model.endAdjustment() } })
            .accessibilityLabel(title)
            .accessibilityValue(delta.formatted(format))
            .accessibilityHint(ends.map { "Decrease for \($0.0.lowercased()), increase for \($0.1.lowercased())." } ?? "")
            if let ends {
                HStack {
                    Text(ends.0)
                    Spacer()
                    Text(ends.1)
                }
                .font(.caption)
                .foregroundStyle(.primary.opacity(0.82))
                .accessibilityHidden(true)
            }
        }
    }
}

private struct CropControls: View {
    @ObservedObject var model: Workspace
    let draft: CropDraft

    private func change(continuous: Bool = false, animateFrame: Bool = false, _ action: (inout CropDraft) -> Void) {
        guard var next = model.crop else { return }
        action(&next)
        model.updateCrop(next, continuous: continuous, animateFrame: animateFrame)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Transform", systemImage: "rotate.3d").font(.headline).accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                transform("Rotate Left", "rotate.left", .rotateLeft)
                transform("Rotate Right", "rotate.right", .rotateRight)
                transform("Flip Horizontally", "arrow.left.and.right.righttriangle.left.righttriangle.right", .flipHorizontal)
                transform("Flip Vertically", "arrow.up.and.down.righttriangle.up.righttriangle.down", .flipVertical)
            }
            straighten
            Divider()
            HStack {
                Label("Crop", systemImage: "crop").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Reset") { change(animateFrame: true) { $0.resetFrame() } }
                    .buttonStyle(.borderless)
                    .disabled(draft.rect == CropDraft.full && draft.aspect == .free)
                    .accessibilityLabel("Reset crop")
                    .help("Restore the full frame")
            }
            HStack(spacing: 8) {
                Picker("Aspect", selection: Binding(get: { draft.aspect }, set: { preset in
                    change(animateFrame: true) { $0.choose(preset, source: model.sourceSize) }
                })) {
                    ForEach(CropDraft.Aspect.allCases, id: \.self) { preset in
                        Text(preset.label(portrait: draft.portrait)).tag(preset)
                    }
                }
                .accessibilityHint("Choose Freeform to adjust each edge independently.")
                Button {
                    change(animateFrame: true) {
                        $0.choose(draft.aspect, source: model.sourceSize, portrait: !draft.portrait)
                    }
                } label: {
                    Image(systemName: "rectangle.landscape.rotate")
                }
                .disabled((draft.aspect.ratio ?? 1) == 1)
                .help("Swap landscape and portrait")
                .accessibilityLabel("Swap landscape and portrait")
            }
            .disabled(model.sourceSize == .zero)
            Text("Drag to draw a crop. Drag an edge to resize it or the center to move it.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Label("Trim edges", systemImage: "inset.filled.rectangle").font(.headline).accessibilityAddTraits(.isHeader)
            Grid(horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    inset("Left", start: true, horizontal: true)
                    inset("Right", start: false, horizontal: true)
                }
                GridRow {
                    inset("Top", start: true, horizontal: false)
                    inset("Bottom", start: false, horizontal: false)
                }
            }
            .disabled(draft.aspect != .free)
            if draft.aspect != .free {
                Text("Choose Freeform to edit each edge independently.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var straighten: some View {
        let angle = Binding(get: { draft.straightenAngle }, set: { value in
            change { $0.straightenAngle = value }
        })
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
        let value = draft.straightenAngle.formatted(format) + "°"
        return VStack(spacing: 4) {
            HStack(spacing: 4) {
                Text("Straighten")
                Spacer()
                if draft.straightenAngle != 0 {
                    Button { angle.wrappedValue = 0 } label: {
                        Image(systemName: "arrow.counterclockwise").frame(width: 20, height: 20)
                    }
                    .buttonStyle(.borderless)
                    .help("Reset Straighten")
                    .accessibilityLabel("Reset Straighten")
                }
                TextField("Angle", value: angle, format: format)
                    .labelsHidden()
                    .controlSize(.small)
                    .font(.callout.monospacedDigit())
                    .multilineTextAlignment(.trailing)
                    .frame(width: 58)
                    .accessibilityLabel("Straighten angle in degrees")
                Text("°").foregroundStyle(.primary.opacity(0.82)).accessibilityHidden(true)
                Stepper("Fine adjustment", value: angle, in: -45...45, step: 0.1)
                    .controlSize(.small)
                    .labelsHidden()
                    .accessibilityValue(value)
                    .help("Adjust by 0.1°")
            }
            .frame(height: 20)
            Slider(value: Binding(get: { draft.straightenAngle }, set: { angle in
                change(continuous: true) { $0.straightenAngle = angle }
            }), in: -45...45, onEditingChanged: { active in
                if !active { model.endCropDrag() }
            })
            .accessibilityLabel("Straighten")
            .accessibilityValue(value)
            .help("Level the horizon. Focal trims the edges to keep the frame filled.")
        }
    }

    private func transform(_ title: String, _ icon: String, _ step: PhotoEdit.Geometry) -> some View {
        Button { change { $0.transform(step) } } label: {
            Image(systemName: icon).frame(maxWidth: .infinity, minHeight: 22)
        }
        .accessibilityLabel(title)
        .help(title)
    }

    private func inset(_ title: String, start: Bool, horizontal: Bool) -> some View {
        let edge = horizontal ? (start ? draft.rect.minX : 1 - draft.rect.maxX)
                              : (start ? draft.rect.minY : 1 - draft.rect.maxY)
        let binding = Binding<Double>(get: { Double(edge) * 100 }, set: { percent in
            change { crop in
                let rect = crop.rect
                let opposite = horizontal ? (start ? rect.maxX : 1 - rect.minX)
                                          : (start ? rect.maxY : 1 - rect.minY)
                let fraction = max(0, min(opposite - 0.001, CGFloat(percent) / 100))
                if horizontal {
                    if start { crop.rect.origin.x = fraction }
                    crop.rect.size.width = opposite - fraction
                } else {
                    if start { crop.rect.origin.y = fraction }
                    crop.rect.size.height = opposite - fraction
                }
            }
        })
        return VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.callout)
            HStack(spacing: 4) {
                TextField(title, value: binding, format: .number.precision(.fractionLength(0...2)))
                    .labelsHidden().multilineTextAlignment(.trailing)
                    .accessibilityLabel(title + " crop inset in percent")
                Text("%").foregroundStyle(.primary.opacity(0.82)).accessibilityHidden(true)
            }
        }
    }
}
