import SwiftUI

/// One playlist: channels by category, the guide, films and series.
struct IPTVScreen: View {
    private enum Section: Hashable { case channels, guide, films, series, search }

    let store: IPTVStore
    @Environment(Library.self) private var library
    @State private var section = Section.channels
    @State private var group = IPTVStore.Group.all
    @State private var settings = false
    @State private var held = false

    var body: some View {
        Group {
            if let list = store.list {
                VStack(spacing: 24) {
                    bar(list).disabled(held)
                    switch section {
                    case .channels: ChannelsView(store: store, group: $group)
                    case .guide: GuideView(store: store, group: $group, held: $held)
                    case .films: FilmGroups(groups: list.films)
                    case .series: SeriesGroups(store: store, entries: list.series)
                    case .search: IPTVSearch(store: store)
                    }
                }
            } else if let error = store.error {
                LoadFailed(message: error) { store.refresh() }
            } else {
                Loading()
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            store.refresh()
            if let last = store.preferences.lastGroup { group = .named(last) }
        }
        .onChange(of: group) {
            if case .named(let name) = group { store.preferences.lastGroup = name } else { store.preferences.lastGroup = nil }
        }
        .fullScreenCover(isPresented: $settings) {
            IPTVSettings(store: store).environment(\.layoutDirection, .rightToLeft).background(.black)
        }
    }

    private func bar(_ list: IPTVList) -> some View {
        HStack(spacing: 20) {
            Text(store.playlist.name).font(.headline).lineLimit(1).frame(maxWidth: 320, alignment: .leading)
            tab("ערוצים", "tv", .channels)
            tab("לוח שידורים", "calendar", .guide)
            if !list.films.isEmpty { tab("סרטים", "film", .films) }
            if !list.series.isEmpty { tab("סדרות", "rectangle.stack", .series) }
            tab("חיפוש", "magnifyingglass", .search)
            Button { settings = true } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("סידור והגדרות")
            Spacer()
            TimelineView(.everyMinute) { Text(Programme.clock($0.date)).font(.headline.monospacedDigit()) }
        }
        .font(.callout)
        .focusSection()
    }

    private func tab(_ title: String, _ symbol: String, _ value: Section) -> some View {
        Button { section = value } label: { Label(title, systemImage: symbol) }
            .tint(section == value ? .accentColor : nil)
            .buttonStyle(.bordered)
            .accessibilityAddTraits(section == value ? .isSelected : [])
    }
}

/// A flat list row, as wide as its column.
struct RowStyle: ButtonStyle {
    var selected = false
    @Environment(\.isFocused) private var focused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(focused ? .black : .white)
            .background(focused ? .white : .white.opacity(selected ? 0.25 : 0.07), in: .rect(cornerRadius: 14))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

struct ChannelLogo: View {
    let url: URL?
    var body: some View {
        AsyncImage(url: url) { $0.resizable().scaledToFit() } placeholder: { Image(systemName: "tv").opacity(0.4) }
            .frame(width: 90, height: 56)
    }
}

private struct ChannelsView: View {
    let store: IPTVStore
    @Binding var group: IPTVStore.Group
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @FocusState private var focused: String?
    @State private var shown: Channel?
    @State private var schedule: Channel?

    var body: some View {
        let channels = store.channels(in: group, library: library)
        HStack(alignment: .top, spacing: 32) {
            ScrollView {
                LazyVStack(spacing: 10) { ForEach(groups) { category($0) } }.padding(12)
            }
            .frame(width: 400).focusSection()
            ScrollView {
                LazyVStack(spacing: 10) {
                    if channels.isEmpty { Text("אין כאן ערוצים").foregroundStyle(.secondary).padding(60) }
                    ForEach(channels) { channel in
                        Button { router.play(channel, in: channels, store: store) } label: { ChannelRow(store: store, channel: channel, isFavorite: library.isFavorite(channel.item)) }
                            .buttonStyle(RowStyle())
                            .focused($focused, equals: channel.id)
                            .contextMenu { menu(channel, channels) }
                    }
                }
                .padding(12)
            }
            .id(group).focusSection()
            ChannelDetails(store: store, channel: shown ?? channels.first).frame(width: 480)
        }
        .onChange(of: focused) { if let focused { shown = channels.first { $0.id == focused } } }
        .onChange(of: group) { shown = nil }
        .fullScreenCover(item: $schedule) { ScheduleScreen(store: store, channel: $0).environment(\.layoutDirection, .rightToLeft).background(.black) }
    }

