import AVFoundation
import CryptoKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

// Local files and embedded tags share the same timeline as LRCLIB's syncedLyrics.
struct LyricSheet: Sendable {
    enum Source: String, Sendable {
        case imported = "Мій файл"
        case embedded = "З аудіофайлу"
        case device = "Музика на iPhone"
        case lrclib = "LRCLIB"
        case ovh = "Lyrics.ovh"
        case unison = "Unison"
        case server = "Jellyfin"
        case subsonic = "Subsonic"
        case netease = "NetEase", kugou = "KuGou", azlyrics = "AZLyrics", songlyrics = "SongLyrics"
        case vagalume = "Vagalume", ondemand = "Lyrics On Demand", paroles = "Paroles.net", textyou = "Text-You"
    }

    struct Word: Sendable {
        let time: Double
        let text: String
    }
    struct Line: Sendable {
        let time: Double?
        let text: String
        var words = [Word]()
    }

    let lines: [Line]
    let source: Source
    var credit:Unison.Attribution?
    var corroboratedBy:Source?
    /// Line times come from another edit of this song and may need a manual shift.
    var approximate = false
    var timed: Bool { lines.first?.time != nil }
    static let maxBytes = 256 * 1024

    // Keep an empty timestamp as a musical break. A line with multiple stamps
    // is a repeated verse, while two different lines at one stamp are a duet.
    init(_ raw: String, source: Source) throws {
        guard raw.utf8.count <= Self.maxBytes else { throw LyricsIssue.invalid }
        var plain: [Line] = []
        var timedText: [Int: [String]] = [:]
        var timings = [Int:[Word]]()
        var offset = 0
        let input = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
        for line in input.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            guard trimmed.utf8.count <= 8192, plain.count < 3000 else { throw LyricsIssue.invalid }
            let lower = trimmed.lowercased()
            if lower.hasPrefix("[offset:"), lower.hasSuffix("]") {
                if let ms = Int(lower.dropFirst(8).dropLast().trimmingCharacters(in: .whitespaces)),
                   (-3_600_000...3_600_000).contains(ms) { offset = ms }
                continue
            }
            if ["[ar:", "[al:", "[ti:", "[by:", "[au:", "[re:", "[ve:", "[length:", "[tool:"]
                .contains(where: { lower.hasPrefix($0) }) { continue }
            var remaining = trimmed[...]
            var stamps: [Int] = []
            while remaining.first == "[", let end = remaining.firstIndex(of: "]"),
                  let ms = Self.milliseconds(remaining[remaining.index(after: remaining.startIndex)..<end]) {
                guard stamps.count < 64 else { throw LyricsIssue.invalid }
                stamps.append(ms)
                remaining = remaining[remaining.index(after: end)...].drop(while: \.isWhitespace)
            }
            if stamps.isEmpty {
                plain.append(Line(time: nil, text: trimmed))
            } else {
                let text = String(remaining)
                    .replacingOccurrences(of: #"<[0-9]{1,3}:[0-9]{2}([.:][0-9]{1,3})?>"#,
                                          with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                for stamp in stamps {
                    if timedText[stamp] == nil { timedText[stamp] = [] }
                    if !text.isEmpty {
                        timedText[stamp]?.append(text)
                        if stamps.count == 1, remaining.contains("<"), timedText[stamp]?.count == 1 {
                            timings[stamp] = Self.words(remaining, lineStart:stamp, expected:text)
                        } else { timings.removeValue(forKey:stamp) }
                    }
                }
                guard timedText.count <= 3000 else { throw LyricsIssue.invalid }
            }
        }
        if timedText.values.contains(where: { !$0.isEmpty }) {
            // A positive LRC offset asks the player to show the line earlier.
            lines = timedText.keys.sorted().map { ms in
                let parts = (timings[ms] ?? []).map {
                    Word(time:max(0,$0.time - Double(offset)/1000),text:$0.text)
                }
                return Line(time: Double(max(0, ms - offset)) / 1000,
                            text: (timedText[ms] ?? []).joined(separator: "\n"), words:parts)
            }
        } else {
            guard !plain.isEmpty else { throw LyricsIssue.invalid }
            lines = plain
        }
        self.source = source
    }

