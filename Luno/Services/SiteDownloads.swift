import Compression
import SafariServices
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Shops and archives where the artist offers the file. The listener presses the site's own button,
/// Luno only puts the finished file into the library.
enum MusicSite: String, CaseIterable, Identifiable {
    case bandcamp = "Bandcamp", archive = "Internet Archive", jamendo = "Jamendo", ncs = "NCS", soundcloud = "SoundCloud", qobuz = "Qobuz"
    var id: String { rawValue }

    var host: String {
        switch self {
        case .bandcamp: return "bandcamp.com"
        case .archive: return "archive.org"
        case .jamendo: return "jamendo.com"
        case .ncs: return "ncs.io"
        case .soundcloud: return "soundcloud.com"
        case .qobuz: return "qobuz.com"
        }
    }

    var about: String {
        switch self {
        case .bandcamp: return "FLAC, ALAC · альбоми Макса Коржа, Miyagi & Эндшпиль · купівля або ціна від 0"
        case .archive: return "FLAC · концерти й незалежні лейбли · безплатно"
        case .jamendo: return "MP3 · незалежні артисти · безплатно"
        case .ncs: return "MP3 · електроніка й фонк NoCopyrightSounds · безплатно"
        case .soundcloud: return "Лише треки, де автор увімкнув завантаження"
        case .qobuz: return "FLAC до 24 біт · купівля"
        }
    }

    func page(_ query: String) -> URL? {
        let q = DiscoveryLinks.encoded(String(query.prefix(150)))
        guard !q.isEmpty else { return URL(string: self == .bandcamp || self == .ncs ? "https://\(host)/" : "https://www.\(host)/") }
        switch self {
        case .bandcamp: return URL(string: "https://bandcamp.com/search?q=\(q)&item_type=t")
        case .archive: return URL(string: "https://archive.org/search?query=\(q)%20AND%20mediatype%3Aaudio")
        case .jamendo: return URL(string: "https://www.jamendo.com/search?q=\(q)")
        case .ncs: return URL(string: "https://ncs.io/free-music?q=\(q)")
        case .soundcloud: return URL(string: "https://soundcloud.com/search/sounds?q=\(q)")
        case .qobuz: return URL(string: "https://www.qobuz.com/us-en/search/tracks/\(q)")
        }
    }

    /// Only a page of these sites may hand a file to Luno.
    static func trusted(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host?.lowercased() else { return false }
        return allCases.contains { host == $0.host || host.hasSuffix("." + $0.host) }
    }

    static let formats: Set<String> = ["flac", "m4a", "alac", "wav", "aif", "aiff", "mp3", "aac"]

    /// A safe local name, or nil for anything that is not music.
    static func fileName(_ suggested: String, mime: String?) -> String? {
        var name = (suggested as NSString).lastPathComponent
        if (name as NSString).pathExtension.isEmpty, let mime, let ext = UTType(mimeType: mime)?.preferredFilenameExtension { name += "." + ext }
        let ext = (name as NSString).pathExtension.lowercased()
        guard !name.hasPrefix("."), ext == "zip" || formats.contains(ext) else { return nil }
        return short(name)
    }

    /// The file system takes 255 bytes, about 120 Cyrillic letters.
    static func short(_ name: String) -> String {
        guard name.utf8.count > 200 else { return name }
        return String((name as NSString).deletingPathExtension.prefix(60)) + "." + (name as NSString).pathExtension
    }
}

/// Reads the albums that shops pack as ZIP. Only audio and LRC files are written, under their last name.
enum AlbumArchive {
    struct Entry { let name: String; let method: Int; let packed: Int; let size: Int; let offset: Int }
    static let limit = 6 << 30

    private static func number(_ data: Data, _ at: Int, _ bytes: Int) -> Int {
        guard at >= 0, at + bytes <= data.count else { return -1 }
        var value: UInt64 = 0
        for i in (0..<bytes).reversed() { value = value << 8 | UInt64(data[data.startIndex + at + i]) }
        return Int(clamping: value)
    }

