import Foundation

/// The open encyclopedia of recordings. Luno asks it whether a song with this title, artist and length really exists,
/// and for its album, date and codes. No sound comes from here.
enum MusicBrainz {
    struct Match: Equatable, Sendable {
        let id: String
        let title: String
        let artist: String
        var album = ""
        var date = ""
        var codes = [String]()
        var page: URL { URL(string:"https://musicbrainz.org/recording/" + id)! }
    }

    /// MusicBrainz allows one request per second.
    private actor Gate {
        private var next = ContinuousClock.now
        func turn() async throws {
            let now = ContinuousClock.now
            let slot = max(now,next)
            next = slot.advanced(by:.milliseconds(1100))
            if slot > now { try await Task.sleep(until:slot,clock:.continuous) }
        }
    }
    private static let gate = Gate()

    static func address(_ song: SongReference) -> URL? {
        let title = Recording.words(SongCatalog.base(song.title)), artist = Recording.words(Recording.lead(song.artist))
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        let query = DiscoveryLinks.encoded("recording:\"\(title)\" AND artist:\"\(artist)\"")
        return URL(string:"https://musicbrainz.org/ws/2/recording?fmt=json&limit=10&query=" + query)
    }

    static func confirm(_ song: SongReference) async -> Match? {
        guard let url = address(song) else { return nil }
        do {
            try await gate.turn()
            var request = URLRequest(url:url,timeoutInterval:6)
            request.setValue("Luno/2.16 (personal music player)",forHTTPHeaderField:"User-Agent")
            let (data,reply) = try await URLSession.shared.data(for:request)
            guard (reply as? HTTPURLResponse)?.statusCode == 200, data.count < 2_000_000 else { return nil }
            return match(data,for:song)
        } catch { return nil }
    }

    /// Title, artist and length have to agree. A live take or a remix is another recording.
    static func match(_ data: Data,for song: SongReference) -> Match? {
        let json = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
        let title = Recording.words(SongCatalog.base(song.title)), people = Set(LRCLib.credits(song.artist).map(Recording.words))
        for row in json?["recordings"] as? [[String:Any]] ?? [] {
            guard let id = row["id"] as? String, UUID(uuidString:id) != nil, let name = row["title"] as? String,
                  Recording.words(SongCatalog.base(name)) == title else { continue }
            if song.seconds > 0, let length = row["length"] as? Double, abs(length / 1000 - song.seconds) > 8 { continue }
            let credits = (row["artist-credit"] as? [[String:Any]] ?? []).compactMap { $0["name"] as? String }
            guard credits.contains(where:{ people.contains(Recording.words($0)) }) else { continue }
            let release = (row["releases"] as? [[String:Any]])?.first
            return Match(id:id,title:name,artist:credits.joined(separator:", "),album:release?["title"] as? String ?? "",
                         date:row["first-release-date"] as? String ?? release?["date"] as? String ?? "",codes:row["isrcs"] as? [String] ?? [])
        }
        return nil
    }
}
