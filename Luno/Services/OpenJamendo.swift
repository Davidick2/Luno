import Foundation

/// Songs that Jamendo's artists published under Creative Commons. The sound comes from Jamendo's own storage as FLAC
/// or MP3. Most songs are in the checked list inside the app, the open catalogue Openverse finds more without a key.
enum OpenJamendo {
    static let source = "Jamendo"

    static func valid(_ id: String) -> Bool { (1...12).contains(id.utf8.count) && id.allSatisfy { $0.isASCII && $0.isNumber } }
    static func owns(_ track: Track) -> Bool { track.id.hasPrefix("jamendo-") }

    static func stream(_ track: Track) throws -> URL {
        guard owns(track), let id = track.streamID, valid(id), track.id == "jamendo-" + id,
              let url = URL(string:"https://prod-1.storage.jamendo.com/?trackid=\(id)&format=\(track.ext == "flac" ? "flac" : "mp32")") else { throw StreamCatalog.Failure.unavailable }
        return url
    }

    static func address(_ text: String,limit: Int = 20) -> URL? {
        let words = Recording.words(String(text.prefix(120)))
        guard !words.isEmpty else { return nil }
        return URL(string:"https://api.openverse.org/v1/audio/?source=jamendo&category=music&page_size=\(min(limit,20))&q=" + DiscoveryLinks.encoded(words))
    }

    static func search(_ text: String) async throws -> [Track] {
        guard let url = address(text) else { return [] }
        var request = URLRequest(url:url,timeoutInterval:10)
        request.setValue("Luno (personal music player)",forHTTPHeaderField:"User-Agent")
        let (data,reply) = try await URLSession.shared.data(for:request)
        let code = (reply as? HTTPURLResponse)?.statusCode
        if code == 429 { throw StreamCatalog.Failure.busy }
        guard code == 200, data.count < 4_000_000 else { throw StreamCatalog.Failure.connection }
        return try tracks(data)
    }

    static func tracks(_ data: Data) throws -> [Track] {
        struct Page: Decodable { let results: [Row] }
        struct Row: Decodable {
            struct Album: Decodable { var title: String? = nil; var foreign_landing_url: String? = nil }
            let title: String?
            let creator: String?
            let foreign_landing_url: String?
            let license: String?
            let license_version: String?
            let duration: Double?
            let mature: Bool?
            let audio_set: Album?
        }
        guard let page = try? JSONDecoder().decode(Page.self,from:data) else { throw StreamCatalog.Failure.malformed }
        var seen = Set<String>()
        return page.results.compactMap { row in
            guard let link = row.foreign_landing_url, let page = URL(string:link), page.scheme == "https", page.host == "www.jamendo.com",
                  page.pathComponents.count >= 3, page.pathComponents[1] == "track", row.mature != true else { return nil }
            let id = page.pathComponents[2], title = row.title?.trimmingCharacters(in:.whitespaces) ?? "", artist = row.creator ?? ""
            guard valid(id), !title.isEmpty, !artist.isEmpty, seen.insert(id).inserted else { return nil }
            var item = Track(id:"jamendo-" + id,title:title,artist:artist)
            item.streamID = id
            item.streamSource = source
            item.album = row.audio_set?.title ?? ""
            item.duration = max(0,(row.duration ?? 0) / 1000)
            item.ext = "mp3"
            item.webURL = page
            if let album = row.audio_set?.foreign_landing_url.flatMap({ URL(string:$0) }), album.pathComponents.count >= 3,
               album.pathComponents[1] == "album", valid(album.pathComponents[2]) {
                item.artworkURL = URL(string:"https://usercontent.jamendo.com/?type=album&id=\(album.pathComponents[2])&width=500&trackid=\(id)")
            }
            return item
        }
    }
}
