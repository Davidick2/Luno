import SwiftUI

// The top of the home screen: one large button for music without choosing, with the listener's artists around it.

extension Font {
    /// Wide letters for the names of pages and for the name of the app.
    static func wide(_ style: Font.TextStyle,_ weight: Font.Weight = .semibold) -> Font {
        Font.system(style).weight(weight).width(.expanded)
    }
}

struct LunoMark: View {
    var body: some View {
        HStack(spacing:7) {
            Image(systemName:"moon.fill").font(.system(size:13,weight:.bold)).foregroundStyle(.tint)
            Text(verbatim:"LUNO").font(.system(size:16,weight:.bold)).fontWidth(.expanded).tracking(2)
        }
        .accessibilityElement(children:.ignore).accessibilityLabel("Luno").accessibilityAddTraits(.isHeader)
    }
}

/// Avatar, the name of the app and the new releases.
struct HomeTopBar: View {
    @EnvironmentObject private var model: AppModel
    var body: some View {
        ZStack {
            LunoMark()
            HStack {
                Button { model.showDrawer = true } label: { ProfileIcon(size:42) }.accessibilityLabel("Мій профіль")
                Spacer()
                NavigationLink { ReleaseList() } label: {
                    Image(systemName:"bell").font(.system(size:18,weight:.semibold))
                        .frame(width:44,height:44).background(Color.primary.opacity(0.09),in:Circle())
                }.accessibilityLabel("Ваші оновлення")
            }.buttonStyle(.plain)
        }.padding(.horizontal,17).padding(.vertical,6)
    }
}

/// The listener's songs that have sound now, the favourite artists first.
@MainActor struct HomeMusic {
    var taste = Taste()
    var ready = [SongReference]()

    static func read(_ model: AppModel) -> HomeMusic {
        var plays = [(artist: String,count: Int)]()
        for week in (model.library.weeklyPlays ?? [:]).values {
            for (id,count) in week { if let item = model.library.tracks[id] { plays.append((artist:item.artist,count:count)) } }
        }
        let liked = LikedSongs.shared.songs
        var seen = Set<String>()
        let ready = (liked + SpotifyShelf.own).filter { model.sourceState(of:$0) == .ready && seen.insert(PlaylistAudit.name($0)).inserted }
        let taste = Taste.read(diary:Array(ListeningDiary.shared.entries.values),liked:liked,followed:FollowedArtists.shared.names,plays:plays,
                               lists:SpotifyShelf.index.lists.prefix(6).flatMap(\.tracks))
        return HomeMusic(taste:taste,ready:taste.sorted(ready))
    }
}

/// What the large button plays.
enum StageMood: String, CaseIterable, Identifiable {
    case all = "Усе підряд", liked = "Лише улюблене", fresh = "Ще не слухали", cyrillic = "Кирилицею", latin = "Іноземне"
    var id: String { rawValue }

    func fits(_ song: SongReference,liked: Set<String>,heard: Set<String>) -> Bool {
        switch self {
        case .all: return true
        case .liked: return liked.contains(song.key)
        case .fresh: return !heard.contains(song.key)
        case .cyrillic: return SongCatalog.cyrillic(song.title + song.artist)
        case .latin: return !SongCatalog.cyrillic(song.title + song.artist)
        }
    }
}

enum DayPart {
    static func greeting(_ hour: Int) -> String {
        switch hour {
        case 5..<11: return "Доброго ранку"
        case 11..<17: return "Добрий день"
        case 17..<23: return "Добрий вечір"
        default: return "Доброї ночі"
        }
    }
    static func title(_ hour: Int) -> String {
        switch hour {
        case 5..<11: return "Музика твого ранку"
        case 11..<17: return "Музика твого дня"
        case 17..<23: return "Музика твого вечора"
        default: return "Музика твоєї ночі"
        }
    }
}

struct HomeStage: View {
    static let name = "Музика для тебе"
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var catalog: SongPlayback
    @AppStorage("luno.profile") private var profile = "Мій профіль"
    @AppStorage("luno.stage.mood") private var chosen = StageMood.all.rawValue
    @State private var music = HomeMusic()
    @State private var open = [SongReference]()
    @State private var faces = [SongReference]()
    @State private var hour = Calendar.current.component(.hour,from:Date())
    @State private var session: SongSession?

    private var mood: StageMood { StageMood(rawValue:chosen) ?? .all }
    private var active: Bool { catalog.song != nil && catalog.name == Self.name }
    private var greeting: String {
        let name = profile.trimmingCharacters(in:.whitespaces)
        return DayPart.greeting(hour) + (name.isEmpty || name == "Мій профіль" ? "" : ", " + name)
    }
    private var pool: [SongReference] {
        let liked = Set(LikedSongs.shared.songs.map(\.key)), heard = music.taste.heard
        let own = music.ready.filter { mood.fits($0,liked:liked,heard:heard) }
        // Three songs are no evening. The checked open catalogue helps, but never pretends to be the listener's own music.
        return own.count >= 12 || mood == .liked ? own : own + open.filter { mood.fits($0,liked:liked,heard:heard) }
    }
    private var files: [Track] { model.all.filter(\.local) }

