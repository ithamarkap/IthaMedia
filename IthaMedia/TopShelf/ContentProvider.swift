import TVServices

/// Shows recently watched above the apps while IthaMedia is highlighted in the top row of the home screen.
final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent() async -> (any TVTopShelfContent)? {
        let all = Shelf.load()
        func isLive(_ entry: ShelfEntry) -> Bool { entry.live ?? (entry.logo != nil) }
        // The sections share one long row, so a short first one keeps the second within reach.
        let live = Array(all.filter(isLive).prefix(6)), onDemand = Array(all.filter { !isLive($0) }.prefix(12))
        let entries = live + onDemand
        Shelf.recordVisit(items: entries.count)
        let guide = entries.contains { $0.guide != nil } ? await Guide.now() : [:]
        let general = Bundle.main.url(forResource: "Tile", withExtension: "png")
        func item(_ entry: ShelfEntry) -> TVTopShelfSectionedItem {
            let item = TVTopShelfSectionedItem(identifier: entry.id)
            item.title = title(entry, now: entry.guide.flatMap { guide[$0] })
            item.imageShape = .hdtv
            let logo = entry.logo.flatMap { Bundle.main.url(forResource: "tile-" + $0, withExtension: "jpg") }
            item.setImageURL(logo ?? entry.image ?? general, for: [.screenScale1x, .screenScale2x])
            item.displayAction = TVTopShelfAction(url: Shelf.link(entry.id))
            item.playAction = TVTopShelfAction(url: Shelf.link(entry.id))
            return item
        }
        // Short titles: the system cuts them to the width of the section's pictures.
        let sections = [("שידור חי", live), ("VOD", onDemand)].filter { !$1.isEmpty }.map { title, entries in
            let section = TVTopShelfItemCollection(items: entries.map(item))
            section.title = title
            return section
        }
        // With nothing to show, the system uses the app's still picture.
        return sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections)
    }

    /// The system decides when to ask again, so the end time shows whether the programme is still the current one.
    private func title(_ entry: ShelfEntry, now programme: Guide.Programme?) -> String {
        guard let programme else { return entry.title }
        let end = Date(timeIntervalSince1970: programme.end).formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute().locale(Locale(identifier: "he")))
        // A logo already names the channel.
        return (entry.logo == nil ? entry.title + " · " : "") + programme.name + " · עד " + end
    }
}
