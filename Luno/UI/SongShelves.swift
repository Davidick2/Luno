import SwiftUI

// Shelves and pages of the own catalogue: popular songs, hits, new releases, personal mixes and similar music.

/// Square sleeves in a row. A tap plays the whole shelf from that song.
struct SongShelf: View {
    let title: String
    var note = ""
    let songs: [SongReference]
    @State private var session: SongSession?
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            NavigationLink { SongListPage(title:title,note:note,songs:songs) } label: {
                HStack { Text(title).font(.title2.bold()); Spacer(); Image(systemName:"chevron.right").foregroundStyle(.secondary) }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            ScrollView(.horizontal,showsIndicators:false) {
                LazyHStack(alignment:.top,spacing:13) {
                    ForEach(Array(songs.prefix(20).enumerated()),id:\.offset) { place,song in
                        Button { session = SongSession(songs:songs,index:place,name:title) } label: {
                            VStack(alignment:.leading,spacing:6) {
                                SongCover(song:song).frame(width:140,height:140)
                                Text(song.title).font(.subheadline.bold()).lineLimit(1)
                                Text(song.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }.frame(width:140,alignment:.leading)
                        }.buttonStyle(.plain).accessibilityLabel("Слухати \(song.title), \(song.artist)")
                    }
                }
            }
        }.plays($session)
    }
}

/// A long list that grows while it is scrolled.
struct SongListPage: View {
    let title: String
    var note = ""
    let songs: [SongReference]
    @EnvironmentObject private var model: AppModel
    @State private var shown = 60
    @State private var session: SongSession?
    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:12) {
                HStack(alignment:.top) {
                    VStack(alignment:.leading,spacing:4) {
                        Text(title).font(.title2.bold())
                        Text(note.isEmpty ? "Пісень \(songs.count)" : "\(note) · пісень \(songs.count)").font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { session = SongSession(songs:Array(songs.shuffled().prefix(500)),name:title) } label: { Image(systemName:"shuffle").font(.title3).frame(width:44,height:50) }
                        .accessibilityLabel("Перемішати")
                    Button { session = SongSession(songs:Array(songs.prefix(500)),name:title) } label: { PlayBadge() }.accessibilityLabel("Слухати")
                }.buttonStyle(.plain).disabled(songs.isEmpty || !model.online)
                OfflineHint()
                PagedRows(songs:songs,name:title,shown:$shown)
            }.padding(17)
        }
        .background { MusicBackdrop() }.navigationBarTitleDisplayMode(.inline).plays($session)
    }
}

private struct PagedRows: View {
    let songs: [SongReference]
    let name: String
    @Binding var shown: Int
    @EnvironmentObject private var model: AppModel
    @State private var session: SongSession?
    var body: some View {
        let page = Array(songs.prefix(shown))
        let copies = SongIndex.localMatches(model.all,songs:page)
        ForEach(Array(page.enumerated()),id:\.offset) { place,song in
            ReferenceRow(song:song,copy:copies[song.id],start:{
                let first = max(0,place - 100)
                session = SongSession(songs:Array(songs[first..<min(songs.count,first + 500)]),index:place - first,name:name)
            })
            .onAppear { if place == shown - 1, shown < songs.count { shown += 60 } }
        }
        .plays($session)
    }
}