    var body: some View {
        let songs = pool
        VStack(spacing:0) {
            Text(greeting).font(.subheadline).foregroundStyle(.secondary)
            Text(DayPart.title(hour)).font(.wide(.title2)).multilineTextAlignment(.center).padding(.top,6)
            ring.padding(.vertical,14)
            HStack(spacing:10) {
                Menu {
                    Picker("Що грати",selection:$chosen) { ForEach(StageMood.allCases) { Text($0.rawValue).tag($0.rawValue) } }
                } label: {
                    Label(mood.rawValue,systemImage:"slider.horizontal.3").font(.subheadline.weight(.medium))
                        .padding(.horizontal,16).frame(minHeight:44).background(Color.primary.opacity(0.09),in:Capsule())
                }.buttonStyle(.plain)
            }
            Text(note(songs)).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.top,10)
        }
        .frame(maxWidth:.infinity).padding(.top,8)
        .plays($session)
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)) { _ in
            hour = Calendar.current.component(.hour,from:Date())
        }
        .task(id:"\(model.online)|\(model.sources)") {
            music = HomeMusic.read(model)
            faces = Self.faces(music)
            guard model.online, open.isEmpty else { return }
            let found = await SongVault.shared.list(limit:300)
            if !Task.isCancelled { open = found }
        }
    }

    private func note(_ songs: [SongReference]) -> String {
        guard model.online else { return files.isEmpty ? "Немає збережених пісень на iPhone" : "Без мережі: пісень на iPhone \(files.count)" }
        let mine = Set(music.ready.map(\.id)), own = songs.filter { mine.contains($0.id) }.count
        if songs.isEmpty { return mood == .liked ? "Серед улюблених ще немає пісень зі звуком" : "Для цього вибору пісень ще немає" }
        return own == songs.count ? "Твоїх пісень зі звуком: \(own)" : "Твоїх пісень: \(own), відкритих записів: \(songs.count - own)"
    }

    /// One sleeve for each artist, those with sound first.
    private static func faces(_ music: HomeMusic) -> [SongReference] {
        var seen = Set<String>(), result = [SongReference]()
        for song in music.ready + music.taste.sorted(SpotifyShelf.own) where song.artwork(large:false) != nil {
            if seen.insert(Recording.words(Recording.lead(song.artist))).inserted { result.append(song) }
            if result.count == 8 { break }
        }
        return result
    }

    private var ring: some View {
        ZStack {
            ForEach(Array(faces.enumerated()),id:\.offset) { place,song in
                let angle = Double(place) * 0.7854 - 1.1781
                StageShape(song:song,kind:place % 4)
                    .rotationEffect(.radians(angle + 1.5708))
                    .offset(x:CGFloat(cos(angle)) * 122,y:CGFloat(sin(angle)) * 122)
            }
            StageButton(active:active,mood:mood.rawValue,press:press)
        }.frame(width:330,height:330)
    }

    private func press() {
        if active { model.command(.toggle); return }
        guard model.online else {
            if files.isEmpty { model.notice = "Без мережі грають лише пісні, збережені на iPhone." } else { model.playShuffled(files) }
            return
        }
        let songs = Self.order(pool)
        guard !songs.isEmpty else {
            model.notice = mood == .liked ? "Збережи кілька пісень зі звуком, і вони заграють тут." : "Для цього вибору пісень ще немає. Спробуй «Усе підряд»."
            return
        }
        session = SongSession(songs:songs,name:Self.name)
    }

    /// Favourites come early, but the order is new every time.
    static func order(_ songs: [SongReference],size: Int = 40) -> [SongReference] {
        var result = [SongReference]()
        for start in stride(from:0,to:songs.count,by:size) {
            result += songs[start..<min(songs.count,start + size)].shuffled()
        }
        return Array(result.prefix(500))
    }
}

/// Apart from the stage, because the engine reports its time five times a second.
private struct StageButton: View {
    let active: Bool
    let mood: String
    let press: () -> Void
    @EnvironmentObject private var engine: PlaybackEngine
    @State private var taps = 0
    var body: some View {
        let playing = active && engine.playing
        Button { taps += 1; press() } label: {
            ZStack {
                Circle().fill(Color.primary.opacity(0.10))
                Circle().strokeBorder(Color.primary.opacity(0.14),lineWidth:1)
                if active && engine.loading { ProgressView().controlSize(.large) }
                else {
                    Image(systemName:playing ? "pause.fill" : "play.fill").font(.system(size:42,weight:.bold))
                        .contentTransition(.symbolEffect(.replace))
                }
            }.frame(width:138,height:138).contentShape(Circle())
        }
        .buttonStyle(.plain).sensoryFeedback(.selection,trigger:taps)
        .accessibilityLabel(playing ? "Пауза" : "Слухати, \(mood)")
    }
}

