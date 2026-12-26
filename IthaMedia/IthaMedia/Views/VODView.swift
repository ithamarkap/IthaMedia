import SwiftUI

struct VODView: View {
    @State private var broadcaster = Broadcaster.kan
    @State private var loaded: [Broadcaster: [ShowRow]] = [:]
    @State private var error: String?
    @State private var attempt = 0
    @State private var query = ""

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Buttons, not a segmented picker: a picker switches channel as the focus passes over it.
                HStack(spacing: 32) {
                    ForEach(Broadcaster.allCases) { item in
                        Button { broadcaster = item } label: {
                            if item == broadcaster { Label(item.title, systemImage: "checkmark") } else { Text(item.title) }
                        }
                    }
                }
                .padding(.top, 24)
                .frame(maxWidth: .infinity)
                .focusSection()
                HStack(spacing: 32) {
                    TextField("חיפוש ב\(broadcaster.title)", text: $query).frame(maxWidth: 800)
                    if searching {
                        Button { query = "" } label: { Label("ניקוי החיפוש", systemImage: "xmark").labelStyle(.iconOnly) }
                    }
                }
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
                .focusSection()
                if let rows = loaded[broadcaster] {
                    if searching {
                        let found = VOD.search(query, in: rows)
                        if found.isEmpty {
                            ContentUnavailableView("לא נמצאו תוכניות ב\(broadcaster.title)", systemImage: "magnifyingglass", description: Text("החיפוש הוא לפי שם התוכנית."))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ShowRows(rows: [ShowRow(title: "תוצאות", shows: found)])
                        }
                    } else {
                        ShowRows(rows: rows).id(broadcaster)
                    }
                } else if let error {
                    LoadFailed(message: error) { attempt += 1 }
                } else {
                    Loading()
                }
            }
            .navigationDestination(for: Show.self) { ShowView(show: $0) }
        }
        .task(id: "\(broadcaster.rawValue)\(attempt)") {
            error = nil
            guard loaded[broadcaster] == nil else { return }
            do { loaded[broadcaster] = try await VOD.rows(broadcaster) } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

/// Several rows scroll sideways; a single one fills the screen as a grid.
struct ShowRows: View {
    let rows: [ShowRow]

    var body: some View {
        ScrollView {
            if rows.count == 1 {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(CardFace.size.width), spacing: 48), count: 4), spacing: 48) {
                    ForEach(rows[0].shows) { ShowCard(show: $0) }
                }
                .padding(.vertical, 40)
                // Lets Down reach the first card from anywhere above, even when there is only one.
                .focusSection()
            } else {
                LazyVStack(alignment: .leading, spacing: 24) { ForEach(rows) { ShowRowView(row: $0) } }
                    .padding(.vertical, 40)
            }
        }
    }
}

struct ShowRowView: View {
    let row: ShowRow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(row.title).font(.title3.bold())
            ScrollView(.horizontal) {
                LazyHStack(spacing: 48) { ForEach(row.shows) { ShowCard(show: $0) } }.padding(.vertical, 32)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }
}

private struct ShowCard: View {
    let show: Show
    var body: some View {
        NavigationLink(value: show) { CardFace(title: show.title, subtitle: "", artwork: show.artwork, symbol: "play.tv") }.buttonStyle(.card)
    }
}

struct ShowView: View {
    let show: Show
    @State private var page: ShowPage?
    @State private var season: Season?
    @State private var episodes: [MediaItem]?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let page {
                ScrollView {
                    VStack(alignment: .leading, spacing: 32) {
                        Text(show.title).font(.title2.bold())
                        if !page.summary.isEmpty { Text(page.summary).foregroundStyle(.secondary).lineLimit(3).frame(maxWidth: 1300, alignment: .leading) }
                        if page.seasons.count > 1 { seasonBar(page.seasons) }
                        if let episodes { grid(episodes) } else if let error {
                            LoadFailed(message: error) { attempt += 1 }
                        } else { Loading().frame(height: 400) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 40)
                }
            } else if let error {
                LoadFailed(message: error) { attempt += 1 }
            } else {
                Loading()
            }
        }
        .task(id: "\(season?.key ?? "")\(attempt)") { await load() }
    }

    private func load() async {
        error = nil
        do {
            if page == nil {
                let loaded = try await VOD.page(show)
                page = loaded
                // Changing the season starts this task again for its episodes.
                season = loaded.seasons.first
            } else if let season {
                episodes = nil
                episodes = try await VOD.episodes(season, of: show)
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func seasonBar(_ seasons: [Season]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 24) {
                ForEach(seasons) { item in
                    Button { season = item } label: {
                        if item.key == season?.key { Label(item.title, systemImage: "checkmark") } else { Text(item.title) }
                    }
                }
            }
            .padding(.vertical, 16)
        }
        .scrollClipDisabled()
        .focusSection()
    }

    private func grid(_ episodes: [MediaItem]) -> some View {
        let ordered = VOD.inOrder(episodes)
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(CardFace.size.width), spacing: 48), count: 4), spacing: 48) {
            ForEach(VOD.forDisplay(episodes)) { MediaCard(item: $0, siblings: ordered) }
        }
        .focusSection()
    }
}
