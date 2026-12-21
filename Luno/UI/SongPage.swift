import SwiftUI

/// Sheets start with the system blue, so each of them sets the chosen accent again.
private struct SheetAccent: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let accent = Palette.accent(model.library.accent,dark:scheme == .dark)
        content.accentColor(accent).tint(accent)
    }
}

extension View {
    func lunoAccent() -> some View { modifier(SheetAccent()) }
}

/// Catalogue songs the listener saved. Kept apart from the library file, so old libraries stay as they are.
@MainActor final class LikedSongs: ObservableObject {
    static let shared = LikedSongs()
    static let storeKey = "luno.likedSongs"
    @Published private(set) var songs: [SongReference]
    private var keys: Set<String>
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.data(forKey:Self.storeKey).flatMap { try? JSONDecoder().decode([SongReference].self,from:$0) } ?? []
        songs = saved
        keys = Set(saved.map(\.key))
    }

    func contains(_ song: SongReference) -> Bool { keys.contains(song.key) }

    func toggle(_ song: SongReference) {
        let key = song.key
        if keys.remove(key) != nil { songs.removeAll { $0.key == key } }
        else { keys.insert(key); songs.insert(song,at:0) }
        if let data = try? JSONEncoder().encode(songs) { defaults.set(data,forKey:Self.storeKey) }
    }
}

struct SongHeart: View {
    let song: SongReference
    var size: CGFloat = 26
    @ObservedObject var liked = LikedSongs.shared
    var body: some View {
        let saved = liked.contains(song)
        Button { liked.toggle(song) } label: {
            Image(systemName:saved ? "checkmark.circle.fill" : "plus.circle").font(.system(size:size))
                .foregroundStyle(saved ? Color.accentColor : Color.primary.opacity(0.8))
                .frame(width:44,height:44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).sensoryFeedback(.selection,trigger:saved)
        .accessibilityLabel(saved ? "Прибрати з улюблених" : "До улюблених").accessibilityValue(song.title)
    }
}

/// Thin seek bar with the elapsed and the remaining time, shared by both players.
struct PlayTimeline: View {
    let time: Double
    let duration: Double
    @Binding var scrub: Double?
    let commit: (Double) -> Void
    var body: some View {
        let position = scrub ?? time
        VStack(spacing:-6) {
            SeekBar(time:time,duration:duration,preview:$scrub,commit:commit)
            HStack {
                Text(position.clock)
                Spacer()
                Text("−" + max(0,duration - position).clock)
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

/// The line that sounds right now, under the sleeve.
struct LyricPeek: View {
    let document: LyricSheet?
    let time: Double
    let open: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        if let document, document.timed {
            let index = document.active(at:time)
            let line = index.map { document.lines[$0].text } ?? ""
            Button(action:open) {
                Text(line.isEmpty ? "♪" : line).font(.title3.bold()).lineLimit(2).minimumScaleFactor(0.8)
                    .multilineTextAlignment(.leading).frame(maxWidth:.infinity,minHeight:52,alignment:.leading)
                    .id(index).transition(.opacity).contentShape(Rectangle())
            }
            .buttonStyle(.plain).animation(reduced ? nil : .easeOut(duration:0.25),value:index)
            .accessibilityHint("Відкрити текст")
        }
    }
}

/// Coloured card with large black lines. The current line is white, a tap on any line seeks to it.
struct LyricCard: View {
    let document: LyricSheet?
    let note: String
    let time: Double
    let shade: CoverShade
    var link: URL?
    let seek: (Double) -> Void
    /// Tells that this line sounds right now, for a recording with a longer opening.
    var align: ((Double) -> Void)? = nil
    let expand: () -> Void

    static func window(_ count: Int,current: Int?,size: Int = 7) -> Range<Int> {
        let start = min(max(0,(current ?? 0) - 1),max(0,count - size))
        return start..<min(count,start + size)
    }

    var body: some View {
        let current = document?.active(at:time)
        VStack(alignment:.leading,spacing:14) {
            HStack(spacing:8) {
                Text("Текст").font(.headline)
                Spacer()
                if let link {
                    ShareLink(item:link) { icon("square.and.arrow.up") }.accessibilityLabel("Поділитися піснею")
                }
                if document != nil {
                    Button(action:expand) { icon("arrow.up.left.and.arrow.down.right") }.accessibilityLabel("Увесь текст")
                }
            }.foregroundStyle(.white)
            if let document {
                VStack(alignment:.leading,spacing:12) {
                    ForEach(Self.window(document.lines.count,current:current),id:\.self) { index in
                        line(document.lines[index],active:index == current,past:index < (current ?? 0))
                    }
                }
                Text(document.source.rawValue + (document.corroboratedBy.map { " = " + $0.rawValue } ?? "") +
                     (document.timed ? (document.approximate && align != nil ? " · Час приблизний. Утримуй рядок, який звучить зараз" : "") : " · Без часу рядків"))
                    .font(.caption2).foregroundStyle(.black.opacity(0.62))
            } else { Text(note).font(.headline).foregroundStyle(.black.opacity(0.75)) }
        }
        .buttonStyle(.plain)
        .padding(18).frame(maxWidth:.infinity,alignment:.leading)
        .background(shade.card,in:RoundedRectangle(cornerRadius:12,style:.continuous))
        .animation(.easeOut(duration:0.2),value:current)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName:name).font(.footnote.bold()).foregroundStyle(.white).frame(width:34,height:34)
            .background(.black.opacity(0.45),in:Circle()).frame(width:40,height:44)
    }

    @ViewBuilder private func line(_ line: LyricSheet.Line,active: Bool,past: Bool) -> some View {
        let text = Text(line.text.isEmpty ? "♪" : line.text).font(.title2.bold()).multilineTextAlignment(.leading)
            .foregroundStyle(active || past ? Color.white.opacity(active ? 1 : 0.78) : Color.black.opacity(0.88))
            .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
        if let position = line.time {
            Button { seek(position) } label: { text }.accessibilityHint("Перейти до \(position.clock)")
                .contextMenu {
                    if let align { Button { align(position) } label: { Label("Цей рядок звучить зараз",systemImage:"waveform") } }
                }
        } else { text }
    }
}

/// Names, roles and the release date, the last card of the page.
struct SongCredits: View {
    let song: SongReference
    let find: (String) -> Void
    @EnvironmentObject private var model: AppModel
    @State private var details: SongCatalog.Song?
    @State private var proof: MusicBrainz.Match?

    static func day(_ text: String) -> String {
        guard let date = try? Date(text,strategy:.iso8601.year().month().day()) else { return text }
        return date.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier:"uk_UA")))
    }