/// The catalogue with filters by language, genre and year.
struct CatalogBrowser: View {
    @EnvironmentObject private var model: AppModel
    @State private var language: String? = "ru"
    @State private var genre: SongGenre?
    @State private var year: Int?
    @State private var order = SongVault.Order.popular
    @AppStorage("luno.catalog.onlyPlayable") private var only = true
    @State private var songs = [SongReference]()
    @State private var counts = SongVault.Counts()
    @State private var shown = 60
    @State private var session: SongSession?
    private var choice: String { "\(language ?? "")|\(genre?.rawValue ?? "")|\(year ?? 0)|\(order.rawValue)|\(only)" }

    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:12) {
                Text("Можна слухати повністю \(counts.playable): кирилицею \(counts.russian), англійською \(counts.english). Ще \(counts.songs - counts.playable) відомих пісень поки без дозволеного аудіоджерела.")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("Доступно для прослуховування",isOn:$only).font(.subheadline.weight(.semibold))
                HStack(spacing:8) {
                    FilterPill(title:"Російські",selected:language == "ru") { language = "ru" }
                    FilterPill(title:"Англійські",selected:language == "en") { language = "en" }
                    FilterPill(title:"Усі",selected:language == nil) { language = nil }
                }
                ScrollView(.horizontal,showsIndicators:false) { HStack(spacing:10) {
                    Picker("Жанр",selection:$genre) {
                        Text("Усі жанри").tag(SongGenre?.none)
                        ForEach(SongGenre.allCases) { Text($0.name).tag(SongGenre?.some($0)) }
                    }
                    Picker("Рік",selection:$year) {
                        Text("Усі роки").tag(Int?.none)
                        ForEach(Array((2000...max(2026,Calendar.current.component(.year,from:Date()))).reversed()),id:\.self) { Text(String($0)).tag(Int?.some($0)) }
                    }
                    Picker("Порядок",selection:$order) { ForEach(SongVault.Order.allCases) { Text($0.rawValue).tag($0) } }
                }.pickerStyle(.menu).buttonStyle(.bordered).fixedSize() }
                HStack {
                    RowHeading(title:"Пісні",count:songs.count)
                    Button { start(songs.shuffled(),0) } label: { Image(systemName:"shuffle").font(.title3).frame(width:44,height:50) }.accessibilityLabel("Перемішати")
                    Button { start(songs,0) } label: { PlayBadge() }.accessibilityLabel("Слухати")
                }.buttonStyle(.plain).disabled(songs.isEmpty || !model.online)
                OfflineHint()
                PagedRows(songs:songs,name:"Каталог",shown:$shown)
                Text("Звук · Audius і Jamendo (Creative Commons), грає у фоні. Відомості · Deezer, Jamendo та набір MTG-Jamendo (CC BY-NC-SA 4.0).")
                    .font(.caption2).foregroundStyle(.secondary)
            }.padding(17)
        }
        .background { MusicBackdrop() }.navigationTitle("Каталог").navigationBarTitleDisplayMode(.inline).plays($session)
        .task(id:choice) {
            if counts.songs == 0 { counts = await SongVault.shared.counts() }
            let found = await SongVault.shared.list(language:language,genre:genre,year:year,order:order,playable:only)
            if !Task.isCancelled { songs = found; shown = 60 }
        }
    }

    private func start(_ list: [SongReference],_ index: Int) { session = SongSession(songs:Array(list.prefix(500)),index:index,name:"Каталог") }
}