    private static func read(_ file: FileHandle, _ offset: Int, _ count: Int) throws -> Data {
        guard offset >= 0, count >= 0 else { throw MediaIssue.unsupported }
        try file.seek(toOffset: UInt64(offset))
        guard let data = try file.read(upToCount: count), data.count == count else { throw MediaIssue.unsupported }
        return data
    }

    static func entries(_ file: FileHandle) throws -> [Entry] {
        let end = Int(try file.seekToEnd())
        let tail = try read(file, max(0, end - 65_557), min(end, 65_557))
        guard tail.count >= 22, let at = stride(from: tail.count - 22, through: 0, by: -1).first(where: { number(tail, $0, 4) == 0x0605_4b50 })
        else { throw MediaIssue.unsupported }
        var size = number(tail, at + 12, 4), start = number(tail, at + 16, 4)
        if size == 0xffff_ffff || start == 0xffff_ffff, number(tail, at - 20, 4) == 0x0706_4b50 {
            let record = try read(file, number(tail, at - 12, 8), 56)
            guard number(record, 0, 4) == 0x0606_4b50 else { throw MediaIssue.unsupported }
            size = number(record, 40, 8)
            start = number(record, 48, 8)
        }
        guard size <= 32 << 20 else { throw MediaIssue.unsupported }
        let list = try read(file, start, size)
        var result = [Entry](), place = 0
        while place + 46 <= list.count, number(list, place, 4) == 0x0201_4b50, result.count < 2000 {
            let name = number(list, place + 28, 2), extra = number(list, place + 30, 2), note = number(list, place + 32, 2)
            guard place + 46 + name + extra + note <= list.count else { throw MediaIssue.unsupported }
            var packed = number(list, place + 20, 4), full = number(list, place + 24, 4), offset = number(list, place + 42, 4)
            var field = place + 46 + name
            let last = field + extra
            while field + 4 <= last {
                let length = number(list, field + 2, 2)
                if number(list, field, 2) == 1 {
                    var value = field + 4
                    if full == 0xffff_ffff { full = number(list, value, 8); value += 8 }
                    if packed == 0xffff_ffff { packed = number(list, value, 8); value += 8 }
                    if offset == 0xffff_ffff { offset = number(list, value, 8) }
                }
                field += 4 + length
            }
            let bytes = list.subdata(in: list.startIndex + place + 46 ..< list.startIndex + place + 46 + name)
            let encrypted = number(list, place + 8, 2) & 1 == 1
            if !encrypted, let path = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1) {
                result.append(Entry(name: path, method: number(list, place + 10, 2), packed: packed, size: full, offset: offset))
            }
            place += 46 + name + extra + note
        }
        return result
    }

    static func unpack(_ url: URL, to folder: URL) throws -> [URL] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var used = Set<String>(), total = 0, result = [URL]()
        for entry in try entries(file) {
            var name = (entry.name.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension.lowercased()
            guard !entry.name.hasSuffix("/"), !entry.name.contains("__MACOSX"), !name.hasPrefix("."),
                  MusicSite.formats.contains(ext) || ext == "lrc", entry.method == 0 || entry.method == 8 else { continue }
            total += entry.size
            guard entry.size > 0, total <= limit else { throw MediaIssue.unsupported }
            name = MusicSite.short(name)
            if !used.insert(name.lowercased()).inserted { name = "\(result.count + 1)-" + name; used.insert(name.lowercased()) }
            let target = folder.appendingPathComponent(name)
            try extract(entry, from: file, to: target)
            result.append(target)
        }
        return result
    }

    private static func extract(_ entry: Entry, from file: FileHandle, to target: URL) throws {
        let head = try read(file, entry.offset, 30)
        guard number(head, 0, 4) == 0x0403_4b50 else { throw MediaIssue.unsupported }
        guard FileManager.default.createFile(atPath: target.path, contents: nil) else { throw MediaIssue.failed }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        var written = 0
        func save(_ data: Data) throws {
            written += data.count
            guard written <= entry.size else { throw MediaIssue.unsupported }
            try output.write(contentsOf: data)
        }
        let filter: OutputFilter? = try entry.method == 8 ? OutputFilter(.decompress, using: .zlib) { data in if let data { try save(data) } } : nil
        var left = entry.packed, offset = entry.offset + 30 + number(head, 26, 2) + number(head, 28, 2)
        while left > 0 {
            try Task.checkCancellation()
            let part = try read(file, offset, min(left, 1 << 20))
            if let filter { try filter.write(part) } else { try save(part) }
            left -= part.count
            offset += part.count
        }
        try filter?.finalize()
        guard written == entry.size else { throw MediaIssue.unsupported }
    }
}

