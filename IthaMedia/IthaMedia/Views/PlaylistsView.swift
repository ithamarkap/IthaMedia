import SwiftUI

struct PlaylistsView: View {
    @Environment(Library.self) private var library
    @State private var adding = false
    @State private var removing: Playlist?
    /// Kept while the app is open, so going back to a playlist does not load it again.
    @State private var stores = Stores()

    private final class Stores { var open: [UUID: IPTVStore] = [:] }

    private func store(_ playlist: Playlist) -> IPTVStore {
        if let store = stores.open[playlist.id] { return store }
        let store = IPTVStore(playlist: playlist)
        stores.open[playlist.id] = store
        return store
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(library.playlists) { playlist in
                        NavigationLink(value: playlist) { Label(playlist.name, systemImage: "list.and.film") }
                            .contextMenu { Button("מחיקה", role: .destructive) { removing = playlist } }
                    }
                    Button { adding = true } label: { Label("הוספת רשימה", systemImage: "plus") }
                } footer: {
                    Text("הוסיפו רשימת M3U או חשבון Xtream שיש לכם הרשאה להשתמש בהם. למחיקה, לחיצה ארוכה על הרשימה.")
                }
            }
            .navigationTitle("IPTV")
            .navigationDestination(for: Playlist.self) { IPTVScreen(store: store($0)) }
            .sheet(isPresented: $adding) { AddPlaylistView() }
            .alert("למחוק את הרשימה?", isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { playlist in
                Button("מחיקה", role: .destructive) { library.remove(playlist) }
                Button("ביטול", role: .cancel) {}
            } message: { Text($0.name) }
        }
    }
}

struct AddPlaylistView: View {
    private enum Source { case m3u, xtream }

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var source = Source.m3u
    @State private var name = ""
    @State private var address = ""
    @State private var user = ""
    @State private var password = ""
    @State private var invalid = false
    @FocusState private var saveFocused: Bool

    private var url: URL? {
        source == .m3u ? Playlist.webURL(address) : Playlist.xtreamURL(server: address, user: user, password: password)
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("סוג", selection: $source) {
                    Text("כתובת M3U").tag(Source.m3u)
                    Text("חשבון Xtream").tag(Source.xtream)
                }
                TextField("שם (לא חובה)", text: $name)
                TextField(source == .m3u ? "כתובת הרשימה" : "כתובת השרת", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                if source == .xtream {
                    TextField("שם משתמש", text: $user).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("סיסמה", text: $password)
                }
                Button {
                    guard let url else { invalid = true; return }
                    library.add(Playlist(name: name.isEmpty ? url.host() ?? "IPTV" : name, url: url))
                    dismiss()
                } label: {
                    // A text button in a Form keeps its white label on tvOS's white focus highlight.
                    Text("שמירה").foregroundStyle(saveFocused ? .black : .white)
                }
                .focused($saveFocused)
            }
            .navigationTitle("הוספת רשימה")
            .alert("הפרטים אינם תקינים", isPresented: $invalid) {} message: {
                Text(source == .m3u ? "יש להזין כתובת אינטרנט מלאה." : "יש להזין כתובת שרת, שם משתמש וסיסמה.")
            }
        }
    }
}