    // Only use word timing actually supplied in enhanced LRC. If tags are
    // incomplete, malformed or out of order, keep the line and its own timing.
    private static func words(_ input: Substring, lineStart: Int, expected: String) -> [Word] {
        var rest = input
        var result = [Word]()
        var stamp = lineStart
        while !rest.isEmpty {
            guard result.count < 256 else { return [] }
            if rest.first == "<" {
                guard let end = rest.firstIndex(of:">"),
                      let value = milliseconds(rest[rest.index(after:rest.startIndex)..<end]),
                      value >= stamp else { return [] }
                stamp = value
                rest = rest[rest.index(after:end)...]
            } else {
                let end = rest.firstIndex(of:"<") ?? rest.endIndex
                result.append(Word(time:Double(stamp)/1000,text:String(rest[..<end])))
                rest = rest[end...]
            }
        }
        guard result.count >= 2, result.map(\.text).joined() == expected else { return [] }
        return result
    }

    private static func milliseconds(_ stamp: Substring) -> Int? {
        let parts = stamp.split(omittingEmptySubsequences: false, whereSeparator: { $0 == ":" || $0 == "." })
        guard (2...3).contains(parts.count), stamp.first(where: { !$0.isNumber }) == ":",
              parts.allSatisfy({ (1...3).contains($0.count) && $0.allSatisfy(\.isNumber) }),
              let minutes = Int(parts[0]), let seconds = Int(parts[1]), seconds < 60 else { return nil }
        var value = (minutes * 60 + seconds) * 1000
        if parts.count == 3, let fraction = Int(parts[2]) {
            value += fraction * [100, 10, 1][parts[2].count - 1]
        }
        return value
    }

    func active(at seconds: Double) -> Int? {
        guard timed, seconds.isFinite, seconds >= 0 else { return nil }
        var lo = 0, hi = lines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if (lines[mid].time ?? .infinity) <= seconds { lo = mid + 1 }
            else { hi = mid }
        }
        return lo == 0 ? nil : lo - 1
    }
}

enum LyricsIssue: LocalizedError {
    case invalid, notFound, instrumental, unavailable, missingArtist, timeout

    var errorDescription: String? {
        switch self {
        case .timeout: return "Пошук зупинено після 5 секунд. Спробуй ще раз або додай свій LRC."
        case .invalid: return "Вибери файл LRC або TXT до 256 КБ у кодуванні UTF‑8 чи UTF‑16."
        case .notFound: return "Не знайдено точного збігу. Спробуй іншу назву чи джерело."
        case .instrumental: return "У LRCLIB цей запис позначено як інструментальний."
        case .unavailable: return "Сервіс текстів недоступний. Спробуй ще раз пізніше."
        case .missingArtist: return "Для пошуку потрібні назва треку та ім’я виконавця."
        }
    }
}

extension MediaStore {
    func importedLyricsURL(for id: String) -> URL {
        let digest = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent("lyrics-\(digest).lrc")
    }

    func localLyrics(for item: Track) async -> LyricSheet? {
        let file = importedLyricsURL(for: item.id)
        if let text = try? String(contentsOf: file, encoding: .utf8),
           let sheet = try? LyricSheet(text, source: .imported) { return sheet }
        if let id = item.deviceSongID, let text = await PhoneMusic.words(for:id) {
            return try? LyricSheet(text,source:.device)
        }
        guard let url = self.file(for: item) else { return nil }
        if item.audio.codec == "FLAC", let tags = try? FileTags.flac(url) {
            for key in ["SYNCEDLYRICS","LYRICS","UNSYNCEDLYRICS","UNSYNCEDLYRIC"] {
                if let value = tags[key], let sheet = try? LyricSheet(value,source:.embedded) { return sheet }
            }
        }
        guard let text = try? await AVURLAsset(url: url).load(.lyrics) else { return nil }
        return try? LyricSheet(text, source: .embedded)
    }

    func importLyrics(from url: URL, for id: String) async throws -> LyricSheet {
        guard ["txt", "lrc"].contains(url.pathExtension.lowercased()) else { throw LyricsIssue.invalid }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var captured: Data?
        var issue: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &issue) { source in
            guard let file = try? FileHandle(forReadingFrom: source) else { return }
            defer { try? file.close() }
            captured = try? file.read(upToCount: LyricSheet.maxBytes + 1)
        }
        if let issue { throw issue }
        guard let data = captured, data.count <= LyricSheet.maxBytes else { throw LyricsIssue.invalid }
        let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
        guard let text = String(data: data, encoding: utf16 ? .utf16 : .utf8),
              !text.contains("\u{0000}") else { throw LyricsIssue.invalid }
        let sheet = try LyricSheet(text, source: .imported)
        try Task.checkCancellation()
        try Data(text.utf8).write(to: importedLyricsURL(for: id),
                                   options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return sheet
    }
}

