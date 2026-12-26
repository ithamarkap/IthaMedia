import AVFoundation
import SwiftUI

struct PlayRequest: Identifiable {
    let id = UUID()
    let items: [MediaItem]
    let index: Int
    /// Set for channels from the user's own playlist, which have a player with a guide and an archive.
    var iptv: IPTVRequest?
}

@MainActor @Observable
final class Router {
    var playing: PlayRequest?
    @ObservationIgnored private let library: Library
    /// Kept while the app is open, so going back to a playlist does not load it again.
    @ObservationIgnored private var stores: [UUID: IPTVStore] = [:]

    init(library: Library) { self.library = library }

    func store(_ playlist: Playlist) -> IPTVStore {
        if let store = stores[playlist.id] { return store }
        let store = IPTVStore(playlist: playlist)
        stores[playlist.id] = store
        return store
    }

    func forgetStores() { stores = [:] }

    /// The playlist a saved channel came from. A saved item knows only its address.
    private func store(for item: MediaItem) -> IPTVStore? {
        if let open = stores.values.first(where: { $0.channel(for: item) != nil }) { return open }
        let sameServer = library.playlists.filter { $0.url.host() == item.url.host() && $0.url.port == item.url.port }
        let sameAccount = sameServer.first { playlist in
            URLComponents(url: playlist.url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "username" && item.url.pathComponents.contains($0.value ?? "") } == true
        }
        return (sameAccount ?? sameServer.first ?? (library.playlists.count == 1 ? library.playlists.first : nil)).map(store)
    }

    func play(_ item: MediaItem, in items: [MediaItem]) {
        // Saved channels need the player that can show them, wherever they are opened from.
        if item.kind == .iptv, item.isLive {
            let store = store(for: item)
            store?.refresh()
            let channel = store?.channel(for: item) ?? Channel(saved: item)
            playing = PlayRequest(items: [item], index: 0, iptv: IPTVRequest(store: store ?? IPTVStore(playlist: Playlist(name: "", url: item.url)), channels: [channel], index: 0, programme: nil, isSaved: true))
            return
        }
        playing = PlayRequest(items: items, index: items.firstIndex(of: item) ?? 0)
    }

    /// Plays a channel live, or one of its programmes from the archive.
    func play(_ channel: Channel, in channels: [Channel], store: IPTVStore, programme: Programme? = nil) {
        let index = channels.firstIndex(of: channel) ?? 0
        playing = PlayRequest(items: [channel.item], index: 0, iptv: IPTVRequest(store: store, channels: channels, index: index, programme: programme))
    }
}

@main
struct IthaMediaApp: App {
    @State private var library: Library
    @State private var router: Router

    init() {
        let library = Library()
        _library = State(initialValue: library)
        _router = State(initialValue: Router(library: library))
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        StreamRelay.clean()
    }

    var body: some Scene {
        WindowGroup {
            RootView(catalog: .builtIn)
                .environment(library)
                .environment(router)
                // Hebrew layout is set here instead of declaring a Hebrew localization: in a right-to-left app
                // tvOS 27 draws the system player's buttons over the title and opens its menus off-screen.
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "he"))
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    let catalog: Catalog
    @Environment(Router.self) private var router
    @Environment(Library.self) private var library

    var body: some View {
        @Bindable var router = router
        @Bindable var library = library
        TabView {
            HomeView(catalog: catalog).tabItem { Label("בית", systemImage: "house") }
            GridScreen(items: catalog.tv).tabItem { Label("טלוויזיה", systemImage: "tv") }
            VODView().tabItem { Label("VOD", systemImage: "play.tv") }
            GridScreen(items: catalog.radio).tabItem { Label("רדיו", systemImage: "radio") }
            PodcastsView(podcasts: catalog.podcasts).tabItem { Label("פודקאסטים", systemImage: "mic") }
            PlaylistsView().tabItem { Label("IPTV", systemImage: "list.and.film") }
            // Only a gear: with a seventh name the tab bar runs out of room.
            SettingsView().tabItem { Image(systemName: "gearshape").accessibilityLabel("הגדרות") }
        }
        // A reset returns to the first tab with nothing left open.
        .id(library.resets)
        .onChange(of: library.resets) { router.forgetStores() }
        .fullScreenCover(item: $router.playing) { request in
            if let iptv = request.iptv { IPTVPlayerScreen(request: iptv, library: library) } else { PlayerScreen(request: request, library: library).reminders() }
        }
        .reminders(active: router.playing == nil)
        // An item chosen on the Apple TV home screen.
        .onOpenURL { link in
            guard let id = Shelf.id(from: link), let item = library.recents.first(where: { $0.id == id }) else { return }
            router.play(item, in: [item])
        }
        .alert("השינוי לא נשמר", isPresented: $library.saveFailed) {} message: {
            Text("הוא יהיה זמין רק עד לסגירת האפליקציה.")
        }
    }
}