    private var groups: [IPTVStore.Group] { [.favorites, .recents, .all] + store.groups.map(IPTVStore.Group.named) }

    private func category(_ value: IPTVStore.Group) -> some View {
        Button { group = value } label: {
            HStack {
                Text(value.title).lineLimit(1)
                Spacer()
                Text(store.channels(in: value, library: library).count, format: .number).font(.caption).opacity(0.6)
            }
        }
        .buttonStyle(RowStyle(selected: group == value))
        .contextMenu {
            if case .named(let name) = value {
                Button { store.move(name, by: -1) } label: { Label("העברה למעלה", systemImage: "arrow.up") }
                Button { store.move(name, by: 1) } label: { Label("העברה למטה", systemImage: "arrow.down") }
                Button { store.setHidden(name, true); if group == value { group = .all } } label: { Label("הסתרת הקטגוריה", systemImage: "eye.slash") }
            }
        }
    }

    @ViewBuilder private func menu(_ channel: Channel, _ channels: [Channel]) -> some View {
        let now = store.programme(on: channel, at: .now)
        if channel.canReplay(now) {
            Button { router.play(channel, in: channels, store: store, programme: now) } label: { Label("מההתחלה", systemImage: "backward.end") }
        }
        Button { schedule = channel } label: { Label(channel.archive == nil ? "לוח שידורים" : "לוח שידורים וארכיון", systemImage: "calendar") }
        Button { library.toggleFavorite(channel.item) } label: {
            if library.isFavorite(channel.item) { Label("הסרה מהמועדפים", systemImage: "star.slash") } else { Label("הוספה למועדפים", systemImage: "star") }
        }
    }
}

struct ChannelRow: View {
    let store: IPTVStore
    let channel: Channel
    var isFavorite = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            let now = store.programme(on: channel, at: context.date)
            HStack(spacing: 18) {
                Text(channel.number, format: .number.grouping(.never)).font(.caption.monospacedDigit()).opacity(0.6).frame(width: 64)
                ChannelLogo(url: channel.item.artwork)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(channel.title).font(.callout.bold()).lineLimit(1)
                        if isFavorite { Image(systemName: "star.fill").font(.caption2) }
                        if channel.archive != nil { Image(systemName: "clock.arrow.circlepath").font(.caption2).opacity(0.6).accessibilityLabel("יש ארכיון") }
                    }
                    if !now.isBlank {
                        Text(now.title).font(.caption).lineLimit(1).opacity(0.8)
                        ProgressView(value: now.progress(at: context.date))
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

private struct ChannelDetails: View {
    let store: IPTVStore
    let channel: Channel?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let channel {
                let now = store.programme(on: channel, at: .now)
                Text(channel.title).font(.title3.bold()).lineLimit(2)
                if store.hasGuide(channel) {
                    Text(now.times).font(.caption).foregroundStyle(.secondary)
                    Text(now.name).font(.headline)
                    Text(now.details).font(.caption).foregroundStyle(.secondary).lineLimit(6)
                    Divider()
                    ForEach(store.programmes(on: channel, from: now.end, to: now.end + 8 * 3600).filter { !$0.isBlank }.prefix(5), id: \.self) { next in
                        HStack(alignment: .top) {
                            Text(Programme.clock(next.start)).monospacedDigit().foregroundStyle(.secondary)
                            Text(next.title).lineLimit(1)
                        }
                        .font(.caption)
                    }
                } else {
                    switch store.guideState {
                    case .loading: Label("לוח השידורים נטען…", systemImage: "arrow.down.circle").foregroundStyle(.secondary)
                    case .failed(let reason): Text("לוח השידורים לא נטען: \(reason)").foregroundStyle(.secondary)
                    default: Text("אין לוח שידורים לערוץ הזה").foregroundStyle(.secondary)
                    }
                }
                if let archive = channel.archive { Label("ארכיון: \(archive.days) ימים", systemImage: "clock.arrow.circlepath").font(.caption) }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 20)
    }
}

/// One channel's programmes by day. What the provider kept can be played.
struct ScheduleScreen: View {
    let store: IPTVStore
    let channel: Channel
    /// Set inside the player, which changes what it plays instead of opening another one.
    var play: ((Programme?) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router
    @Environment(Library.self) private var library
    @State private var day = Calendar.current.startOfDay(for: .now)
    @FocusState private var focused: Programme?

    var body: some View {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day + 86400
        let list = store.programmes(on: channel, from: day, to: end)
        HStack(alignment: .top, spacing: 40) {
            VStack(alignment: .leading, spacing: 10) {
                Text(channel.title).font(.title3.bold()).padding(.bottom, 12)
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(guideDays(back: channel.archive?.days ?? 0), id: \.self) { value in
                            Button(Programme.day(value)) { day = value }.buttonStyle(RowStyle(selected: day == value))
                        }
                    }
                    .padding(12)
                }
            }
            .frame(width: 400).focusSection()
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(list, id: \.self) { programme in
                            ProgrammeButton(channel: channel, programme: programme, play: choose).focused($focused, equals: programme).id(programme)
                        }
                    }
                    .padding(12)
                }
                .focusSection()
                .defaultFocus($focused, list.first { $0.contains(.now) })
                .onAppear { if let now = list.first(where: { $0.contains(.now) }) { scroll.scrollTo(now, anchor: .center) } }
            }
        }
        .padding(60)
    }

    private func choose(_ programme: Programme?) {
        if let play { play(programme) } else { dismiss(); router.play(channel, in: [channel], store: store, programme: programme) }
    }
}

