import Foundation

/// Catalogue songs that were heard for at least thirty seconds. Only this iPhone knows them.
/// Files and streams of the library keep their own history in `LibraryState`.
@MainActor final class ListeningDiary: ObservableObject {
    static let shared = ListeningDiary()

    struct Entry: Codable {
        var song: SongReference
        var count: Int
        var last: Date
        var weeks: [String:Int]
    }

    @Published private(set) var entries: [String:Entry]
    private let file: URL

    init(file: URL = URL.applicationSupportDirectory.appendingPathComponent("Luno/diary-v1.json")) {
        self.file = file
        entries = (try? Data(contentsOf:file)).flatMap { try? JSONDecoder().decode([String:Entry].self,from:$0) } ?? [:]
    }

    static func week(_ date: Date) -> String {
        let calendar = Calendar(identifier:.iso8601)
        return String(format:"%04d-W%02d",calendar.component(.yearForWeekOfYear,from:date),calendar.component(.weekOfYear,from:date))
    }

    func add(_ song: SongReference,at date: Date = Date()) {
        let key = song.key
        guard !key.isEmpty else { return }
        var entry = entries[key] ?? Entry(song:song,count:0,last:date,weeks:[:])
        entry.song = song
        entry.count += 1
        entry.last = date
        entry.weeks[Self.week(date),default:0] += 1
        for old in entry.weeks.keys.sorted().dropLast(12) { entry.weeks[old] = nil }
        entries[key] = entry
        // The oldest songs leave first, so the file stays small.
        if entries.count > 800 { for old in entries.sorted(by:{ $0.value.last < $1.value.last }).prefix(100) { entries[old.key] = nil } }
        save()
    }

    func clear() { entries = [:]; save() }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try? data.write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }

    var recent: [SongReference] { entries.values.sorted { $0.last > $1.last }.map(\.song) }
    var top: [Entry] { entries.values.sorted { $0.count != $1.count ? $0.count > $1.count : $0.last > $1.last } }
    var plays: Int { entries.values.reduce(0) { $0 + $1.count } }
    var weeks: [(week: String,songs: [(song: SongReference,count: Int)])] {
        var all = [String:[(song: SongReference,count: Int)]]()
        for entry in entries.values { for (week,count) in entry.weeks { all[week,default:[]].append((entry.song,count)) } }
        return all.keys.sorted(by:>).map { week in (week,(all[week] ?? []).sorted { $0.count != $1.count ? $0.count > $1.count : $0.song.title < $1.song.title }) }
    }
}

/// What the listener likes, from plays, saved songs and followed artists. The own playlists help until there is a history.
struct Taste: Sendable {
    /// Artist names the way `Recording.words` writes them, the favourite first.
    var artists = [String]()
    var heard = Set<String>()

