import SwiftUI

struct PodcastsView: View {
    let podcasts: [Catalog.Podcast]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(CardFace.size.width), spacing: 48), count: 4), spacing: 48) {
                    ForEach(podcasts) { podcast in
                        NavigationLink(value: podcast) {
                            CardFace(title: podcast.title, subtitle: podcast.subtitle, logo: podcast.logo, symbol: "mic")
                        }
                        .buttonStyle(.card)
                    }
                }
                .padding(.vertical, 40)
            }
            .navigationDestination(for: Catalog.Podcast.self) { EpisodesView(podcast: $0) }
        }
    }
}

struct EpisodesView: View {
    let podcast: Catalog.Podcast
    @State private var feed: PodcastFeed?
    @State private var error: String?
    @State private var attempt = 0
    @Environment(Router.self) private var router
    @Environment(Library.self) private var library

    var body: some View {
        Group {
            if let feed {
                List(feed.episodes) { episode in
                    Button { router.play(episode, in: feed.episodes) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(episode.title).lineLimit(2)
                                Text(episode.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if library.position(for: episode) != nil { Text("המשך").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    .contextMenu {
                        if library.position(for: episode) != nil {
                            Button { library.setPosition(nil, for: episode) } label: { Label("איפוס התקדמות הצפייה", systemImage: "arrow.counterclockwise") }
                        }
                    }
                }
            } else if let error {
                LoadFailed(message: error) { self.error = nil; attempt += 1 }
            } else {
                Loading()
            }
        }
        .navigationTitle(podcast.title)
        .task(id: attempt) {
            guard feed == nil else { return }
            do { feed = try await Loader.podcast(podcast.feed) } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
