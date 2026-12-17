import Foundation
import CryptoKit

/// Free FLAC recordings that the artists allowed to share: independent labels (netlabels)
/// and concerts (etree) of the Internet Archive. No account, key or subscription.
/// Tracks use Luno's own player, so the queue, lock screen, background and offline copies work.
enum OpenLossless {
    struct Release: Identifiable, Hashable, Sendable {
        let id: String
        let title: String
        let artist: String
        var concert = false
        /// Without a picture the archive would answer with a drawing of the sound wave.
        var pictured = true
        var cover: URL? { pictured ? URL(string:"https://archive.org/services/img/" + id) : nil }
        var page: URL { URL(string:"https://archive.org/details/" + id)! }
    }

    enum Issue: LocalizedError {
        case offline
        var errorDescription: String? { "Internet Archive зараз не відповідає. Спробуй ще раз." }
    }

    static let source = "Internet Archive"

    static func valid(_ id: String) -> Bool {
        (1...160).contains(id.utf8.count) && id.range(of:#"^[A-Za-z0-9][A-Za-z0-9._-]*$"#,options:.regularExpression) != nil
    }

    /// Every word has to occur in the title, artist or genre. An empty text means the most popular releases.
    static func address(_ text: String,limit: Int = 24) -> URL? {
        let words = Recording.words(String(text.prefix(120))).split(separator:" ").prefix(8)
        let terms = words.map { "(title:\"\($0)\" OR creator:\"\($0)\" OR subject:\"\($0)\")" }
        let scope = words.isEmpty ? "collection:netlabels" : "collection:(netlabels OR etree)"
        let query = (terms + [scope,"format:Flac","-collection:stream_only"]).joined(separator:" AND ")
        let fields = ["identifier","title","creator","collection","format"].map { "fl%5B%5D=" + $0 }.joined(separator:"&")
        return URL(string:"https://archive.org/advancedsearch.php?q=\(DiscoveryLinks.encoded(query))&\(fields)" +
                   "&sort%5B%5D=downloads+desc&rows=\(limit)&output=json")
    }

    private static func load(_ url: URL) async throws -> Data {
        var request = URLRequest(url:url,timeoutInterval:15)
        request.setValue("Luno (personal music player)",forHTTPHeaderField:"User-Agent")
        let (data,reply) = try await URLSession.shared.data(for:request)
        guard (reply as? HTTPURLResponse)?.statusCode == 200, data.count < 12_000_000 else { throw Issue.offline }
        return data
    }

    /// The archive returns one value as text and several as a list.
    private static func text(_ value: Any?) -> String {
        if let list = value as? [Any] { return list.compactMap { $0 as? String }.joined(separator:", ") }
        return (value as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
    }

    static func search(_ text: String,limit: Int = 24) async throws -> [Release] {
        guard let url = address(text,limit:limit) else { return [] }
        return try releases(try await load(url))
    }

    static func releases(_ data: Data) throws -> [Release] {
        guard let root = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let rows = (root["response"] as? [String:Any])?["docs"] as? [[String:Any]] else { throw Issue.offline }
        var seen = Set<String>()
        let found: [Release] = rows.compactMap { row in
            let id = text(row["identifier"]), artist = text(row["creator"])
            var title = text(row["title"])
            guard valid(id), !title.isEmpty, seen.insert(id).inserted else { return nil }
            // "Artist - Album" and "Artist Live at Place" already show the artist on their own line.
            for prefix in [artist + " - ",artist + " – ",artist + " "] where !artist.isEmpty && title.hasPrefix(prefix) && title.count > prefix.count + 2 {
                title = String(title.dropFirst(prefix.count))
                break
            }
            let groups = row["collection"] as? [String] ?? [text(row["collection"])]
            return Release(id:id,title:title,artist:artist.isEmpty ? "Різні виконавці" : artist,concert:groups.contains("etree"),
                           pictured:(row["format"] as? [String] ?? [text(row["format"])]).contains("JPEG"))
        }
        // Releases with a real sleeve come first, each group keeps the order of popularity.
        return found.filter(\.pictured) + found.filter { !$0.pictured }
    }

    static func tracks(_ release: Release) async throws -> [Track] {
        guard valid(release.id), let url = URL(string:"https://archive.org/metadata/" + release.id) else { throw Issue.offline }
        return try tracks(try await load(url),of:release)
    }

    static func seconds(_ text: String) -> Double {
        let parts = text.split(separator:":").map { Double($0) ?? .nan }
        let total = parts.reduce(0) { $0 * 60 + $1 }
        return total.isFinite && total > 0 ? total : 0
    }

    private static func readable(_ name: String) -> String {
        let base = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
        return base.replacingOccurrences(of:"_",with:" ").split(separator:" ").joined(separator:" ")
    }

    /// The full-size front cover, sharper than the archive’s small preview.
    private static func front(_ files: [[String:Any]],_ id: String) -> URL? {
        let pictures = files.filter { file in
            text(file["format"]) == "JPEG" && text(file["private"]) != "true" &&
                (10_000...4_000_000).contains(Int(text(file["size"])) ?? 0)
        }.map { text($0["name"]) }
        func rank(_ name: String) -> Int {
            let low = name.lowercased()
            if ["front","cover","folder"].contains(where:{ low.contains($0) }) && !low.contains("back") { return 0 }
            return ["back","inlay","tray","label","cd"].contains(where:{ low.contains($0) }) ? 2 : 1
        }
        guard let name = pictures.enumerated().min(by:{ (rank($0.element),$0.offset) < (rank($1.element),$1.offset) })?.element else { return nil }
        let path = name.split(separator:"/").map { DiscoveryLinks.encoded(String($0)) }.joined(separator:"/")
        return URL(string:"https://archive.org/download/\(id)/\(path)")
    }

    static func tracks(_ data: Data,of release: Release) throws -> [Track] {
        guard let root = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let files = root["files"] as? [[String:Any]] else { throw Issue.offline }
        func stem(_ name: String) -> String { (name as NSString).deletingPathExtension }
        // Titles are often kept only with the MP3 or WAV version of the same file.
        var details = [String:[String:Any]]()
        for file in files {
            let name = text(file["name"])
            guard !name.isEmpty, !text(file["title"]).isEmpty else { continue }
            if details[stem(name)] == nil || text(file["format"]).lowercased().hasSuffix("flac") { details[stem(name)] = file }
        }
        let audio = files.filter { file in
            let name = text(file["name"]).lowercased()
            // A private file belongs to a recording that may only be streamed on the archive's site.
            return name.hasSuffix(".flac") && text(file["private"]) != "true" && (file["private"] as? Bool) != true
        }
        let light = Dictionary(files.filter { text($0["name"]).lowercased().hasSuffix(".mp3") && text($0["private"]) != "true" }
            .map { (stem(text($0["name"])),text($0["name"])) },uniquingKeysWith:{ first,_ in first })
        func address(_ name: String) -> URL? {
            URL(string:"https://archive.org/download/\(release.id)/" + name.split(separator:"/").map { DiscoveryLinks.encoded(String($0)) }.joined(separator:"/"))
        }
        let picture = front(files,release.id) ?? release.cover
        var seen = Set<String>()
        return audio.sorted { text($0["name"]).localizedStandardCompare(text($1["name"])) == .orderedAscending }.compactMap { file in
            let name = text(file["name"])
            guard !name.isEmpty, seen.insert(stem(name)).inserted,
                  let url = address(name), DirectAudio.accepts(url) else { return nil }
            let more = details[stem(name)] ?? [:]
            func field(_ key: String) -> String { let own = text(file[key]); return own.isEmpty ? text(more[key]) : own }
            let hash = SHA256.hash(data:Data(url.absoluteString.utf8)).prefix(16).map { String(format:"%02x",$0) }.joined()
            let title = field("title"), artist = field("artist")
            var item = Track(id:"archive-" + hash,title:title.isEmpty ? readable(name) : title,
                             artist:artist.isEmpty ? release.artist : artist)
            item.album = release.title
            item.trackNumber = Int(field("track").prefix { $0.isNumber })
            item.duration = seconds(text(file["length"]))
            item.audio = AudioInfo(codec:"FLAC")
            item.ext = "flac"
            item.directURL = url
            item.lightURL = light[stem(name)].flatMap(address)
            item.canDownload = true
            item.streamSource = source
            item.artworkURL = picture
            item.webURL = release.page
            return item
        }
    }

    static func owns(_ item: Track) -> Bool {
        item.id.hasPrefix("archive-") && item.artworkURL?.host == "archive.org" && item.artworkURL?.scheme == "https"
    }

    /// The sleeve for the lock screen.
    static func artwork(for item: Track) async throws -> Data {
        guard owns(item), let url = item.artworkURL else { throw Issue.offline }
        let data = try await load(url)
        guard data.count < 6_000_000 else { throw Issue.offline }
        return data
    }
}
