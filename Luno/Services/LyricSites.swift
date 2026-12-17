import Foundation

/// Public lyric pages and timed-lyric catalogues, asked one page per opened song.
/// Sites that refuse automated readers are left out. Nothing is stored on disk.
enum LyricSites {
    struct Site: Sendable {
        let source: LyricSheet.Source
        let host: String
        let separator: String
        let prefix: String
        let middle: String
        let suffix: String
        let pattern: String
        /// Knows Cyrillic songs, under addresses in Latin letters.
        var cyrillic = false

        func url(artist: String, title: String) -> URL? {
            guard cyrillic || !LyricMatch.cyrillic(artist + title),
                  let a = LyricSites.slug(artist, separator), let t = LyricSites.slug(title, separator) else { return nil }
            return URL(string: "https://" + host + "/" + prefix + a + "/" + middle + t + suffix)
        }
    }

    static let pages = [
        Site(source: .azlyrics, host: "www.azlyrics.com", separator: "", prefix: "lyrics/", middle: "", suffix: ".html",
             pattern: #"(?is)<!-- Usage of azlyrics.*?-->(.*?)</div>"#),
        Site(source: .songlyrics, host: "www.songlyrics.com", separator: "-", prefix: "", middle: "", suffix: "-lyrics/",
             pattern: #"(?is)<p class="lyrics-verse">(.*?)</p>"#, cyrillic: true),
        Site(source: .vagalume, host: "www.vagalume.com.br", separator: "-", prefix: "", middle: "", suffix: ".html",
             pattern: #"(?is)<div id="?lyrics"?(?:\s[^>]*)?>(.*?)</div>"#, cyrillic: true),
        Site(source: .ondemand, host: "www.lyricsondemand.com", separator: "_", prefix: "", middle: "", suffix: "",
             pattern: #"(?is)data-annotation-key="main_\d+"[^>]*>(.*?)</div>"#),
        Site(source: .paroles, host: "www.paroles.net", separator: "-", prefix: "", middle: "paroles-", suffix: "",
             pattern: #"(?is)>Paroles de la chanson [^<]*</h2>(.*?)(?=<h2|<footer|<section)"#)
    ]
    /// Lists every song of an artist on one small page. Asked for Cyrillic names, which most other sites do not know.
    static let textYou = Site(source: .textyou, host: "text-you.net", separator: "+", prefix: "songs/", middle: "", suffix: ".html",
                              pattern: #"(?is)<pre id="song-text"[^>]*>(.*?)</pre>"#, cyrillic: true)
    /// LRCLIB, Lyrics.ovh and Unison are asked by LyricsRace together with these.
    static var total: Int { pages.count + 5 }

    static func jobs(_ item: Track, variant: Bool, session: URLSession) -> [LyricsRace.Job] {
        var jobs: [LyricsRace.Job] = []
        for site in pages where site.url(artist: lead(item.artist), title: item.title) != nil {
            jobs.append { try await page(site, item: item, session: session) }
        }
        if LyricMatch.cyrillic(item.title + item.artist) { jobs.append { try await listed(item, session: session) } }
        jobs.append { try await netease(item, variant: variant, session: session) }
        jobs.append { try await kugou(item, variant: variant, session: session) }
        return jobs
    }

    // MARK: Names

    static func lead(_ artist: String) -> String { Recording.lead(artist).trimmingCharacters(in: .whitespaces) }

    /// Page addresses use Latin letters only. Returning nil skips the site.
    static func slug(_ text: String, _ separator: String) -> String? {
        let name = LyricMatch.cyrillic(text) ? LyricMatch.latin(text) : text
        let plain = name.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX")).lowercased()
            .replacingOccurrences(of: "[’'.]", with: "", options: .regularExpression)
        guard !plain.contains(where: { $0.isLetter && !$0.isASCII }) else { return nil }
        let parts = plain.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) })
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: separator)
    }

    /// "Song - Super Slowed" has the words of "Song", never its timing.
    static func original(_ title: String) -> String? {
        let pattern = #"(?i)\s*(?:\s[-–]\s|[(\[])(?:(?!\s[-–]\s)[^()\[\]])*\b(?:slowed|sped[\s-]?up|speed[\s-]?up|nightcore|reverb)\b(?:(?!\s[-–]\s)[^()\[\]])*[)\]]?\s*$"#
        let base = title.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return base.isEmpty || base == title ? nil : base
    }

    static func same(title: String, artist: String, as item: Track) -> Bool {
        LyricMatch.title(LRCLib.cleaned(Track(title: title, artist: artist)).title, item.title) && LyricMatch.artist(artist, item.artist)
    }

    // MARK: Pages

    private static func page(_ site: Site, item: Track, session: URLSession) async throws -> LyricSheet {
        guard let url = site.url(artist: lead(item.artist), title: item.title) else { throw LyricsIssue.notFound }
        return try read(try await text(url, site: site, session: session), site: site, item: item)
    }

    private static func text(_ url: URL, site: Site, session: URLSession) async throws -> String {
        let data = try await LRCLib.fetch(request(url), session: session, host: site.host, limit: 2_000_000)
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw LyricsIssue.unavailable
        }
        return html
    }

    /// The artist's page names all songs, the second page has the words.
    private static func listed(_ item: Track, session: URLSession) async throws -> LyricSheet {
        for name in LyricMatch.spellings(lead(item.artist)) {
            do {
                // Sixty songs on a page, the best known first. A missing page ends the list.
                for number in 1...4 {
                    guard let page = artistPage(name, number) else { break }
                    let list = try await text(page, site: textYou, session: session)
                    try Task.checkCancellation()
                    guard let path = songPath(list, title: item.title), let url = URL(string: "https://" + textYou.host + path) else { continue }
                    var named = item
                    named.artist = name
                    return try read(try await text(url, site: textYou, session: session), site: textYou, item: named)
                }
            } catch LyricsIssue.notFound { try Task.checkCancellation() }
        }
        throw LyricsIssue.notFound
    }

    static func artistPage(_ name: String, _ number: Int = 1) -> URL? {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
        let words = Recording.words(name).split(separator: " ").compactMap { String($0).addingPercentEncoding(withAllowedCharacters: plain) }
        return words.isEmpty ? nil : URL(string: "https://" + textYou.host + "/" + textYou.prefix + words.joined(separator: "+") +
                   (number > 1 ? "-\(number)" : "") + textYou.suffix)
    }

    static func songPath(_ html: String, title: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"(?is)<a\b[^>]*href="(/[a-z_]+/[0-9]+-[a-z0-9_-]+\.html)"[^>]*>(.*?)</a>"#) else { return nil }
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let path = Range(match.range(at: 1), in: html), let name = Range(match.range(at: 2), in: html) else { continue }
            if LyricMatch.title(plain(String(html[name])), title) { return String(html[path]) }
        }
        return nil
    }

