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

    func play(_ item: MediaItem, in items: [MediaItem]) {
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
    @State private var library = Library()
    @State private var router = Router()

    init() {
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
