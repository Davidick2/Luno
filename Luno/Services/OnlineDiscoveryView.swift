import SwiftUI
import Foundation
#if MUSIC_KIT
import MusicKit
#endif

// Keep the whole query in one path segment (Spotify) or one form field.
// In particular, "AC/DC", "C++" and "&" must survive the round trip.
enum DiscoveryLinks {
    static func encoded(_ text: String) -> String {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        return text.addingPercentEncoding(withAllowedCharacters: safe) ?? ""
    }

    static var deviceRegion: String {
        guard let code = Locale.current.region?.identifier, code.count == 2 else { return "UA" }
        return code.uppercased()
    }

    static func storeURL(term: String, region: String) -> URL? {
        let query = encoded(term).replacingOccurrences(of: "%20", with: "+")
        return URL(string: "https://itunes.apple.com/search?term=\(query)&country=\(encoded(region))&media=music&entity=song&limit=20")
    }

    static func external(term: String, region: String) -> [(name: String, url: URL)] {
        let q = encoded(term)
        let empty = term.isEmpty
        let storefront = encoded(region.lowercased())
        let sites = [
            ("SoundCloud", empty ? "https://soundcloud.com/discover" : "https://soundcloud.com/search/sounds?q=\(q)"),
            ("Spotify", empty || q == "." || q == ".." ? "https://open.spotify.com/search" : "https://open.spotify.com/search/\(q)"),
            ("Apple Music", empty ? "https://music.apple.com/\(storefront)/new" : "https://music.apple.com/\(storefront)/search?term=\(q)"),
            ("Ремікси · SoundCloud", "https://soundcloud.com/search/sounds?q=\(empty ? "" : q + "%20")remix"),
            (empty ? "Інді · SoundCloud" : "Виконавці · SoundCloud",
             empty ? "https://soundcloud.com/search/sounds?q=indie" : "https://soundcloud.com/search/people?q=\(q)")
        ]
        return sites.compactMap { name, link in
            guard let url = URL(string: link) else { return nil }
            return (name, url)
        }
    }
}

struct StoreSong: Decodable, Identifiable {
    let trackId: Int
    let trackName: String
    let artistName: String
    let trackViewUrl: String?
    var trackTimeMillis: Int? = nil
    var artworkUrl100: String? = nil
    /// The same catalogue song for the shared in-app player.
    var reference: SongReference {
        SongReference(title:trackName,artist:artistName,link:destination?.absoluteString ?? "https://music.apple.com/song/\(trackId)",
                      suffix:-1,durationMS:trackTimeMillis,image:artworkUrl100)
    }
    var seconds: Double { Double(trackTimeMillis ?? 0) / 1000 }
    func matches(_ reference:SongReference) -> Bool {
        guard destination != nil else { return false }
        var track = Track(title:trackName, artist:artistName)
        track.duration = seconds
        return Recording.exact(track,for:reference)
    }
    var id: Int { trackId }

    var destination: URL? {
        guard let text = trackViewUrl, let url = URL(string: text),
              url.scheme == "https", let host = url.host?.lowercased(),
              ["itunes.apple.com", "music.apple.com"].contains(host),
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }
}

private struct DiscoveryFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

actor StoreCatalog {
    static let shared = StoreCatalog()
    private struct Response: Decodable { let results: [StoreSong] }
    private let session = URLSession(configuration: .ephemeral)
    private var nextRequest = ContinuousClock.now
    private var recent = [URL: (ContinuousClock.Instant, [StoreSong])]()

    func search(term: String, region: String) async throws -> [StoreSong] {
        guard let url = DiscoveryLinks.storeURL(term: term, region: region) else { throw URLError(.badURL) }
        try Task.checkCancellation()
        if let (expiry,songs) = recent[url], expiry > ContinuousClock.now { return songs }
        while nextRequest > ContinuousClock.now {
            try await Task.sleep(until:nextRequest,clock:.continuous)
            try Task.checkCancellation()
            if let (expiry,songs) = recent[url], expiry > ContinuousClock.now { return songs }
        }
        nextRequest = ContinuousClock.now.advanced(by: .seconds(3))
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 15))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw DiscoveryFailure(message: "iTunes Store тимчасово недоступний. Повторіть пошук пізніше.")
        }
        var seen = Set<Int>()
        let hits = try JSONDecoder().decode(Response.self, from: data).results.filter {
            $0.destination != nil && seen.insert($0.id).inserted
        }
        if recent.count >= 20, let first = recent.min(by:{ $0.value.0 < $1.value.0 }) { recent[first.key] = nil }
        recent[url] = (.now.advanced(by:.seconds(300)),hits)
        return hits
    }
}

