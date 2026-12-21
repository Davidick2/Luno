import SwiftUI

struct SongReference: Codable, Identifiable {
    let title, artist, link: String
    let suffix: Int
    var durationMS: Int? = nil
    var cover: String? = nil
    var image: String? = nil
    var deezer: Int? = nil
    /// The catalogue knows the song, but no whole recording of it.
    var unavailable: Bool? = nil
    /// The permitted source that has the whole sound, see `SongSource`.
    var open: String? = nil
    var isrc: String? = nil
    var album: String? = nil
    func artwork(large: Bool) -> URL? {
        if let image {
            let sized = image.replacingOccurrences(of:"100x100bb",with:large ? "600x600bb" : "200x200bb")
                .replacingOccurrences(of:"/500x500-",with:large ? "/1000x1000-" : "/250x250-")
                .replacingOccurrences(of:"&width=300",with:large ? "&width=600" : "&width=300")
            guard let url = URL(string:sized), url.scheme == "https", url.user == nil, url.port == nil,
                  let host = url.host?.lowercased(), host.hasSuffix(".mzstatic.com") || host == "cdn-images.dzcdn.net" ||
                    host == "usercontent.jamendo.com" || StreamCatalog.contentURL(url) else { return nil }
            return url
        }
        guard let cover, cover.range(of:"^[0-9a-f]{24}$",options:.regularExpression) != nil else { return nil }
        return URL(string:"https://i.scdn.co/image/ab67616d0000" + (large ? "b273" : "1e02") + cover)
    }
    var seconds: Double { Double(durationMS ?? 0) / 1000 }
    var id: String { link }
    var url: URL? {
        if suffix == -1 { return URL(string:link) }
        guard SpotifyShelf.index.suffixes.indices.contains(suffix) else { return nil }
        return URL(string: link + SpotifyShelf.index.suffixes[suffix])
    }
    var key: String { Recording.words(artist + " " + title) }
}

struct ReferenceList: Decodable, Identifiable {
    let name: String
    let url: URL
    let tracks: [SongReference]
    var coverURL: URL? = nil
    var id: URL { url }
}

struct SongIndex: Decodable {
    let suffixes: [String]
    let lists: [ReferenceList]
    static func recordingKey(_ artist:String,_ title:String) -> String {
        Recording.key(artist,title)
    }
    static func prefer(_ a:Track,to b:Track) -> Bool {
        if a.audio.rank != b.audio.rank { return a.audio.rank > b.audio.rank }
        if a.local != b.local { return a.local }
        if a.canDownload != b.canDownload { return a.canDownload }
        return (a.audio.bitrate ?? 0) > (b.audio.bitrate ?? 0)
    }
    static func localMatches(_ tracks:[Track],songs:[SongReference],server:[Track] = []) -> [String:Track] {
        let pool = tracks.filter(\.local) + server
        guard !pool.isEmpty else { return [:] }
        let known = Dictionary(grouping:pool) { recordingKey($0.artist,$0.title) }, book = OwnBook.of(pool)
        var result = [String:Track]()
        for song in songs {
            let same = (known[recordingKey(song.artist,song.title)] ?? []).filter { Recording.compatible(song.seconds,$0.duration) }
            result[song.id] = (same + book.matches(song)).sorted { prefer($0,to:$1) }.first
        }
        return result
    }
    static func load() -> Self {
        guard let file = Bundle.main.url(forResource:"Playlists",withExtension:"json"),
              let data = try? Data(contentsOf:file),
              let index = try? JSONDecoder().decode(Self.self,from:data),
              index.lists.allSatisfy({ list in list.tracks.allSatisfy { index.suffixes.indices.contains($0.suffix) } })
        else { return Self(suffixes:[],lists:[]) }
        return index
    }
}

