import Foundation

/// Artists the listener follows. Their new releases come first on the home screen.
@MainActor final class FollowedArtists: ObservableObject {
    static let shared = FollowedArtists()
    static let storeKey = "luno.followedArtists"
    @Published private(set) var names: [String]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        names = defaults.stringArray(forKey:Self.storeKey) ?? []
    }

    func contains(_ name: String) -> Bool {
        let key = Recording.words(name)
        return names.contains { Recording.words($0) == key }
    }

    func toggle(_ name: String) {
        let key = Recording.words(name)
        guard !key.isEmpty else { return }
        if contains(name) { names.removeAll { Recording.words($0) == key } } else { names.insert(name,at:0) }
        defaults.set(names,forKey:Self.storeKey)
    }
}

/// What the player tells about an artist: the photo, fans and best songs come from Deezer,
/// the text from Wikipedia. Wikidata connects the two by the artist's number, never by a similar name.
actor ArtistNotes {
    static let shared = ArtistNotes()

    struct Note: Sendable {
        let id: Int?
        let name: String
        let photo: URL?
        let fans: Int?
        let top: [SongReference]
        var text: String? = nil
        var page: URL? = nil
    }

    private struct Artist: Decodable {
        let id: Int
        let name: String
        var picture_xl: String? = nil
        var nb_fan: Int? = nil
    }
    private var known = [String:Note]()

    func find(_ name: String) async -> Note? {
        let key = Recording.words(name)
        guard !key.isEmpty else { return nil }
        if let hit = known[key] { return hit }
        let russian = SongCatalog.cyrillic(name)
        guard let hits = try? await SongCatalog.load("search/artist?limit=5&q=" + DiscoveryLinks.encoded(name),
                                                     as:SongCatalog.Page<Artist>.self,russian:russian).data,
              let hit = hits.filter({ Recording.words($0.name) == key }).max(by:{ ($0.nb_fan ?? 0) < ($1.nb_fan ?? 0) }) else { return nil }
        let top = (try? await SongCatalog.load("artist/\(hit.id)/top?limit=25",as:SongCatalog.Page<SongCatalog.Song>.self,
                                               russian:russian).data.map { $0.reference() }) ?? []
        // Deezer answers with an empty picture address when there is no photo.
        let photo = hit.picture_xl.flatMap { $0.contains("/artist//") ? nil : URL(string:$0) }
        let note = Note(id:hit.id,name:hit.name,photo:photo,fans:hit.nb_fan,top:top)
        if known.count > 100 { known.removeAll() }
        known[key] = note
        return note
    }

    /// Ukrainian first, then Russian or English.
    func story(_ note: Note) async -> (String?,URL?) {
        guard let id = note.id else { return (nil,nil) }
        struct Search: Decodable {
            struct Query: Decodable { struct Hit: Decodable { let title: String }; let search: [Hit] }
            let query: Query
        }
        struct Entities: Decodable {
            struct Entity: Decodable { struct Link: Decodable { let title: String }; var sitelinks: [String:Link]? = nil }
            let entities: [String:Entity]
        }
        struct Summary: Decodable {
            struct Links: Decodable { struct Page: Decodable { let page: String }; let mobile: Page }
            let extract: String
            var content_urls: Links? = nil
        }
        let base = "https://www.wikidata.org/w/api.php?format=json&"
        guard let item = await Self.load(base + "action=query&list=search&srlimit=1&srsearch=haswbstatement:P2722%3D\(id)",as:Search.self)?
                .query.search.first?.title,
              let links = await Self.load(base + "action=wbgetentities&props=sitelinks&sitefilter=ukwiki%7Cruwiki%7Cenwiki&ids=" + item,as:Entities.self)?
                .entities[item]?.sitelinks else { return (nil,nil) }
        for language in ["uk","ru","en"] {
            guard let title = links[language + "wiki"]?.title else { continue }
            let path = DiscoveryLinks.encoded(title.replacingOccurrences(of:" ",with:"_"))
            guard let page = await Self.load("https://\(language).wikipedia.org/api/rest_v1/page/summary/" + path,as:Summary.self),
                  !page.extract.isEmpty else { continue }
            let result = (page.extract,page.content_urls.flatMap { URL(string:$0.mobile.page) })
            let key = Recording.words(note.name)
            known[key]?.text = result.0
            known[key]?.page = result.1
            return result
        }
        return (nil,nil)
    }

    private static func load<T: Decodable>(_ address: String,as type: T.Type) async -> T? {
        guard let url = URL(string:address) else { return nil }
        guard let (data,reply) = try? await URLSession.shared.data(for:URLRequest(url:url,timeoutInterval:6)),
              (reply as? HTTPURLResponse)?.statusCode == 200, data.count < 1_000_000 else { return nil }
        return try? JSONDecoder().decode(T.self,from:data)
    }
}