@MainActor final class SiteSession: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    @Published private(set) var progress: Double?
    @Published private(set) var note = ""
    @Published private(set) var loading = false
    let web: WKWebView
    /// Puts finished files into the library and answers how many were added.
    var deliver: (@MainActor ([URL]) async -> Int)?
    private var files = [ObjectIdentifier: URL]()
    private var watchers = [ObjectIdentifier: NSKeyValueObservation]()
    private var queue: Task<Void, Never>?
    /// A started download is finished even when the page is closed.
    private static var busy = [ObjectIdentifier: SiteSession]()

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
    }

    func open(_ url: URL) { web.load(URLRequest(url: url)) }

    /// Stops the sound of the page. Downloads go on.
    func leave() {
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let scheme = navigationAction.request.url?.scheme?.lowercased(), ["https", "http", "about", "blob", "data"].contains(scheme) else { return .cancel }
        return navigationAction.shouldPerformDownload ? .download : .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        let response = navigationResponse.response
        let attached = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().hasPrefix("attachment") == true
        let audio = navigationResponse.isForMainFrame && response.mimeType?.lowercased().hasPrefix("audio/") == true
        return attached || audio || !navigationResponse.canShowMIMEType ? .download : .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) { loading = true }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loading = false }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { loading = false }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { loading = false }

    /// Links that ask for a new window stay in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(navigationAction.request)
        return nil
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        guard MusicSite.trusted(web.url) || MusicSite.trusted(response.url) else {
            note = "Luno приймає файли лише з Bandcamp, Internet Archive, Jamendo, NCS, SoundCloud і Qobuz."
            return nil
        }
        guard let name = MusicSite.fileName(suggestedFilename, mime: response.mimeType) else {
            note = "Це не музика. Підходять FLAC, ALAC, WAV, AIFF, AAC, MP3 або ZIP з ними. OGG і Opus iPhone не грає."
            return nil
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("site-" + UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        let target = folder.appendingPathComponent(name), id = ObjectIdentifier(download)
        files[id] = target
        Self.busy[id] = self
        progress = 0
        note = "Завантажується \(name)"
        watchers[id] = download.progress.observe(\.fractionCompleted) { [weak self] value, _ in
            let part = value.fractionCompleted
            Task { @MainActor [weak self] in if self?.files[id] != nil { self?.progress = part } }
        }
        return target
    }

    func downloadDidFinish(_ download: WKDownload) {
        let id = ObjectIdentifier(download)
        watchers[id] = nil
        guard let file = files.removeValue(forKey: id) else { return }
        progress = nil
        note = "Додаємо в бібліотеку…"
        let earlier = queue
        queue = Task {
            await earlier?.value
            await keep(file)
            Self.busy[id] = nil
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let id = ObjectIdentifier(download)
        watchers[id] = nil
        Self.busy[id] = nil
        progress = nil
        guard let file = files.removeValue(forKey: id) else { return }
        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        note = "Завантаження перервалося. Натисни кнопку на сайті ще раз."
    }

    private func keep(_ file: URL) async {
        let folder = file.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            var songs = [file]
            if file.pathExtension.lowercased() == "zip" {
                songs = try await Task.detached(priority: .userInitiated) {
                    let parts = try AlbumArchive.unpack(file, to: folder.appendingPathComponent("album", isDirectory: true))
                    try? FileManager.default.removeItem(at: file)
                    return parts
                }.value
            }
            guard songs.contains(where: { $0.pathExtension.lowercased() != "lrc" }) else { throw MediaIssue.unsupported }
            let added = await deliver?(songs) ?? 0
            note = added > 0 ? "Додано в бібліотеку: \(added)" : "Не вдалося прочитати цей файл."
        } catch { note = "Не вдалося відкрити архів. Вибери на сайті формат FLAC, ALAC або MP3." }
    }
}