@MainActor
struct OnlineDiscoveryView: View {
    let query: String
    let onBeginMusicKit: () -> Void
    init(query: String, onBeginMusicKit: @escaping () -> Void) {
        self.query = query
        self.onBeginMusicKit = onBeginMusicKit
    }
    @AppStorage("luno.storeRegion") private var region = DiscoveryLinks.deviceRegion
    @State private var selectedApple: StoreSong?
    @State private var results: [StoreSong] = []
    @State private var request: Task<Void, Never>?
    @State private var notice: String?
    #if MUSIC_KIT
    @ObservedObject private var playback = CatalogPlayback.shared
    @State private var songs: [Song] = []
    #endif

    private enum Catalog {
        case store
        #if MUSIC_KIT
        case apple
        #endif
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static let countries = ["UA", "ES", "US", "GB", "PL", "DE", "FR", "IT", "CA"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Інші сервіси").font(.title3.bold())
                Spacer()
                countryPicker
            }
            #if MUSIC_KIT
            if playback.active {
                CatalogTransport(session: playback, state: playback.player.state,
                                 queue: playback.player.queue, onBegin: onBeginMusicKit)
            }
            if let message = playback.message { note(message) }
            #endif
            note("Кнопки зі стрілкою відкривають результати у відповідному сервісі.")
            externalLinks
            if term.isEmpty {
                note("Введіть назву або виконавця, щоб знайти трек в інтернеті.")
            } else {
                searchActions
                if let notice { note(notice) }
                storeRows
                #if MUSIC_KIT
                catalogRows
                #endif
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(item:$selectedApple) { ApplePlayer(song:$0) }
        .onChange(of: term) { _, _ in clearSearch() }
        .onChange(of: region) { _, _ in clearSearch() }
        .onDisappear {
            request?.cancel()
            request = nil
        }
    }

    private var countryPicker: some View {
        Menu {
            Picker("Країна iTunes Store", selection: $region) {
                let codes = Self.countries
                ForEach(codes.contains(DiscoveryLinks.deviceRegion) ? codes : [DiscoveryLinks.deviceRegion] + codes, id: \.self) { code in
                    Text(Locale(identifier: "uk_UA").localizedString(forRegionCode: code) ?? code).tag(code)
                }
            }
        } label: {
            Label(region, systemImage: "globe").font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
        }
        .accessibilityLabel("Країна iTunes Store, \(region)")
    }

    private var externalLinks: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(DiscoveryLinks.external(term: term, region: region), id: \.name) { item in
                    Link(destination: item.url) {
                        HStack(spacing: 6) {
                            Text(item.name)
                            Image(systemName: "arrow.up.right").font(.caption2.bold())
                        }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(.tint.opacity(0.10), in: Capsule())
                        .frame(minHeight: 44)
                    }
                    .accessibilityHint("Відкриває сервіс окремо")
                }
            }
        }
    }

    private var searchActions: some View {
        HStack(spacing: 8) {
            Button { search(.store) } label: {
                Label("iTunes Store", systemImage: "magnifyingglass").frame(minHeight: 30)
            }
            #if MUSIC_KIT
            Button { search(.apple) } label: {
                Label("Apple Music", systemImage: "play.circle").frame(minHeight: 30)
            }
            #endif
            if request != nil { ProgressView().accessibilityLabel("Пошук") }
        }
        .buttonStyle(.bordered)
        .font(.subheadline.weight(.semibold))
        .disabled(request != nil)
    }

    private var storeRows: some View {
        ForEach(results) { song in
            if song.destination != nil {
                Button { selectedApple = song } label: {
                    HStack {
                        trackName(song.trackName, song.artistName, "Apple Music · потрібен доступ")
                        Spacer()
                        Image(systemName: "play.circle.fill").font(.title2)
                    }
                    .frame(minHeight: 52).contentShape(Rectangle())
                }
            }
        }
    }

    private func trackName(_ title: String, _ artist: String, _ source: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.body.weight(.medium)).lineLimit(1).foregroundStyle(.primary)
            HStack(spacing: 6) {
                Text(artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Text(source).font(.caption.weight(.medium)).foregroundStyle(.tint).layoutPriority(1)
            }
        }.multilineTextAlignment(.leading)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func clearSearch() {
        request?.cancel()
        request = nil
        results = []
        notice = nil
        #if MUSIC_KIT
        songs = []
        #endif
    }

    private func search(_ source: Catalog) {
        clearSearch()
        let keyword = term
        let country = region
        guard !keyword.isEmpty else { return }
        request = Task {
            defer { if !Task.isCancelled { request = nil } }
            do {
                switch source {
                case .store:
                    let matches = try await StoreCatalog.shared.search(term: keyword, region: country)
                    try Task.checkCancellation()
                    let expected = SpotifyShelf.targets(keyword)
                    results = expected.isEmpty ? matches : matches.filter { row in expected.contains { row.matches($0) } }
                    if results.isEmpty { notice = "Збігів в iTunes Store немає. Спробуйте іншу країну або назву." }
                #if MUSIC_KIT
                case .apple:
                    try await CatalogPlayback.requireSubscription()
                    try Task.checkCancellation()
                    var search = MusicCatalogSearchRequest(term: keyword, types: [Song.self])
                    search.limit = 20
                    let response = try await search.response()
                    try Task.checkCancellation()
                    songs = Array(response.songs).filter { $0.playParameters != nil }
                    if songs.isEmpty { notice = "В Apple Music немає доступних для відтворення збігів." }
                #endif
                }
            } catch {
                guard !Task.isCancelled else { return }
                notice = (error as? DiscoveryFailure)?.message ?? "Пошук не вдався. Перевірте доступ до мережі та каталогу."
            }
        }
    }

    #if MUSIC_KIT
    private var catalogRows: some View {
        ForEach(songs) { song in
            HStack(spacing: 10) {
                Button {
                    playback.start(songs: songs, selected: song, onBegin: onBeginMusicKit)
                } label: {
                    HStack {
                        Image(systemName: "play.circle.fill").font(.title2).foregroundStyle(.tint)
                        trackName(song.title, song.artistName, "Apple Music")
                        Spacer()
                    }
                    .frame(minHeight: 52).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(playback.busy)
                if let url = song.url {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.right").frame(width: 44, height: 44)
                    }.accessibilityLabel("Відкрити \(song.title) в Apple Music")
                }
            }
        }
    }
    #endif
}

