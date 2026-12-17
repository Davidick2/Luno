import Foundation

/// One song of Luno's own catalogue. Names, dates and sleeves come from Deezer, or from the open source that also has the sound.
struct CatalogEntry: Sendable, Identifiable, Equatable {
    let id: Int
    var title: String
    var artist: String
    var artistID: Int
    var album: String
    var date: String
    var seconds: Int
    var genre: String
    var language: String
    var rank: Int
    var cover: String
    /// The permitted source with the whole sound, or nothing.
    var open: String

    var year: Int { Int(date.prefix(4)) ?? 0 }
    /// A whole recording in a permitted source is known. Anything else is shown, but never counted as playable.
    var ready: Bool { !open.isEmpty }

    var picture: String? {
        if cover.count == 32 { return "https://cdn-images.dzcdn.net/images/cover/\(cover)/500x500-000000-80-0-0.jpg" }
        if OpenJamendo.valid(cover) { return "https://usercontent.jamendo.com/?type=album&id=\(cover)&width=300" }
        let part = cover.split(separator:"/")
        return part.count == 2 ? "https://\(part[0])/content/\(part[1])/1000x1000.jpg" : nil
    }

    var reference: SongReference {
        let source = SongSource(open)
        return SongReference(title:title,artist:artist,link:id > 0 ? "https://www.deezer.com/track/\(id)" : source?.page ?? "",suffix:-1,durationMS:seconds * 1000,
                             image:picture,deezer:id > 0 ? id : nil,unavailable:ready ? nil : true,open:ready ? open : nil)
    }

    init?(line: Substring) {
        let part = line.split(separator:"\t",omittingEmptySubsequences:false)
        guard part.count == 12, let number = Int(part[0]), !part[1].isEmpty, !part[2].isEmpty else { return nil }
        // Lists of older versions have something else in the last column. It is not a source.
        let source = SongSource(String(part[11]))
        guard number > 0 || source != nil else { return nil }
        id = number > 0 ? number : source?.number ?? 0
        title = String(part[1]); artist = String(part[2]); artistID = Int(part[3]) ?? 0; album = String(part[4]); date = String(part[5])
        seconds = Int(part[6]) ?? 0; genre = String(part[7]); language = String(part[8]); rank = Int(part[9]) ?? 0
        cover = String(part[10]); open = source?.text ?? ""
    }

    init(_ song: SongCatalog.Song,date: String,genre: String,language: String) {
        id = song.id; title = song.title; artist = song.artist.name; artistID = song.artist.id ?? 0
        album = song.album?.title ?? ""; self.date = date; seconds = song.duration; self.genre = genre; self.language = language
        rank = Int(song.rank ?? 0); open = ""
        let path = song.album?.cover_big.flatMap { URL(string:$0) }?.pathComponents ?? []
        cover = path.firstIndex(of:"cover").flatMap { path.indices.contains($0 + 1) ? path[$0 + 1] : nil } ?? ""
        if cover.count != 32 { cover = "" }
    }

    var line: String {
        func clean(_ text: String) -> String { text.split(whereSeparator:{ $0.isWhitespace }).joined(separator:" ") }
        return [String(max(0,id)),clean(title),clean(artist),String(artistID),clean(album),date,String(seconds),genre,language,String(rank),cover,open].joined(separator:"\t")
    }
}

enum SongGenre: String, CaseIterable, Identifiable {
    case pop, rap, rock, dance, rnb, alternative, other
    var id: String { rawValue }
    var name: String {
        switch self {
        case .pop: return "Поп"
        case .rap: return "Реп і хіп-хоп"
        case .rock: return "Рок"
        case .dance: return "Електронна"
        case .rnb: return "R&B"
        case .alternative: return "Альтернатива"
        case .other: return "Інше"
        }
    }
    private var words: [String] {
        switch self {
        case .pop: return ["поп","pop"]
        case .rap: return ["реп","рэп","rap","хіп хоп","хип хоп","hip hop","hiphop"]
        case .rock: return ["рок","rock"]
        case .dance: return ["електроніка","електронна","электроника","электронная","electronic","electro","dance","edm","house","хаус","техно","techno"]
        case .rnb: return ["r b","rnb","рнб","ритм н блюз","soul","соул"]
        case .alternative: return ["альтернатива","alternative","інді","инди","indie"]
        case .other: return []
        }
    }
    static func named(_ text: String) -> SongGenre? { allCases.first { $0.words.contains(text) } }
}

/// Writes Cyrillic and Latin names the same way, so "макс корж" also finds "Max Korzh".
enum Latin {
    private static let letters: [Character:String] = ["а":"a","б":"b","в":"v","г":"g","ґ":"g","д":"d","е":"e","ё":"e","є":"e","ж":"zh","з":"z","и":"i","і":"i",
        "ї":"i","й":"i","к":"k","л":"l","м":"m","н":"n","о":"o","п":"p","р":"r","с":"s","т":"t","у":"u","ў":"u","ф":"f","х":"h","ц":"ts","ч":"ch","ш":"sh",
        "щ":"sh","ъ":"","ы":"i","ь":"","э":"e","ю":"iu","я":"ia"]

