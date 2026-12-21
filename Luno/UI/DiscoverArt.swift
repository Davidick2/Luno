import SwiftUI
import PhotosUI

struct MusicBackdrop: View {
    @AppStorage("luno.deepBlack") private var deepBlack = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        (scheme == .dark ? (deepBlack ? .black : Color(hex: "121212")) : Color(hex: "F8F8F8"))
            .ignoresSafeArea().allowsHitTesting(false)
    }
}

struct LunoHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: () -> Trailing
    @EnvironmentObject private var model: AppModel
    var body: some View {
        HStack(spacing: 10) {
            Button { model.showDrawer = true } label: { ProfileIcon(size:34) }
                .buttonStyle(.plain).accessibilityLabel("Мій профіль")
            Text(title).font(.title2.bold())
                .lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            trailing().labelStyle(.iconOnly).buttonStyle(.plain)
                .font(.system(size: 22, weight: .medium))
        }.padding(.top, 6)
    }
}

struct FilterPill: View {
    let title: String
    let selected: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.medium))
                .foregroundStyle(selected ? Color.black : Color.primary)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(selected ? Color.accentColor : Color.primary.opacity(0.11), in: Capsule())
                .frame(minHeight: 44)
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Where the side menu leads.
enum ProfilePage: String, Identifiable {
    case profile, statistics, recent, news, quality, playback, storage, sources
    var id: String { rawValue }
}

/// The panel that rises from below after a tap on the avatar.
struct ProfileDrawer: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("luno.profile") private var name = "Мій профіль"
    let open: (ProfilePage) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { open(.profile) } label: {
                HStack(spacing: 12) {
                    ProfileIcon(size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.title3.bold()).lineLimit(1)
                        Text("Переглянути профіль").font(.footnote).foregroundStyle(.secondary)
                    }
                }.contentShape(Rectangle())
            }.padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 14)
            VStack(alignment: .leading, spacing: 0) {
                row("Статистика прослуховування", "chart.line.uptrend.xyaxis") { open(.statistics) }
                row("Нещодавнє", "clock.arrow.circlepath") { open(.recent) }
                row("Відтворення", "slider.horizontal.3") { open(.playback) }
                row("Якість медіафайлів", "waveform") { open(.quality) }
                row("Пам’ять і кеш", "internaldrive") { open(.storage) }
                row("Музичні джерела", "server.rack") { open(.sources) }
                row("Налаштування та конфіденційність", "gearshape") { model.showDrawer = false; model.showSettings = true }
            }.padding(.bottom, 14)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Capsule().fill(Color.primary.opacity(0.25)).frame(width: 38, height: 5).padding(.top, 9) }
        .background {
            UnevenRoundedRectangle(topLeadingRadius: 34, topTrailingRadius: 34, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground)).ignoresSafeArea()
        }
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { model.showDrawer = false }
    }

    private func row(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: symbol).font(.title3).frame(width: 28)
                Text(title).font(.body.weight(.medium)).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }.padding(.horizontal, 22).frame(minHeight: 52).contentShape(Rectangle())
        }
    }
}

