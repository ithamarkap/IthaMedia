import SwiftUI

struct HomeView: View {
    let catalog: Catalog
    @Environment(Library.self) private var library

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if !library.favorites.isEmpty { MediaRow(title: "מועדפים", items: library.favorites) }
                if !library.recents.isEmpty { MediaRow(title: "נצפו לאחרונה", items: library.recents, isRecent: true) }
                MediaRow(title: "שידור חי", items: catalog.tv)
                MediaRow(title: "רדיו", items: Array(catalog.radio.prefix(12)))
            }
            .padding(.vertical, 40)
        }
    }
}
