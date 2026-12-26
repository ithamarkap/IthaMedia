import SwiftUI
import TVServices

/// Hands the recently watched list to the home screen.
@MainActor
enum ShelfWriter {
    static func eraseTiles() {
        if let folder = Shelf.tiles { try? FileManager.default.removeItem(at: folder) }
    }

    static func update(_ items: [MediaItem]) {
        let folder = Shelf.tiles
        if let folder { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        Shelf.save(items.map {
            let channel = Catalog.builtIn.channels[$0.id]
            return ShelfEntry(id: $0.id, title: $0.title, image: $0.artwork ?? (channel?.logo == nil ? tile($0, in: folder) : nil),
                              logo: channel?.logo, guide: channel?.guide, live: $0.isLive)
        })
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    /// Items from own playlists may have no picture, so their card is drawn once and saved.
    /// Without a shared folder the extension uses its own general picture.
    private static func tile(_ item: MediaItem, in folder: URL?) -> URL? {
        guard let file = folder?.appending(path: item.id + ".png") else { return nil }
        if FileManager.default.fileExists(atPath: file.path()) { return file }
        let renderer = ImageRenderer(content: CardFace(title: item.title, subtitle: item.subtitle, symbol: item.isAudio ? "waveform" : "tv")
            .environment(\.layoutDirection, .rightToLeft).environment(\.colorScheme, .dark))
        renderer.scale = 2
        guard let data = renderer.uiImage?.pngData(), (try? data.write(to: file)) != nil else { return nil }
        return file
    }
}
