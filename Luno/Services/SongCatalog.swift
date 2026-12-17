import Foundation

/// One search over two open catalogues. Deezer knows how often a song is played, iTunes adds
/// songs that Deezer lacks. No account is needed. Only names, lengths and sleeves come from here.
enum SongCatalog {
    struct Artist: Decodable, Sendable {
        var id: Int? = nil
        let name: String
        var picture_medium: String? = nil
        var role: String? = nil
    }
    struct Album: Decodable, Sendable {
        var id: Int? = nil
        var title: String? = nil
        var cover_big: String? = nil
        var release_date: String? = nil
        var record_type: String? = nil
        var artist: Artist? = nil
    }
    struct Song: Decodable, Sendable {
        let id: Int
        let title: String
        let duration: Int
        var rank: Double? = nil
        let artist: Artist
        var album: Album? = nil
        var isrc: String? = nil
        var release_date: String? = nil
        var contributors: [Artist]? = nil

        func reference(cover: String? = nil) -> SongReference {
            SongReference(title:title,artist:artist.name,link:"https://www.deezer.com/track/\(id)",suffix:-1,
                          durationMS:duration * 1000,image:album?.cover_big ?? cover,deezer:id)
        }
    }
    struct Page<Item: Decodable>: Decodable { let data: [Item] }

    static func cyrillic(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x400...0x52F).contains($0.value) }
    }

    static func load<T: Decodable>(_ path: String,as type: T.Type,russian: Bool = false) async throws -> T {
        guard let url = URL(string:"https://api.deezer.com/" + path) else { throw URLError(.badURL) }
        var request = URLRequest(url:url,timeoutInterval:6)
        // With this header Russian artists keep their own spelling instead of a transcription.
        request.setValue(russian ? "ru" : "en",forHTTPHeaderField:"Accept-Language")
        let (data,reply) = try await URLSession.shared.data(for:request)
        guard (reply as? HTTPURLResponse)?.statusCode == 200, data.count < 4_000_000 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self,from:data)
    }

    static func search(_ text: String,limit: Int = 40) async throws -> [Song] {
        let query = DiscoveryLinks.encoded(String(text.prefix(150)))
        return try await load("search?limit=\(limit)&q=" + query,as:Page<Song>.self,russian:cyrillic(text)).data
    }

    // MARK: Ranking

    /// Words that make another recording. A bracket with one of them stays part of the name.
    static let edits: Set<String> = ["slowed","sped","reverb","nightcore","remix","live","instrumental","karaoke","cover",
        "acoustic","tekk","hardtekk","hardstyle","8d","boosted","loop","hour","mashup","reaction","edit","version","demo","mix",
        "intro","extended","mixed","stripped","rendition","pitched","ремикс","минус","караоке"]

    static func split(_ text: String) -> [String] { Recording.words(text).split(separator:" ").map(String.init) }

    /// "Closer (feat. Halsey)" is "Closer", but "Closer (Remix)" is not.
    static func base(_ title: String) -> String {
        title.replacing(#/\s*[\(\[][^\)\]]*[\)\]]/#) { match -> String in
            let text = String(match.output)
            return split(text).contains { edits.contains($0) } ? text : ""
        }
    }

    /// 0: the name is exactly what was typed. 1: every typed word occurs. 2: anything else.
    static func tier(_ query: [String],title: String,artist: String) -> Int {
        let name = split(base(title)), people = split(artist)
        var rest = query
        var whole = !name.isEmpty
        for word in name {
            if let place = rest.firstIndex(of:word) { rest.remove(at:place) } else { whole = false }
        }
        if whole && rest.allSatisfy({ people.contains($0) }) { return 0 }
        let all = name + people
        let covered = query.allSatisfy { word in
            all.contains(word) || (word == query.last && all.contains { $0.hasPrefix(word) })
        }
        return covered ? 1 : 2
    }

    private struct Row {
        let song: SongReference
        let tier: Int
        let order: Int
        var score: Double
        var matched = false
    }

    /// The weights were chosen on 50 songs compared with Spotify's own search.
    static func merge(_ text: String,_ first: [Song],_ second: [StoreSong]) -> [SongReference] {
        let query = split(text), local = cyrillic(text)
        var rows = first.enumerated().map { place,item in
            Row(song:item.reference(),tier:tier(query,title:item.title,artist:item.artist.name),order:place,
                score:(item.rank ?? 0) + (place == 0 ? 60_000 : 0))
        }
        let known = rows.count
        for (place,item) in second.enumerated() {
            let name = Recording.words(base(item.trackName)), people = Set(split(item.artistName))
            let step = Double(place)
            let same = (0..<known).first { index in
                let song = rows[index].song
                return Recording.words(base(song.title)) == name && abs(song.seconds - item.seconds) <= 4 &&
                    !people.isDisjoint(with:split(song.artist))
            }
            if let same {
                guard !rows[same].matched else { continue }
                rows[same].matched = true
                rows[same].score += local ? max(0,100_000 - 40_000 * step) : 60_000
            } else {
                rows.append(Row(song:item.reference,tier:tier(query,title:item.trackName,artist:item.artistName),order:known + place,
                                score:local ? 450_000 - 40_000 * step : 250_000 - 30_000 * step))
            }
        }
        return rows.sorted { a,b in
            if a.tier != b.tier { return a.tier < b.tier }
            return a.score != b.score ? a.score > b.score : a.order < b.order
        }.map(\.song)
    }

    // MARK: Charts and new releases

    static func chart(_ genre: Int) async throws -> [SongReference] {
        try await load("chart/\(genre)/tracks?limit=50",as:Page<Song>.self).data.map { $0.reference() }
    }

    struct Release: Identifiable, Sendable {
        let id: Int
        let title: String
        let artist: String
        let date: String
        let cover: URL?
        let single: Bool

        func songs() async throws -> [SongReference] {
            struct Full: Decodable { let tracks: Page<Song>; var cover_big: String? = nil }
            let full = try await SongCatalog.load("album/\(id)",as:Full.self,russian:SongCatalog.cyrillic(artist + title))
            return full.tracks.data.map { $0.reference(cover:full.cover_big) }
        }
    }

    static func latest(of name: String) async -> Release? {
        let russian = cyrillic(name)
        guard let hit = try? await load("search/artist?limit=1&q=" + DiscoveryLinks.encoded(name),as:Page<Artist>.self,russian:russian).data.first,
              Recording.words(hit.name) == Recording.words(name), let id = hit.id,
              let albums = try? await load("artist/\(id)/albums?limit=60",as:Page<Album>.self,russian:russian).data else { return nil }
        let newest = albums.filter { $0.id != nil && $0.title != nil }.max { ($0.release_date ?? "") < ($1.release_date ?? "") }
        guard let newest, let album = newest.id, let title = newest.title, let date = newest.release_date else { return nil }
        return Release(id:album,title:title,artist:hit.name,date:date,cover:newest.cover_big.flatMap { URL(string:$0) },
                       single:newest.record_type == "single")
    }
}

