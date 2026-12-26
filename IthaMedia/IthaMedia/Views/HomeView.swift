import SwiftUI

struct HomeView: View {
    let catalog: Catalog
    @Environment(Library.self) private var library

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if !library.favorites.isEmpty { MediaRow(title: "מועדפים", items: library.favorites) }
                let live = library.recents.filter(\.isLive), onDemand = library.recents.filter { !$0.isLive }
                if !live.isEmpty { MediaRow(title: "נצפו לאחרונה · שידור חי", items: live, isRecent: true) }
                if !onDemand.isEmpty { MediaRow(title: "המשך צפייה · VOD", items: onDemand, isRecent: true) }
                MediaRow(title: "שידור חי", items: catalog.tv)
                MediaRow(title: "רדיו", items: Array(catalog.radio.prefix(12)))
            }
            .padding(.vertical, 40)
        }
    }
}