    static func read(_ html: String, site: Site, item: Track) throws -> LyricSheet {
        // A moved page or a site's guess must still name the requested song and artist.
        let heading = " " + LyricMatch.latin(plain(groups(#"(?is)<title[^>]*>(.*?)</title>"#, in: html).first ?? "")) + " "
        let title = LyricMatch.latin(LyricMatch.core(item.title)), artist = LyricMatch.latin(lead(item.artist))
        guard !title.isEmpty, !artist.isEmpty, heading.contains(" " + title + " "),
              heading.contains(" " + artist + " ") else { throw LyricsIssue.notFound }
        let body = plain(groups(site.pattern, in: html).joined(separator: "<br>"))
        let lines = body.split(separator: "\n")
        guard lines.count >= 4, body.count >= 80, !lines.contains(where: { $0.count > 400 }) else { throw LyricsIssue.notFound }
        return try LyricSheet(body, source: site.source).untimed()
    }

    static func groups(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    static func plain(_ html: String) -> String {
        let steps = [(#"(?is)<(script|style|button|svg|ins)\b.*?</\1>"#, ""), (#"[\r\n]+"#, " "),
                     (#"(?i)</?br\s*/?>|</p>|</div>"#, "\n"), (#"<[^>]+>"#, "")]
        var text = html
        for (pattern, value) in steps {
            text = text.replacingOccurrences(of: pattern, with: value, options: .regularExpression)
        }
        for (name, value) in [("&nbsp;", " "), ("&quot;", "\""), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">")] {
            text = text.replacingOccurrences(of: name, with: value)
        }
        for code in Set(groups(#"&#(x?[0-9a-fA-F]{1,6});"#, in: text)) {
            let hex = code.lowercased().hasPrefix("x")
            guard let number = UInt32(hex ? String(code.dropFirst()) : code, radix: hex ? 16 : 10),
                  let scalar = UnicodeScalar(number) else { continue }
            text = text.replacingOccurrences(of: "&#" + code + ";", with: String(Character(scalar)))
        }
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Paroles.net dispose") }.joined(separator: "\n")
    }

    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.setValue("Luno/2 (personal iOS music player)", forHTTPHeaderField: "User-Agent")
        return request
    }

    // MARK: Timed catalogues

    private static func address(_ host: String, _ path: String, _ fields: [(String, String)]) throws -> URL {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = host
        parts.path = path
        parts.queryItems = fields.map { URLQueryItem(name: $0.0, value: $0.1) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw LyricsIssue.unavailable }
        return url
    }

    private static func object(_ url: URL, session: URLSession) async throws -> [String: Any] {
        let data = try await LRCLib.fetch(request(url), session: session, host: url.host ?? "", limit: 1_000_000)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LyricsIssue.unavailable }
        return json
    }

    struct Match { let id: String; let key: String; let seconds: Double }

    static func neteaseMatch(_ json: [String: Any], item: Track) -> Match? {
        let songs = (json["result"] as? [String: Any])?["songs"] as? [[String: Any]] ?? []
        return closest(songs.compactMap { song in
            let names = (song["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            guard let id = song["id"], let name = song["name"] as? String,
                  same(title: name, artist: names.joined(separator: ", "), as: item) else { return nil }
            return Match(id: "\(id)", key: "", seconds: ((song["duration"] as? NSNumber)?.doubleValue ?? 0) / 1000)
        }, item: item)
    }

    static func kugouMatch(_ json: [String: Any], item: Track) -> Match? {
        let songs = json["candidates"] as? [[String: Any]] ?? []
        return closest(songs.compactMap { song in
            guard let id = song["id"], let key = song["accesskey"] as? String, let name = song["song"] as? String,
                  let singer = song["singer"] as? String,
                  same(title: name, artist: singer.replacingOccurrences(of: "、", with: ", "), as: item) else { return nil }
            return Match(id: "\(id)", key: key, seconds: ((song["duration"] as? NSNumber)?.doubleValue ?? 0) / 1000)
        }, item: item)
    }

    private static func closest(_ matches: [Match], item: Track) -> Match? {
        guard item.duration > 0 else { return matches.first }
        return matches.min { abs($0.seconds - item.duration) < abs($1.seconds - item.duration) }
    }

    private static func netease(_ item: Track, variant: Bool, session: URLSession) async throws -> LyricSheet {
        let host = "music.163.com"
        let found = try await object(address(host, "/api/search/get", [("s", lead(item.artist) + " " + item.title), ("type", "1"), ("limit", "8")]), session: session)
        guard let match = neteaseMatch(found, item: item) else { throw LyricsIssue.notFound }
        try Task.checkCancellation()
        let reply = try await object(address(host, "/api/song/lyric", [("id", match.id), ("lv", "1")]), session: session)
        guard let raw = (reply["lrc"] as? [String: Any])?["lyric"] as? String else { throw LyricsIssue.notFound }
        return try aligned(body(raw, title: item.title), source: .netease, seconds: match.seconds, item: item, variant: variant)
    }

    private static func kugou(_ item: Track, variant: Bool, session: URLSession) async throws -> LyricSheet {
        let host = "lyrics.kugou.com"
        let length = item.duration > 0 && !variant ? String(Int(item.duration * 1000)) : ""
        let found = try await object(address(host, "/search", [("ver", "1"), ("man", "yes"), ("client", "pc"),
            ("keyword", lead(item.artist) + " - " + item.title), ("duration", length), ("hash", "")]), session: session)
        guard let match = kugouMatch(found, item: item) else { throw LyricsIssue.notFound }
        try Task.checkCancellation()
        let reply = try await object(address(host, "/download", [("ver", "1"), ("client", "pc"), ("id", match.id),
            ("accesskey", match.key), ("fmt", "lrc"), ("charset", "utf8")]), session: session)
        guard let content = reply["content"] as? String, let data = Data(base64Encoded: content),
              let raw = String(data: data, encoding: .utf8) else { throw LyricsIssue.notFound }
        return try aligned(body(raw, title: item.title), source: .kugou, seconds: match.seconds, item: item, variant: variant)
    }

    /// Drop the opening credits ("Title - Artist", "作词 : …"), which are not sung.
    static func body(_ raw: String, title: String) throws -> String {
        guard !raw.contains("纯音乐") else { throw LyricsIssue.notFound }
        let credit = #"(?i)^(?:作词|作曲|编曲|制作|混音|母带|(?:lyrics|composed|produced|written|arranged|mixed|mastered) by)"#
        let name = Recording.words(title)
        var opening = true
        var kept = [Substring]()
        for line in raw.split(whereSeparator: \.isNewline) {
            let words = line.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if opening, !words.isEmpty {
                if words.contains("：") || words.range(of: credit, options: .regularExpression) != nil ||
                    (words.contains(" - ") && Recording.words(words).contains(name)) { continue }
                opening = false
            }
            kept.append(line)
        }
        return kept.joined(separator: "\n")
    }

    static func aligned(_ raw: String, source: LyricSheet.Source, seconds: Double, item: Track, variant: Bool = false) throws -> LyricSheet {
        let sheet = try LyricSheet(raw, source: source)
        guard sheet.lines.filter({ !$0.text.isEmpty }).count >= 4 else { throw LyricsIssue.notFound }
        return try LyricMatch.fit(sheet, from: seconds, to: item.duration, variant: variant)
    }
}
