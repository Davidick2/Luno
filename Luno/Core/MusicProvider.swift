import Foundation

/// One source of music that Luno's own player may stream. A new source needs only this and a line in `MusicProviders.all`.
/// Every one of them gives whole songs that its artists allowed to be streamed.
protocol MusicProvider: Sendable {
    var name: String { get }
    /// What the source really delivers, shown in the settings.
    var quality: String { get }
    /// The terms that allow the playback.
    var terms: String { get }
    func owns(_ track: Track) -> Bool
    func search(_ text: String) async throws -> [Track]
    /// A fresh address of the sound. Short-lived addresses are never stored.
    func stream(_ track: Track) async throws -> URL
    func artwork(_ track: Track) async throws -> Data
}

extension MusicProvider {
    func stream(_ track: Track) async throws -> URL {
        guard let url = track.directURL, DirectAudio.accepts(url) else { throw MediaIssue.unsupported }
        return url
    }
    func artwork(_ track: Track) async throws -> Data { try await MusicProviders.picture(track.artworkURL) }
}

struct AudiusProvider: MusicProvider {
    let name = "Audius"
    let quality = "MP3 до 320 кбіт/с"
    let terms = "Офіційний відкритий API, артисти самі публікують записи"
    func owns(_ track: Track) -> Bool { track.id.hasPrefix("audius-") }
    func search(_ text: String) async throws -> [Track] { try await StreamCatalog.search(text) }
    func stream(_ track: Track) async throws -> URL { try await StreamCatalog.playbackURL(for:track) }
    func artwork(_ track: Track) async throws -> Data { try await StreamCatalog.artwork(for:track) }
}

struct ArchiveProvider: MusicProvider {
    let name = OpenLossless.source
    let quality = "FLAC 16–24 біт або MP3"
    let terms = "Записи, які артисти дозволили поширювати"
    func owns(_ track: Track) -> Bool { OpenLossless.owns(track) }
    /// The archive finds releases, so the songs of the best two are looked through.
    func search(_ text: String) async throws -> [Track] {
        var found = [Track]()
        for release in try await OpenLossless.search(text,limit:2) {
            try Task.checkCancellation()
            found += (try? await OpenLossless.tracks(release)) ?? []
        }
        return found
    }
    func artwork(_ track: Track) async throws -> Data { try await OpenLossless.artwork(for:track) }
}

struct JamendoProvider: MusicProvider {
    let name = OpenJamendo.source
    let quality = "FLAC або MP3 192–320 кбіт/с"
    let terms = "Ліцензії Creative Commons, список перевірених пісень уже в Luno"
    func owns(_ track: Track) -> Bool { OpenJamendo.owns(track) }
    /// The checked list inside the app answers at once. The public search behind it allows only a few questions a day.
    func search(_ text: String) async throws -> [Track] {
        await SongVault.shared.search(text,limit:60).compactMap { song in
            SongSource(song.open).flatMap { $0.service == .jamendo ? $0.track(for:song) : nil }
        }
    }
    func stream(_ track: Track) async throws -> URL { try OpenJamendo.stream(track) }
}

enum MusicProviders {
    static let all: [any MusicProvider] = [ArchiveProvider(),AudiusProvider(),JamendoProvider()]

    /// Without the ones the listener switched off.
    static var active: [any MusicProvider] { all.filter { OpenSources.enabled($0.name) } }

    static func owner(_ track: Track) -> (any MusicProvider)? { all.first { $0.owns(track) } }

    static func stream(_ track: Track) async throws -> URL {
        guard let provider = owner(track) else { throw StreamCatalog.Failure.unavailable }
        return try await provider.stream(track)
    }

    static func artwork(_ track: Track) async throws -> Data {
        if let provider = owner(track) { return try await provider.artwork(track) }
        return try await picture(track.artworkURL)
    }

    static func picture(_ url: URL?) async throws -> Data {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil else { throw MediaIssue.unsupported }
        let (data,reply) = try await URLSession.shared.data(for:URLRequest(url:url,timeoutInterval:10))
        guard let http = reply as? HTTPURLResponse, http.statusCode == 200, http.mimeType?.hasPrefix("image/") == true,
              (1...6_000_000).contains(data.count) else { throw MediaIssue.unsupported }
        return data
    }

    /// The same recording in another open source, the best confirmed quality first. Title, artist and length have to fit.
    static func find(_ song: SongReference,excluding used: Set<String> = [],seconds: Double = 6) async -> Track? {
        await ask(song,excluding:used,seconds:seconds).track
    }

    /// `sure` is true only when every source really answered, so a lost connection is never taken for "nothing".
    static func ask(_ song: SongReference,excluding used: Set<String> = [],seconds: Double = 6) async -> (track: Track?,sure: Bool) {
        let lead = Recording.lead(song.artist), title = SongCatalog.base(song.title)
        let text = (lead + " " + title).trimmingCharacters(in:.whitespaces), sources = active
        guard !lead.isEmpty, !title.isEmpty, !sources.isEmpty else { return (nil,false) }
        if OpenSources.enabled(OpenJamendo.source), let own = await SongVault.shared.recording(song,service:.jamendo), !used.contains(own.id) { return (own,true) }
        let hits = await withTaskGroup(of:(late: Bool,tracks: [Track]?).self) { group in
            for provider in sources { group.addTask { (false,try? await provider.search(text)) } }
            group.addTask { try? await Task.sleep(for:.seconds(seconds)); return (true,nil) }
            var found = [Track](), good = 0, answers = 0
            while answers < sources.count, let part = await group.next() {
                // The last task only limits the time: whoever is late does not count.
                if part.late { break }
                answers += 1
                if let tracks = part.tracks { good += 1; found += tracks }
            }
            group.cancelAll()
            return (tracks:found,sure:good == sources.count)
        }
        return (best(hits.tracks,for:song,excluding:used),hits.sure)
    }

    /// Asks the memory first, then the sources, and remembers the answer.
    @MainActor static func look(_ song: SongReference,excluding used: Set<String> = []) async -> Track? {
        let book = SourceBook.shared
        if let known = book.track(song), !used.contains(known.id) { return known }
        if used.isEmpty, book.state(song) == .missing, song.unavailable != true || book.entries[song.key] != nil { return nil }
        let answer = await ask(song,excluding:used)
        guard !Task.isCancelled else { return nil }
        if answer.track != nil || (answer.sure && used.isEmpty) { book.remember(answer.track,for:song) }
        return answer.track
    }

    static func best(_ tracks: [Track],for song: SongReference,excluding used: Set<String> = []) -> Track? {
        // Anybody may call an account like a known artist, so a found copy has to come from a checked one.
        Recording.candidates(tracks.filter { !used.contains($0.id) && $0.official != false },for:song).first
    }
}