@MainActor func guideDays(back: Int) -> [Date] {
    let today = Calendar.current.startOfDay(for: .now)
    return (-min(back, 14)...3).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: today) }
}

/// Plays, replays or sets a reminder, depending on when the programme is.
private struct ProgrammeButton: View {
    let channel: Channel
    let programme: Programme
    /// Called with nothing for the live channel.
    let play: (Programme?) -> Void
    @State private var choice: ProgrammeChoice?

    var body: some View {
        let live = programme.contains(.now), past = programme.end <= .now
        Button { choice = ProgrammeChoice(channel: channel, programme: programme) } label: {
            HStack(spacing: 24) {
                Text(programme.times).font(.caption.monospacedDigit()).frame(width: 190, alignment: .leading)
                VStack(alignment: .leading) {
                    Text(programme.name).lineLimit(1)
                    if !programme.details.isEmpty { Text(programme.details).font(.caption2).opacity(0.7).lineLimit(1) }
                }
                Spacer()
                if live { Text("עכשיו").font(.caption.bold()) } else if past, channel.canReplay(programme) { Image(systemName: "play.circle") }
            }
            .opacity(past && !channel.canReplay(programme) ? 0.45 : 1)
        }
        .buttonStyle(RowStyle(selected: live))
        .programmeDialog($choice, play: play)
    }
}

struct ProgrammeChoice: Identifiable {
    let channel: Channel
    let programme: Programme
    var id: String { "\(channel.id) \(programme.start.timeIntervalSince1970)" }
}

private struct ProgrammeDialog: ViewModifier {
    @Binding var choice: ProgrammeChoice?
    let play: (Programme?) -> Void
    @Environment(Library.self) private var library

    func body(content: Content) -> some View {
        content.alert(choice?.programme.name ?? "", isPresented: .init(get: { choice != nil }, set: { if !$0 { choice = nil } }), presenting: choice) { choice in
            let channel = choice.channel, programme = choice.programme
            if programme.contains(.now) { Button("צפייה בשידור החי") { play(nil) } }
            if channel.canReplay(programme) { Button(programme.contains(.now) ? "מההתחלה" : "צפייה מהארכיון") { play(programme) } }
            if programme.start > .now, !programme.isBlank {
                let reminder = Reminder(item: channel.item, title: programme.title, start: programme.start)
                Button(library.reminders.contains(reminder) ? "ביטול התזכורת" : "תזכורת כשמתחיל") { library.toggleReminder(reminder) }
            }
            Button("סגירה", role: .cancel) {}
        } message: { choice in
            let programme = choice.programme
            let status = programme.end <= .now && !choice.channel.canReplay(programme) ? "\nהתוכנית כבר אינה זמינה בארכיון." : programme.start > .now && !programme.isBlank ? "\nהתזכורת תופיע רק כשהאפליקציה פתוחה." : ""
            Text("\(choice.channel.title) · \(Programme.day(programme.start)) \(programme.times)\n\(programme.details)\(status)")
        }
    }
}

