import SwiftUI
import WebKit

/// Which YouTube video belongs to a song. Known releases come with the app, the rest the listener picks once.
/// Only the public id of the video is kept, never an address of its sound.
@MainActor final class VideoBook: ObservableObject {
    static let shared = VideoBook()
    static let storeKey = "luno.videoChoice"
    @Published private(set) var chosen: [String:String]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.dictionary(forKey:Self.storeKey) as? [String:String] ?? [:]
        chosen = saved.filter { Self.valid($0.value) }
    }

    nonisolated static func valid(_ id: String) -> Bool {
        id.range(of:"^[A-Za-z0-9_-]{11}$",options:.regularExpression) != nil
    }

    /// The video that an ordinary YouTube page shows. Any other page gives nothing.
    nonisolated static func id(in url: URL?) -> String? {
        guard let url, url.scheme == "https", let host = url.host?.lowercased(),
              host == "youtube.com" || host.hasSuffix(".youtube.com") else { return nil }
        let parts = url.path.split(separator:"/").map(String.init)
        var found: String?
        if parts == ["watch"] {
            found = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first { $0.name == "v" }?.value
        } else if parts.count == 2, parts[0] == "shorts" { found = parts[1] }
        return found.flatMap { valid($0) ? $0 : nil }
    }

    func video(_ song: SongReference) -> String? { chosen[song.key] ?? VideoIndex.video(song) }

    func choose(_ id: String,for song: SongReference) {
        guard Self.valid(id) else { return }
        chosen[song.key] = id
        defaults.set(chosen,forKey:Self.storeKey)
    }

    /// The song itself and the known videos after it, in the order of the list.
    func batch(_ songs: [SongReference],from place: Int,limit: Int = 40) -> [String] {
        guard songs.indices.contains(place), video(songs[place]) != nil else { return [] }
        var seen = Set<String>()
        return Array(songs[place...].compactMap { video($0) }.filter { seen.insert($0).inserted }.prefix(limit))
    }
}

/// YouTube's own search page. The video that the listener opens there is remembered for the song.
private struct VideoSearch: UIViewRepresentable {
    let page: URL
    let found: (String) -> Void
    /// Forgotten when Luno closes, so its questions about cookies are asked once per start.
    @MainActor private static let store = WKWebsiteDataStore.nonPersistent()

    final class Watcher {
        var token: NSKeyValueObservation?
        var done = false
    }
    func makeCoordinator() -> Watcher { Watcher() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.websiteDataStore = Self.store
        let view = WKWebView(frame:.zero,configuration:config)
        view.allowsBackForwardNavigationGestures = true
        let watcher = context.coordinator, found = self.found
        // The page changes its address without loading again, so the address itself is watched.
        watcher.token = view.observe(\.url,options:[.new]) { [weak watcher] view,_ in
            Task { @MainActor in
                guard let watcher, !watcher.done, let id = VideoBook.id(in:view.url) else { return }
                watcher.done = true
                found(id)
            }
        }
        view.load(URLRequest(url:page))
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Watcher) {
        coordinator.token = nil
        view.pauseAllMediaPlayback(completionHandler:nil)
        view.stopLoading()
    }
}

/// Songs without own sound in YouTube's official player: no account and no payment.
/// The video stays on screen, because YouTube allows other apps nothing else.
struct FreePlayer: View {
    let songs: [SongReference]
    @State private var place: Int
    @State private var choosing = false
    @State private var shown = false
    @ObservedObject private var book = VideoBook.shared
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    init(songs: [SongReference],start: Int) {
        self.songs = songs
        _place = State(initialValue:songs.indices.contains(start) ? start : 0)
    }

    private var song: SongReference { songs[place] }