private struct SitePage: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

/// Artist pages, not stream URLs. The key is the ISRC in the listener's list.
/// The artist's site decides availability and play limits. Never put these pages in the audio queue.
enum ArtistPage {
    private static let releases: [String:(artist:String,title:String,ms:Int,page:String)] = [
        "CA5KR2646944":("HELLBLADE","discipline - Slowed",97149,"hellblade-1/song/discipline-slowed"),
        "CA5KR2655208":("HELLBLADE","ZELENUYU - Slowed",109140,"egopbez/song/zelenuyu-slowed"),
        "CA5KR2653677":("GoldZoro","I kissed a girl - Hardstyle",174022,"goldzoro/song/i-kissed-a-girl-hardstyle"),
        "CA5KR2650472":("HELLBLADE, MATORO","BANG BANG (TEKK) - slowed",90530,"hellblade-1/song/bang-bang-tekk-slowed")
    ]

    static func search(_ song: SongReference, youtube: Bool) -> URL? {
        var c = URLComponents()
        c.scheme = "https"
        c.host = youtube ? "www.youtube.com" : "soundcloud.com"
        c.path = youtube ? "/results" : "/search/sounds"
        let query = song.artist + " " + song.title + (youtube ? " official audio" : "")
        c.queryItems = [URLQueryItem(name:youtube ? "search_query" : "q",value:query)]
        return c.url
    }

    static func link(_ song: SongReference) -> URL? {
        if let code = OwnBook.code(song.isrc), let item = releases[code] {
            guard Recording.words(item.artist) == Recording.words(song.artist),
                  Recording.words(item.title) == Recording.words(song.title),
                  abs(song.seconds - Double(item.ms)/1000) < 1 else { return nil }
            return URL(string:"https://audiomack.com/" + item.page)
        }
        // Search results from other catalogues can lack the playlist identifier.
        let pair = Recording.words(song.artist) + "/" + Recording.words(song.title)
        switch pair {
        case "juice wrld/lucid dreams" where abs(song.seconds - 239) <= 3:
            return URL(string:"https://audiomack.com/juicewrld/song/lucid-dreams")
        case "juice wrld/all girls are the same" where abs(song.seconds - 165) <= 3:
            return URL(string:"https://audiomack.com/juicewrld/song/all-girls-are-the-same")
        case "ynw melly/murder on my mind" where abs(song.seconds - 268) <= 3:
            return URL(string:"https://audiomack.com/ynw-melly/song/murder-on-my-mind")
        default: break
        }
        switch OwnBook.code(song.isrc) {
        case "CA5KR2678696":
            guard Recording.words(song.artist) == "dvspair",
                  Recording.words(song.title) == "easy money slowed",
                  abs(song.seconds - 121.618) < 1 else { return nil }
            return URL(string:"https://audiomack.com/dvspair-1/song/easy-money-slowed")
        case "CA5KR2646831":
            guard Recording.words(song.artist) == "hardx nx ze hrxstal",
                  Recording.words(song.title) == "electrosouls slowed",
                  abs(song.seconds - 165.698) < 1 else { return nil }
            return URL(string:"https://audiomack.com/hardx-4/song/electrosouls-slowed")
        default: return bandcamp(song)
        }
    }

    private static let korzh: [String:(title:String, seconds:Int, slug:String)] = [
        "FRS182107897": ("Сожжены", 174, "--12"),
        "FRS182107898": ("Лучший вайб", 238, "--8"),
        "TCACU1602119": ("Стилево", 110, "--24"),
        "FRS182107905": ("Балконы", 279, "--2"),
        "TCABR1318599": ("Зелёный чемодан", 223, "--46"),
        "TCACU1602130": ("Бессонница - Zest Remix", 176, "remix-by-zest"),
        "TCADD1744503": ("Пламенный свет", 236, "--30"),
        "FRS182107902": ("На дому", 172, "--9"),
        "TCADH1794491": ("Малиновый закат", 177, "--18"),
        "FRS182107912": ("17 лет", 336, "17"),
        "TCABR1318590": ("За тобой", 236, "--37"),
        "TCABR1318588": ("Стань", 188, "--35"),
        "TCABR1318598": ("Тает дым", 206, "--45"),
        "TCACU1602128": ("Мой друг", 213, "--26"),
        "TCADH1794493": ("Напалм", 140, "--20"),
        "TCABR1318597": ("Эндорфин", 268, "--44"),
        "TCABR1318589": ("Мотылёк", 236, "--36"),
        "TCADH1794494": ("Горы по колено", 240, "--21"),
        "FRS182107911": ("Исключение", 301, "--6"),
    ]