struct ProfileSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let page: ProfilePage
    var body: some View {
        NavigationStack {
            Group {
                switch page {
                case .profile: LunoProfile()
                case .statistics: ListeningWeeks()
                case .recent:
                    HistoryPage()

                case .news: ReleaseList()
                case .quality: QualityView()
                case .playback: PlaybackView()
                case .storage: StorageView()
                case .sources: SourcesView()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрити") { dismiss() } } }
        }
    }
}

/// Streaming quality. Every choice here really changes what is played.
struct QualityView: View {
    @AppStorage(StreamQuality.wifiKey) private var wifi = StreamQuality.high.rawValue
    @AppStorage(StreamQuality.mobileKey) private var mobile = StreamQuality.high.rawValue
    var body: some View {
        List {
            section("Якість відтворення через Wi‑Fi", $wifi)
            section("Якість відтворення через мобільну мережу", $mobile)
            Section {
                LabeledContent("Якість завантаження", value: "Оригінал")
            } footer: {
                Text("Вибір діє для записів Internet Archive і Jamendo, бо вони мають і FLAC, і MP3. Нова якість вмикається з наступної пісні. Твої файли й власний сервер грають без перекодування. Audius віддає MP3. Luno ніколи не видає MP3 за Lossless.")
            }
        }
        .scrollContentBackground(.hidden).background { MusicBackdrop() }
        .navigationTitle("Якість медіафайлів")
    }

    private func section(_ title: String, _ choice: Binding<String>) -> some View {
        Section(title) {
            ForEach(StreamQuality.allCases, id: \.self) { option in
                Button { choice.wrappedValue = option.rawValue } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(option.rawValue)
                            Text(option.note).font(.footnote).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if choice.wrappedValue == option.rawValue { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(choice.wrappedValue == option.rawValue ? .isSelected : [])
            }
        }
    }
}
enum Mix: String, CaseIterable, Identifiable {
    case hiphop = "Hip-Hop/Rap", house = "House", electronic = "Electronic", chill = "Lo-Fi"
    case pop = "Pop", techno = "Techno", drum = "Drum & Bass", alternative = "Alternative"
    case soul = "R&B/Soul", trap = "Trap", rock = "Rock", deep = "Deep House"
    var id: String { rawValue }
    var name: String {
        switch self {
        case .hiphop: return "Хіп-хоп"
        case .house: return "Хаус"
        case .electronic: return "Електроніка"
        case .pop: return "Поп"
        case .rock: return "Рок"
        case .trap: return "Треп"
        case .alternative: return "Інді"
        case .techno: return "Техно"
        case .soul: return "R&B"
        default: return rawValue
        }
    }
    /// The same genre in the Deezer charts, nil where it has none.
    var chart: Int? {
        switch self {
        case .hiphop, .trap: return 116
        case .pop: return 132
        case .rock: return 152
        case .house, .deep: return 113
        case .electronic, .techno, .drum: return 106
        case .soul: return 165
        case .alternative: return 85
        case .chill: return nil
        }
    }
    /// Bright plain colour of the search tile.
    var tile: Color {
        switch self {
        case .hiphop: return Color(hex:"BA5D07")
        case .house: return Color(hex:"8D67AB")
        case .electronic: return Color(hex:"1E3264")
        case .chill: return Color(hex:"477D95")
        case .pop: return Color(hex:"148A08")
        case .techno: return Color(hex:"503750")
        case .drum: return Color(hex:"E13300")
        case .alternative: return Color(hex:"608108")
        case .soul: return Color(hex:"DC148C")
        case .trap: return Color(hex:"8C1932")
        case .rock: return Color(hex:"E91429")
        case .deep: return Color(hex:"0D73EC")
        }
    }
}

// An optional local photograph belongs only to Luno. Never upload it to a service.
struct PlaylistPhotoPicker: View {
    let key: String
    @EnvironmentObject private var model: AppModel
    @AppStorage private var photo: String
    @State private var choice: PhotosPickerItem?
    @State private var failed = false
    init(key:String) {
        self.key = key
        _photo = AppStorage(wrappedValue:"","luno.photo." + key)
    }

    var body: some View {
        PhotosPicker(selection:$choice,matching:.images) {
            Label(photo.isEmpty ? "Вибрати фото" : "Змінити фото",systemImage:"photo")
                .font(.subheadline.weight(.medium))
        }
        .buttonStyle(.borderless)
        .contextMenu {
            if !photo.isEmpty {
                Button("Повернути обкладинку", systemImage:"arrow.uturn.backward") { setPhoto("") }
            }
        }
        .task(id:choice) {
            guard let choice else { return }
            defer { if !Task.isCancelled { self.choice = nil } }
            guard let data = try? await choice.loadTransferable(type:Data.self), data.count <= 40_000_000 else {
                if !Task.isCancelled { failed = true }
                return
            }
            let store = model.store
            let id = UUID().uuidString
            let ok = await Task.detached(priority:.utility) {
                store.storeArt(data,for:"playlist-" + id)
            }.value
            if Task.isCancelled {
                if ok { try? FileManager.default.removeItem(at:store.art("playlist-" + id)) }
            } else if ok { setPhoto(id) }
            else { failed = true }
        }
        .alert("Не вдалося прочитати фото. Вибери інше зображення до 40 МБ.",isPresented:$failed) {
            Button("Гаразд",role:.cancel) {}
        }
    }

    private func setPhoto(_ id:String) {
        let old = photo
        photo = id
        if UUID(uuidString:old) != nil { try? FileManager.default.removeItem(at:model.store.art("playlist-" + old)) }
    }
}

private struct SleeveImage<Fallback:View>: View {
    @AppStorage private var photo:String
    @EnvironmentObject private var model:AppModel
    let remote:URL?
    let fallback:Fallback
    @State private var image:UIImage?
    @State private var loaded:URL?
    init(key:String,remote:URL? = nil,@ViewBuilder fallback:()->Fallback) {
        _photo = AppStorage(wrappedValue:"","luno.photo." + key)
        self.remote = remote
        self.fallback = fallback()
    }

    var body:some View {
        let custom = UUID(uuidString:photo) != nil
        let url = custom ? model.store.art("playlist-" + photo) : remote
        let online = model.online
        Color.clear.aspectRatio(1,contentMode:.fit)
            .overlay {
                if loaded == url, let image {
                    Image(uiImage:image).resizable().aspectRatio(contentMode:custom ? .fill : .fit)
                } else { fallback }
            }.clipped()
            .task(id:"\(url?.absoluteString ?? "")-\(online)") {
                guard let url else { image = nil; loaded = nil; return }
                let cache = CoverThumbnails.shared
                let pixels = custom ? 600 : 360
                if let hit = cache.cached(url,pixels:pixels) { image = hit; loaded = url; return }
                guard custom || online else { return }
                let result = await cache.image(url,pixels:pixels)
                guard !Task.isCancelled else { return }
                image = result
                loaded = url
            }
    }
}

struct PlaylistCover: View {
    let list: Playlist
    var body: some View {
        SleeveImage(key:list.id.uuidString) { TrackCollage(list:list) }
    }
}

private struct TrackCollage: View {
    @EnvironmentObject private var model: AppModel
    let list: Playlist
    var body: some View {
        let tracks = list.tracks.compactMap { model.library.tracks[$0] }
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            if tracks.count >= 4 {
                VStack(spacing: 0) {
                    ForEach(0..<2, id: \.self) { row in
                        HStack(spacing: 0) {
                            ForEach(0..<2, id: \.self) { column in
                                Cover(item: tracks[row * 2 + column], radius: 0).frame(width:side/2,height:side/2)
                            }
                        }
                    }
                }
            } else if let item = tracks.first {
                Cover(item: item, radius: 0).frame(width:side,height:side)
            } else {
                PlainSleeve(symbol:"music.note.list").frame(width:side,height:side)
            }
        }.aspectRatio(1,contentMode:.fit)
    }
}

struct SpecialSleeve: View {
    var liked: Bool
    var body: some View {
        LinearGradient(colors: liked ? [Color(hex:"5432DD"),Color(hex:"A989FF"),Color(hex:"82E1EB")] :
                       [Color(hex:"154259"),Color(hex:"228992"),Color(hex:"78E2BF")],
                       startPoint:.topLeading,endPoint:.bottomTrailing)
            .overlay {
                GeometryReader { geo in
                    Image(systemName: liked ? "heart.fill" : "arrow.down.circle.fill")
                        .font(.system(size: geo.size.width*0.42, weight: .bold)).foregroundStyle(.white)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }.aspectRatio(1,contentMode:.fit)
    }
}

extension ReferenceList {
    var artwork:URL? {
        guard let url = coverURL, url.scheme == "https", url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased(),
              ["mosaic.scdn.co","i.scdn.co","image-cdn-fa.spotifycdn.com","pickasso.spotifycdn.com"].contains(host)
        else { return nil }
        return url
    }
}

struct PersonalCover: View {
    let list: ReferenceList
    var body: some View {
        SleeveImage(key:list.url.lastPathComponent,remote:list.artwork) {
            // Plain type when offline, with a different tint for each playlist.
            let index = SpotifyShelf.index.lists.firstIndex { $0.id == list.id } ?? 0
            let inks = ["DC5436","283146","48302C","643261","355B46","1C4162"]
            GeometryReader { geo in
                let size = min(geo.size.width,geo.size.height)
                Color(hex:inks[index % inks.count]).overlay {
                    Text(String(list.name.trimmingCharacters(in:.whitespaces).prefix(2)).uppercased())
                        .font(.system(size:size * 0.45, weight:.black,design:.rounded))
                        .tracking(-size * 0.025).foregroundStyle(.white)
                }
            }
        }.accessibilityHidden(true)
    }
}

struct ProfileIcon:View {
    @AppStorage("luno.profile") private var name = "Мій профіль"
    let size:CGFloat
    var body: some View {
        Text(String(name.prefix(1)).uppercased()).font(.system(size:size*0.52,weight:.semibold,design:.rounded))
            .foregroundStyle(.black).frame(width:size,height:size)
            .background(LinearGradient(colors:[Color(hex:"FFBD81"),Color(hex:"F18462")],startPoint:.topLeading,endPoint:.bottomTrailing),in:Circle())
    }
}

struct LunoProfile:View {
    @EnvironmentObject private var model:AppModel
    @AppStorage("luno.profile") private var name = "Мій профіль"
    @State private var draft = ""
    @State private var edit = false
    var body: some View {
        List {
            HStack(spacing:16) {
                ProfileIcon(size:82)
                VStack(alignment:.leading,spacing:6) {
                    Text(name).font(.title2.bold())
                    Text("\(model.favorites.count) улюблених · \(model.all.filter(\.local).count) на iPhone").font(.caption)
                    Button("Змінити ім’я") { draft = name; edit = true }.buttonStyle(.bordered)
                }
            }.listRowBackground(Color.clear)
            NavigationLink { ListeningWeeks() } label: { Label("Статистика прослуховування",systemImage:"chart.bar.fill") }
            NavigationLink { HistoryPage() } label: { Label("Нещодавні",systemImage:"clock.arrow.circlepath") }
            Toggle(isOn:$model.privateSession) { Label("Без історії та статистики",systemImage:"eye.slash") }
            Toggle(isOn:Binding(get:{model.library.offline},set:model.setOffline)) { Label("Офлайн",systemImage:"wifi.slash") }
            Button { model.showSettings = true } label: { Label("Налаштування",systemImage:"gearshape") }
            Section("Мої плейлисти") {
                ForEach(model.library.playlists) { list in
                    NavigationLink(list.name) { PlaylistView(id:list.id) }
                }
                ForEach(SpotifyShelf.index.lists.prefix(6)) { list in
                    NavigationLink { ReferenceSongs(songs:list.tracks,name:list.name,source:list.url) } label: {
                        HStack { PersonalCover(list:list).frame(width:46,height:46).clipShape(RoundedRectangle(cornerRadius:7)); Text(list.name).lineLimit(2) }
                    }
                }
            }
        }.scrollContentBackground(.hidden).background { MusicBackdrop() }
        .navigationTitle("Профіль").navigationBarTitleDisplayMode(.inline)
        .alert("Ім’я в Luno",isPresented:$edit) {
            TextField("Ім’я",text:$draft)
            Button("Зберегти") { name = String(draft.trimmingCharacters(in:.whitespacesAndNewlines).prefix(40)) }
                .disabled(draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            Button("Скасувати",role:.cancel) {}
        }
    }
}

struct ListeningWeeks: View {
    @EnvironmentObject private var model:AppModel
    @ObservedObject private var diary = ListeningDiary.shared
    var body: some View {
        let stats = model.library.weeklyPlays ?? [:]
        List {
            Text("Luno враховує пісню, якщо вона звучала щонайменше 30 секунд. Дані за останні 12 тижнів зберігаються лише на iPhone.").font(.footnote).foregroundStyle(.secondary)
            if !diary.entries.isEmpty { catalogue }
            if stats.isEmpty && diary.entries.isEmpty { Label("Поки немає прослуховувань",systemImage:"waveform") }
            ForEach(stats.keys.sorted(by:>),id:\.self) { week in
                let counts = stats[week] ?? [:]
                let tracks = counts.keys.sorted { counts[$0,default:0] > counts[$1,default:0] }.compactMap { model.library.tracks[$0] }
                Section(week.replacingOccurrences(of:"-W",with:" · тиждень ")) {
                    ForEach(tracks.prefix(5)) { track in
                        HStack {
                            Cover(item:track,radius:8).frame(width:48,height:48)
                            VStack(alignment:.leading) {
                                Text(track.title).font(.headline).lineLimit(1)
                                Text(track.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Text("×\(counts[track.id,default:0])").font(.headline.monospacedDigit()).foregroundStyle(.tint)
                        }
                    }
                }
            }
        }.navigationTitle("Статистика").scrollContentBackground(.hidden).background { MusicBackdrop() }
    }

    @ViewBuilder private var catalogue: some View {
        let top = diary.top
        let people = Dictionary(grouping:top) { Recording.lead($0.song.artist) }.mapValues { $0.reduce(0) { $0 + $1.count } }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        Section("Увесь каталог") {
            LabeledContent("Прослуховувань",value:String(diary.plays))
            LabeledContent("Різних пісень",value:String(diary.entries.count))
        }
        Section("Найчастіші виконавці") {
            ForEach(people.prefix(5),id:\.key) { LabeledContent($0.key,value:"×\($0.value)") }
        }
        Section("Найчастіші пісні") {
            ForEach(Array(top.prefix(5).enumerated()),id:\.offset) { _,entry in row(entry.song,entry.count) }
        }
        ForEach(diary.weeks,id:\.week) { item in
            Section("Каталог · тиждень " + item.week.replacingOccurrences(of:"-W",with:" · ")) {
                ForEach(Array(item.songs.prefix(5).enumerated()),id:\.offset) { _,entry in row(entry.song,entry.count) }
            }
        }
    }

    private func row(_ song: SongReference,_ count: Int) -> some View {
        HStack {
            SongCover(song:song).frame(width:48,height:48)
            VStack(alignment:.leading) {
                Text(song.title).font(.headline).lineLimit(1)
                Text(song.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text("×\(count)").font(.headline.monospacedDigit()).foregroundStyle(.tint)
        }
    }
}