/// A sleeve cut to one of four simple shapes.
private struct StageShape: View {
    let song: SongReference
    let kind: Int
    var body: some View {
        let cover = SongCover(song:song)
        Group {
            switch kind {
            case 0: cover.frame(width:70,height:70).clipShape(Circle())
            case 1: cover.frame(width:92,height:92).frame(width:50,height:88).clipShape(Capsule())
            case 2: cover.frame(width:68,height:68)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius:34,bottomLeadingRadius:34,bottomTrailingRadius:34,topTrailingRadius:6,style:.continuous))
            default: cover.frame(width:88,height:88).frame(width:86,height:44)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius:43,bottomLeadingRadius:6,bottomTrailingRadius:6,topTrailingRadius:43,style:.continuous))
            }
        }.accessibilityHidden(true)
    }
}

/// A square sleeve with the name of the mix on a light strip.
struct LabelSleeve: View {
    let song: SongReference
    let label: String
    var body: some View {
        SongCover(song:song,large:true)
            .overlay { LinearGradient(colors:[.clear,.black.opacity(0.45)],startPoint:.center,endPoint:.bottom) }
            .overlay(alignment:.bottomLeading) {
                Text(label).font(.footnote.bold()).foregroundStyle(.black).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal,11).frame(maxWidth:.infinity,minHeight:26,alignment:.leading)
                    .background(Color.white.opacity(0.92),in:Capsule()).padding(9)
            }
            .overlay(alignment:.topLeading) { Image(systemName:"moon.fill").font(.caption2).foregroundStyle(.white).padding(11) }
            .clipShape(RoundedRectangle(cornerRadius:20,style:.continuous))
    }
}

/// Mixes in a row, each opens as a list.
struct MixShelf: View {
    let title: String
    let mixes: [Taste.Mix]
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(title).font(.title2.bold())
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(alignment:.top,spacing:14) {
                    ForEach(mixes) { mix in
                        NavigationLink { SongListPage(title:mix.name,note:mix.note,songs:mix.songs) } label: {
                            VStack(alignment:.leading,spacing:9) {
                                if let cover = mix.songs.first(where:{ $0.artwork(large:true) != nil }) ?? mix.songs.first {
                                    LabelSleeve(song:cover,label:mix.name).frame(width:164,height:164)
                                }
                                Text(mix.note).font(.footnote).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                            }.frame(width:164,alignment:.leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("\(mix.name), \(mix.note)")
                    }
                }
            }.scrollClipDisabled()
        }
    }
}

/// Songs of one artist the listener returns to.
struct BecauseShelf: Identifiable {
    let artist: String
    let songs: [SongReference]
    var id: String { artist }
}

extension Taste {
    /// Up to three favourite artists with enough songs for a row.
    func because(_ songs: [SongReference],count: Int = 3,least: Int = 4) -> [BecauseShelf] {
        let groups = Dictionary(grouping:songs) { Recording.words(Recording.lead($0.artist)) }
        return Array(artists.compactMap { name -> BecauseShelf? in
            guard let own = groups[name], own.count >= least, let first = own.first else { return nil }
            return BecauseShelf(artist:Recording.lead(first.artist),songs:own)
        }.prefix(count))
    }

    /// One mix for each favourite artist: the own songs of the artist and others in the same language.
    func artistMixes(_ songs: [SongReference],day: Int,count: Int = 8) -> [Mix] {
        let groups = Dictionary(grouping:songs) { Recording.words(Recording.lead($0.artist)) }
        var result = [Mix]()
        for name in artists {
            guard result.count < count else { break }
            guard let own = groups[name], own.count >= 3, let first = own.first else { continue }
            var dice = Dice(state:UInt64(bitPattern:Int64(day * 53 + result.count)))
            let local = SongCatalog.cyrillic(first.title + first.artist)
            let others = songs.filter { Recording.words(Recording.lead($0.artist)) != name && SongCatalog.cyrillic($0.title + $0.artist) == local }
                .shuffled(using:&dice).prefix(20)
            let lead = Recording.lead(first.artist)
            var guests = [String]()
            for song in others where guests.count < 3 {
                let guest = Recording.lead(song.artist)
                if !guests.contains(guest) { guests.append(guest) }
            }
            // The first song belongs to the artist, so the mix starts and looks like its name.
            let head = own.shuffled(using:&dice)
            let rest = (Array(head.dropFirst()) + others).shuffled(using:&dice)
            result.append(Mix(id:100 + result.count,name:"\(lead) · Мікс",note:([lead] + guests).joined(separator:", "),songs:Array(head.prefix(1)) + rest))
        }
        return result
    }
}