/// A local reference to an item. Discard link sharing parameters before doing anything with it.
struct PlaylistLink {
    let kind: String
    let code: String
    var canonical: String { "https://open.spotify.com/\(kind)/\(code)" }
    init?(_ text: String) {
        var parts: [String]
        if text.hasPrefix("spotify:") {
            parts = text.split(separator:":",omittingEmptySubsequences:false).dropFirst().map(String.init)
        } else {
            guard let url = URLComponents(string:text), url.scheme == "https",
                  url.host?.lowercased() == "open.spotify.com", url.port == nil,
                  url.user == nil, url.password == nil else { return nil }
            parts = url.percentEncodedPath.split(separator:"/").map(String.init)
            if let lang = parts.first, lang.range(of:#"^intl-[a-zA-Z]{2}$"#,options:.regularExpression) != nil {
                parts.removeFirst()
            }
        }
        guard parts.count == 2, ["playlist","track"].contains(parts[0]), parts[1].utf8.count == 22,
              parts[1].range(of:#"^[a-zA-Z0-9]{22}$"#,options:.regularExpression) != nil else { return nil }
        kind = parts[0]
        code = parts[1]
    }
}

struct SpotifyShelf: View {
    @EnvironmentObject private var model: AppModel
    nonisolated static let index = SongIndex.load()
    nonisolated static let requested = [
        SongReference(title:"Murder on My Mind",artist:"YNW Melly",link:"https://open.spotify.com/track/7eBqSVxrzQZtK2mmgRG6lC?utm_source=openai&utm_medium=chatgpt&go=1&nap_web=1&request_id=cfd9d9ac-35f0-4802-85a6-1f4e944ffcb4",suffix:-1,durationMS:268434,cover:"0f5397dc6aa91374897182e0"),
        SongReference(title:"Lucid Dreams",artist:"Juice WRLD",link:"https://open.spotify.com/track/285pBltuF7vW8TeWk8hdRR?utm_source=openai&utm_medium=chatgpt&go=1&nap_web=1&request_id=8b8364d0-63e8-42b2-a5d4-0a1398d8bbf2",suffix:-1,cover:"f7db43292a6a99b21b51d5b4"),
        SongReference(title:"Розовое вино",artist:"Eldzhey, FEDUK",link:"https://open.spotify.com/track/2gcFOhxQOqAx1OABnxvUZ4?utm_source=openai&utm_medium=chatgpt&go=1&nap_web=1&request_id=8cb1101b-e376-40f6-8257-e48a3c7cddbe",suffix:-1,cover:"2edee723caf914084593d5bf")
    ]
    nonisolated static let searchable: [(SongReference,String)] = {
        var seen = Set<String>()
        return index.lists.flatMap(\.tracks).filter { seen.insert($0.id).inserted }.map { ($0,$0.key) }
    }()
    /// Every song of the own six playlists once. The slowed version counts for itself.
    nonisolated static let own: [SongReference] = {
        var seen = Set<String>()
        return index.lists.prefix(6).flatMap(\.tracks).filter { seen.insert(PlaylistAudit.name($0)).inserted }
    }()
    /// Songs of the listener's own six playlists. Only these may come before the catalogue's answer.
    nonisolated private static let ownKeys = Set((requested + index.lists.prefix(6).flatMap(\.tracks)).map(\.key))
    nonisolated static func personal(_ text: String) -> [SongReference] { targets(text).filter { ownKeys.contains($0.key) } }
    nonisolated private static let entries: [(SongReference,String,String,String)] = {
        var seen = Set<String>()
        return (requested + searchable.map { $0.0 }).compactMap { song in
            let identity = song.link.split(separator:"?").first.map(String.init) ?? song.link
            guard seen.insert(identity).inserted else { return nil }
            let aliases = song.title == "Розовое вино" ? " элджей федук" : ""
            return (song,song.key + aliases,Recording.words(song.title),Recording.words(song.artist))
        }
    }()

    nonisolated static func matches(_ text:String) -> [SongReference] {
        let phrase = Recording.words(String(text.prefix(256)))
        let terms = phrase.split(separator:" ").map(String.init)
        guard !terms.isEmpty else { return [] }
        var exact = [SongReference](), prefix = [SongReference](), other = [SongReference]()
        for (song,key,title,artist) in entries where terms.allSatisfy({ key.contains($0) }) {
            if title == phrase || title + " " + artist == phrase || artist + " " + title == phrase {
                exact.append(song)
            } else if title.hasPrefix(phrase) { prefix.append(song) }
            else { other.append(song) }
        }
        return exact + prefix + other
    }

