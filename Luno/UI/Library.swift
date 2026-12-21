import SwiftUI
import MediaPlayer

struct LibraryView: View {
    private enum SectionMode: String, CaseIterable {
        case every = "Усе", lists = "Плейлисти", saved = "Завантажено", all = "Треки"
        case lossless = "Lossless", albums = "Альбоми", artists = "Виконавці"
    }
    private enum Order: String, CaseIterable { case newest = "Нещодавні", title = "За назвою", artist = "За виконавцем" }
    @EnvironmentObject private var model: AppModel
    @State private var section = SectionMode.every
    @State private var order = Order.newest
    @State private var filtering = false
    @State private var filter = ""
    @AppStorage("luno.libraryGrid") private var grid = false
    @State private var deleting: Playlist?
    @State private var confirmScan = false
    @ObservedObject private var liked = LikedSongs.shared
    @ObservedObject private var followed = FollowedArtists.shared

    private var tracks: [Track] {
        let items: [Track]
        switch section {
        case .lossless: items = model.visible.filter { $0.audio.lossless }
        case .saved: items = model.all.filter(\.local)
        default: items = model.visible
        }
        let matches = LibraryGroup.matching(items,query:filter)
        switch order {
        case .newest: return matches
        case .title: return matches.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist: return matches.sorted { $0.artist.localizedStandardCompare($1.artist) == .orderedAscending }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            LunoHeader(title: "Моя бібліотека") {
                NavigationLink { SavedSongs(liked:false) } label: { Label("Завантажено",systemImage:"arrow.down.circle").frame(width:40,height:44) }
                Button {
                    filtering.toggle()
                    if !filtering { filter = "" }
                } label: { Label("Фільтр", systemImage: filtering ? "xmark" : "magnifyingglass").frame(width: 40,height:44) }
                Menu {
                    Button { model.createPlaylist = true } label: { Label("Новий плейлист",systemImage:"music.note.list") }
                    ImportButton()
                    Button { confirmScan = true } label: { Label("Музика на iPhone",systemImage:"music.note.house") }
                        .disabled(model.importing != nil || model.locked)
                } label: { Image(systemName:"plus").frame(width:40,height:44) }.accessibilityLabel("Додати")
            }.padding(.horizontal,17)
            if filtering {
                TextField("Знайти в бібліотеці",text:$filter)
                    .autocorrectionDisabled().padding(11)
                    .background(Color.primary.opacity(0.10),in:RoundedRectangle(cornerRadius:18,style:.continuous))
                    .padding(.horizontal,17).padding(.top,8)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(SectionMode.allCases, id: \.self) { value in
                        FilterPill(title:value.rawValue,selected:section==value) { section=value }
                    }
                }.padding(.horizontal, 17).padding(.vertical, 6)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 15) {
                    OfflineHint()
                    switch section {
                    case .every, .lists: lists
                    case .albums, .artists: groups
                    default: songs
                    }
                }.padding(.horizontal, 17).padding(.vertical, 10)
            }.scrollDismissesKeyboard(.immediately)
        }
        .background { MusicBackdrop() }
        .toolbar(.hidden, for: .navigationBar)
        .alert("Додати музику з iPhone?",isPresented:$confirmScan) {
            Button("Перевірити медіатеку") { Task { await model.scanPhoneMusic() } }
            Button("Скасувати",role:.cancel) {}
        } message: {
            Text("Luno збереже назви й посилання на локальні пісні без захисту в програмі «Музика». Аудіо залишиться там. Хмарні записи й захищені завантаження підписок буде пропущено.")
        }
        .onChange(of: model.library.playlists.count) { old, new in
            if new > old { section = .lists; filter = "" }
        }
        .confirmationDialog("Видалити плейлист?", isPresented: Binding(get: { deleting != nil },
                             set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { list in
            Button("Видалити «\(list.name)»", role: .destructive) {
                model.library.playlists.removeAll { $0.id == list.id }
                model.save()
                let key = "luno.photo." + list.id.uuidString
                if let id = UserDefaults.standard.string(forKey:key), UUID(uuidString:id) != nil {
                    try? FileManager.default.removeItem(at:model.store.art("playlist-" + id))
                    UserDefaults.standard.removeObject(forKey:key)
                }
            }
        } message: { _ in Text("Усі треки залишаться в медіатеці.") }
    }

    @ViewBuilder private var songs: some View {
        let results = tracks
        if results.isEmpty {
            ContentUnavailableView {
                Label("Тут ще немає треків", systemImage: "music.note")
            } description: {
                Text(!filter.isEmpty ? "Спробуйте інший запит." : "Імпортуйте свої файли або відкрийте добірки онлайн.")
            } actions: {
                Button("Знайти музику") { model.find() }.buttonStyle(.borderedProminent)
                ImportButton().buttonStyle(.bordered)
            }
        } else {
            HStack {
                Button { model.playShuffled(results) } label: { Label("Перемішати", systemImage: "shuffle") }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
                Spacer()
                SaveCollection(items:results)
                sorting

            }
            TrackList(items: results)
        }
    }


    @ViewBuilder private var groups: some View {
        let albums = section == .albums
        let grouped = LibraryGroup.sections(tracks,albums:albums)
        ForEach(grouped) { group in
            let items = group.songs
            if let first = items.first {
                NavigationLink {
                    if albums { LibraryAlbum(group:group,first:first) } else { ArtistView(name:Recording.lead(group.name)) }
                } label: {
                    HStack(spacing: 13) {
                        Cover(item: first, radius: albums ? 14 : 31).frame(width: 62, height: 62)
                        VStack(alignment:.leading,spacing:4) {
                            Text(group.name).font(.headline).lineLimit(2)
                            if albums { Text(group.owner).font(.caption).lineLimit(1).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Text("\(items.count)").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        if grouped.isEmpty { Text("Додайте треки до медіатеки.").foregroundStyle(.secondary) }
    }

    private var sorting: some View {
        Menu {
            Picker("Сортування", selection: $order) {
                ForEach(Order.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
            }
        } label: {
            Label(order.rawValue, systemImage: "arrow.up.arrow.down").font(.subheadline.weight(.medium)).frame(minHeight:40)
        }.buttonStyle(.plain)
    }

    @ViewBuilder private var lists: some View {
        let found = model.library.playlists.reversed().filter { filter.isEmpty || $0.name.localizedStandardContains(filter) }
        let matched = order == .newest ? found : found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if filter.isEmpty {
            NavigationLink { ImportMusicView() } label: {
                HStack(spacing:14) {
                    Image(systemName:"square.and.arrow.down").font(.title3.weight(.semibold)).frame(width:50,height:50)
                        .background(Color.primary.opacity(0.10),in:Circle())
                    VStack(alignment:.leading,spacing:3) {
                        Text("Додати музику").font(.headline)
                        Text("З файлів, Google Drive або свого сервера").font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:0)
                    Image(systemName:"chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        HStack {
            sorting
            Spacer()
            Button { grid.toggle() } label: {
                Image(systemName:grid ? "list.bullet" : "square.grid.2x2")
                    .font(.body).frame(width:44,height:40,alignment:.trailing)
            }.buttonStyle(.plain).accessibilityLabel(grid ? "Список" : "Сітка")
        }
        if filter.isEmpty || "Пісні, що сподобалися".localizedStandardContains(filter) {
            NavigationLink { SavedSongs(liked:true) } label: { LikedCard(count:model.library.likes.count + liked.songs.count) }.buttonStyle(.plain)
        }
        if section == .every {
            ForEach(followed.names.filter { filter.isEmpty || $0.localizedStandardContains(filter) },id:\.self) { name in
                NavigationLink { ArtistView(name:name) } label: { FollowedRow(name:name) }.buttonStyle(.plain)
            }
        }
        let columns = Array(repeating: GridItem(.flexible(),spacing:14),count:grid ? 2 : 1)
        LazyVGrid(columns:columns,alignment:.leading,spacing:grid ? 18 : 12) {
            ForEach(SpotifyShelf.index.lists.prefix(6).filter { filter.isEmpty || $0.name.localizedStandardContains(filter) }) { list in
                NavigationLink { ReferenceSongs(songs:list.tracks,name:list.name,source:list.url) } label: {
                    playlistTile(list.name.trimmingCharacters(in:.whitespaces),count:list.tracks.count) { PersonalCover(list:list) }
                }
            }
            ForEach(matched) { list in
                NavigationLink { PlaylistView(id:list.id) } label: {
                    playlistTile(list.name,count:list.tracks.count,
                                 saved:!list.tracks.isEmpty && list.tracks.allSatisfy { model.library.tracks[$0]?.local == true }) { PlaylistCover(list:list) }
                }
                .contextMenu {
                    Button(role:.destructive) { deleting = list } label: { Label("Видалити плейлист",systemImage:"trash") }
                }
            }
            if filter.isEmpty {
                NavigationLink { SavedSongs(liked:false) } label: {
                    playlistTile("На iPhone",count:model.all.filter(\.local).count,saved:true) { SpecialSleeve(liked:false) }
                }
            }
        }.buttonStyle(.plain)
        if filter.isEmpty { SpotifyShelf() }
    }

    private func playlistTile<Art: View>(_ title: String,count: Int,saved: Bool = false,
                                         @ViewBuilder art: () -> Art) -> some View {
        let layout = grid ? AnyLayout(VStackLayout(alignment:.leading,spacing:8)) : AnyLayout(HStackLayout(spacing:12))
        return layout {
            art().aspectRatio(1,contentMode:.fit).frame(width:grid ? nil : 70,height:grid ? nil : 70)
                .clipShape(RoundedRectangle(cornerRadius:16,style:.continuous))
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.body.weight(.medium)).lineLimit(grid ? 1 : 2)
                HStack(spacing:5) {
                    if saved && count > 0 { Image(systemName:"arrow.down.circle.fill").foregroundStyle(Color(hex:"1ED760")) }
                    Text("Плейлист • Треків \(count)").foregroundStyle(.secondary).lineLimit(1)
                }.font(.footnote)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.contentShape(Rectangle())
    }
}
/// The saved songs, the first and the largest thing in the library.
private struct LikedCard: View {
    let count: Int
    var body: some View {
        HStack(spacing:16) {
            Image(systemName:"heart.fill").font(.system(size:26,weight:.bold)).foregroundStyle(.white)
                .frame(width:58,height:58).background(.white.opacity(0.18),in:Circle())
            VStack(alignment:.leading,spacing:4) {
                Text("Пісні, що сподобалися").font(.headline).foregroundStyle(.white)
                Text(count == 0 ? "Тут з’явиться все, що ти збережеш" : "Пісень: \(count)").font(.footnote).foregroundStyle(.white.opacity(0.8))
            }
            Spacer(minLength:0)
        }
        .padding(18).frame(maxWidth:.infinity,minHeight:96,alignment:.leading)
        .background(LinearGradient(colors:[Color(hex:"4A2BC4"),Color(hex:"7E5BE0"),Color(hex:"3E9AA8")],startPoint:.topLeading,endPoint:.bottomTrailing))
        .clipShape(RoundedRectangle(cornerRadius:24,style:.continuous)).contentShape(Rectangle())
    }
}

/// An artist the listener follows, with a sleeve from the own playlists.
private struct FollowedRow: View {
    let name: String
    @State private var song: SongReference?
    var body: some View {
        HStack(spacing:13) {
            Group { if let song { SongCover(song:song) } else { PlainSleeve(symbol:"music.mic") } }
                .frame(width:62,height:62).clipShape(Circle())
            VStack(alignment:.leading,spacing:4) {
                Text(name).font(.body.weight(.medium)).lineLimit(1)
                Text("Виконавець").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength:0)
        }.contentShape(Rectangle())
        .task(id:name) {
            let key = Recording.words(name)
            song = SpotifyShelf.own.first { Recording.words(Recording.lead($0.artist)) == key }
        }
    }
}

private struct LibraryAlbum: View {
    let group: LibraryGroup
    let first: Track
    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:16) {
                AlbumHead(title:group.name,artist:group.owner,note:PageLength.text(count:group.songs.count,seconds:group.songs.reduce(0) { $0 + $1.duration })) {
                    Cover(item:first,radius:0)
                } controls: { TrackControls(items:group.songs) }.padding(.bottom,10)
                TrackList(items:group.songs)
            }.padding(17)
        }.background { MusicBackdrop() }.navigationBarTitleDisplayMode(.inline)
    }
}

struct PlaylistView: View {
    @EnvironmentObject private var model: AppModel
    let id: UUID
    @State private var adding = false
    @State private var renaming = false
    @State private var name = ""
    private var index: Int? { model.library.playlists.firstIndex { $0.id == id } }
    private var list: Playlist? { index.map { model.library.playlists[$0] } }
    private var tracks: [Track] { list?.tracks.compactMap { model.library.tracks[$0] } ?? [] }

    var body: some View {
        List {
            if let list {
                HStack(spacing:19) {
                    PlaylistCover(list:list).frame(width:120,height:120).clipShape(RoundedRectangle(cornerRadius:12))
                    VStack(alignment:.leading,spacing:10) {
                        Text("Треків \(tracks.count)").font(.subheadline).foregroundStyle(.secondary)
                        StartCollection(items:tracks)
                        PlaylistPhotoPicker(key:list.id.uuidString)
                    }
                }.listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
            if tracks.isEmpty {
                Button("Додати з бібліотеки") { adding = true }
                Button("Знайти треки онлайн") { model.find() }
            } else {
                let playlistTracks = tracks
                ForEach(Array(playlistTracks.enumerated()),id:\.offset) { index,track in
                    TrackRow(track: track, collection: playlistTracks, occurrence:index)
                }
                    .onMove { offsets, target in
                        guard let index else { return }
                        model.library.playlists[index].tracks.move(fromOffsets: offsets, toOffset: target)
                        model.save()
                    }
                    .onDelete { indexes in
                        guard let index else { return }
                        model.library.playlists[index].tracks.remove(atOffsets: indexes)
                        model.save()
                    }
            }
            MixFooter(seed:tracks,name:list?.name ?? "")
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden).background { MusicBackdrop() }
        .navigationTitle(list?.name ?? "Плейлист")
        .toolbar {
            Button { adding = true } label: { Label("Додати", systemImage: "plus") }
            Button { name = list?.name ?? ""; renaming = true } label: { Label("Перейменувати", systemImage: "pencil") }
            EditButton()
        }
        .alert("Назва плейлиста", isPresented: $renaming) {
            TextField("Назва", text: $name)
            Button("Зберегти") {
                let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let index, !text.isEmpty else { return }
                model.library.playlists[index].name = text
                model.save()
            }
            Button("Скасувати", role: .cancel) {}
        }
        .sheet(isPresented: $adding) {
            NavigationStack {
                List(model.visible) { item in
                    let added = list?.tracks.contains(item.id) == true
                    Button { model.add(item, to: id) } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.title).foregroundStyle(.primary)
                                SourceLine(item: item)
                            }
                            Spacer()
                            Image(systemName: added ? "checkmark" : "plus")
                        }
                    }.disabled(added)
                }
                .overlay {
                    if model.visible.isEmpty {
                        Button("Перейти до пошуку") { adding = false; model.find() }
                    }
                }
                .navigationTitle("Додати треки")
                .toolbar { Button("Готово") { adding = false } }
            }
        }
    }
}

enum PhoneMusic {
    static func allowed(_ url:URL?,cloud:Bool,protected:Bool) -> Bool {
        guard !cloud, !protected, let url else { return false }
        return url.scheme == "ipod-library" || url.isFileURL
    }

    private static func accessible(_ song:MPMediaItem) -> Bool {
        guard !song.hasProtectedAsset, !song.isCloudItem else { return false }
        return allowed(song.assetURL,cloud:false,protected:false)
    }

    private static func item(_ id:UInt64) -> MPMediaItem? {
        guard MPMediaLibrary.authorizationStatus() == .authorized else { return nil }
        let query = MPMediaQuery.songs()
        query.addFilterPredicate(MPMediaPropertyPredicate(value:NSNumber(value:id),forProperty:MPMediaItemPropertyPersistentID))
        guard let song = query.items?.first, song.persistentID == id, accessible(song) else { return nil }
        return song
    }
    static func url(for id:UInt64) async -> URL? { item(id)?.assetURL }
    static func words(for id:UInt64) async -> String? { item(id)?.lyrics }

    static func scan() async throws -> [Track] {
        guard MPMediaLibrary.authorizationStatus() == .authorized,
              let songs = MPMediaQuery.songs().items else { throw MediaIssue.missing }
        var result = [Track]()
        for song in songs {
            try Task.checkCancellation()
            guard song.persistentID != 0, accessible(song), let title = song.title else { continue }
            var track = Track(id:"phone-\(song.persistentID)",title:title,artist:song.artist ?? "Невідомий виконавець")
            track.album = song.albumTitle ?? ""
            track.albumArtist = song.albumArtist
            track.trackNumber = song.albumTrackNumber > 0 ? song.albumTrackNumber : nil
            track.discNumber = song.discNumber > 0 ? song.discNumber : nil
            track.deviceSongID = song.persistentID
            let length = song.playbackDuration
            track.duration = length.isFinite ? max(0,length) : 0
            result.append(track)
        }
        return result
    }

    static func merge(_ tracks:[Track],into library:inout LibraryState) {
        var existing = Set(library.order)
        var added = [String]()
        for var track in tracks {
            guard let id = track.deviceSongID, track.id == "phone-\(id)" else { continue }
            if let old = library.tracks[track.id], old.deviceSongID == id,
               old.title == track.title, old.artist == track.artist, abs(old.duration-track.duration) < 1 {
                track.audio = old.audio
            }
            library.tracks[track.id] = track
            if existing.insert(track.id).inserted { added.append(track.id) }
        }
        library.order.insert(contentsOf:added,at:0)
        let active = Set(tracks.map(\.id))
        for key in Array(library.tracks.keys) where library.tracks[key]?.deviceSongID != nil && !active.contains(key) {
            library.tracks[key]?.deviceSongID = nil
            library.tracks[key]?.audio = AudioInfo()
        }
    }
}

extension AppModel {
    func scanPhoneMusic() async {
        guard importing == nil, !locked else { return }
        importing = "Перевіряю музику на iPhone"
        defer { importing = nil }
        if MPMediaLibrary.authorizationStatus() == .notDetermined {
            await withCheckedContinuation { (continuation:CheckedContinuation<Void,Never>) in
                MPMediaLibrary.requestAuthorization { _ in continuation.resume() }
            }
        }
        guard MPMediaLibrary.authorizationStatus() == .authorized else {
            notice = "Дозволь доступ до медіатеки для Luno в параметрах iPhone."
            return
        }
        do {
            let items = try await PhoneMusic.scan()
            var state = library
            PhoneMusic.merge(items,into:&state)
            library = state
            save()
            notice = "Доступно локальних пісень без захисту — \(items.count). Переглянь «Бібліотека» → «На iPhone». Кодек перевіряємо під час відтворення."
        } catch { notice = "Не вдалося прочитати медіатеку iPhone." }
    }
}