/// Credits and the recording code of one song, asked once per launch.
actor SongDetails {
    static let shared = SongDetails()
    private var known = [String:SongCatalog.Song]()

    func find(_ song: SongReference) async -> SongCatalog.Song? {
        if let hit = known[song.key] { return hit }
        var id = song.deezer
        let russian = SongCatalog.cyrillic(song.artist + song.title)
        if id == nil {
            let words = SongCatalog.split(SongCatalog.base(song.title)), people = Set(SongCatalog.split(song.artist))
            let hits = (try? await SongCatalog.search(Recording.lead(song.artist) + " " + SongCatalog.base(song.title),limit:10)) ?? []
            id = hits.first { hit in
                SongCatalog.split(SongCatalog.base(hit.title)) == words && !people.isDisjoint(with:SongCatalog.split(hit.artist.name)) &&
                    (song.seconds == 0 || abs(Double(hit.duration) - song.seconds) <= 4)
            }?.id
        }
        guard let id, let full = try? await SongCatalog.load("track/\(id)",as:SongCatalog.Song.self,russian:russian) else { return nil }
        if known.count > 200 { known.removeAll() }
        known[song.key] = full
        return full
    }
}

/// The newest releases of the listener's own artists.
actor ReleaseNews {
    static let shared = ReleaseNews()
    private var found = [SongCatalog.Release]()
    private var asked = false

    /// The most frequent artists of the personal playlists. Another part of the list takes a turn every day.
    static func artists(_ lists: [ReferenceList],day: Int,count: Int = 6) -> [String] {
        var plays = [String:Int]()
        for song in lists.flatMap(\.tracks) { plays[Recording.lead(song.artist),default:0] += 1 }
        let names = plays.filter { !$0.key.isEmpty }.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(18).map { $0.key }
        guard names.count > count else { return names }
        return (0..<count).map { names[(day * count + $0) % names.count] }
    }

    func load() async -> [SongCatalog.Release] {
        if asked { return found }
        let day = Int(Date().timeIntervalSince1970 / 86_400)
        let followed = Array(await FollowedArtists.shared.names.prefix(8))
        var seen = Set<String>()
        let names = (followed + Self.artists(Array(SpotifyShelf.index.lists.prefix(6)),day:day)).filter { seen.insert(Recording.words($0)).inserted }
        let hits = await withTaskGroup(of:SongCatalog.Release?.self) { group in
            for name in names { group.addTask { await SongCatalog.latest(of:name) } }
            var all = [SongCatalog.Release]()
            for await hit in group { if let hit { all.append(hit) } }
            return all
        }
        guard !Task.isCancelled, !hits.isEmpty else { return hits }
        found = hits.sorted { $0.date > $1.date }
        asked = true
        return found
    }
}
