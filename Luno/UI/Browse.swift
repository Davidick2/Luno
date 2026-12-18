import SwiftUI

struct HomeView: View {
    private enum Tile: Identifiable {
        case liked, saved, own(Playlist), list(ReferenceList)
        var id: String {
            switch self {
            case .liked: return "liked"
            case .saved: return "saved"
            case .own(let list): return list.id.uuidString
            case .list(let list): return list.url.absoluteString
            }
        }
    }
    @EnvironmentObject private var model: AppModel
    @State private var genre: Mix?
    @State private var trending: [Track] = []
    @State private var releases = [SongCatalog.Release]()
    @State private var loading = false
    @State private var failed = false
    @State private var attempt = 0
    @State private var loaded: String?
    private var feed: String { "\(genre?.rawValue ?? "all")|\(model.online)|\(attempt)" }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { model.showDrawer = true } label: { ProfileIcon(size: 34) }
                    .buttonStyle(.plain).accessibilityLabel("Мій профіль")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        FilterPill(title: "Усе", selected: genre == nil) { genre = nil }
                        if model.online {
                            ForEach(Mix.allCases) { group in
                                FilterPill(title: group.name, selected: genre == group) { genre = group }
                            }
                        }
                    }
                }
            }.padding(.leading, 17).padding(.vertical, 6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 26) {
                    OfflineHint()
                    if let genre, model.online { genrePage(genre) } else { everything }
                }.padding(.horizontal, 17).padding(.top, 4).padding(.bottom, 24)
            }.refreshable { attempt += 1 }
        }
        .background { MusicBackdrop() }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: model.online) { if model.online, releases.isEmpty { releases = await ReleaseNews.shared.load() } }
        .task(id: feed) {
            guard model.online else { trending = []; loaded = nil; loading = false; return }
            if loaded == feed && !trending.isEmpty { return }
            let key = feed
            loading = true
            failed = false
            trending = []
            do {
                let hits = try await StreamCatalog.trending(genre: genre?.rawValue)
                try Task.checkCancellation()
                trending = hits
                loaded = key
            } catch { if !Task.isCancelled { failed = true } }
            if !Task.isCancelled { loading = false }
        }
    }

    @ViewBuilder private var everything: some View {
        shortcuts
        if model.online {
            HomeShelves()
        }
        let history = model.history
        if !history.isEmpty { RecordShelf(title: "Нещодавно з бібліотеки", items: history) }
        if model.online {
            if let first = releases.first { NewReleaseCard(release: first) }
            if releases.count > 1 {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Нове від твоїх виконавців").font(.title2.bold())
                    ForEach(releases.dropFirst().prefix(3)) { release in
                        NavigationLink { ReleaseSongs(release: release) } label: { ReleaseRow(release: release) }.buttonStyle(.plain)
                    }
                }
            }
            SpotifyShelf().shelf("Хіти 2020–2026", Array(SpotifyShelf.index.lists.dropFirst(6)))
            let saved = Array(model.visible.filter { !model.library.played.contains($0.id) }.prefix(10))
            if !saved.isEmpty { RecordShelf(title: "Ще не слухали", items: saved) }
        } else {
            let local = model.all.filter(\.local)
            if local.isEmpty { ImportPanel() } else {
                RowHeading(title: "На iPhone", count: local.count)
                TrackList(items: local)
            }
        }
    }

    @ViewBuilder private func genrePage(_ mix: Mix) -> some View {
        audius(title: "\(mix.name) · незалежні артисти")
        LosslessShelf(title: mix.name + " у Lossless", query: mix.openTerm)
        if let chart = mix.chart { ChartSongs(genre: chart, name: mix.name).id(mix) }
    }

    @ViewBuilder private func audius(title: String) -> some View {
        if loading && trending.isEmpty {
            HStack { ProgressView(); Text("Завантажую музику…").font(.subheadline) }.foregroundStyle(.secondary)
        } else if failed || trending.isEmpty {
            if !loading { RetryCatalog { attempt += 1 } }
        } else { RecordShelf(title: title, items: trending) }
    }

    /// Eight tiles in two columns: saved songs, own playlists, then the six saved ones.
    private var tiles: [Tile] {
        var all: [Tile] = [.liked]
        all += model.library.playlists.reversed().prefix(3).map { Tile.own($0) }
        if model.all.contains(where: \.local) { all.append(.saved) }
        all += SpotifyShelf.index.lists.prefix(6).map { Tile.list($0) }
        return Array(all.prefix(8))
    }

    private var shortcuts: some View {
        LazyVGrid(columns: [GridItem(.flexible(),spacing:8),GridItem(.flexible(),spacing:8)],spacing:8) {
            ForEach(tiles) { tile in
                switch tile {
                case .liked:
                    NavigationLink { SavedSongs(liked: true) } label: { Shortcut(title:"Пісні, що сподобалися") { SpecialSleeve(liked:true) } }
                case .saved:
                    NavigationLink { SavedSongs(liked: false) } label: { Shortcut(title:"На iPhone") { SpecialSleeve(liked:false) } }
                case .own(let list):
                    NavigationLink { PlaylistView(id:list.id) } label: { Shortcut(title:list.name) { PlaylistCover(list:list) } }
                case .list(let list):
                    NavigationLink { ReferenceSongs(songs:list.tracks,name:list.name,source:list.url) } label: {
                        Shortcut(title:list.name.trimmingCharacters(in:.whitespaces)) { PersonalCover(list:list) }
                    }
                }
            }
        }.buttonStyle(.plain)
    }
}