    static func bandcamp(_ song: SongReference) -> URL? {
        guard ["макс корж","max korzh"].contains(Recording.words(song.artist)),
              let code = OwnBook.code(song.isrc), let page = korzh[code],
              Recording.words(song.title) == Recording.words(page.title),
              abs(song.seconds - Double(page.seconds)) <= 3 else { return nil }
        return URL(string:"https://makskorjofficial.bandcamp.com/track/" + page.slug)
    }
}

private struct ReleaseWidget: UIViewRepresentable {
    let page: URL
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame:.zero,configuration:config)
        // Load the provider's visible player, leaving its controls and access rules intact.
        if page.host == "audiomack.com", let url = URL(string:"https://audiomack.com/embed" + page.path) {
            view.load(URLRequest(url:url))
        }
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: ()) {
        view.pauseAllMediaPlayback(completionHandler:nil)
        view.stopLoading()
    }
}

private struct ArtistWebPage: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url:url) }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

struct ArtistPageButton: View {
    let song: SongReference
    @EnvironmentObject private var model: AppModel
    private struct Destination: Identifiable {
        var id: URL
    }
    @State private var destination: Destination?
    var body: some View {
        if model.online {
          VStack(alignment:.leading,spacing:8) {
           if let id = VideoIndex.video(song) { VideoReleases(ids:[id]) }
           if let page = ArtistPage.link(song) {
            let audiomack = page.host == "audiomack.com"
            Button {
                model.command(.pause)
                destination = Destination(id:page)
            } label: {
                HStack(spacing:12) {
                    Image(systemName:"play.circle.fill").font(.title)
                    VStack(alignment:.leading,spacing:3) {
                        Text("Слухати на сторінці виконавця").font(.subheadline.bold())
                        Text(audiomack ? "Audiomack · вебплеєр без імпорту" : "Bandcamp у Luno · сторінку треба тримати відкритою")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:0)
                    Image(systemName:"chevron.right").font(.caption.bold())
                }
                .multilineTextAlignment(.leading).frame(minHeight:48).contentShape(Rectangle())
            }.buttonStyle(.plain)
           }
           Menu {
               ForEach([true,false],id:\.self) { youtube in
                   if let url = ArtistPage.search(song,youtube:youtube) {
                       Button(youtube ? "YouTube" : "SoundCloud") {
                           model.command(.pause)
                           destination = Destination(id:url)
                       }
                   }
               }
           } label: {
               Label("Шукати у вебплеєрі",systemImage:"magnifyingglass").font(.subheadline.bold()).frame(minHeight:44)
           }
          }
          .sheet(item:$destination) { target in
                if target.id.host == "makskorjofficial.bandcamp.com" {
                    SiteBrowser(site:.bandcamp,query:"",page:target.id).lunoAccent()
                } else if target.id.host == "audiomack.com", target.id.query == nil {
                    VStack(alignment:.leading,spacing:14) {
                        HStack {
                            Text("Audiomack").font(.headline)
                            Spacer()
                            Button("Закрити") { destination = nil }
                        }
                        Text(song.title).font(.title2.bold())
                        Text(song.artist).foregroundStyle(.secondary)
                        ReleaseWidget(page:target.id).frame(minHeight:250)
                        Text("Натисни ▶ у вебплеєрі. Доступність та якість визначає сервіс. Тримай вікно відкритим.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Відкрити повну сторінку") { destination = Destination(id:target.id.appending(queryItems:[URLQueryItem(name:"view",value:"full")])) }
                    }.padding()
                } else { ArtistWebPage(url:target.id) }
            }
        }
    }
}

