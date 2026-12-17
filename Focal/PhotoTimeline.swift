import SwiftUI

/// Use the window for column count and decode size, leaving the split pane
/// free to resize the existing covers as the sidebar moves.
@Observable final class TimelineLayout {
    var windowWidth: CGFloat = 0
}

/// Each period points into the same newest-first sequence used by the full grid.
struct PhotoTimeline: View {
    @ObservedObject var library: PhotoLibrary
    let folder: UUID?
    let album: UUID?
    let favoritesOnly: Bool
    let filters: LibraryFilters
    let view: LibraryView
    let yearToReveal: Date?
    let cellSize: CGFloat
    let onSelect: (PhotoPeriod) -> Void

    @Environment(\.calendar) private var calendar
    @Environment(TimelineLayout.self) private var layout
    @State private var periods: [PhotoPeriod]?
    @State private var errorMessage: String?

    private let inset: CGFloat = 18
    private let spacing: CGFloat = 16
    private var availableWidth: CGFloat { layout.windowWidth - 2 * inset + spacing }
    private var columnCount: Int {
        let minimum = view == .years ? max(250, cellSize * 2) : max(175, cellSize * 1.35)
        return max(1, Int(availableWidth / (minimum + spacing)))
    }

    var body: some View {
        Group {
            if let periods {
                let columns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: columnCount)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: spacing) {
                            if view == .years {
                                covers(periods)
                            } else {
                                ForEach(years(in: periods)) { year in
                                    Section {
                                        covers(year.months)
                                    } header: {
                                        Text(year.start, format: .dateTime.year())
                                            .font(.title.weight(.semibold))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.top, 6)
                                            .accessibilityAddTraits(.isHeader)
                                            .id(year.id)
                                    }
                                }
                            }
                        }
                        .padding(inset)
                    }
                    .onAppear {
                        if let yearToReveal { proxy.scrollTo(Year.ID(start: yearToReveal), anchor: .top) }
                    }
                }
            } else if let errorMessage {
                ContentUnavailableView("Couldn’t Load Photos", systemImage: "photo",
                                       description: Text(errorMessage))
            } else {
                MediaLoadingView(poster: nil, background: .clear, label: "Grouping photos")
            }
        }
        .task(id: library.revision) {
            do {
                let result = try await library.periods(in: folder, by: view == .years ? .year : .month,
                                                       calendar: calendar, favoritesOnly: favoritesOnly, filters: filters,
                                                       album: album)
                try Task.checkCancellation()
                periods = result
                errorMessage = nil
            } catch {
                guard !Task.isCancelled else { return }
                periods = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func covers(_ items: [PhotoPeriod]) -> some View {
        ForEach(items) { period in
            Button { onSelect(period) } label: {
                PeriodCover(period: period, isYear: view == .years,
                            edit: period.cover.mayHaveEdit ? library.savedEdit(for: period.cover.url) : PhotoEdit(),
                            decodeWidth: availableWidth / CGFloat(columnCount) - spacing)
            }
            .buttonStyle(.plain)
            .accessibilityHint(view == .years ? "Show months in this year" : "Show photos from this month")
        }
    }

    private struct Year: Identifiable {
        // January's cover and its year header can share a date, but each needs
        // a distinct scroll target in the lazy grid.
        struct ID: Hashable { let start: Date }
        let start: Date
        var months: [PhotoPeriod]
        var id: ID { ID(start: start) }
    }

    private func years(in months: [PhotoPeriod]) -> [Year] {
        var result: [Year] = []
        for month in months {
            guard let start = calendar.dateInterval(of: .year, for: month.start)?.start else { continue }
            if result.last?.start != start { result.append(Year(start: start, months: [])) }
            result[result.count - 1].months.append(month)
        }
        return result
    }
}

private struct PeriodCover: View {
    let period: PhotoPeriod
    let isYear: Bool
    let edit: PhotoEdit
    let decodeWidth: CGFloat

    @Environment(\.displayScale) private var displayScale
    @State private var thumbnail: CGImage?
    @State private var unavailable = false

    private struct Request: Equatable {
        let photo: PhotoItem
        let edit: PhotoEdit
        let pixels: Int
    }

    private var count: String {
        period.count == 1 ? "1 photo" : "\(period.count.formatted()) photos"
    }

    var body: some View {
        Color(nsColor: .quaternaryLabelColor)
            .aspectRatio(isYear ? 1.65 : 1.45, contentMode: .fit)
            .overlay {
                GeometryReader { bounds in
                    let pixels = max(128, Int(ceil(decodeWidth * displayScale / 64)) * 64)
                    let request = Request(photo: period.cover, edit: edit, pixels: pixels)
                    ZStack {
                        if let thumbnail {
                            Image(decorative: thumbnail, scale: displayScale)
                                .resizable()
                                .scaledToFill()
                        } else if unavailable {
                            Image(systemName: "photo").font(.title).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: bounds.size.width, height: bounds.size.height)
                    .task(id: request) { await load(request) }
                }
            }
            .overlay(alignment: .bottomLeading) {
                LinearGradient(colors: [.clear, .black.opacity(0.72)], startPoint: .top, endPoint: .bottom)
                    .frame(height: isYear ? 128 : 98)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(period.start, format: isYear ? .dateTime.year() : .dateTime.month(.wide))
                        .font(isYear ? .largeTitle.bold() : .title2.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text(count).font(.callout)
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                .padding(isYear ? 18 : 13)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(period.start, format: isYear ? .dateTime.year() : .dateTime.month(.wide).year()))
            .accessibilityValue(count)
    }

    private func load(_ request: Request) async {
        do {
            let image = try await ImagePipeline.shared.thumbnail(
                url: request.photo.url, modified: request.photo.modified, edit: request.edit, pixels: request.pixels
            )
            try Task.checkCancellation()
            thumbnail = image
            unavailable = false
        } catch {
            guard !Task.isCancelled else { return }
            thumbnail = nil
            unavailable = true
        }
    }
}