// Only the song being read is sent, with no account, IDs, stream URLs or files.
enum LRCLib {
    private struct Result: Decodable {
        let trackName: String
        let artistName: String
        let albumName: String?
        let duration: Double
        let instrumental: Bool
        let syncedLyrics: String?
        let plainLyrics: String?
    }

    private static func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func request(for item: Track, search: Bool = false) throws -> URLRequest {
        let title = trimmed(item.title), artist = trimmed(item.artist), album = trimmed(item.album)
        guard !title.isEmpty, !artist.isEmpty, artist != "Невідомий виконавець" else {
            throw LyricsIssue.missingArtist
        }
        var fields = [URLQueryItem(name: "track_name", value: title),
                      URLQueryItem(name: "artist_name", value: artist)]
        if !search, !album.isEmpty { fields.append(URLQueryItem(name: "album_name", value: album)) }
        if !search, (1...3600).contains(item.duration.rounded()) {
            fields.append(URLQueryItem(name: "duration", value: String(Int(item.duration.rounded()))))
        }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "lrclib.net"
        parts.path = search ? "/api/search" : "/api/get"
        parts.queryItems = fields
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw LyricsIssue.unavailable }
        return prepared(url)
    }

    static func credits(_ value:String) -> [String] {
        value.lowercased().replacingOccurrences(of:"ё",with:"е")
            .replacingOccurrences(of:#"\s+(?:feat\.?|ft\.?|featuring|&|×)\s+|;\s*|,\s+"#,with:";",options:.regularExpression)
            .split(separator:";").map { trimmed(String($0)) }.filter { !$0.isEmpty }.sorted()
    }

    /// `variant` means that a slowed or sped-up recording asks for the words of its original.
    static func decode(_ data: Data, for item: Track, search: Bool = false, variant: Bool = false) throws -> LyricSheet {
        let decoder = JSONDecoder()
        let records: [Result]
        if search { records = try decoder.decode([Result].self, from: data) }
        else { records = [try decoder.decode(Result.self, from: data)] }
        let album = trimmed(item.album)
        func order(_ record: Result) -> (Int, Int, Double) {
            let fits = item.duration <= 0 || Recording.compatible(item.duration, record.duration)
            let words = record.syncedLyrics?.isEmpty == false
            let same = !album.isEmpty && record.albumName.map(trimmed)?.caseInsensitiveCompare(album) == .orderedSame
            return (words ? (fits ? 0 : 1) : 2, same ? 0 : 1, item.duration > 0 ? abs(record.duration - item.duration) : 0)
        }
        let candidates = records.filter {
            LyricMatch.title($0.trackName, item.title) && LyricMatch.artist($0.artistName, item.artist)
        }.sorted { order($0) < order($1) }
        for record in candidates where !record.instrumental {
            if let synced = record.syncedLyrics, let sheet = try? LyricSheet(synced, source: .lrclib), sheet.timed {
                return try LyricMatch.fit(sheet, from: record.duration, to: item.duration, variant: variant)
            }
            if let plain = record.plainLyrics, let sheet = try? LyricSheet(plain, source: .lrclib) { return sheet }
        }
        if candidates.contains(where: \.instrumental) { throw LyricsIssue.instrumental }
        throw LyricsIssue.notFound
    }

    static func cleaned(_ item: Track, recoverUpload:Bool = true) -> Track {
        var song = item
        if recoverUpload {
            let removed = song.title.replacingOccurrences(of:#"(?i)^\s*(?:www\.)?(?:10convert\.com|y2mate\.com|yt1s\.com)[\s_\-]+"#,with:"",options:.regularExpression)
            if removed != song.title {
                song.title = removed.replacingOccurrences(of:#"_[a-zA-Z0-9_-]{11}(?=\.[a-zA-Z0-9]+$|$)"#,with:"",options:.regularExpression)
                    .replacingOccurrences(of:"_",with:" ")
                    .replacingOccurrences(of:#"(?i)\.(mp3|wav|flac|m4a|aac|mp4)$"#,with:"",options:.regularExpression)
                    .replacingOccurrences(of:#"(?i)[\s\-]*(?:\(?[0-9]{2,3}\s*k(?:bps)?\)?|[0-9]{3,4}p)$"#,with:"",options:.regularExpression)
                let label = song.title.replacingOccurrences(of:#"(?i)[\s\-]+official[\s\-]+(?:music[\s\-]+)?(?:video|audio)$"#,with:"",options:.regularExpression)
                let matches = SpotifyShelf.targets(label)
                if matches.count == 1, let match = matches.first {
                    song.artist = match.artist
                    song.title = match.title
                } else if let delimiter = song.title.range(of:#"\s+[-–—]\s+"#,options:.regularExpression) {
                    let lead = trimmed(String(song.title[..<delimiter.lowerBound]))
                    let title = trimmed(String(song.title[delimiter.upperBound...]))
                    if !lead.isEmpty && !title.isEmpty {
                        song.artist = lead
                        song.title = title
                    }
                }
            }
        }
        let regex = #"(?i)\s*[\[(](?:official (?:music )?(?:video|audio)|lyrics?|lyric video|explicit|hd|4k)[\])]\s*$"#
        for _ in 0..<3 { song.title = song.title.replacingOccurrences(of: regex, with: "", options: .regularExpression) }
        song.artist = song.artist.replacingOccurrences(of: #"(?i) - topic$"#, with: "", options: .regularExpression)
        if let split = song.title.range(of: " - ") {
            let artist = String(song.title[..<split.lowerBound])
            if artist.caseInsensitiveCompare(song.artist) == .orderedSame || song.artist == "Невідомий виконавець" {
                song.artist = artist
                song.title = String(song.title[split.upperBound...])
            }
        }
        if recoverUpload { song.title = song.title.replacingOccurrences(of:#"(?i)\s+[\[(]?(?:feat\.?|ft\.?|featuring)\s+[^()\[\]]+[\])]?$"#,with:"",options:.regularExpression) }
        song.title = trimmed(song.title)
        song.artist = trimmed(song.artist)
        return song
    }

    static func lookup(_ raw: Track) async throws -> LyricSheet {
        try await LyricsRace.lookup(raw)
    }

    static func other(_ item:Track, session: URLSession) async throws -> LyricSheet {
        try await alternateLyrics(item) { try await session.data(for:$0) }
    }

    static func alternateLyrics(_ item:Track, fetch:(URLRequest) async throws -> (Data,URLResponse)) async throws -> LyricSheet {
        let fields = [trimmed(Recording.lead(item.artist)),trimmed(item.title)]
        guard fields.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.count < 250 }),
              let url = URL(string:"https://api.lyrics.ovh/v1/" + fields.map(DiscoveryLinks.encoded).joined(separator:"/")) else { throw LyricsIssue.notFound }
        struct Response:Decodable { let lyrics:String }
        let (data,reply) = try await fetch(URLRequest(url:url,timeoutInterval:4))
        if (reply as? HTTPURLResponse)?.statusCode == 404 { throw LyricsIssue.notFound }
        guard (reply as? HTTPURLResponse)?.statusCode == 200, reply.url?.host == "api.lyrics.ovh",
              data.count <= 512_000, let text = try? JSONDecoder().decode(Response.self,from:data).lyrics else { throw LyricsIssue.unavailable }
        // This provider does not supply a verified timeline.
        return try LyricSheet(text,source:.ovh).untimed()
    }

    typealias Fetch = (URLRequest) async throws -> Data

    /// One record chosen by the service, about 20 KB. A search answer for a popular song takes almost a megabyte.
    static func direct(_ item: Track, variant: Bool = false, fetch: Fetch) async throws -> LyricSheet {
        var lean = item
        lean.artist = Recording.lead(item.artist)
        lean.album = ""
        if !variant, (1...3600).contains(item.duration.rounded()) {
            do { return try decode(try await fetch(request(for: lean)), for: item) } catch LyricsIssue.notFound {}
            try Task.checkCancellation()
        }
        lean.duration = 0
        return try decode(try await fetch(request(for: lean)), for: item, variant: variant)
    }

    /// The same title with the first artist, then both as free words, then the title alone for a name
    /// that the service writes in another alphabet.
    static func search(_ item: Track, variant: Bool = false, fetch: Fetch) async throws -> LyricSheet {
        var lean = item
        lean.artist = Recording.lead(item.artist)
        var steps = [try request(for: lean, search: true), query(["q": lean.artist + " " + lean.title])]
        if LyricMatch.cyrillic(lean.title + lean.artist) { steps.append(query(["track_name": lean.title])) }
        var issue = LyricsIssue.notFound
        for step in steps {
            do { return try decode(try await fetch(step), for: item, search: true, variant: variant) }
            catch let error as LyricsIssue {
                guard error == .notFound || error == .instrumental else { throw error }
                if error == .instrumental { issue = error }
            }
            try Task.checkCancellation()
        }
        throw issue
    }

    private static func query(_ fields: [String: String]) -> URLRequest {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "lrclib.net"
        parts.path = "/api/search"
        parts.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return prepared(parts.url ?? URL(string: "https://lrclib.net/api/search")!)
    }

    private static func prepared(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.setValue("Luno/2 (personal iOS music player)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    static func fetch(_ request: URLRequest, session: URLSession, host:String = "lrclib.net",
                      limit:Int = 2 * 1024 * 1024) async throws -> Data {
        var (data, response) = try await session.data(for: request)
        // A busy site answers the second, later request. The race still ends on time.
        if let code = (response as? HTTPURLResponse)?.statusCode, code == 429 || code >= 500 {
            try await Task.sleep(for: .milliseconds(700))
            (data, response) = try await session.data(for: request)
        }
        guard let http = response as? HTTPURLResponse else { throw LyricsIssue.unavailable }
        if http.statusCode == 404 { throw LyricsIssue.notFound }
        guard http.statusCode == 200, http.url?.scheme == "https", http.url?.host == host else { throw LyricsIssue.unavailable }
        guard data.count <= limit else { throw LyricsIssue.unavailable }
        return data
    }
}

struct LyricsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    // Kept only for this presentation, so moving back in the queue is instant.
    @State private var readings: [String: LyricSheet] = [:]

    var body: some View {
        Group {
            if let item = model.current {
                LyricsPage(item: item, readings: $readings).id(item.id)
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
    }
}

private struct LyricsPage: View {
    let item: Track
    @Binding var readings: [String: LyricSheet]
    @AppStorage("lyrics.automaticPrivateLookup") private var automaticPrivateLookup = true
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var engine: PlaybackEngine
    @Environment(\.dismiss) private var dismiss
    @State private var document: LyricSheet?
    @State private var revision = UUID()
    @State private var busy = true
    @State private var searching = false
    @State private var message: String?
    @State private var picking = false
    @State private var confirmingSearch = false
    @State private var confirmingRemoval = false
    @State private var hasImported = false
    @State private var correcting = false
    @State private var correctedTitle = ""
    @State private var correctedArtist = ""
    @State private var action: Action = .load(UUID())
    @State private var scrub: Double?
    @State private var shift = 0.0

    private func align(_ position: Double?) {
        shift = position.map { engine.time - $0 } ?? 0
        LyricShift.save(position == nil ? nil : shift, for: item.id)
    }

    private enum Action: Equatable {
        case load(UUID)
        case lookup(UUID)
        case corrected(String, String, UUID)
        case read(URL, UUID)
    }

    private var automatic: Bool { item.isPublicStream || automaticPrivateLookup }

    private func requestSearch() {
        if automatic { action = .lookup(UUID()) }
        else { confirmingSearch = true }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if busy {
                ProgressView(searching ? "Шукаємо текст…" : "Читаємо текст…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let document {
                LyricLines(document: document, time: scrub ?? engine.time, shift: shift, align: { align($0) })
                    .id(revision)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if document.approximate && shift == 0 {
                    Text("Цей запис має іншу тривалість. Утримуй рядок, який зараз звучить, щоб синхронізувати текст.")
                        .font(.footnote.weight(.medium)).multilineTextAlignment(.center).padding(.horizontal, 22)
                }
                LyricsAttribution(sheet:document)
            } else {
                emptyState
            }
            if let message {
                Text(message).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
                    .padding(.horizontal, 22).padding(.top, 6)
            }
            transport
        }
        .background { AlbumAtmosphere(item: item, playing: engine.playing) }
        .onAppear { shift = LyricShift.load(item.id) }
        .task(id: action) { await perform(action) }
        .onChange(of: model.online) { _, online in
            if !online, searching { action = .load(UUID()) }
        }
        .alert("Уточнити пошук тексту", isPresented: $correcting) {
            TextField("Назва", text: $correctedTitle)
            TextField("Виконавець", text: $correctedArtist)
            Button("Шукати") { action = .corrected(correctedTitle, correctedArtist, UUID()) }
            Button("Скасувати", role: .cancel) {}
        } message: { Text("Ці два поля отримають до 10 сайтів із текстами. Пошук триває до 5 секунд.") }
        .confirmationDialog("Пошук тексту", isPresented: $confirmingSearch, titleVisibility: .visible) {
            Button("Лише для цього треку") { action = .lookup(UUID()) }
            Button("Завжди шукати для моєї музики") {
                automaticPrivateLookup = true
                action = .lookup(UUID())
            }
            Button("Скасувати", role: .cancel) {}
        } message: {
            Text("До 10 сайтів із текстами отримають назву й виконавця, а LRCLIB і KuGou також тривалість. Автопошук працює лише на екрані тексту.")
        }
        .confirmationDialog("Видалити текст із Luno?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("Видалити копію тексту", role: .destructive) {
                do {
                    try FileManager.default.removeItem(at: model.store.importedLyricsURL(for: item.id))
                    hasImported = false
                    action = .load(UUID())
                    document = nil
                } catch { message = "Копію тексту не вдалося видалити." }
            }
            Button("Скасувати", role: .cancel) {}
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.plainText, UTType(filenameExtension: "lrc") ?? .data]) { result in
            guard model.current?.id == item.id else { return }
            switch result {
            case .success(let url): action = .read(url, UUID())
            case .failure: message = "Не вдалося відкрити файл."
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down").font(.headline).frame(width: 44, height: 44)
                    .background(.primary.opacity(0.10), in: Circle())
            }.accessibilityLabel("Закрити текст")
            Cover(item: item, radius: 9).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.headline).lineLimit(1)
                Text(item.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button(action: requestSearch) {
                    Label("Знайти текст", systemImage: "magnifyingglass")
                }.disabled(!model.online)
                Button {
                    let clean = LRCLib.cleaned(item)
                    correctedTitle = clean.title
                    correctedArtist = clean.artist
                    correcting = true
                } label: { Label("Уточнити пошук", systemImage: "pencil") }.disabled(!model.online)
                Button { picking = true } label: {
                    Label(hasImported ? "Замінити текст" : "Імпортувати LRC або TXT", systemImage: "doc.badge.plus")
                }
                if shift != 0 {
                    Button { align(nil) } label: { Label("Скинути зсув тексту", systemImage: "arrow.counterclockwise") }
                }
                if hasImported {
                    Button(role: .destructive) { confirmingRemoval = true } label: {
                        Label("Видалити мій текст", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis").font(.headline).frame(width: 44, height: 44)
                    .background(.primary.opacity(0.10), in: Circle())
            }.accessibilityLabel("Джерела тексту").disabled(busy)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 18).padding(.top, 22).padding(.bottom, 12)
    }

    private var emptyState: some View {
        GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 15) {
                    Image(systemName: "quote.bubble.fill").font(.system(size: 44)).opacity(0.84)
                    Text("Текст пісні").font(.title2.bold())
                    Text(model.online
                         ? "Перевір, чи є текст для цього запису, або додай власний файл."
                         : "Ти офлайн. Додай файл LRC із часовими мітками або звичайний TXT.")
                        .font(.body).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if model.online {
                        LyricsLinks(item:item)
                        Button(action: requestSearch) {
                            Label("Знайти текст", systemImage: "magnifyingglass")
                                .font(.headline).padding(.horizontal, 18).frame(height: 48)
                                .foregroundStyle(.black).background(.white, in: Capsule())
                        }.buttonStyle(.plain)
                    }
                    Button {
                    let clean = LRCLib.cleaned(item)
                    correctedTitle = clean.title
                    correctedArtist = clean.artist
                    correcting = true
                } label: { Label("Уточнити пошук", systemImage: "pencil") }.disabled(!model.online)
                Button { picking = true } label: {
                        Label("Імпортувати LRC або TXT", systemImage: "doc.badge.plus")
                            .font(.subheadline.bold()).frame(minHeight: 44)
                    }.buttonStyle(.plain)
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
        }
    }

    private var transport: some View {
        let duration = max(1, engine.duration)
        let seconds = min(duration, max(0, scrub ?? engine.time))
        return VStack(spacing: 3) {
            SeekBar(time:engine.time,duration:engine.duration,preview:$scrub) { model.command(.seek($0)) }
            .tint(.primary).disabled(engine.duration <= 0).accessibilityLabel("Позиція відтворення")
            HStack {
                Text(seconds.clock)
                Spacer()
                Text("−" + max(0, engine.duration - seconds).clock)
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            HStack(spacing: 36) {
                Button { model.command(.previous) } label: {
                    Image(systemName: "backward.fill").font(.title2).frame(width: 48, height: 48)
                }.accessibilityLabel("Попередній трек")
                Button { model.command(.toggle) } label: {
                    Image(systemName: engine.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 24, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 62, height: 62).background(.white, in: Circle())
                }.accessibilityLabel(engine.playing ? "Пауза" : "Відтворити")
                Button { model.command(.next) } label: {
                    Image(systemName: "forward.fill").font(.title2).frame(width: 48, height: 48)
                }.accessibilityLabel("Наступний трек")
            }.buttonStyle(.plain)
        }
        .padding(.horizontal, 27).padding(.top, 8).padding(.bottom, 14)
    }

    private func perform(_ request: Action) async {
        busy = true
        searching = false
        message = nil
        defer { if !Task.isCancelled { busy = false; searching = false } }
        do {
            let result: LyricSheet?
            switch request {
            case .load:
                searching = model.online && (automatic || item.remoteID != nil)
                do {
                    result = try await LyricsRace.lookup(item,store:model.store,online:model.online,
                                                        publicSearch:automatic,cached:readings[item.id])
                } catch where !automatic && (item.remoteID == nil || !model.online) {
                    result = nil
                }
            case let .corrected(title, artist, _):
                guard model.online else { return }
                searching = true
                var fixed = Track(title: title, artist: artist)
                fixed.streamID = item.streamID
                fixed.duration = item.duration
                result = try await LRCLib.lookup(fixed)
            case .lookup:
                guard model.online else { return }
                searching = true
                result = try await LRCLib.lookup(item)
            case .read(let url, _): result = try await model.store.importLyrics(from: url, for: item.id)
            }
            guard !Task.isCancelled, item.id == model.current?.id else { return }
            document = result
            revision = UUID()
            if result?.source == .imported { hasImported = true }
            if let result, ![.imported, .embedded, .device].contains(result.source) {
                if readings.count >= 8, let first = readings.keys.first { readings[first] = nil }
                readings[item.id] = result
            }
        } catch {
            guard !Task.isCancelled else { return }
            if let issue = error as? LyricsIssue { message = issue.localizedDescription }
            else if searching { message = LyricsIssue.unavailable.localizedDescription }
            else { message = "Не вдалося прочитати або зберегти текст." }
        }
    }
}

/// A manual correction for one recording, kept on this iPhone.
enum LyricShift {
    private static let key = "luno.lyricShift"
    static func load(_ id: String) -> Double {
        (UserDefaults.standard.dictionary(forKey: key)?[id] as? Double) ?? 0
    }
    static func save(_ value: Double?, for id: String) {
        var all = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        all[id] = value
        UserDefaults.standard.set(all, forKey: key)
    }
}

struct LyricsAttribution: View {
    let sheet:LyricSheet
    var body: some View {
        VStack(spacing:3) {
            if let credit = sheet.credit {
                HStack(spacing:5) {
                    Link("Lyrics from Unison",destination:credit.song)
                    Text("·")
                    Link(credit.author,destination:credit.profile).lineLimit(1)
                }
            }
            let check = sheet.corroboratedBy.map { "  =  " + $0.rawValue } ?? ""
            Text(sheet.source.rawValue + check + (sheet.timed ? "  ·  Синхронізовано" : "  ·  Без часових міток"))
                .foregroundStyle(.secondary)
        }.font(.caption.weight(.medium))
    }
}

struct LyricLines: View {
    let document: LyricSheet
    let time: Double
    var shift = 0.0
    var externalSeek: ((Double) -> Void)? = nil
    var align: ((Double) -> Void)? = nil
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var browsing = false
    private var clock: Double { time - shift }
    private var current: Int? { document.active(at: clock) }
    private var motion: Animation? { reduceMotion ? nil : .spring(duration: 0.52, bounce: 0.16) }

    var body: some View {
        GeometryReader { size in
            ScrollViewReader { reader in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(document.lines.indices, id: \.self) { index in
                            row(index, reader: reader).id(index)
                        }
                    }
                    .padding(.horizontal, 26)
                    .padding(.top, document.timed ? size.size.height * 0.28 : 30)
                    .padding(.bottom, document.timed ? size.size.height * 0.64 : 48)
                }
                .mask {
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0), .init(color: .black, location: 0.07),
                        .init(color: .black, location: 0.90), .init(color: .clear, location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting && document.timed { browsing = true }
                }
                .onChange(of: current, initial: true) { previous, next in
                    guard document.timed, !browsing, !voiceOver else { return }
                    withAnimation(previous == next ? nil : motion) {
                        reader.scrollTo(next ?? 0, anchor: UnitPoint(x: 0.5, y: 0.32))
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if browsing && document.timed {
                        Button {
                            browsing = false
                            withAnimation(motion) { reader.scrollTo(current ?? 0, anchor: UnitPoint(x: 0.5, y: 0.32)) }
                        } label: {
                            Label("Поточний рядок", systemImage: "waveform")
                                .font(.subheadline.bold()).padding(.horizontal, 16).frame(height: 44)
                                .background(.regularMaterial, in: Capsule())
                        }
                        .buttonStyle(.plain).padding(.trailing, 16).padding(.bottom, 8)
                    }
                }
            }
        }
    }

    private func highlighted(_ line: LyricSheet.Line, useTimings: Bool) -> Text {
        if line.text.isEmpty { return Text("•  •  •") }
        guard useTimings else { return Text(line.text) }
        var result = AttributedString()
        for word in line.words {
            var part = AttributedString(word.text)
            part.foregroundColor = Color.primary.opacity(clock >= word.time ? 1 : 0.53)
            result += part
        }
        return Text(result)
    }

    @ViewBuilder private func row(_ index: Int, reader: ScrollViewProxy) -> some View {
        let line = document.lines[index]
        if let position = line.time {
            let active = index == current
            let focused = !browsing && !voiceOver && contrast != .increased
            let distance = abs(index - (current ?? 0))
            let end = document.lines.indices.contains(index + 1) ? document.lines[index + 1].time : nil
            let fill = LyricSheet.progress(at:clock,from:position,to:end)
            Button {
                browsing = false
                let target = max(0, position + shift)
                if let externalSeek { externalSeek(target) } else { model.playLyricLine(at:target) }
                withAnimation(motion) { reader.scrollTo(index, anchor: UnitPoint(x: 0.5, y: 0.32)) }
            } label: {
                let useTimings = active && !line.words.isEmpty && focused && !reduceMotion
                let words = highlighted(line,useTimings:useTimings)
                    .font(.system(.title, design: .rounded, weight: .heavy)).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                words
                    .opacity(active ? (focused && !reduceMotion && !useTimings ? 0.75 : 1) : (focused ? (distance <= 1 ? 0.58 : 0.38) : 0.82))
                    .overlay(alignment:.leading) {
                        if active && focused && !reduceMotion && !useTimings {
                            words.mask {
                                GeometryReader { geo in
                                    Rectangle().frame(width:geo.size.width * CGFloat(fill))
                                        .animation(.linear(duration:0.21),value:fill)
                                }
                            }.accessibilityHidden(true)
                        }
                    }
                    .scaleEffect(active || !focused || reduceMotion ? 1 : 0.92, anchor: .leading)
                    .blur(radius: distance > 1 && focused && !reduceMotion ? min(2.4,CGFloat(distance-1)*0.85) : 0)
                    .animation(motion, value: current)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.vertical, 8).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
                if let align {
                    Button { browsing = false; align(position) } label: {
                        Label("Цей рядок звучить зараз", systemImage: "waveform")
                    }
                }
            }
            .accessibilityLabel(line.text.isEmpty ? "Інструментальна пауза" : line.text)
            .accessibilityHint("Перейти до \(position.clock)")
            .accessibilityAddTraits(active ? .isSelected : [])
        } else {
            Text(line.text).font(.system(.title2, design: .rounded, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true).padding(.vertical, 9)
        }
    }
}

extension LyricSheet {
    static func progress(at time:Double,from start:Double,to end:Double?) -> Double {
        guard let end, end > start, time.isFinite else { return 1 }
        return min(1,max(0,(time-start)/(end-start)))
    }
}