private struct Shortcut<Art: View>: View {
    let title: String
    @ViewBuilder let art: () -> Art
    var body: some View {
        HStack(spacing: 8) {
            art().frame(width:56,height:56).clipped()
            Text(title).font(.footnote.weight(.bold)).lineLimit(2).minimumScaleFactor(0.9)
                .multilineTextAlignment(.leading).padding(.trailing,6)
            Spacer(minLength:0)
        }.frame(maxWidth:.infinity,alignment:.leading)
        .background(Color.primary.opacity(0.11))
        .clipShape(RoundedRectangle(cornerRadius:5,style:.continuous)).contentShape(Rectangle())
    }
}

struct SavedSongs: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var saved = LikedSongs.shared
    @State private var session: SongSession?
    let liked: Bool
    private var title: String { liked ? "Пісні, що сподобалися" : "На iPhone" }
    var body: some View {
        let items = liked ? model.favorites : model.all.filter(\.local)
        let songs = liked ? saved.songs : []
        ScrollView {
            LazyVStack(alignment:.leading,spacing:16) {
                HStack(spacing:16) {
                    SpecialSleeve(liked: liked).frame(width:112,height:112).clipShape(RoundedRectangle(cornerRadius:6))
                    VStack(alignment:.leading,spacing:10) {
                        Text("Треків \(items.count + songs.count)").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        if !items.isEmpty { StartCollection(items:items) }
                    }
                }
                OfflineHint()
                if !songs.isEmpty {
                    HStack {
                        RowHeading(title:"З пошуку",count:songs.count)
                        if model.online {
                            Button { session = SongSession(songs:songs.shuffled(),name:title) } label: { Image(systemName:"shuffle").font(.title3).frame(width:44,height:44) }
                                .accessibilityLabel("Перемішати")
                            Button { session = SongSession(songs:songs,name:title) } label: { PlayBadge() }.accessibilityLabel("Слухати")
                        }
                    }.buttonStyle(.plain)
                    SongRows(songs:songs,name:title)
                    if !items.isEmpty { RowHeading(title:"Треки Luno",count:items.count) }
                }
                if items.isEmpty && songs.isEmpty {
                    if liked {
                        Button { model.find() } label: { Label("Знайти перші треки",systemImage:"magnifyingglass") }
                            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                        Text("Натисни плюс біля пісні, щоб зберегти її тут.").foregroundStyle(.secondary)
                    } else { ImportPanel() }
                } else { TrackList(items:items) }
            }.padding(17)
        }.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .background { MusicBackdrop() }
        .plays($session)
    }
}
struct StartCollection: View {
    @EnvironmentObject private var model: AppModel
    let items: [Track]
    /// The Drive folder is never offered as a whole, its songs are saved one by one.
    var saving = true
    var body: some View {
        let playable = items.filter(model.playable)
        HStack(spacing:13) {
            Button {
                if let first = playable.first { model.play(first, among:playable) }
            } label: {
                Image(systemName:"play.fill").font(.title3).foregroundStyle(Color(uiColor:.systemBackground))
                    .frame(width:48,height:48).background(.tint,in:Circle())
            }.accessibilityLabel("Відтворити")
            Button {
                model.playShuffled(playable)
            } label: { Image(systemName:"shuffle").font(.title3).frame(width:44,height:44) }.accessibilityLabel("Перемішати")
            if saving { SaveCollection(items:playable) }
        }.buttonStyle(.borderless).disabled(playable.isEmpty)
    }
}

