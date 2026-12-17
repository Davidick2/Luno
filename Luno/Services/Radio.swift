import SwiftUI

/// Public radio stations from the community catalogue Radio Browser. No key and no account.
/// The stations themselves pay for the songs they send, and their streams play with the screen locked.
struct RadioStation: Decodable, Identifiable, Sendable {
    let stationuuid: String
    let name: String
    let url_resolved: String
    var favicon: String? = nil
    var countrycode: String? = nil
    var codec: String? = nil
    var bitrate: Int? = nil
    var lastcheckok: Int? = nil
    var homepage: String? = nil
    var tags: String? = nil
    var id: String { stationuuid }

    static func accepts(_ url: URL) -> Bool {
        url.scheme == "https" && !(url.host ?? "").isEmpty && url.user == nil && url.password == nil
    }

    /// Some stations fill their name with search words, others start it with marks.
    var title: String {
        let clean = name.split(whereSeparator:\.isWhitespace).joined(separator:" ")
            .trimmingCharacters(in:CharacterSet(charactersIn:"#-_*=|.•> ").union(.whitespaces))
        return clean
    }

    /// News and talk stations do not belong in a music app.
    var music: Bool {
        let text = ((tags ?? "") + "," + name).lowercased()
        return !["news","talk","новости","вести","politic","sport","speech"].contains { text.contains($0) }
    }

    var track: Track? {
        let kind = (codec ?? "").uppercased()
        guard music, UUID(uuidString:stationuuid) != nil, let url = URL(string:url_resolved), Self.accepts(url), lastcheckok != 0,
              (2...60).contains(title.count), kind.hasPrefix("AAC") || kind == "MP3" else { return nil }
        var item = Track(id:"radio-" + stationuuid.lowercased(),title:title,artist:"Радіо")
        item.directURL = url
        item.live = true
        item.streamSource = "Радіо"
        let bits = bitrate ?? 0
        item.audio = AudioInfo(codec:kind == "MP3" ? "MP3" : "AAC",bitrate:(16...512).contains(bits) ? bits * 1000 : nil)
        if let icon = favicon.flatMap({ URL(string:$0) }), icon.scheme == "https", !icon.pathExtension.lowercased().hasPrefix("svg") { item.artworkURL = icon }
        if let page = homepage.flatMap({ URL(string:$0) }), page.scheme == "https" { item.webURL = page }
        return item
    }
}

enum RadioGroup: String, CaseIterable, Identifiable {
    case russian = "Російські станції", world = "Світові хіти", hiphop = "Хіп-хоп і R&B", dance = "Танцювальна", rock = "Рок"
    var id: String { rawValue }

    var queries: [String] {
        switch self {
        case .russian: return ["countrycode=RU"]
        case .world: return ["countrycode=GB&tag=pop","tag=top%2040","tag=hits"]
        case .hiphop: return ["tag=hiphop","tag=hip%20hop","tag=rnb"]
        case .dance: return ["tag=dance","tag=house"]
        case .rock: return ["tag=rock"]
        }
    }
}

actor RadioBrowser {
    static let shared = RadioBrowser()
    private var known = [String:[Track]]()

    static func tracks(_ data: Data) throws -> [Track] {
        var seen = Set<String>()
        return try JSONDecoder().decode([RadioStation].self,from:data).compactMap(\.track).filter { seen.insert($0.title.lowercased()).inserted }
    }

    private func load(_ query: String,limit: Int) async throws -> [Track] {
        guard let url = URL(string:"https://all.api.radio-browser.info/json/stations/search?\(query)&is_https=true&hidebroken=true&order=clickcount&reverse=true&limit=\(limit)") else { return [] }
        var request = URLRequest(url:url,timeoutInterval:10)
        request.setValue("Luno/2.15",forHTTPHeaderField:"User-Agent")
        let (data,reply) = try await URLSession.shared.data(for:request)
        guard (reply as? HTTPURLResponse)?.statusCode == 200, data.count < 4_000_000 else { throw StreamCatalog.Failure.connection }
        return try Self.tracks(data)
    }

    func stations(_ group: RadioGroup) async throws -> [Track] {
        if let hit = known[group.rawValue] { return hit }
        var seen = Set<String>(), found = [Track](), problem: Error?
        for query in group.queries {
            do { for item in try await load(query,limit:40) where seen.insert(item.id).inserted { found.append(item) } }
            catch { problem = error }
        }
        if found.isEmpty, let problem { throw problem }
        known[group.rawValue] = found
        return found
    }

    func search(_ text: String) async throws -> [Track] {
        let words = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard words.count >= 2 else { return [] }
        return try await load("name=" + DiscoveryLinks.encoded(String(words.prefix(60))),limit:20)
    }
}

struct RadioView: View {
    @EnvironmentObject private var model: AppModel
    @State private var group = RadioGroup.russian
    @State private var stations = [Track]()
    @State private var loading = false
    @State private var failed = false
    @State private var attempt = 0
    var body: some View {
        VStack(spacing:0) {
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:8) {
                    ForEach(RadioGroup.allCases) { item in FilterPill(title:item.rawValue,selected:group == item) { group = item } }
                }.padding(.horizontal,17).padding(.vertical,8)
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:16) {
                    OfflineHint()
                    Text("Прямий ефір грає у фоні та із заблокованим екраном. Пісню вибирає станція.").font(.footnote).foregroundStyle(.secondary)
                    if loading { ProgressView() }
                    if failed {
                        Text("Каталог станцій не відповідає.").font(.subheadline)
                        Button("Спробувати ще раз") { attempt += 1 }.buttonStyle(.bordered)
                    }
                    TrackList(items:stations)
                    if !stations.isEmpty { Text("Список станцій · Radio Browser").font(.caption2).foregroundStyle(.secondary) }
                }.padding(17)
            }
        }
        .background { MusicBackdrop() }
        .navigationTitle("Радіо").navigationBarTitleDisplayMode(.inline)
        .task(id:"\(group.rawValue)|\(attempt)|\(model.online)") {
            stations = []; failed = false
            guard model.online else { return }
            loading = true
            do { stations = try await RadioBrowser.shared.stations(group) } catch { if !Task.isCancelled { failed = true } }
            if !Task.isCancelled { loading = false }
        }
    }
}