/// Everything on the home screen that comes from the catalogue and from the listener's own habits.
struct HomeShelves: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var diary = ListeningDiary.shared
    @State private var mixes = [Taste.Mix]()
    /// Songs of the own playlists and the liked ones that really have sound now.
    @State private var mine = [SongReference]()
    @State private var total = 0

    var body: some View {
        VStack(alignment:.leading,spacing:26) {
            if mine.isEmpty { start } else { SongShelf(title:"Твої пісні, які вже грають",note:"Із твоїх плейлистів та улюблених",songs:mine) }
            NativeMusicShelf()
            if !mixes.isEmpty { personal }
            let recent = diary.recent.filter { model.sourceState(of:$0) == .ready }
            if !recent.isEmpty { SongShelf(title:"Нещодавно слухали",songs:Array(recent.prefix(60))) }
            HStack(spacing:14) {
                NavigationLink { RadioView() } label: { GenreTile(title:"Радіо з хітами",tint:Color(hex:"AF2896"),symbol:"dot.radiowaves.left.and.right") }
                NavigationLink { OpenMusicPage() } label: { GenreTile(title:"Незалежна музика",tint:Color(hex:"5038A0"),symbol:"music.note.list") }
            }.buttonStyle(.plain)
        }
        .task(id:"\(model.online)|\(model.sources)") { await load() }
    }

    /// Honest start: the names are here, the sound needs a source.
    private var start: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Твої плейлисти").font(.title2.bold())
            VideoReleases(ids:VideoIndex.homeIDs)
            Text("У добірках \(total) пісень. Для прослуховування у фоні та без мережі додай аудіофайли з iPhone, Google Drive або свого сервера.")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack(spacing:10) {
                NavigationLink { SourcesView() } label: { Text("Під’єднати музику").frame(minHeight:30) }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                Button("Додати файли") { model.showImporter = true }.buttonStyle(.bordered)
            }.font(.subheadline.bold())
        }.padding(16).frame(maxWidth:.infinity,alignment:.leading).background(Color.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:12))
    }

    private var personal: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Мікси для тебе").font(.title2.bold())
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(alignment:.top,spacing:13) {
                    ForEach(mixes) { mix in
                        NavigationLink { SongListPage(title:mix.name,note:mix.note,songs:mix.songs) } label: {
                            VStack(alignment:.leading,spacing:6) {
                                MixSleeve(songs:mix.songs).frame(width:150,height:150)
                                Text(mix.name).font(.subheadline.bold())
                                Text(mix.note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }.frame(width:150,alignment:.leading)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func load() async {
        guard model.online else { return }
        let own = SpotifyShelf.own
        total = own.count
        var seen = Set<String>(), plays = [(artist: String,count: Int)]()
        for week in (model.library.weeklyPlays ?? [:]).values {
            for (id,count) in week { if let item = model.library.tracks[id] { plays.append((artist:item.artist,count:count)) } }
        }
        let ready = (LikedSongs.shared.songs + own).filter { model.sourceState(of:$0) == .ready && seen.insert(PlaylistAudit.name($0)).inserted }
        let taste = Taste.read(diary:Array(diary.entries.values),liked:LikedSongs.shared.songs,followed:FollowedArtists.shared.names,plays:plays,
                               lists:SpotifyShelf.index.lists.prefix(6).flatMap(\.tracks))
        let day = Int(Date().timeIntervalSince1970 / 86_400)
        mixes = await Task.detached(priority:.utility) { taste.own(ready,day:day) }.value
        mine = taste.sorted(ready)
    }
}

/// A selection of verified artist uploads with full native streams.
private struct NativeMusicShelf: View {
    private struct Release: Sendable {
        let id: String
        let artist: String
        let title: String
        let seconds: Double
    }
    private static let releases = [
        Release(id:"y8NWZ",artist:"Alina Baraz",title:"More Than Enough",seconds:152),
        Release(id:"w7yl5",artist:"Alina Baraz",title:"To Me",seconds:257),
        Release(id:"K7vE9",artist:"ODESZA",title:"Say My Name (feat. Zyra)",seconds:263),
        Release(id:"Q0Ob4",artist:"ODESZA",title:"Higher Ground (feat. Naomi Wild)",seconds:215),
        Release(id:"PkrZN",artist:"Alina Baraz",title:"Alone With You",seconds:226),
        Release(id:"G0wyE",artist:"Skrillex",title:"Kliptown Empyrean",seconds:226)
    ]
    @EnvironmentObject private var model: AppModel
    @State private var songs: [Track] = []

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if !songs.isEmpty {
                HStack {
                    VStack(alignment:.leading,spacing:4) {
                        Text("Грає у фоні").font(.title2.bold())
                        Text("Відкриті релізи · Audius").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { if let track = songs.first { model.play(track,among:songs) } } label: {
                        Image(systemName:"play.circle.fill").font(.largeTitle).accessibilityLabel("Слухати добірку")
                    }.buttonStyle(.plain)
                }
                ForEach(songs) { TrackRow(track:$0,collection:songs) }
            }
        }
        .task(id:model.online) {
            let releases = Self.releases
            let saved = releases.compactMap { model.library.tracks["audius-" + $0.id] }.filter(\.local)
            songs = saved
            guard model.online, OpenSources.enabled("Audius") else { return }
            let live = await withTaskGroup(of:(Int,Track?).self) { group in
                for (i, release) in releases.enumerated() {
                    group.addTask {
                        let track = try? await StreamCatalog.verifiedTrack(id:release.id,artist:release.artist,title:release.title,seconds:release.seconds)
                        return (i,track)
                    }
                }
                var hits: [(Int,Track)] = []
                for await (i,track) in group { if let track { hits.append((i,track)) } }
                return hits.sorted { $0.0 < $1.0 }.map { $0.1 }
            }
            guard !Task.isCancelled else { return }
            songs = live + saved.filter { old in !live.contains { $0.id == old.id } }
        }
    }
}

/// Music of independent artists that may be streamed freely. It has a page of its own and no place among the listener's favourites.
struct OpenMusicPage: View {
    @State private var fresh = [SongReference]()
    @State private var russian = [SongReference]()
    @State private var english = [SongReference]()
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:26) {
                Text("Повні записи незалежних виконавців з Audius, Jamendo та Internet Archive. Відомих хітів тут немає.").font(.subheadline).foregroundStyle(.secondary)
                if !english.isEmpty { SongShelf(title:"Англійською",note:"Грають у фоні",songs:english) }
                if !russian.isEmpty { SongShelf(title:"Кирилицею",note:"Грають у фоні",songs:russian) }
                if !fresh.isEmpty { SongShelf(title:"Найновіші",note:"Грають у фоні",songs:fresh) }
                LosslessShelf()
                NavigationLink { CatalogBrowser() } label: { GenreTile(title:"Увесь каталог",tint:Color(hex:"5038A0"),symbol:"music.note.list") }.buttonStyle(.plain)
            }.padding(17)
        }
        .background { MusicBackdrop() }.navigationTitle("Незалежна музика").navigationBarTitleDisplayMode(.inline)
        .task {
            guard english.isEmpty else { return }
            english = await SongVault.shared.list(language:"en",limit:200)
            russian = await SongVault.shared.list(language:"ru",limit:200)
            fresh = await SongVault.shared.list(order:.fresh,limit:150)
        }
    }
}

