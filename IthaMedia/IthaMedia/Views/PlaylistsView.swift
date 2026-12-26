import SwiftUI

struct PlaylistsView: View {
    @Environment(Library.self) private var library
    @State private var adding = false
    @State private var removing: Playlist?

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
            .navigationDestination(for: Playlist.self) { PlaylistView(playlist: $0) }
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

struct PlaylistView: View {
    let playlist: Playlist
    @State private var groups: [ChannelGroup]?
    @State private var error: String?
    @State private var attempt = 0
    @State private var search = ""

    var body: some View {
        Group {
            if let groups {
                content(groups).searchable(text: $search, prompt: "חיפוש ערוץ")
            } else if let error {
                LoadFailed(message: error) { self.error = nil; attempt += 1 }
            } else {
                Loading()
            }
        }
        .navigationTitle(playlist.name)
        .task(id: attempt) {
            guard groups == nil else { return }
            do { groups = try await Loader.playlist(playlist.url) } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    @ViewBuilder private func content(_ groups: [ChannelGroup]) -> some View {
        if search.isEmpty {
            List(groups) { group in
                NavigationLink { GridScreen(items: group.items).navigationTitle(group.name) } label: {
                    LabeledContent(group.name, value: group.items.count, format: .number)
                }
            }
        } else {
            // Capped: a two-letter search in a large list can match tens of thousands of entries.
            let matches = Array(groups.lazy.flatMap(\.items).filter { $0.title.localizedCaseInsensitiveContains(search) }.prefix(200))
            if matches.isEmpty { ContentUnavailableView.search(text: search) } else { GridScreen(items: matches) }
        }
    }
}