struct ImportPanel: View {
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Label("Твоя музика офлайн",systemImage:"headphones").font(.headline)
            Text("Додай FLAC, ALAC, MP3 чи AAC. Для тексту вибери разом із треком однойменний файл .lrc. Копії залишаться на iPhone.").font(.subheadline).foregroundStyle(.secondary)
            ImportButton().buttonStyle(.bordered).buttonBorderShape(.capsule)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(18)
            .background(Color.primary.opacity(0.065),in:RoundedRectangle(cornerRadius:20))
    }
}

private struct RetryCatalog: View {
    let retry: () -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            Text("Не вдалося завантажити добірку Audius.").font(.subheadline)
            Button("Спробувати ще раз",action:retry).buttonStyle(.bordered)
        }
    }
}

private struct RecordShelf: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    let items: [Track]
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            NavigationLink {
                ScrollView { LazyVStack { TrackList(items:items) }.padding(17) }.navigationTitle(title)
                    .navigationBarTitleDisplayMode(.inline).background { MusicBackdrop() }
            } label: {
                HStack { Text(title).font(.title2.bold()); Spacer(); Image(systemName:"chevron.right").foregroundStyle(.secondary) }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
            ScrollView(.horizontal, showsIndicators:false) {
                LazyHStack(alignment:.top,spacing:13) {
                    ForEach(items.prefix(14)) { track in
                        let song = model.resolved(track)
                        VStack(alignment:.leading,spacing:5) {
                            Button { model.play(song,among:items) } label: {
                                VStack(alignment:.leading,spacing:8) {
                                    Cover(item:song,radius:14).frame(width:145,height:145)
                                        .overlay(alignment:.bottomTrailing) {
                                            Image(systemName:"play.fill").font(.caption.bold()).foregroundStyle(.white)
                                                .frame(width:32,height:32).background(.black.opacity(0.55),in:Circle()).padding(8)
                                        }
                                    Text(song.title).font(.subheadline.bold()).lineLimit(1)
                                }
                            }.buttonStyle(.plain)
                            Text(song.artist).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                            Text(song.source).font(.caption2.weight(.semibold)).foregroundStyle(.tint)
                        }.frame(width:145,alignment:.leading)
                            .contextMenu {
                                Button { model.like(song) } label: {
                                    Label(model.library.likes.contains(song.id) ? "Прибрати з улюблених" : "До улюблених",systemImage:"heart")
                                }
                                Button { model.enqueue(song,next:true) } label: { Label("Відтворити далі",systemImage:"text.insert") }
                                Button { model.find(song.artist) } label: { Label("Пошук виконавця",systemImage:"magnifyingglass") }
                            }
                    }
                }
            }
        }
    }
}