struct SiteBrowser: View {
    let site: MusicSite
    let query: String
    var page: URL? = nil
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = SiteSession()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                button("xmark", "Закрити") { dismiss() }
                VStack(spacing: 1) {
                    Text(site.rawValue).font(.headline)
                    if page?.path.hasPrefix("/track/") == true {
                        Text("Натисни ▶︎ на сайті. Кількість прослуховувань може бути обмежена.")
                            .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    } else {
                        Text("Завантажений із сайту файл з’явиться в Luno").font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }.frame(maxWidth: .infinity)
                button("chevron.backward", "Назад") { session.web.goBack() }
                button("arrow.clockwise", "Оновити") { session.web.reload() }
            }.padding(.horizontal, 8).padding(.top, 10)
            if let progress = session.progress { ProgressView(value: progress).padding(.horizontal, 16) }
            else if session.loading { ProgressView().controlSize(.small) }
            if !session.note.isEmpty {
                Text(session.note).font(.footnote.weight(.medium)).multilineTextAlignment(.center).padding(.horizontal, 16).padding(.vertical, 6)
            }
            SitePage(web: session.web).ignoresSafeArea(edges: .bottom)
        }
        .background { MusicBackdrop() }
        .interactiveDismissDisabled(session.progress != nil)
        .onAppear {
            session.deliver = { [model] urls in
                while model.importing != nil { try? await Task.sleep(for: .milliseconds(200)) }
                let before = model.all.count
                await model.importFiles(urls)
                return model.all.count - before
            }
            if session.web.url == nil, let page = page ?? site.page(query) { session.open(page) }
        }
        .onDisappear { session.leave() }
    }

    private func button(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.headline).frame(width: 44, height: 44).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }
}

/// The list of sites for one song or for the words in the search field.
struct SiteList: View {
    let title: String
    var artist = ""
    var reference: SongReference? = nil
    @State private var site: MusicSite?

    /// Bandcamp knows "Макс Корж", not "Max Korzh".
    nonisolated static func query(_ title: String, _ artist: String, for site: MusicSite) -> String {
        guard !artist.isEmpty else { return title }
        var lead = Recording.lead(artist)
        if site == .bandcamp, LyricMatch.cyrillic(title), let name = LyricMatch.spellings(lead).first(where: LyricMatch.cyrillic) { lead = name }
        return lead + " " + LyricMatch.core(title)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let reference { ArtistPageButton(song:reference) }
            Text("Завантажити файл").font(.headline)
            Text("Куплений або безплатний файл із цих сайтів одразу стане в бібліотеку. Далі Luno грає саме його: у фоні, офлайн і без відео.")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(MusicSite.allCases) { item in
                Button { site = item } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundStyle(.tint)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.rawValue).font(.body.weight(.semibold))
                            Text(item.about).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                    }.frame(minHeight: 48).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .sheet(item: $site) { SiteBrowser(site: $0, query: Self.query(title, artist, for: $0)).lunoAccent() }
    }
}

/// Every site in one place, with the pages of artists from the listener's playlists that sell their own files.
struct SiteHub: View {
    let title: String
    @State private var shop: Shop?

    struct Shop: Identifiable {
        let name, about: String
        let url: URL
        var id: URL { url }
    }
    static let shops = [
        Shop(name: "Макс Корж", about: "Офіційні альбоми у FLAC", url: URL(string: "https://makskorjofficial.bandcamp.com/music")!),
        Shop(name: "Miyagi & Эндшпиль", about: "Hajime, частини 1–3, у FLAC", url: URL(string: "https://miyagiendspiel.bandcamp.com/music")!)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                SiteList(title: title)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Артисти з твоїх плейлистів на Bandcamp").font(.headline)
                    Text("Купується один раз, без підписки. Ціну показує сайт.").font(.footnote).foregroundStyle(.secondary)
                    ForEach(Self.shops) { item in
                        Button { shop = item } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name).font(.body.weight(.semibold))
                                Text(item.about).font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }.padding(17)
        }
        .background { MusicBackdrop() }
        .navigationTitle("Завантажити музику").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .sheet(item: $shop) { SiteBrowser(site: .bandcamp, query: "", page: $0.url).lunoAccent() }
    }
}