    static func read(diary: [ListeningDiary.Entry],liked: [SongReference],followed: [String],plays: [(artist: String,count: Int)],
                     lists: [SongReference]) -> Taste {
        var score = [String:Double]()
        func add(_ artist: String,_ value: Double) {
            let name = Recording.words(Recording.lead(artist))
            if !name.isEmpty { score[name,default:0] += value }
        }
        for entry in diary { add(entry.song.artist,Double(min(entry.count,12))) }
        for song in liked { add(song.artist,3) }
        for name in followed { add(name,8) }
        for item in plays { add(item.artist,Double(min(item.count,12))) }
        for song in lists { add(song.artist,0.4) }
        return Taste(artists:score.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key),heard:Set(diary.map { $0.song.key }))
    }

    struct Mix: Identifiable, Sendable {
        let id: Int
        let name: String
        let note: String
        let songs: [SongReference]
    }

    /// The same mix for the whole day, another one tomorrow.
    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    /// The favourite artists lead, every artist keeps the order of the playlists.
    func sorted(_ songs: [SongReference]) -> [SongReference] {
        let place = Dictionary(artists.enumerated().map { ($0.element,$0.offset) },uniquingKeysWith:{ first,_ in first })
        return songs.enumerated().map { (song:$0.element,rank:place[Recording.words(Recording.lead($0.element.artist))] ?? .max,order:$0.offset) }
            .sorted { ($0.rank,$0.order) < ($1.rank,$1.order) }.map(\.song)
    }

    /// Mixes of nothing but the listener's own playable songs: three favourite artists and others in the same language.
    func own(_ songs: [SongReference],day: Int,count: Int = 5) -> [Mix] {
        guard songs.count >= 12 else { return [] }
        let byArtist = Dictionary(grouping:songs) { Recording.words(Recording.lead($0.artist)) }
        let leaders = artists.filter { byArtist[$0] != nil }
        var result = [Mix]()
        for number in 0..<count {
            let group = Array(leaders.dropFirst(number * 3).prefix(3))
            guard !group.isEmpty else { break }
            var dice = Dice(state:UInt64(bitPattern:Int64(day * 31 + number)))
            var picked = [SongReference]()
            for name in group { picked += (byArtist[name] ?? []).shuffled(using:&dice).prefix(12) }
            let used = Set(picked.map(\.id)), local = picked.filter { SongCatalog.cyrillic($0.title) }.count * 2 > picked.count
            let rest = songs.filter { !used.contains($0.id) && SongCatalog.cyrillic($0.title) == local }.shuffled(using:&dice)
            picked += rest.prefix(max(0,40 - picked.count))
            picked.shuffle(using:&dice)
            result.append(Mix(id:number,name:"Мікс дня \(number + 1)",note:group.compactMap { byArtist[$0]?.first.map { Recording.lead($0.artist) } }.joined(separator:", "),songs:picked))
        }
        return result
    }

    /// Each mix has three favourite artists and other popular songs of the same genre and language.
    func mixes(_ entries: [CatalogEntry],day: Int,count: Int = 5) -> [Mix] {
        let open = entries.filter(\.ready)
        let byArtist = Dictionary(grouping:open) { Recording.words(Recording.lead($0.artist)) }
        let mine = artists.filter { byArtist[$0] != nil }.prefix(count * 3)
        var result = [Mix]()
        for number in 0..<count {
            let group = Array(mine.dropFirst(number * 3).prefix(3))
            guard !group.isEmpty else { break }
            var dice = Dice(state:UInt64(bitPattern:Int64(day * 31 + number)))
            var own = [CatalogEntry]()
            for name in group {
                let songs = (byArtist[name] ?? []).sorted { $0.id < $1.id }
                own.append(contentsOf:songs.shuffled(using:&dice).prefix(7))
            }
            let kinds = Dictionary(grouping:own) { $0.genre + $0.language }
            let kind = kinds.max { ($0.value.count,$0.key) < ($1.value.count,$1.key) }?.key ?? ""
            let used = Set(own.map(\.id)), names = Set(group)
            let pool = open.filter { $0.genre + $0.language == kind && !used.contains($0.id) && !names.contains(Recording.words(Recording.lead($0.artist))) }
                .sorted { $0.rank != $1.rank ? $0.rank > $1.rank : $0.id < $1.id }.prefix(250)
            // New songs first, known ones fill the rest.
            let others = pool.shuffled(using:&dice), fresh = others.filter { !heard.contains($0.reference.key) }
            let rest: [CatalogEntry] = fresh + others.filter { heard.contains($0.reference.key) }
            var songs: [CatalogEntry] = own + Array(rest.prefix(max(0,40 - own.count)))
            songs.shuffle(using:&dice)
            let shown = group.compactMap { byArtist[$0]?.first.map { Recording.lead($0.artist) } }
            result.append(Mix(id:number,name:"Мікс дня \(number + 1)",note:shown.joined(separator:", "),songs:songs.map(\.reference)))
        }
        return result
    }
}