private struct MixView: View {
    @EnvironmentObject private var model: AppModel
    let mix: Mix
    @State private var results: [Track] = []
    @State private var loading = true
    @State private var attempt = 0

    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:20) {
                Text(mix.name).font(.largeTitle.bold()).frame(maxWidth:.infinity,minHeight:120,alignment:.bottomLeading)
                if !model.online { OfflineHint() }
                if let chart = mix.chart { ChartSongs(genre:chart,name:mix.name) }
                LosslessShelf(title:mix.name + " у Lossless",query:mix.openTerm)
                if model.online {
                    HStack {
                        VStack(alignment:.leading,spacing:3) {
                            RowHeading(title:"Незалежні артисти")
                            Text("Audius · MP3 · грає у фоні").font(.caption).foregroundStyle(.secondary)
                        }
                        StartCollection(items:results)
                    }
                    if loading { ProgressView() }
                    else if results.isEmpty { RetryCatalog { attempt += 1 } }
                    else { TrackList(items:results) }
                }
            }.padding(17)
        }
        .background {
            ZStack(alignment:.top) {
                MusicBackdrop()
                LinearGradient(colors:[mix.tile,mix.tile.opacity(0)],startPoint:.top,endPoint:.bottom).frame(height:300)
            }.ignoresSafeArea()
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id:"\(attempt)-\(model.online)") {
            guard model.online else { results = []; return }
            loading = true
            let hits = try? await StreamCatalog.trending(genre:mix.rawValue)
            if !Task.isCancelled { results = hits ?? []; loading = false }
        }
    }
}
struct SearchView: View {
    @EnvironmentObject private var model: AppModel
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var remote: [Track] = []
    @State private var publicHits: [Track] = []
    @State private var searching = false
    @State private var loading = false
    @State private var publicError = false
    @State private var failure: String?
    @State private var retry = 0
    @State private var area = 0
    @State private var publicKey = ""
    @State private var serverKey = ""