    var body: some View {
        VStack(spacing:0) { if let details { card(details) } }
            .task(id:song.key) {
                details = nil; proof = nil
                guard model.online else { return }
                let hit = await SongDetails.shared.find(song)
                if !Task.isCancelled { details = hit }
                guard hit != nil, let match = await MusicBrainz.confirm(song), !Task.isCancelled else { return }
                proof = match
            }
    }

    private func card(_ details: SongCatalog.Song) -> some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Відомості").font(.headline)
            ForEach(Array((details.contributors ?? [details.artist]).enumerated()),id:\.offset) { place,person in
                Button { find(person.name) } label: {
                    HStack {
                        VStack(alignment:.leading,spacing:3) {
                            Text(person.name).font(.body.weight(.semibold))
                            Text(place == 0 || person.role == "Main" ? "Виконавець" : "Гість").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("Знайти пісні виконавця")
            }
            if let album = details.album?.title { fact("Альбом",album) }
            if let date = details.release_date ?? details.album?.release_date { fact("Дата виходу",Self.day(date)) }
            if let code = details.isrc ?? proof?.codes.first { fact("Код запису ISRC",code) }
            if let proof { Link("Запис підтверджено в MusicBrainz ↗",destination:proof.page).font(.footnote.weight(.semibold)) }
            Text("Дані каталогу · Deezer").font(.caption2).foregroundStyle(.secondary)
        }.padding(16).playerCard()
    }

    private func fact(_ name: String,_ value: String) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(value).font(.body.weight(.semibold))
            Text(name).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

/// The page of a catalogue song, built like the player of a file.
struct SongPage: View {
    let song: SongReference
    @ObservedObject var clock: SongClock
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var catalog: SongPlayback
    @State private var scrub: Double?
    @State private var words: LyricSheet?
    @State private var note = "Шукаємо текст пісні…"
    @State private var title = ""
    @State private var artist = ""
    @State private var named = ""
    @State private var correcting = false
    @State private var revision = 0
    @State private var reading = false
    @State private var queue = false
    @State private var sources = false
    @State private var buying = false
    @State private var collapsed = false
    @State private var shade = CoverShade.neutral
    @State private var shift = 0.0

    /// Words of the last songs, so that coming back to a song needs no new search.
    @MainActor private static var recent = [(key:String,sheet:LyricSheet)]()

    private var length: Double { clock.length > 0 ? clock.length : song.seconds }
    private var time: Double { scrub ?? clock.seconds }
    private var recording: String { song.key + "|" + (catalog.track?.id ?? "") }
    private var searching: Bool { catalog.wanted && catalog.track == nil }

    var body: some View {
        GeometryReader { geo in
            let inset: CGFloat = geo.size.height < 705 ? 19 : 24
            let side = max(136,min(geo.size.width - 2 * inset,geo.size.height - 400))
            ScrollView(showsIndicators:false) {
                VStack(spacing:18) {
                    VStack(spacing:10) {
                        header
                        Spacer(minLength:0)
                        stage(side)
                        Spacer(minLength:0)
                        info
                        PlayTimeline(time:clock.seconds,duration:length,scrub:$scrub,commit:catalog.seek)
                        controls
                        footer
                    }.frame(minHeight:max(500,geo.size.height - 74))
                    LyricCard(document:words,note:note,time:time - shift,shade:shade,link:link,
                              seek:{ catalog.seek(max(0,$0 + shift)) },align:{ align($0) }) { reading = true }
                    if let next = catalog.upcoming.first {
                        NextCard(title:next.title,artist:next.artist,queue:{ queue = true },play:catalog.next) { SongCover(song:next) }
                    }
                    PlayerStory(song:song,close:close)
                }
                .frame(maxWidth:530).padding(.horizontal,inset).padding(.top,10).padding(.bottom,30).frame(maxWidth:.infinity)
            }
            .playerScroll($collapsed,after:geo.size.height * 0.8,close:close)
            .overlay(alignment:.top) {
                if collapsed {
                    PlayerTopBar(title:song.title,artist:song.artist,shade:shade,progress:length > 0 ? clock.seconds / length : 0,
                                 playing:catalog.wanted,toggle:{ catalog.command(.toggle) }) { SongHeart(song:song,size:22) }
                }
            }
            .animation(.easeOut(duration:0.2),value:collapsed)
        }
        .background { ShadeBackdrop(shade:shade) }
        .lunoAccent().environment(\.colorScheme,.dark)
        .accessibilityAddTraits(.isModal)
        .alert("Пошук тексту",isPresented:$correcting) {
            TextField("Назва",text:$title)
            TextField("Виконавець",text:$artist)
            Button("Шукати") { revision += 1 }
            Button("Скасувати",role:.cancel) {}
        }
        .sheet(isPresented:$reading) { fullText }
        .sheet(isPresented:$queue) { upcoming.lunoAccent() }
        .sheet(isPresented:$sources) { ReferencePlayer(song:song).lunoAccent() }
        .sheet(isPresented:$buying) {
            ScrollView { SiteList(title:song.title,artist:song.artist,reference:song).padding(20).padding(.top,8) }
                .background { MusicBackdrop() }.lunoAccent()
        }

        .onChange(of:clock.length) { _,value in
            if song.seconds > 0, value > 0, !Recording.compatible(song.seconds,value) { words?.approximate = true }
        }
        .onChange(of:recording,initial:true) { _,value in shift = LyricShift.load(value) }
        .task(id:song.artwork(large:false)) { shade = await CoverShade.load(song.artwork(large:false)) }
        .task(id:"\(song.key)|\(revision)") { await findWords() }
    }

    private var link: URL? { catalog.track?.webURL ?? song.url }
    private func close() { catalog.open = false }
    private func again() { SourceBook.shared.forget(song); catalog.go(catalog.index) }

    private var header: some View {
        HStack {
            Button(action:close) {
                Image(systemName:"chevron.down").font(.title3.weight(.semibold)).frame(width:44,height:44,alignment:.leading).contentShape(Rectangle())
            }.accessibilityLabel("Згорнути")
            Spacer()
            Text(catalog.name.isEmpty ? "Зараз грає" : catalog.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            Spacer()
            Menu {
                Button("Шукати аудіоджерело ще раз",systemImage:"arrow.triangle.2.circlepath") { again() }
                Button("Завантажити файл",systemImage:"arrow.down.circle") { buying = true }
                Button("Інші джерела",systemImage:"square.stack.3d.up") { sources = true }
                Button("Уточнити пошук тексту",systemImage:"text.magnifyingglass") { correcting = true }

            } label: { Image(systemName:"ellipsis").font(.title3.weight(.semibold)).frame(width:44,height:44,alignment:.trailing) }
                .accessibilityLabel("Дії з піснею")
        }.buttonStyle(.plain)
    }

    private func stage(_ side: CGFloat) -> some View {
        VStack(alignment:.leading,spacing:12) {
                SongCover(song:song,large:true).frame(width:side,height:side)
                    .shadow(color:.black.opacity(0.30),radius:18,y:8).frame(maxWidth:.infinity)
                    .overlay { if searching { ProgressView().controlSize(.large).tint(.white).padding(22).background(.black.opacity(0.55),in:Circle()) } }
            if catalog.missing {
                VStack(alignment:.leading,spacing:8) {
                    ArtistPageButton(song:song,songs:catalog.songs)
                    Text((catalog.note.isEmpty ? "" : catalog.note + " ") + "Для фонового відтворення в Luno додай файл або під’єднай свій сервер.")
                        .font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
                    HStack(spacing:10) {
                        Button("Додати файл") { model.showImporter = true }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                        Button("Шукати ще раз") { again() }.buttonStyle(.bordered)
                    }.font(.footnote.bold())
                }
            } else if !catalog.note.isEmpty { Text(catalog.note).font(.footnote).foregroundStyle(.secondary) }
            LyricPeek(document:words,time:time - shift) { reading = true }
        }
    }

    private var info: some View {
        HStack(spacing:4) {
            VStack(alignment:.leading,spacing:3) {
                Text(song.title).font(.title2.bold()).lineLimit(2).minimumScaleFactor(0.8)
                Text(song.artist).font(.body).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth:.infinity,alignment:.leading).accessibilityElement(children:.combine)
            SongHeart(song:song,size:27)
        }
    }

    private var controls: some View {
        HStack(spacing:0) {
            Button(action:catalog.shuffle) {
                Image(systemName:"shuffle").font(.title3).foregroundStyle(catalog.shuffled ? Color.accentColor : Color.primary)
                    .frame(width:44,height:54,alignment:.leading)
            }.accessibilityLabel("Перемішати").accessibilityAddTraits(catalog.shuffled ? .isSelected : [])
            Spacer(minLength:0)
            Button(action:catalog.previous) { Image(systemName:"backward.end.fill").font(.system(size:30)).frame(width:54,height:54) }
                .accessibilityLabel("Попередня пісня")
            Spacer(minLength:0)
            Button { catalog.command(.toggle) } label: {
                Image(systemName:catalog.wanted ? "pause.fill" : "play.fill").font(.system(size:27,weight:.bold)).foregroundStyle(.black)
                    .frame(width:66,height:66).background(.white,in:Circle())
            }.accessibilityLabel(catalog.wanted ? "Пауза" : "Відтворити")
            Spacer(minLength:0)
            Button(action:catalog.next) { Image(systemName:"forward.end.fill").font(.system(size:30)).frame(width:54,height:54) }
                .disabled(!catalog.canGoForward).opacity(catalog.canGoForward ? 1 : 0.4).accessibilityLabel("Наступна пісня")
            Spacer(minLength:0)
            Button(action:catalog.cycle) {
                Image(systemName:catalog.loop == .one ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(catalog.loop == .off ? Color.primary : Color.accentColor).frame(width:44,height:54,alignment:.trailing)
            }.accessibilityLabel(catalog.loop.label)
        }.buttonStyle(.plain)
    }

    private var footer: some View {
        HStack(spacing:4) {
            RoutePicker(dark:true).frame(width:32,height:44).accessibilityLabel("Вибрати аудіовихід")
            if catalog.track != nil { SourceLabel(engine:model.engine,track:catalog.track) }

            Spacer(minLength:0)
            if catalog.track != nil { SpeedMenu(engine:model.engine) }
            if let link { ShareLink(item:link) { Image(systemName:"square.and.arrow.up").font(.body).frame(width:44,height:44) }.accessibilityLabel("Поділитися піснею") }
            Button { reading = true } label: { Image(systemName:"quote.bubble").font(.body).frame(width:44,height:44) }.accessibilityLabel("Текст")
            Button { queue = true } label: { Image(systemName:"list.bullet").font(.title3).frame(width:44,height:44,alignment:.trailing) }
                .accessibilityLabel("Черга")
        }.buttonStyle(.plain)
    }

    private var fullText: some View {
        VStack(spacing:8) {
            HStack(spacing:12) {
                SongCover(song:song).frame(width:44,height:44)
                VStack(alignment:.leading,spacing:2) {
                    Text(song.title).font(.headline).lineLimit(1)
                    Text(song.artist).font(.subheadline).opacity(0.75).lineLimit(1)
                }
                Spacer()
                Button { reading = false } label: { Image(systemName:"chevron.down").font(.headline).frame(width:44,height:44) }
                    .buttonStyle(.plain).accessibilityLabel("Закрити текст")
            }.padding(.horizontal,20).padding(.top,18)
            if let words {
                LyricLines(document:words,time:time,shift:shift,externalSeek:catalog.seek,align:{ align($0) })
                    .id("\(song.key)|\(revision)|\(words.source.rawValue)")
                if words.approximate && shift == 0 {
                    Text("Цей запис має іншу тривалість. Утримуй рядок, який зараз звучить, щоб синхронізувати текст.")
                        .font(.footnote.weight(.medium)).multilineTextAlignment(.center).padding(.horizontal,22)
                }
                LyricsAttribution(sheet:words).padding(.bottom,10)
            } else { Text(note).padding(24).frame(maxHeight:.infinity) }
        }
        .background { shade.deep.ignoresSafeArea() }.environment(\.colorScheme,.dark)
    }

    private var upcoming: some View {
        NavigationStack {
            List {
                Section("Зараз грає") { row(song) }
                if !catalog.upcoming.isEmpty {
                    Section("Далі") {
                        ForEach(Array(catalog.upcoming.prefix(80).enumerated()),id:\.offset) { place,next in
                            Button { queue = false; catalog.go(catalog.index + 1 + place) } label: { row(next) }.buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("Черга").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { queue = false } }
        }.presentationDetents([.medium,.large])
    }

    private func row(_ song: SongReference) -> some View {
        HStack(spacing:12) {
            SongCover(song:song).frame(width:46,height:46)
            VStack(alignment:.leading,spacing:3) {
                Text(song.title).font(.body.weight(.medium)).lineLimit(1)
                Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength:0)
        }.contentShape(Rectangle())
    }

    /// Remembers for this recording that the line sounds right now.
    private func align(_ position: Double) {
        shift = clock.seconds - position
        LyricShift.save(shift,for:recording)
    }

    private func show(_ sheet: LyricSheet) {
        var sheet = sheet
        if song.seconds > 0, clock.length > 0, !Recording.compatible(song.seconds,clock.length) { sheet.approximate = true }
        words = sheet
    }

    private func findWords() async {
        let deadline = ContinuousClock.now.advanced(by:.milliseconds(4650))
        if revision == 0, let known = Self.recent.first(where:{ $0.key == song.key }) { show(known.sheet); return }
        words = nil
        note = "Шукаємо текст пісні…"
        if named != song.key { named = song.key; title = song.title; artist = song.artist }
        var item = Track(title:title,artist:artist)
        item.duration = song.seconds
        item.streamID = song.spotifyCode ?? song.link
        do {
            let result = try await LyricsRace.lookup(item,deadline:deadline) { show($0) }
            guard !Task.isCancelled else { return }
            show(result)
            Self.recent = [(key:song.key,sheet:result)] + Self.recent.filter { $0.key != song.key }.prefix(29)
        } catch {
            guard !Task.isCancelled else { return }
            switch error as? LyricsIssue {
            case .timeout, .unavailable: note = "Сайти з текстами не відповіли за 5 секунд. Повторити можна в меню «…»."
            case .instrumental: note = "Це інструментальна пісня, слів у ній немає."
            default: note = "Жоден із сайтів не знає тексту цієї пісні. Уточнити назву можна в меню «…»."
            }
        }
    }
}