/// Four real sleeves of the mix.
private struct MixSleeve: View {
    let songs: [SongReference]
    var body: some View {
        let four = Array(songs.filter { $0.image != nil }.prefix(4))
        if four.count == 4 {
            VStack(spacing:0) {
                ForEach(0..<2,id:\.self) { row in
                    HStack(spacing:0) { ForEach(0..<2,id:\.self) { column in SongCover(song:four[row * 2 + column]) } }
                }
            }.clipShape(RoundedRectangle(cornerRadius:8,style:.continuous))
        } else { PlainSleeve() }
    }
}

/// Artists and songs close to the one that plays.
struct SimilarMusic: View {
    let artist: Int
    let song: String
    @EnvironmentObject private var model: AppModel
    @State private var artists = [SongCatalog.Artist]()
    @State private var songs = [SongReference]()
    var body: some View {
        VStack(spacing:18) {
            if !songs.isEmpty {
                VStack(alignment:.leading,spacing:8) {
                    HStack {
                        Text("Схожі пісні").font(.headline)
                        Spacer()
                        Button("Слухати всі") { model.listen(SongSession(songs:songs,name:"Схоже · \(song)")) }.font(.footnote.bold()).foregroundStyle(Color.accentColor)
                    }
                    ForEach(Array(songs.prefix(5).enumerated()),id:\.offset) { place,item in
                        Button { model.listen(SongSession(songs:songs,index:place,name:"Схоже · \(song)")) } label: {
                            HStack(spacing:12) {
                                SongCover(song:item).frame(width:46,height:46)
                                VStack(alignment:.leading,spacing:3) {
                                    Text(item.title).font(.body.weight(.medium)).lineLimit(1)
                                    Text(item.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer(minLength:0)
                            }.contentShape(Rectangle())
                        }
                    }
                }.buttonStyle(.plain).padding(16).playerCard()
            }
            if !artists.isEmpty {
                VStack(alignment:.leading,spacing:12) {
                    Text("Схожі виконавці").font(.headline).padding(.horizontal,16)
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack(alignment:.top,spacing:14) {
                            ForEach(Array(artists.enumerated()),id:\.offset) { _,item in
                                Button {
                                    model.find(item.name)
                                    model.catalog.open = false
                                    model.showPlayer = false
                                } label: {
                                    VStack(spacing:8) {
                                        RemoteCover(url:item.picture_medium.flatMap { URL(string:$0) },radius:45).frame(width:90,height:90)
                                        Text(item.name).font(.footnote.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center)
                                    }.frame(width:96)
                                }.accessibilityLabel("Пісні \(item.name)")
                            }
                        }.padding(.horizontal,16)
                    }
                }.buttonStyle(.plain).padding(.vertical,16).playerCard()
            }
        }
        .task(id:artist) {
            guard model.online else { return }
            let key = Recording.words(song)
            let found = (try? await SongCatalog.station(artist)) ?? []
            guard !Task.isCancelled else { return }
            songs = found.filter { Recording.words($0.title) != key }
            let near = (try? await SongCatalog.load("artist/\(artist)/related?limit=12",as:SongCatalog.Page<SongCatalog.Artist>.self).data) ?? []
            if !Task.isCancelled { artists = near }
        }
    }
}

/// Songs of the catalogue and of the library that were played lately.
struct HistoryPage: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var diary = ListeningDiary.shared
    @State private var shown = 60
    var body: some View {
        let songs = diary.recent, tracks = model.history
        ScrollView {
            LazyVStack(alignment:.leading,spacing:12) {
                if !songs.isEmpty { PagedRows(songs:songs,name:"Нещодавні",shown:$shown) }
                if !tracks.isEmpty {
                    RowHeading(title:"З бібліотеки",count:tracks.count)
                    TrackList(items:tracks)
                }
            }.padding(17)
        }
        .background { MusicBackdrop() }
        .overlay { if songs.isEmpty && tracks.isEmpty { Text("Тут з’являться пісні, які ти слухав.").foregroundStyle(.secondary) } }
        .navigationTitle("Нещодавні").navigationBarTitleDisplayMode(.inline)
    }
}
