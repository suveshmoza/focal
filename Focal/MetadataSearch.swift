import SwiftUI

// Keep partial numbers and incomplete date ranges out of the library query.
struct MetadataSearchDraft {
    enum Dates: String, CaseIterable {
        case any = "Any date"
        case on = "On"
        case from = "From"
        case through = "Through"
        case between = "Between"
    }

    var camera: String
    var lens: String
    var iso: String
    var isoComparison: MetadataSearch.Comparison
    var width: String
    var height: String
    var sizeComparison: MetadataSearch.Comparison
    var dates: Dates
    var start: Date
    var end: Date

    init(_ search: MetadataSearch = MetadataSearch()) {
        camera = search.camera
        lens = search.lens
        iso = search.iso.map(String.init) ?? ""
        isoComparison = search.isoComparison
        width = search.width.map(String.init) ?? ""
        height = search.height.map(String.init) ?? ""
        sizeComparison = search.sizeComparison
        start = search.from ?? search.through ?? .now
        end = search.through ?? .now
        switch (search.from, search.through) {
        case (nil, nil): dates = .any
        case (_, nil): dates = .from
        case (nil, _): dates = .through
        case (.some, .some): dates = Calendar.current.isDate(start, inSameDayAs: end) ? .on : .between
        }
    }

    var error: String? {
        for (label, value) in [("ISO", iso), ("width", width), ("height", height)] {
            let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty && (Int(raw) ?? 0) <= 0 { return "Enter a positive whole number for \(label)." }
        }
        if dates == .between && Calendar.current.compare(start, to: end, toGranularity: .day) == .orderedDescending {
            return "The end date must be on or after the start date."
        }
        return nil
    }

    var criteria: MetadataSearch? {
        guard error == nil else { return nil }
        func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var search = MetadataSearch(camera: trimmed(camera), lens: trimmed(lens), iso: Int(trimmed(iso)),
                                    width: Int(trimmed(width)), height: Int(trimmed(height)))
        if search.iso != nil { search.isoComparison = isoComparison }
        if search.width != nil || search.height != nil { search.sizeComparison = sizeComparison }
        let calendar = Calendar.current
        if dates == .on || dates == .from || dates == .between { search.from = calendar.startOfDay(for: start) }
        if dates == .on || dates == .through { search.through = calendar.startOfDay(for: start) }
        if dates == .between { search.through = calendar.startOfDay(for: end) }
        return search
    }
}

struct MetadataSearchSheet: View {
    @ObservedObject private var model: Workspace
    @ObservedObject private var library: PhotoLibrary
    @State private var draft: MetadataSearchDraft
    @State private var count: Int?
    @State private var applying = false
    @FocusState private var cameraFocused: Bool
    @Environment(\.dismiss) private var dismiss

    init(model: Workspace) {
        self.model = model
        library = model.library
        _draft = State(initialValue: MetadataSearchDraft(model.filters.metadata))
    }

    private struct Request: Equatable {
        var query: LibraryQuery?
        var revision: Int
        var apply: Bool
    }

    private var scope: String {
        var filters = model.filters
        filters.metadata = MetadataSearch()
        var parts = [model.libraryTitle]
        if !model.searchText.isEmpty { parts.append("Filename contains “\(model.searchText)”") }
        if !filters.isEmpty { parts.append(filters.summary) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let request = Request(query: draft.criteria.map { criteria in
            var query = model.query
            query.filters.metadata = criteria
            return query
        }, revision: applying ? 0 : library.revision, apply: applying)
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Search by Metadata").font(.headline)
                Text(scope)
                    .lineLimit(2).foregroundStyle(.secondary)
            }
            fields
                .disabled(applying)
            HStack {
                if let error = draft.error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                } else if let count {
                    Text(count == 1 ? "1 matching photo" : "\(count.formatted()) matching photos")
                        .monospacedDigit()
                } else {
                    Text(library.isIndexing ? "Indexing…" : "Searching…")
                }
                Spacer()
            }
            .foregroundStyle(.secondary)
            .font(.callout)
            HStack {
                Button("Reset") { draft = MetadataSearchDraft() }
                    .disabled(applying || draft.criteria == MetadataSearch())
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(draft.criteria == MetadataSearch() && !model.filters.metadata.isEmpty ? "Clear Metadata Search" : "Search") {
                    applying = true
                }
                .keyboardShortcut(.defaultAction)
                .disabled(applying || request.query == nil || request.query == model.query)
            }
        }
        .padding(22)
        .frame(width: 500)
        .onAppear { cameraFocused = true }
        .task(id: request) {
            count = nil
            guard let query = request.query else { return }
            if !request.apply { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            let matches = await library.prepare(query)
            guard !Task.isCancelled else { return }
            if request.apply {
                guard model.showingMetadataSearch else { return }
                model.setFilters(query.filters)
                dismiss()
            } else {
                count = matches
            }
        }
    }

    private var fields: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 12) {
            GridRow {
                Text("Camera").gridColumnAlignment(.trailing)
                TextField("Make or model", text: $draft.camera)
                    .accessibilityLabel("Camera make or model")
                    .focused($cameraFocused)
            }
            GridRow {
                Text("Lens")
                TextField("Make or model", text: $draft.lens)
                    .accessibilityLabel("Lens make or model")
            }
            GridRow {
                Text("ISO")
                HStack {
                    comparison("ISO", $draft.isoComparison)
                    TextField("Any", text: $draft.iso).accessibilityLabel("ISO")
                }
            }
            GridRow {
                Text("Original size")
                HStack {
                    comparison("Original size", $draft.sizeComparison)
                    TextField("Width", text: $draft.width).accessibilityLabel("Width in pixels")
                    Text("×").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Height", text: $draft.height).accessibilityLabel("Height in pixels")
                    Text("px").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            GridRow {
                Text("Date taken")
                HStack {
                    Picker("Date taken", selection: $draft.dates) {
                        ForEach(MetadataSearchDraft.Dates.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .labelsHidden().frame(width: 106)
                    if draft.dates != .any {
                        DatePicker(draft.dates == .between ? "Start date" : "Date taken",
                                   selection: $draft.start, displayedComponents: .date)
                            .labelsHidden()
                    }
                    if draft.dates == .between {
                        Text("–").foregroundStyle(.secondary)
                        DatePicker("End date", selection: $draft.end, displayedComponents: .date)
                            .labelsHidden()
                    }
                }
            }
        }
        .textFieldStyle(.roundedBorder)
        .autocorrectionDisabled()
    }

    private func comparison(_ name: String, _ selection: Binding<MetadataSearch.Comparison>) -> some View {
        Picker("\(name) comparison", selection: selection) {
            ForEach(MetadataSearch.Comparison.allCases, id: \.self) { Text($0.rawValue) }
        }
        .labelsHidden().frame(width: 106)
    }
}
