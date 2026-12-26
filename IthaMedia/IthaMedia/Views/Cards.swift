import SwiftUI

/// One focusable tile. Hold the remote's button for the menu.
struct MediaCard: View {
    let item: MediaItem
    let siblings: [MediaItem]
    /// Set in the recently watched row, where the menu also offers to remove the item.
    var isRecent = false
    @Environment(Router.self) private var router
    @Environment(Library.self) private var library

    var body: some View {
        Button { router.play(item, in: siblings) } label: {
            CardFace(title: item.title, subtitle: item.subtitle, artwork: item.artwork, logo: Catalog.builtIn.channels[item.id]?.logo, symbol: item.isAudio ? "waveform" : "tv")
                .overlay(alignment: .topTrailing) {
                    if library.isFavorite(item) {
                        Image(systemName: "star.fill").foregroundStyle(.yellow).padding(16)
                    }
                }
        }
        .buttonStyle(.card)
        .contextMenu {
            Button { library.toggleFavorite(item) } label: {
                if library.isFavorite(item) { Label("הסרה מהמועדפים", systemImage: "star.slash") } else { Label("הוספה למועדפים", systemImage: "star") }
            }
            if library.position(for: item) != nil {
                Button { library.setPosition(nil, for: item) } label: { Label("איפוס התקדמות הצפייה", systemImage: "arrow.counterclockwise") }
            }
            if isRecent {
                Button(role: .destructive) { library.removeRecent(item) } label: { Label("הסרה מנצפו לאחרונה", systemImage: "trash") }
            }
        }
    }
}

struct CardFace: View {
    static let size = CGSize(width: 380, height: 214)

    let title: String
    let subtitle: String
    var artwork: URL?
    var logo: String?
    var symbol = "tv"

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [tint, tint.opacity(0.35)], startPoint: .top, endPoint: .bottom).background(.black)
            if let logo, let image = UIImage(named: "logo-\(logo).jpg") {
                Image(uiImage: image).resizable().scaledToFill()
                LinearGradient(stops: [.init(color: .clear, location: 0.5), .init(color: .black.opacity(0.85), location: 0.8)], startPoint: .top, endPoint: .bottom)
            } else if let artwork {
                AsyncImage(url: artwork) { $0.resizable().scaledToFit() } placeholder: { Color.clear }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
            } else {
                Image(systemName: symbol).font(.system(size: 64)).foregroundStyle(.white.opacity(0.18))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(20)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).lineLimit(2)
                if !subtitle.isEmpty { Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1) }
            }
            .foregroundStyle(.white)
            .padding(20)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipped()
    }

    /// Stable per title (String.hashValue changes on every launch).
    private var tint: Color {
        let sum = title.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 360 }
        return Color(hue: Double(sum) / 360, saturation: 0.6, brightness: 0.55)
    }
}

struct MediaGrid: View {
    let items: [MediaItem]

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(CardFace.size.width), spacing: 48), count: 4), spacing: 48) {
            ForEach(items) { MediaCard(item: $0, siblings: items) }
        }
        .padding(.vertical, 40)
    }
}

struct GridScreen: View {
    let items: [MediaItem]
    var body: some View { ScrollView { MediaGrid(items: items) } }
}

struct MediaRow: View {
    let title: String
    let items: [MediaItem]
    var isRecent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title3.bold())
            ScrollView(.horizontal) {
                LazyHStack(spacing: 48) { ForEach(items) { MediaCard(item: $0, siblings: items, isRecent: isRecent) } }
                    .padding(.vertical, 32)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }
}

/// Focusable, so the focus waits here instead of jumping to the tab bar while content loads.
struct Loading: View {
    var body: some View {
        ProgressView("טוען…").frame(maxWidth: .infinity, maxHeight: .infinity).focusable()
    }
}

struct LoadFailed: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("הטעינה נכשלה", systemImage: "wifi.exclamationmark")
        } description: { Text(message) } actions: { Button("ניסיון נוסף", action: retry) }
    }
}