extension View {
    func programmeDialog(_ choice: Binding<ProgrammeChoice?>, play: @escaping (Programme?) -> Void) -> some View { modifier(ProgrammeDialog(choice: choice, play: play)) }
}

// MARK: Films, series, search

private struct FilmGroups: View {
    let groups: [ChannelGroup]
    var body: some View {
        List(groups) { group in
            NavigationLink { GridScreen(items: group.items).navigationTitle(group.name).toolbar(.hidden, for: .tabBar) } label: {
                LabeledContent(group.name, value: group.items.count, format: .number)
            }
        }
    }
}

private struct SeriesGroups: View {
    let store: IPTVStore
    let entries: [SeriesEntry]

    var body: some View {
        let groups = Dictionary(grouping: entries, by: \.category)
        List(groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { name in
            NavigationLink { SeriesGrid(store: store, entries: groups[name] ?? []).navigationTitle(name) } label: {
                LabeledContent(name, value: groups[name]?.count ?? 0, format: .number)
            }
        }
    }
}

private struct SeriesGrid: View {
    let store: IPTVStore
    let entries: [SeriesEntry]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(CardFace.size.width), spacing: 48), count: 4), spacing: 48) {
                ForEach(entries) { entry in
                    NavigationLink { SeriesEpisodes(store: store, entry: entry) } label: { CardFace(title: entry.title, subtitle: "", artwork: entry.artwork, symbol: "rectangle.stack") }
                        .buttonStyle(.card)
                }
            }
            .padding(.vertical, 40)
        }
        .toolbar(.hidden, for: .tabBar)
    }
}

private struct SeriesEpisodes: View {
    let store: IPTVStore
    let entry: SeriesEntry
    @Environment(Router.self) private var router
    @State private var seasons: [ChannelGroup]?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let seasons {
                List(seasons) { season in
                    Section(season.name) { ForEach(season.items) { item in Button(item.title) { router.play(item, in: seasons.flatMap(\.items)) } } }
                }
            } else if let error {
                LoadFailed(message: error) { self.error = nil; attempt += 1 }
            } else { Loading() }
        }
        .navigationTitle(entry.title)
        .toolbar(.hidden, for: .tabBar)
        .task(id: attempt) {
            guard seasons == nil, let account = Xtream(store.playlist.url) else { return }
            do { seasons = try await account.episodes(of: entry) } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

private struct IPTVSearch: View {
    let store: IPTVStore
    @Environment(Router.self) private var router
    @State private var text = ""
    @State private var choice: ProgrammeChoice?

    var body: some View {
        // Capped: two letters can match tens of thousands of entries in a large list.
        let query = text.trimmingCharacters(in: .whitespaces)
        let channels = query.isEmpty ? [] : Array(store.channels.lazy.filter { $0.title.localizedCaseInsensitiveContains(query) }.prefix(60))
        let films = query.isEmpty ? [] : Array((store.list?.films ?? []).lazy.flatMap(\.items).filter { $0.title.localizedCaseInsensitiveContains(query) }.prefix(60))
        let programmes = query.count < 2 ? [] : store.search(query)
        VStack(spacing: 20) {
            TextField("חיפוש ערוץ, תוכנית או סרט", text: $text)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !channels.isEmpty { Text("ערוצים").font(.headline) }
                    ForEach(channels) { channel in
                        Button { router.play(channel, in: channels, store: store) } label: { ChannelRow(store: store, channel: channel) }.buttonStyle(RowStyle())
                    }
                    if !programmes.isEmpty { Text("בלוח השידורים").font(.headline) }
                    ForEach(programmes, id: \.programme) { entry in
                        Button { choice = ProgrammeChoice(channel: entry.channel, programme: entry.programme) } label: {
                            HStack { Text(entry.programme.title); Spacer(); Text("\(entry.channel.title) · \(Programme.day(entry.programme.start)) \(entry.programme.times)").font(.caption) }
                        }
                        .buttonStyle(RowStyle())
                    }
                    if !films.isEmpty { Text("סרטים").font(.headline) }
                    ForEach(films) { film in Button(film.title) { router.play(film, in: films) }.buttonStyle(RowStyle()) }
                    if !query.isEmpty, channels.isEmpty, programmes.isEmpty, films.isEmpty { ContentUnavailableView.search(text: query) }
                }
                .padding(12)
            }
            .focusSection()
        }
        .programmeDialog($choice) { programme in
            if let channel = choice?.channel { router.play(channel, in: [channel], store: store, programme: programme) }
        }
    }
}