    nonisolated static func targets(_ text:String) -> [SongReference] {
        let phrase = Recording.words(String(text.prefix(256)))
        guard !phrase.isEmpty else { return [] }
        return entries.compactMap { song,_,title,artist in
            guard title == phrase || artist + " " + title == phrase || title + " " + artist == phrase else { return nil }
            return song
        }
    }
    var query = ""
    var body: some View {
        if query.isEmpty {
            NavigationLink {
                ReferenceSongs(songs:Self.index.lists.prefix(6).flatMap(\.tracks),name:"Мої шість плейлистів")
            } label: {
                Label("Перевірити всі плейлисти · Lossless",systemImage:"waveform.badge.magnifyingglass")
                    .font(.subheadline.bold()).padding(14).frame(maxWidth:.infinity)
                    .background(.thinMaterial,in:RoundedRectangle(cornerRadius:18))
            }

            shelf("Хіти 2020–2026",Array(Self.index.lists.dropFirst(6)))
        } else {
            let hits = Self.matches(query)
            if !hits.isEmpty {
                NavigationLink { ReferenceSongs(songs:hits,name:"Збіги в добірках") } label: {
                    Label("З моїх добірок · \(hits.count)",systemImage:"list.bullet").font(.headline)
                }
                let top = Array(hits.prefix(3))
                let copies = SongIndex.localMatches(model.all,songs:top)
                ForEach(top) { song in ReferenceRow(song:song,copy:copies[song.id],songs:top) }
            }
        }
    }
    @ViewBuilder static func linked(_ link:PlaylistLink) -> some View {
        if link.kind == "track", let song = entries.first(where:{ $0.0.spotifyCode == link.code })?.0 {
            ReferenceRow(song:song)
        } else if link.kind == "playlist", let list = index.lists.first(where:{ $0.url.lastPathComponent == link.code }) {
            NavigationLink { ReferenceSongs(songs:list.tracks,name:list.name,source:list.url) } label: {
                Label(list.name + " · \(list.tracks.count)",systemImage:"music.note.list").font(.headline)
            }
        } else {
            Text("Цього запису немає у збережених добірках. Спробуй пошук за назвою.").font(.subheadline)
        }
    }
    @ViewBuilder func shelf(_ title:String,_ lists:[ReferenceList]) -> some View {
        if !lists.isEmpty {
            Text(title).font(.headline)
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:10) {
                    ForEach(lists) { list in
                        NavigationLink { ReferenceSongs(songs:list.tracks,name:list.name,source:list.url) } label: {
                            VStack(alignment:.leading,spacing:8) {
                                PersonalCover(list:list).frame(width:150,height:150)
                                    .clipShape(RoundedRectangle(cornerRadius:10,style:.continuous))
                                Text(list.name).font(.subheadline.weight(.semibold)).lineLimit(2,reservesSpace:true)
                                Text("\(list.tracks.count) треків").font(.caption).foregroundStyle(.secondary)
                            }.frame(width:150,alignment:.leading)
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct ReferenceSongs: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var book = SourceBook.shared
    let songs:[SongReference]
    let name:String
    var source:URL?
    @State private var filter = ""
    @State private var copies = [String:Track]()
    @State private var local = [String:Track]()
    @State private var server = [Track]()
    @State private var request = 0
    @State private var busy = false
    @State private var info = ""
    @State private var mode = 0
    @State private var session: SongSession?
    @State private var settings = false
    @ObservedObject private var audit = PlaylistAudit.shared
    @AppStorage("luno.hideMissing") private var hide = false
    private var scope:MusicServers? { model.online && model.servers.connected ? model.servers : nil }
    private func refresh() {
        local = SongIndex.localMatches(model.all,songs:songs)
        let available = server.filter(model.playable).map { item -> Track in
            if let current = model.library.tracks[item.id], current.audio.verified {
                var match = current
                match.canDownload = item.canDownload
                return match
            }
            return item
        }
        copies = available.isEmpty ? local : SongIndex.localMatches(model.all,songs:songs,server:available)
    }
    private func scan() async {
        guard request > 0, let scope else { return }
        busy = true
        info = ""
        defer { busy = false }
        do {
            let keys = Set(songs.map { SongIndex.recordingKey($0.artist,$0.title) })
            let results = try await scope.lookup(scan:keys)
            try Task.checkCancellation()
            guard scope == self.scope else { return }
            server = results.tracks
            refresh()
            info = "Збігів за назвою й виконавцем — \(results.tracks.count). Кодек перевіряємо під час відтворення. " + results.note
        } catch {
            if !Task.isCancelled { info = "Перевірка не завершена. Перевір підключення до сервера." }
        }
    }
    var body: some View {
        let map = mode == 2 ? local : copies
        let sounding = Set(songs.filter { copies[$0.id] != nil || model.sourceState(of:$0) == .ready }.map(\.id))
        let rows = songs.indices.filter { i in
            let song = songs[i]
            if hide, mode == 0, !sounding.contains(song.id) { return false }
            guard filter.isEmpty || Recording.words(filter).split(separator:" ").allSatisfy({ song.key.contains(String($0)) }) else { return false }
            switch mode {
            case 1: return map[song.id]?.audio.lossless == true
            case 2: return map[song.id] != nil
            case 3: return !sounding.contains(song.id)
            case 4: return sounding.contains(song.id)
            default: return true
            }
        }
        let playableRows = rows.filter { map[songs[$0].id] != nil }
        let positions = Dictionary(uniqueKeysWithValues: playableRows.enumerated().map { ($0.element,$0.offset) })
        let queue = playableRows.compactMap { map[songs[$0].id] }
        List {
            VStack(alignment:.leading,spacing:12) {
                if let source, let list = SpotifyShelf.index.lists.first(where:{ $0.url == source }) {
                    HStack(alignment:.center,spacing:16) {
                        PersonalCover(list:list).frame(width:112,height:112)
                            .shadow(color:.black.opacity(0.25),radius:12,y:5)
                        VStack(alignment:.leading,spacing:9) {
                            Text(name.trimmingCharacters(in:.whitespaces)).font(.title3.bold()).fixedSize(horizontal:false,vertical:true)
                            PlaylistPhotoPicker(key:source.lastPathComponent)
                        }
                    }
                } else { Text(name).font(.title2.bold()).lineLimit(3) }
                let verified = songs.filter { copies[$0.id]?.audio.lossless == true }.count
                Text("Треків \(songs.count)  ·  На iPhone \(songs.filter { local[$0.id] != nil }.count)  ·  Lossless \(verified)")
                    .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                let ready = songs.filter { sounding.contains($0.id) }.count, fresh = source.flatMap { audit.fresh[$0.absoluteString] } ?? 0
                VideoReleases(ids:VideoIndex.ids(rows.map { songs[$0] }))
                Text("У плеєрі Luno \(ready)  ·  Без фонового аудіо \(songs.count - ready)" + (fresh > 0 ? "  ·  Нових джерел \(fresh)" : ""))
                    .font(.subheadline.weight(.semibold))
                if ready < songs.count {
                    Text("Недоступні пісні оживуть самі, коли їхні файли з’являться на Google Drive, на твоєму сервері або в Luno." + (hide ? " Зараз їх приховано." : ""))
                        .font(.footnote).foregroundStyle(.secondary)
                    if model.online { SourceSearch(songs:songs.filter { !sounding.contains($0.id) }) }
                    HStack(spacing:10) {
                        MissingExport(name:name,songs:songs)
                        Button { settings = true } label: { Label("Джерела",systemImage:"server.rack") }
                    }.buttonStyle(.bordered).font(.subheadline)
                }
                if let scope {
                    if busy { ProgressView("Перевіряю \(scope.name)…") }
                    else { Button("Перевірити \(scope.name)") { request += 1 }.buttonStyle(.bordered) }
                } else {
                    Button("Додати файли") { model.showImporter = true }.buttonStyle(.bordered)
                }
                if !info.isEmpty { Text(info).font(.footnote) }
            }.padding(.vertical,8).frame(maxWidth:.infinity,alignment:.leading)
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
            Picker("Показати",selection:$mode) {
                Text("Усі").tag(0)
                Text("Доступно для прослуховування").tag(4)
                Text("Lossless").tag(1)
                Text("Офлайн").tag(2)
                Text("Без аудіоджерела").tag(3)
            }.pickerStyle(.menu)
            if let first = queue.first {
                HStack {
                    Button { model.play(first,among:queue) } label: {
                        Label("Слухати в Luno · \(queue.count)",systemImage:"play.circle.fill")
                    }
                    Spacer()
                    SaveCollection(items:queue)
                }.buttonStyle(.borderless)
            }
            if model.online, !rows.isEmpty, mode != 2 {
                let listed = rows.map { songs[$0] }
                HStack(spacing:12) {
                    Button { session = SongSession(songs:listed) } label: {
                        Label("Слухати онлайн",systemImage:"play.fill").frame(maxWidth:.infinity,minHeight:30)
                    }.buttonStyle(.borderedProminent)
                    Button { session = SongSession(songs:listed.shuffled()) } label: {
                        Image(systemName:"shuffle").frame(width:44,height:30)
                    }.buttonStyle(.bordered).accessibilityLabel("Перемішати онлайн")
                }.listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if rows.isEmpty { Text("Для цього фільтра немає треків.").foregroundStyle(.secondary) }
            ForEach(rows,id:\.self) { i in
                let song = songs[i]
                ReferenceRow(song:song,copy:map[song.id],queue:queue,position:positions[i],
                             start:{ session = SongSession(songs:rows.map { songs[$0] },index:rows.firstIndex(of:i) ?? 0) })
                    .swipeActions {
                        if let file = map[song.id], file.canDownload, !file.local, local[song.id]?.id != file.id {
                            Button("Зберегти",systemImage:"arrow.down.circle") { model.download(file) }
                                .disabled(model.downloading.contains(file.id)).tint(.indigo)
                        }
                    }
            }
            if filter.isEmpty && mode == 0 { MixFooter(seed:queue,name:name,excluded:Set(songs.map(\.key))) }
        }.listStyle(.plain).scrollContentBackground(.hidden).background { MusicBackdrop() }
        .navigationTitle("Плейлист").navigationBarTitleDisplayMode(.inline).searchable(text:$filter,prompt:"Трек або виконавець")
        .plays($session)
        .sheet(isPresented:$settings) { ProfileSheet(page:.sources).lunoAccent() }
        .onAppear { refresh() }
        .onChange(of:model.library.tracks) { _,_ in refresh() }
        .onChange(of:model.sources) { _,_ in refresh() }
        .onChange(of:scope) { _,_ in server = []; request = 0; info = ""; refresh() }
        .task(id:request) { await scan() }
    }
}

struct ReferenceRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var catalog: SongPlayback
    let song: SongReference
    var copy:Track?
    var queue:[Track] = []
    var position: Int?
    var songs: [SongReference] = []
    var start: (() -> Void)?
    @State private var opened = false
    @State private var session: SongSession?
    @ObservedObject private var book = SourceBook.shared
    /// The same song as in the bar above the tabs.
    private var sounding: Bool {
        guard catalog.song == nil else { return catalog.key == song.key }
        return copy != nil && copy?.id == model.current?.id
    }
    var body: some View {
        HStack(spacing:4) {
        Button {
            if let file = copy ?? SongIndex.localMatches(model.all,songs:[song])[song.id] {
                model.play(file,among:position == nil ? [file] : queue,at:position)
            } else if model.online {
                if let start { start() }
                else { session = SongSession(songs:songs.isEmpty ? [song] : songs,index:songs.firstIndex { $0.id == song.id } ?? 0) }
            } else {
                opened = true
            }
        } label: {
            HStack(spacing:12) {
                SongCover(song:song).frame(width:50,height:50)
                    .overlay(alignment:.bottomTrailing) {
                        if copy?.local == true {
                            Image(systemName:"arrow.down.circle.fill").font(.subheadline)
                                .symbolRenderingMode(.palette).foregroundStyle(.black,.tint).offset(x:4,y:4)
                        }
                    }
                VStack(alignment:.leading,spacing:4) {
                    Text(song.title).font(.body.weight(.medium)).lineLimit(2).foregroundStyle(sounding ? Color.accentColor : Color.primary)
                    Text(song.artist + (copy.map { " · " + $0.source } ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    if copy == nil { SourceMark(song:song,book:book) }
                }.opacity(copy == nil && model.sourceState(of:song) == .missing ? 0.55 : 1)
                Spacer()
                if let file = copy, !file.audio.verified && !file.audio.codec.isEmpty { Text(file.audio.codec + "?").font(.caption2) }
                if copy?.audio.lossless == true { Text("Lossless").font(.caption2.bold()).foregroundStyle(.tint) }
            }.frame(minHeight:50).contentShape(Rectangle())
        }.buttonStyle(.plain)
        if copy == nil {
            Button { opened = true } label: {
                Image(systemName:"ellipsis").font(.body.bold()).foregroundStyle(Color.secondary).frame(width:44,height:44)
            }.buttonStyle(.borderless).accessibilityLabel("Інші джерела для \(song.title)")
        }
        }
        .sheet(isPresented:$opened) { ReferencePlayer(song:song).lunoAccent() }
        .plays($session)
    }
}

/// Where the sound of a song comes from, or the honest word that there is no source yet.
struct SourceMark: View {
    let song: SongReference
    @ObservedObject var book: SourceBook
    @EnvironmentObject private var model: AppModel
    private var name: String {
        if let file = model.ownTrack(for:song) { return file.local ? "На iPhone" : file.source }
        if let source = SongSource(song.open), source.enabled { return source.service == .jamendo ? OpenJamendo.source : "Audius" }
        return book.track(song)?.source ?? "Мій файл"
    }
    var body: some View {
        switch model.sourceState(of:song) {
        case .ready:
            Label(name,systemImage:"checkmark.circle.fill").font(.caption2).foregroundStyle(.tint)
        case .missing where model.online && VideoBook.shared.video(song) != nil:
            Label("YouTube · безкоштовно",systemImage:"play.rectangle.fill").font(.caption2).foregroundStyle(.secondary)
        case .missing:
            Label(model.online ? "Немає аудіоджерела" : "Не збережено на iPhone",
                  systemImage:model.online ? "speaker.slash" : "wifi.slash").font(.caption2).foregroundStyle(.orange)
        case .unknown: Label("Аудіоджерело ще не знайдено",systemImage:"questionmark.circle").font(.caption2).foregroundStyle(.secondary)
        }
    }
}

/// Looks through the permitted sources for every song of a list, one after another.
struct SourceSearch: View {
    let songs: [SongReference]
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var book = SourceBook.shared
    @State private var run = 0
    @State private var done = 0
    @State private var found = 0
    @State private var total = 0
    var body: some View {
        let waiting = songs.filter { model.sourceState(of:$0) != .ready }
        VStack(alignment:.leading,spacing:8) {
            if run > 0 {
                HStack(spacing:10) {
                    ProgressView(value:Double(done),total:Double(max(total,1)))
                    Text("\(done) із \(total)").font(.caption.monospacedDigit())
                    Button("Зупинити") { run = 0 }.font(.caption.bold())
                }
            } else if !waiting.isEmpty {
                Button { run += 1 } label: { Label("Знайти аудіоджерела для плейлиста",systemImage:"magnifyingglass") }.buttonStyle(.bordered)
            }
            if total > 0 { Text("Знайдено \(found). Luno приймає лише той самий запис того самого виконавця.").font(.caption).foregroundStyle(.secondary) }
        }
        .task(id:run) {
            guard run > 0 else { return }
            done = 0; found = 0; total = waiting.count
            model.refreshSources()
            for song in waiting {
                if model.sourceState(of:song) == .ready { found += 1; done += 1; continue }
                book.forget(song)
                if await MusicProviders.look(song) != nil { found += 1 }
                guard !Task.isCancelled else { return }
                done += 1
                try? await Task.sleep(for:.milliseconds(250))
            }
            run = 0
        }
    }
}