    static func plain(_ text: String) -> String {
        Recording.words(text).map { letters[$0] ?? String($0) }.joined()
    }

    static func fold(_ word: String) -> String {
        var text = plain(word).folding(options:.diacriticInsensitive,locale:nil)
        for (from,to) in [("igh","ai"),("dzh","j"),("shch","sh"),("sch","sh"),("kh","h"),("ph","f"),("ck","k"),("x","ks"),("y","i"),("w","v"),("q","k")] {
            text = text.replacingOccurrences(of:from,with:to)
        }
        var result = "", last: Character = " "
        let all = Array(text)
        for (place,letter) in all.enumerated() {
            let next = place + 1 < all.count ? all[place + 1] : " "
            let written: Character = letter == "c" && next != "h" ? "k" : letter
            if written != last || written.isNumber { result.append(written) }
            last = written
        }
        return result
    }

    /// Letters that have to change. Two swapped neighbours count once. Anything above the limit is the same: too much.
    static func distance(_ a: [UInt8],_ b: [UInt8],limit: Int) -> Int {
        guard abs(a.count - b.count) <= limit else { return limit + 1 }
        if a.isEmpty || b.isEmpty { return max(a.count,b.count) }
        var before = [Int](), last = Array(0...b.count)
        for i in 1...a.count {
            var row = [i] + [Int](repeating:0,count:b.count)
            for j in 1...b.count {
                row[j] = min(last[j] + 1,row[j - 1] + 1,last[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { row[j] = min(row[j],before[j - 2] + 1) }
            }
            if row.min()! > limit { return limit + 1 }
            before = last
            last = row
        }
        return last[b.count]
    }
}

/// Search by title, artist, album, genre and year. Every word has to fit, small mistakes are forgiven.
struct SongFinder: Sendable {
    let entries: [CatalogEntry]
    private let words: [[UInt8]]
    /// Word numbers of every song. Words of the album alone are kept apart and count less.
    private let names: [[Int32]]
    private let albums: [[Int32]]
    private static let filler: Set<String> = ["музика","музыка","music","пісні","песни","songs","хіти","хиты","hits","року","роки","год","года"]

    init(_ entries: [CatalogEntry]) {
        self.entries = entries
        var known = [String:Int32](), list = [[UInt8]]()
        func number(_ word: String) -> Int32? {
            let text = Latin.fold(word)
            guard !text.isEmpty else { return nil }
            if let hit = known[text] { return hit }
            let id = Int32(list.count)
            known[text] = id
            list.append(Array(text.utf8))
            return id
        }
        func numbers(_ text: String) -> [Int32] { Recording.words(text).split(separator:" ").compactMap { number(String($0)) } }
        names = entries.map { numbers($0.title + " " + $0.artist) }
        albums = entries.map { numbers($0.album) }
        words = list
    }

    static func limit(_ count: Int) -> Int { count < 4 ? 0 : count < 8 ? 1 : 2 }

    /// The text is the name of one of the people, in any alphabet and with small mistakes.
    static func names(_ text: String,_ artist: String) -> Bool {
        func joined(_ name: String) -> [UInt8] {
            Array(Recording.words(name).split(separator:" ").filter { $0 != "the" }.map { Latin.fold(String($0)) }.joined().utf8)
        }
        let wanted = joined(text)
        guard wanted.count > 1 else { return false }
        return ([artist] + artist.components(separatedBy:CharacterSet(charactersIn:",&"))).contains {
            let name = joined($0)
            return !name.isEmpty && Latin.distance(wanted,name,limit:limit(wanted.count)) <= limit(wanted.count)
        }
    }

    /// 0 is the same word, 1 its beginning, then the number of mistakes.
    private func costs(_ token: [UInt8]) -> [Int32:Int] {
        var found = [Int32:Int]()
        let limit = Self.limit(token.count)
        for (place,word) in words.enumerated() {
            if word == token { found[Int32(place)] = 0 }
            else if token.count >= 2, word.starts(with:token) { found[Int32(place)] = 1 }
            else if limit > 0, word.count >= 3, word.first == token.first || limit > 1 {
                let wrong = Latin.distance(token,word,limit:limit)
                if wrong <= limit { found[Int32(place)] = 1 + wrong }
            }
        }
        return found
    }

    func search(_ text: String,limit: Int = 60) -> [CatalogEntry] {
        let all = Recording.words(String(text.prefix(120))).split(separator:" ").map(String.init)
        let years = all.compactMap { $0.count == 4 ? Int($0) : nil }.filter { (2000...2099).contains($0) }
        if let year = years.last {
            let rest = all.filter { $0 != String(year) }
            let found = match(rest,year:year,limit:limit)
            if !found.isEmpty { return found }
        }
        return match(all,year:nil,limit:limit)
    }

    private func match(_ input: [String],year: Int?,limit: Int) -> [CatalogEntry] {
        let useful = input.filter { !Self.filler.contains($0) }
        let genre = SongGenre.named(useful.joined(separator:" "))
        if genre != nil || (useful.isEmpty && year != nil) {
            return Array(entries.filter { (genre == nil || $0.genre == genre?.rawValue) && (year == nil || $0.year == year) }
                .sorted { $0.rank > $1.rank }.prefix(limit))
        }
        let tokens = input.prefix(8).map { Array(Latin.fold($0).utf8) }.filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }
        let tables = tokens.map(costs)
        var hits = [(place: Int,cost: Int)]()
        for place in entries.indices where year == nil || entries[place].year == year {
            var cost = 0
            for table in tables {
                let name = names[place].compactMap { table[$0] }.min()
                let album = albums[place].compactMap { table[$0] }.min().map { $0 + 3 }
                guard let best = [name,album].compactMap({ $0 }).min() else { cost = -1; break }
                cost += best
            }
            if cost >= 0 { hits.append((place,cost)) }
        }
        return hits.sorted { $0.cost != $1.cost ? $0.cost < $1.cost : entries[$0.place].rank > entries[$1.place].rank }.prefix(limit).map { entries[$0.place] }
    }
}

/// The catalogue on the iPhone: a compact list inside the app and the additions that arrive every day without a new version.
actor SongVault {
    static let shared = SongVault()

    struct Counts: Equatable, Sendable {
        var songs = 0, playable = 0, russian = 0, english = 0
        var newest = ""
    }
    enum Order: String, CaseIterable, Identifiable, Sendable {
        case popular = "Популярні", fresh = "Нові"
        var id: String { rawValue }
    }

    private let file: URL
    private let source: @Sendable () -> String
    private var finder: SongFinder?
    /// Songs with a checked source by their first artist.
    private var sources: [String:[CatalogEntry]]?
    private var working = false

    init(file: URL = URL.applicationSupportDirectory.appendingPathComponent("Luno/catalog-extra.tsv"),source: @escaping @Sendable () -> String = {
        ["Catalog","Open"].compactMap { Bundle.main.url(forResource:$0,withExtension:"tsv") }.compactMap { try? String(contentsOf:$0,encoding:.utf8) }.joined(separator:"\n")
    }) {
        self.file = file
        self.source = source
    }

    static func parse(_ text: String) -> [CatalogEntry] { text.split(separator:"\n").compactMap { CatalogEntry(line:$0) } }

    private func extra() -> [CatalogEntry] { Self.parse((try? String(contentsOf:file,encoding:.utf8)) ?? "") }

    private func ready() -> SongFinder {
        if let finder { return finder }
        var added = [Int:CatalogEntry]()
        for entry in extra() { added[entry.id] = entry }
        var all = Self.parse(source()).map { entry -> CatalogEntry in
            guard var newer = added.removeValue(forKey:entry.id) else { return entry }
            if newer.open.isEmpty { newer.open = entry.open }
            return newer
        }
        all.append(contentsOf:added.values.sorted { $0.id < $1.id })
        let made = SongFinder(all)
        finder = made
        return made
    }

    func counts() -> Counts {
        let all = ready().entries, open = all.filter(\.ready)
        return Counts(songs:all.count,playable:open.count,russian:open.filter { $0.language == "ru" }.count,
                      english:open.filter { $0.language == "en" }.count,newest:all.map(\.date).max() ?? "")
    }

    func entries() -> [CatalogEntry] { ready().entries }

    func search(_ text: String,limit: Int = 60) -> [SongReference] { ready().search(text,limit:limit).map(\.reference) }

    /// The same recording among the songs whose sound was checked before they got into the app.
    func recording(_ song: SongReference,service: SongSource.Service) -> Track? {
        let title = Recording.words(SongCatalog.base(song.title)), lead = Recording.words(Recording.lead(song.artist))
        let known = sources ?? Dictionary(grouping:ready().entries.filter(\.ready)) { Recording.words(Recording.lead($0.artist)) }
        sources = known
        for entry in known[lead] ?? [] where entry.open.hasPrefix(service.rawValue) {
            let found = entry.reference
            guard Recording.words(SongCatalog.base(found.title)) == title, Recording.compatible(song.seconds,found.seconds) else { continue }
            return SongSource(found.open)?.track(for:found)
        }
        return nil
    }

    func list(language: String? = nil,genre: SongGenre? = nil,year: Int? = nil,order: Order = .popular,playable: Bool = true,
              limit: Int = .max) -> [SongReference] {
        let rows = ready().entries.filter {
            (language == nil || $0.language == language) && (genre == nil || $0.genre == genre?.rawValue) &&
                (year == nil || $0.year == year) && (!playable || $0.ready)
        }
        let sorted = rows.sorted { a,b in
            if order == .fresh, a.date != b.date { return a.date > b.date }
            return a.rank != b.rank ? a.rank > b.rank : a.id < b.id
        }
        return sorted.prefix(limit).map(\.reference)
    }

    // MARK: Daily additions

    static func language(_ song: SongCatalog.Song,known: String?) -> String {
        let text = song.title + song.artist.name
        if text.lowercased().contains(where:{ "іїєґў".contains($0) }) { return "uk" }
        if SongCatalog.cyrillic(text) { return "ru" }
        return known ?? ""
    }

    /// New songs of the charts and of the catalogue's own artists. Another group of artists takes a turn every day.
    @discardableResult
    func refresh(day: Int = Int(Date().timeIntervalSince1970 / 86_400),groups: Int = 8) async -> Int {
        guard !working else { return 0 }
        working = true
        defer { working = false }
        let base = ready().entries
        var known = Dictionary(base.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
        var keys = Set(base.map { $0.reference.key })
        var artists = [Int:(rank: Int,language: String,genre: String)]()
        for entry in base where entry.artistID > 0 && entry.rank > artists[entry.artistID]?.rank ?? -1 {
            artists[entry.artistID] = (entry.rank,entry.language,entry.genre)
        }
        let order = artists.sorted { $0.value.rank != $1.value.rank ? $0.value.rank > $1.value.rank : $0.key < $1.key }.map(\.key)
        var paths = ["chart/0/tracks?limit=100","chart/116/tracks?limit=50","chart/132/tracks?limit=50","chart/106/tracks?limit=50",
                     "chart/152/tracks?limit=50","chart/165/tracks?limit=50"].map { ($0,false) }
        if !order.isEmpty {
            // Half of the turns go to the hundred most popular artists.
            let best = Array(order.prefix(100))
            for step in 0..<groups {
                let id = step % 2 == 0 ? best[(day * groups / 2 + step / 2) % best.count] : order[(day * groups / 2 + step / 2) % order.count]
                paths.append(("artist/\(id)/top?limit=30",artists[id]?.language == "ru"))
            }
        }
        var found = [SongCatalog.Song](), seen = Set<Int>(), changed = [Int:CatalogEntry]()
        for (path,russian) in paths {
            guard !Task.isCancelled else { return 0 }
            let songs = (try? await SongCatalog.load(path,as:SongCatalog.Page<SongCatalog.Song>.self,russian:russian).data) ?? []
            for song in songs where seen.insert(song.id).inserted {
                if var old = known[song.id] {
                    let rank = Int(song.rank ?? 0)
                    if rank > 0, abs(rank - old.rank) > 20_000 { old.rank = rank; known[song.id] = old; changed[song.id] = old }
                } else if !keys.contains(song.reference().key) { found.append(song) }
            }
            try? await Task.sleep(for:.milliseconds(150))
        }
        var fresh = 0
        for song in found.sorted(by:{ ($0.rank ?? 0) > ($1.rank ?? 0) }).prefix(40) {
            guard !Task.isCancelled else { break }
            let home = song.artist.id.flatMap { artists[$0] }
            guard let full = try? await SongCatalog.load("track/\(song.id)",as:SongCatalog.Song.self,russian:home?.language == "ru"),
                  let date = full.release_date ?? full.album?.release_date, date >= "2000", keys.insert(full.reference().key).inserted else { continue }
            changed[song.id] = CatalogEntry(full,date:date,genre:home?.genre ?? "other",language:Self.language(full,known:home?.language))
            fresh += 1
            try? await Task.sleep(for:.milliseconds(150))
        }
        guard !changed.isEmpty else { return 0 }
        var all = Dictionary(extra().map { ($0.id,$0) },uniquingKeysWith:{ _,last in last })
        for (id,entry) in changed { all[id] = entry }
        let rows = all.values.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id > $1.id }.prefix(4000)
        try? FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try? Data(rows.map(\.line).joined(separator:"\n").utf8).write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        finder = nil
        sources = nil
        return fresh
    }

    static let checkedKey = "luno.catalog.checked"
    /// Once a day, never on paid traffic.
    func refreshDaily(expensive: Bool,now: Date = Date(),defaults: UserDefaults = .standard) async {
        guard !expensive, now.timeIntervalSince1970 - defaults.double(forKey:Self.checkedKey) > 72_000 else { return }
        await refresh()
        if !Task.isCancelled { defaults.set(now.timeIntervalSince1970,forKey:Self.checkedKey) }
    }
}