// MARK: Settings

private struct IPTVSettings: View {
    let store: IPTVStore
    @Environment(Library.self) private var library
    @State private var address = ""
    @State private var badAddress = false

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section("סידור") {
                    Picker("מיון ערוצים", selection: $store.preferences.channelSort) {
                        Text("לפי הרשימה").tag(IPTVPreferences.Sort.playlist)
                        Text("לפי מספר").tag(IPTVPreferences.Sort.number)
                        Text("לפי שם").tag(IPTVPreferences.Sort.name)
                    }
                    Toggle("מיון קטגוריות לפי שם", isOn: $store.preferences.sortsGroupsByName)
                    NavigationLink("הצגת קטגוריות וסידורן") { GroupSettings(store: store) }
                }
                Section {
                    Picker("הזזת שעות", selection: $store.preferences.guideHours) {
                        ForEach(-12...12, id: \.self) { Text($0 == 0 ? "ללא" : "\u{200E}\($0 > 0 ? "+" : "")\($0)").tag($0) }
                    }
                    TextField("כתובת לוח שידורים אחר (XMLTV, לא חובה)", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .onSubmit(saveGuide)
                } header: { Text("לוח שידורים") } footer: { Text("אם השעות בלוח אינן נכונות, הזיזו אותן כאן. כתובת ריקה: הלוח של הספק.") }
                Section {
                    Button("רענון הערוצים והלוח") { store.refresh(force: true) }
                    LabeledContent("לוח שידורים", value: guideText)
                    if let expires = store.list?.expires { LabeledContent("המנוי בתוקף עד", value: expires.formatted(Date.FormatStyle(locale: Locale(identifier: "he")).day().month().year())) }
                }
            }
            .navigationTitle(store.playlist.name)
            .onAppear { address = store.playlist.guide?.absoluteString ?? "" }
            .alert("הכתובת אינה תקינה", isPresented: $badAddress) {}
        }
    }

    private var guideText: String {
        switch store.guideState {
        case .loading: "נטען…"
        case .ready: "פעיל"
        case .missing: "אין"
        case .failed(let reason): reason
        }
    }

    private func saveGuide() {
        let url = Playlist.webURL(address)
        guard address.trimmingCharacters(in: .whitespaces).isEmpty || url != nil else { badAddress = true; return }
        guard url != store.playlist.guide else { return }
        var changed = store.playlist
        changed.guide = url
        library.update(changed)
        store.replace(changed)
    }
}

private struct GroupSettings: View {
    let store: IPTVStore

    var body: some View {
        List {
            Section {
                ForEach(store.allGroups, id: \.self) { group in
                    let hidden = store.preferences.hiddenGroups.contains(group)
                    Button { store.setHidden(group, !hidden) } label: { HStack { Text(group); Spacer(); Image(systemName: hidden ? "eye.slash" : "eye") } }
                        .contextMenu {
                            Button { store.move(group, by: -1) } label: { Label("העברה למעלה", systemImage: "arrow.up") }
                            Button { store.move(group, by: 1) } label: { Label("העברה למטה", systemImage: "arrow.down") }
                        }
                }
            } footer: { Text("לחיצה מציגה או מסתירה. לחיצה ארוכה משנה את הסדר.") }
        }
        .navigationTitle("קטגוריות")
    }
}