    var body: some View {
        VStack(spacing:12) {
            HStack(spacing:12) {
                SongCover(song:song).frame(width:48,height:48)
                VStack(alignment:.leading,spacing:2) {
                    Text(song.title).font(.headline).lineLimit(1)
                    Text(song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength:0)
                Button { dismiss() } label: { Image(systemName:"xmark").font(.body.bold()).frame(width:44,height:44).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("Закрити")
            }.padding(.horizontal,16).padding(.top,14)
            if !model.online {
                ContentUnavailableView("Немає мережі",systemImage:"wifi.slash",description:Text("YouTube грає лише онлайн."))
            } else if !choosing, let id = book.video(song) {
                player(id)
            } else { search }
        }
        .frame(maxHeight:.infinity,alignment:.top)
        .background { MusicBackdrop() }
        // The player starts by itself only once it is really on screen.
        .task { try? await Task.sleep(for:.milliseconds(600)); shown = true }
        .onReceive(NotificationCenter.default.publisher(for:Notification.Name("LunoLocalWillPlay"))) { _ in dismiss() }
    }

    @ViewBuilder private func player(_ id: String) -> some View {
        let ids = book.batch(songs,from:place)
        ZStack {
            Color.black
            if shown { YouTubePlayer(ids:ids,autoplay:true).id("\(place)|\(id)") } else { ProgressView().tint(.white) }
        }
        .aspectRatio(16.0 / 9.0,contentMode:.fit).frame(minHeight:200)
        HStack(spacing:10) {
            step("backward.end.fill","Попередня пісня",place - 1)
            Button("Інше відео") { choosing = true }.buttonStyle(.bordered).frame(maxWidth:.infinity)
            step("forward.end.fill","Наступна пісня",place + 1)
        }.padding(.horizontal,16)
        VStack(alignment:.leading,spacing:10) {
            if ids.count > 1 { Text("Далі зіграють самі: \(ids.count - 1). Назву пісні, що звучить, показує плеєр.").font(.subheadline) }
            Text("Безкоштовно, без входу й підписки. Реклама та якість залежать від YouTube. Коли закрити вікно або заблокувати екран, відео зупиниться.")
                .font(.footnote).foregroundStyle(.secondary)
            if let page = URL(string:"https://www.youtube.com/watch?v=" + id) {
                Link("Плеєр не грає це відео? Відкрити в YouTube ↗",destination:page).font(.footnote.weight(.semibold))
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,16)
    }

    @ViewBuilder private var search: some View {
        Text("Торкнись потрібного відео. Luno запам’ятає його для цієї пісні, і далі воно вмикатиметься одразу.")
            .font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,16)
        if choosing, book.video(song) != nil { Button("Назад до плеєра") { choosing = false }.font(.footnote.bold()) }
        if let page = ArtistPage.search(song,youtube:true) {
            let wanted = song
            VideoSearch(page:page) { book.choose($0,for:wanted); choosing = false }
                .id("\(place)|\(choosing)").ignoresSafeArea(edges:.bottom)
        }
    }

    private func step(_ symbol: String,_ label: String,_ target: Int) -> some View {
        let possible = songs.indices.contains(target)
        return Button { choosing = false; place = target } label: { Image(systemName:symbol).font(.title3).frame(width:54,height:44).contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(!possible).opacity(possible ? 1 : 0.35).accessibilityLabel(label)
    }
}

/// The first choice for a song that has no file and no open stream.
struct FreeListenButton: View {
    let song: SongReference
    /// The list around the song, so the music goes on after it.
    var songs = [SongReference]()
    @EnvironmentObject private var model: AppModel
    @State private var open = false

    static func session(_ song: SongReference,among songs: [SongReference]) -> (songs:[SongReference],start:Int) {
        guard let place = songs.firstIndex(where:{ $0.id == song.id && $0.key == song.key }) else { return ([song],0) }
        return (songs,place)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            Button { model.command(.pause); open = true } label: {
                Label("Слухати безкоштовно",systemImage:"play.rectangle.fill").font(.headline).frame(maxWidth:.infinity,minHeight:36)
            }.buttonStyle(.borderedProminent).foregroundStyle(.black)
            Text("Офіційний плеєр YouTube. Без входу й оплати, відео лишається на екрані.").font(.caption).foregroundStyle(.secondary)
        }
        .sheet(isPresented:$open) {
            let session = Self.session(song,among:songs)
            FreePlayer(songs:session.songs,start:session.start).lunoAccent().presentationDetents([.large])
        }
    }
}

// MARK: Slowed, Speed Up, Distorted

enum PlaySpeed: Double, CaseIterable, Identifiable {
    case slowed = 0.8, slower = 0.9, normal = 1, faster = 1.1, spedUp = 1.25
    var id: Double { rawValue }
    var short: String { String(format:"%g×",locale:Locale(identifier:"uk_UA"),rawValue) }
    var name: String {
        switch self {
        case .slowed: return "Slowed · " + short
        case .slower: return "Повільніше · " + short
        case .normal: return "Звичайно"
        case .faster: return "Швидше · " + short
        case .spedUp: return "Speed Up · " + short
        }
    }
}

struct SpeedPicker: View {
    let engine: PlaybackEngine
    @ObservedObject private var effects: PlayEffects
    init(engine: PlaybackEngine) {
        self.engine = engine
        _effects = ObservedObject(wrappedValue:engine.effects)
    }
    var body: some View {
        Picker("Швидкість",selection:Binding(get:{ PlaySpeed(rawValue:effects.speed) ?? .normal },set:{ engine.setSpeed($0.rawValue) })) {
            ForEach(PlaySpeed.allCases) { Text($0.name).tag($0) }
        }
        Toggle("Distorted",isOn:Binding(get:{ effects.distorted },set:{ engine.setDistorted($0) }))
    }
}

/// In both full players. Shows the speed instead of the icon while it is not the usual one.
struct SpeedMenu: View {
    let engine: PlaybackEngine
    @ObservedObject private var effects: PlayEffects
    init(engine: PlaybackEngine) {
        self.engine = engine
        _effects = ObservedObject(wrappedValue:engine.effects)
    }
    var body: some View {
        let speed = PlaySpeed(rawValue:effects.speed) ?? .normal
        Menu { SpeedPicker(engine:engine) } label: {
            Group {
                if speed == .normal { Image(systemName:"gauge.with.dots.needle.50percent").font(.body) }
                else { Text(speed.short).font(.footnote.bold().monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7) }
            }
            .foregroundStyle(speed == .normal && !effects.distorted ? Color.primary : Color.accentColor)
            .frame(width:44,height:44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel("Швидкість і звук").accessibilityValue(speed.name)
    }
}