    private var term: String { model.searchQuery.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var key: String { "\(term)|\(model.online)|\(area)|\(retry)" }
    private var isLink: Bool { term.contains("://") || term.hasPrefix("spotify:") }
    private var local: [Track] {
        LibraryGroup.matching(model.visible,query:term)
    }
    private let areas = [(0,"Усе"),(5,"Lossless"),(2,"Бібліотека"),(1,"Онлайн"),(3,"Сервіси")]

    var body: some View {
        VStack(spacing:10) {
            LunoHeader(title:"Пошук") { EmptyView() }.frame(minHeight:44)
            HStack(spacing:10) {
                Image(systemName:"magnifyingglass").font(.headline)
                TextField("Що ви хочете послухати?",text:$model.searchQuery,prompt:Text("Що ви хочете послухати?").foregroundColor(.black.opacity(0.68)))
                    .focused($focused).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .submitLabel(.search).onSubmit { focused = false }
                if !model.searchQuery.isEmpty {
                    Button { model.searchQuery = ""; focused = true } label: { Image(systemName:"xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Очистити пошук")
                }
            }.padding(.horizontal,14).frame(minHeight:49)
                .foregroundStyle(.black).tint(.black).background(.white,in:RoundedRectangle(cornerRadius:6))
                .overlay { if scheme == .light { RoundedRectangle(cornerRadius:6).stroke(Color.primary.opacity(0.2)) } }
            if !term.isEmpty || area != 0 {
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:8) {
                        ForEach(areas,id:\.0) { entry in
                            FilterPill(title:entry.1,selected:area == entry.0) { area = entry.0; focused = false }
                        }
                    }
                }
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:16) {
                    OfflineHint()
                    if area == 5 && model.online {
                        if !isLink { sites; LosslessGrid(query:term) }
                    } else if term.isEmpty {
                        suggestions
                    } else {
                        results
                    }

                    if model.online && area != 2 && isLink {
                        if let link = PlaylistLink(term) { SpotifyShelf.linked(link) }
                        else if let url = URL(string:term), DirectAudio.accepts(url) { DirectAudio(url:url).id(url) }
                        else { Text("Встав посилання Spotify або пряме HTTPS-посилання на власний FLAC, M4A, AAC, MP3 чи WAV без параметрів.").font(.subheadline) }
                    }
                    if model.online && !isLink && area == 3 {
                        OnlineDiscoveryView(query:term) { model.yieldToCatalog() }
                    }
                }.padding(.bottom,25)
            }
            .scrollDismissesKeyboard(.immediately)
        }.padding(.horizontal,17)
            .toolbar(.hidden,for:.navigationBar).background { MusicBackdrop() }
            .task(id:key) { await searchPublic() }
            .task(id:key + (model.account?.scope ?? "") + (model.subsonic?.scope ?? "")) { await searchServers() }
            .onChange(of:model.searchQuery) { _,_ in if model.selectedTab != 2 { area = 0 } }
            .onChange(of:model.online) { _,online in if !online { area = 0 } }
    }

    private var sites: some View {
        NavigationLink { SiteHub(title:term) } label: {
            HStack(spacing:12) {
                Image(systemName:"arrow.down.circle.fill").font(.title2).foregroundStyle(.tint)
                VStack(alignment:.leading,spacing:3) {
                    Text("Завантажити файл із сайту").font(.body.weight(.semibold))
                    Text("Bandcamp, Internet Archive, Jamendo, NCS та інші").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength:0)
                Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }.frame(minHeight:48).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var suggestions: some View {
        if area == 2 || !model.online {
            if model.visible.isEmpty { ImportPanel() } else { TrackList(items:model.visible) }
        } else if area != 3 {
            RowHeading(title:"Переглянути все")
            LazyVGrid(columns:[GridItem(.flexible(),spacing:14),GridItem(.flexible())],spacing:14) {
                NavigationLink { CatalogBrowser() } label: { GenreTile(title:"Каталог",tint:Color(hex:"5038A0"),symbol:"music.note.list") }
                NavigationLink { RadioView() } label: { GenreTile(title:"Радіо наживо",tint:Color(hex:"AF2896"),symbol:"dot.radiowaves.left.and.right") }
                Button { area = 5 } label: { GenreTile(title:"Lossless без підписки",tint:Color(hex:"E8115B"),symbol:"waveform") }
                NavigationLink { ServerLibrary(drive:true) } label: { GenreTile(title:"Google Drive",tint:Color(hex:"1E5AA8"),symbol:"externaldrive.fill") }
                NavigationLink { ServerLibrary() } label: { GenreTile(title:"Мій сервер",tint:Color(hex:"006450"),symbol:"server.rack") }
                NavigationLink { SiteHub(title:"") } label: { GenreTile(title:"Завантажити музику",tint:Color(hex:"1E3264"),symbol:"arrow.down.circle.fill") }
                ForEach(Mix.allCases) { mix in
                    NavigationLink { MixView(mix:mix) } label: { MixTile(mix:mix) }
                }
            }.buttonStyle(.plain)
            SpotifyShelf().shelf("Хіти 2020–2026",Array(SpotifyShelf.index.lists.dropFirst(6)))
            if model.servers.connected { serverResults }
        }
    }

    @ViewBuilder private var results: some View {
        let targets = SpotifyShelf.targets(term)
        let matches = area == 2 ? local : Recording.results(local,targets:targets)
        let publicHits = publicKey == key ? self.publicHits : []
        if area <= 1 && term.count >= 2 && !isLink {
            if model.online { CatalogSongs(query:term) } else { SpotifyShelf(query:term) }
        }
        if area == 0 || area == 2 || !model.online {
            if !matches.isEmpty {
                RowHeading(title:"У бібліотеці",count:matches.count)
                TrackList(items:matches)
            } else if area == 2 || !model.online {
                Text("У бібліотеці збігів немає.").foregroundStyle(.secondary)
            }
        }
        if model.online && area <= 1 && !isLink {
            if term.count >= 2 { LosslessShelf(title:"Lossless за запитом",query:term) }
            if model.drive?.folder != nil {
                let words = Recording.words(term).split(separator:" ").map(String.init)
                let own = words.isEmpty ? [] : Array(ServerLibrary.select(ServerIndex.drive.tracks,words).prefix(20))
                if !own.isEmpty { RowHeading(title:"На Google Drive",count:own.count); TrackList(items:own) }
            }
            if model.servers.connected { serverResults }
            if publicError { RetryCatalog { retry += 1 } }
            if !publicHits.isEmpty {
                VStack(alignment:.leading,spacing:3) {
                    RowHeading(title:"Незалежні артисти")
                    Text("Audius · MP3 · грає у фоні").font(.caption).foregroundStyle(.secondary)
                }
                TrackList(items:area == 0 ? Array(publicHits.prefix(8)) : publicHits)
            }
            if term.count >= 2 { MoreOpenMusic(query:term) }
        }
    }

    @ViewBuilder private var serverResults: some View {
        HStack { RowHeading(title:model.servers.name); if loading { ProgressView() } }
        if remote.isEmpty && !loading && failure == nil {
            Text("Немає записів за цим запитом.").font(.footnote).foregroundStyle(.secondary)
        }
        if let failure {
            Text(failure).font(.footnote).foregroundStyle(.secondary)
            Button("Спробувати ще раз") { retry += 1 }
        }
        TrackList(items:serverKey == key ? remote : [])
    }

    private func searchPublic() async {
        publicHits = []; publicError = false; searching = false
        let text = term
        let requestKey = key
        guard !isLink, model.online, area <= 1, !text.isEmpty else { return }
        searching = true
        do {
            try await Task.sleep(for:.milliseconds(380))
            let targets = SpotifyShelf.targets(text)
            let items: [Track]
            if targets.count == 1, let song = targets.first {
                items = try await StreamCatalog.find(song,using:StreamCatalog.search)
            } else {
                items = Recording.results(try await StreamCatalog.search(text),targets:targets)
            }
            try Task.checkCancellation()
            guard requestKey == key else { return }
            publicHits = items
            publicKey = requestKey
        } catch { if !Task.isCancelled { publicError = true } }
        if !Task.isCancelled { searching = false }
    }

    private func searchServers() async {
        remote = []; failure = nil; loading = false
        guard !isLink, model.online, area <= 1, model.servers.connected else { return }
        let text = term
        let requestKey = key
        loading = true
        do {
            try await Task.sleep(for:.milliseconds(280))
            let targets = SpotifyShelf.targets(text)
            let items = try await model.servers.lookup(targets.first?.title ?? text)
            try Task.checkCancellation()
            guard requestKey == key else { return }
            remote = Recording.results(items.tracks,targets:targets)
            serverKey = requestKey
            if !items.failed.isEmpty { failure = items.note }
        } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        if !Task.isCancelled { loading = false }
    }
}

/// Songs under free licences and radio stations with this name.
private struct MoreOpenMusic: View {
    let query: String
    @State private var songs = [Track]()
    @State private var stations = [Track]()
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            if !songs.isEmpty {
                VStack(alignment:.leading,spacing:3) {
                    RowHeading(title:"Вільні ліцензії")
                    Text("Jamendo · MP3 · грає у фоні").font(.caption).foregroundStyle(.secondary)
                }
                TrackList(items:Array(songs.prefix(8)))
            }
            if !stations.isEmpty {
                RowHeading(title:"Радіо")
                TrackList(items:Array(stations.prefix(5)))
            }
        }
        .task(id:query) {
            songs = []
            try? await Task.sleep(for:.milliseconds(700))
            guard !Task.isCancelled else { return }
            let open = (try? await OpenJamendo.search(query)) ?? []
            if !Task.isCancelled { songs = open }
        }
        // A slow music catalogue must not hold back a station that has already answered.
        .task(id:query) {
            stations = []
            try? await Task.sleep(for:.milliseconds(700))
            guard !Task.isCancelled else { return }
            let air = (try? await RadioBrowser.shared.search(query)) ?? []
            if !Task.isCancelled { stations = air }
        }
    }
}