#if MUSIC_KIT
// Lifetime is independent of the search tab. Keep this queue entirely in MusicKit.
@MainActor
private final class CatalogPlayback: ObservableObject {
    static let shared = CatalogPlayback()
    var player: ApplicationMusicPlayer { .shared }
    @Published private(set) var active = false
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    private var operation: Task<Void, Never>?
    private var listener: NSObjectProtocol?

    private init() {
        listener = NotificationCenter.default.addObserver(forName: Notification.Name("LunoLocalWillPlay"),
                                                           object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    static func requireSubscription() async throws {
        guard await MusicAuthorization.request() == .authorized else {
            throw DiscoveryFailure(message: "Дозвольте доступ до медіатеки в параметрах iPhone або відкрийте Apple Music окремо.")
        }
        let subscription = try await MusicSubscription.current
        guard subscription.canPlayCatalogContent else {
            throw DiscoveryFailure(message: "Для відтворення каталогу потрібна активна підписка Apple Music.")
        }
    }

    func start(songs: [Song]? = nil, selected: Song? = nil, onBegin: @escaping () -> Void) {
        perform {
            try await Self.requireSubscription()
            try Task.checkCancellation()
            onBegin()
            if let songs, let selected {
                self.player.queue = ApplicationMusicPlayer.Queue(for: songs, startingAt: selected)
            }
            self.active = true
            try await self.player.play()
        }
    }

    func skip() {
        perform { try await self.player.skipToNextEntry() }
    }

    func stop() {
        operation?.cancel()
        if active { player.stop() }
        active = false
        message = nil
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = nil
        operation = Task {
            defer {
                busy = false
                operation = nil
            }
            do {
                try Task.checkCancellation()
                try await action()
            } catch {
                if !Task.isCancelled {
                    message = (error as? DiscoveryFailure)?.message ?? "Apple Music не може відтворити цей трек. Спробуйте інший."
                }
            }
            if Task.isCancelled { player.stop() }
        }
    }
}

@MainActor
private struct CatalogTransport: View {
    @ObservedObject var session: CatalogPlayback
    @ObservedObject var state: MusicKit.MusicPlayer.State
    @ObservedObject var queue: ApplicationMusicPlayer.Queue
    let onBegin: () -> Void

    var body: some View {
        let playing = state.playbackStatus == .playing
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Apple Music").font(.caption.bold()).foregroundStyle(.tint)
                Text(queue.currentEntry?.title ?? "Черга Apple Music").font(.subheadline.weight(.medium)).lineLimit(1)
                if let artist = queue.currentEntry?.subtitle {
                    Text(artist).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            Button {
                if playing { session.player.pause() } else { session.start(onBegin: onBegin) }
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
            }
            .accessibilityLabel(playing ? "Пауза" : "Відтворити")
            .disabled(session.busy)
            Button { session.skip() } label: {
                Image(systemName: "forward.end.fill").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Наступний трек")
            .disabled(session.busy)
            Button { session.stop() } label: {
                Image(systemName: "stop.fill").frame(width: 44, height: 44)
            }.accessibilityLabel("Зупинити Apple Music")
        }
        .padding(12)
        .background(.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
    }
}
#endif
