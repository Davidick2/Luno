import Foundation

/// Personal, non-commercial integration. Keep both attribution links with the document.
enum Unison {
    struct Attribution: Sendable {
        let song: URL
        let author: String
        let profile: URL
    }

    private struct Reply: Decodable {
        struct Item: Decodable {
            struct Person: Decodable { let keyId:String; let displayName:String }
            let song, artist, lyrics, format, videoId:String
            let submitter:Person
            let hidden:Bool?
        }
        let data:Item
    }

    static func request(for item:Track) throws -> URLRequest {
        var c = URLComponents(string:"https://unison.betterlyrics.org/lyrics")
        c?.queryItems = [URLQueryItem(name:"song",value:item.title),URLQueryItem(name:"artist",value:item.artist)]
        let query = c?.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        c?.percentEncodedQuery = query
        guard let url = c?.url else { throw LyricsIssue.invalid }
        var req = URLRequest(url:url,timeoutInterval:4)
        req.setValue("Luno/2.9 (personal iOS music player)",forHTTPHeaderField:"User-Agent")
        req.setValue("application/json",forHTTPHeaderField:"Accept")
        return req
    }

    static func decode(_ data:Data, for item:Track) throws -> LyricSheet {
        guard data.count <= 750_000 else { throw LyricsIssue.invalid }
        let row = try JSONDecoder().decode(Reply.self,from:data).data
        guard row.hidden != true, row.lyrics.utf8.count <= LyricSheet.maxBytes,
              LyricMatch.title(row.song,item.title), LyricMatch.artist(row.artist,item.artist),
              row.videoId.range(of:"^[A-Za-z0-9_-]{11}$",options:.regularExpression) != nil,
              row.submitter.keyId.range(of:"^[A-Za-z0-9_-]{1,128}$",options:.regularExpression) != nil,
              !row.submitter.displayName.isEmpty,
              let song = URL(string:"https://unison.betterlyrics.org/song/" + row.videoId),
              let author = URL(string:"https://unison.betterlyrics.org/curator/" + row.submitter.keyId)
        else { throw LyricsIssue.notFound }
        var sheet:LyricSheet
        switch row.format.lowercased() {
        case "ttml": sheet = try TimedText.parse(row.lyrics,expected:item.duration)
        case "lrc","elrc","plain","txt": sheet = try LyricSheet(row.lyrics,source:.unison)
        default: throw LyricsIssue.notFound
        }
        sheet.credit = Attribution(song:song,author:String(row.submitter.displayName.prefix(80)),profile:author)
        return sheet
    }
}

/// Convert the timed subset of TTML into Luno's existing, bounded Enhanced LRC timeline.
final class TimedText: NSObject, XMLParserDelegate {
    private var start:Int?
    private var paragraph = ""
    private var rows = [String]()
    private var duration:Int?
    private var depth = 0
    private var body = false
    private var blockedDepth:Int?
    private var buffered = 0
    private var useTiming = true

    static func parse(_ raw:String,expected:Double) throws -> LyricSheet {
        guard raw.utf8.count <= LyricSheet.maxBytes,
              !raw.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !raw.localizedCaseInsensitiveContains("<!ENTITY") else { throw LyricsIssue.invalid }
        let reader = TimedText()
        let parser = XMLParser(data:Data(raw.utf8))
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = true
        parser.delegate = reader
        guard parser.parse(), !reader.rows.isEmpty else { throw LyricsIssue.invalid }
        let rows = reader.useTiming ? reader.rows : reader.rows.map {
            $0.replacingOccurrences(of:#"^\[[0-9:.]+\]|<[0-9:.]+>"#,with:"",options:.regularExpression)
        }
        let sheet = try LyricSheet(rows.joined(separator:"\n"),source:.unison)
        if !reader.useTiming { return try sheet.untimed() }
        if let ms = reader.duration, !Recording.compatible(expected,Double(ms)/1000) {
            return try sheet.untimed()
        }
        return sheet
    }

    static func milliseconds(_ value:String?) -> Int? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in:.whitespacesAndNewlines)
        let millis = text.hasSuffix("ms")
        let parts = text.dropLast(millis ? 2 : (text.hasSuffix("s") ? 1 : 0)).split(separator:":",omittingEmptySubsequences:false)
        guard (1...3).contains(parts.count) else { return nil }
        var sum = 0.0
        for part in parts {
            guard let n = Double(part), n.isFinite, n >= 0 else { return nil }
            sum = sum * 60 + n
        }
        let result = millis ? sum : sum * 1000
        guard result < 60_000_000 else { return nil }
        return Int(result.rounded())
    }

    private func stamp(_ ms:Int) -> String {
        String(format:"%02d:%02d.%03d",ms/60000,(ms/1000)%60,ms%1000)
    }

    func parser(_ parser:XMLParser,didStartElement elementName:String,namespaceURI:String?,
                qualifiedName qName:String?,attributes attrs:[String:String] = [:]) {
        depth += 1
        guard depth < 40, rows.count < 3000, !Task.isCancelled else { parser.abortParsing(); return }
        guard blockedDepth == nil else { return }
        if attrs["ttm:role"] == "x-bg" || attrs["role"] == "x-bg" {
            blockedDepth = depth
            return
        }
        if elementName == "body" { body = true; duration = Self.milliseconds(attrs["dur"]) }
        guard body else { return }
        if elementName == "p" {
            paragraph = ""
            start = Self.milliseconds(attrs["begin"])
            if start == nil { useTiming = false }
        } else if elementName == "span", let ms = Self.milliseconds(attrs["begin"]), let start, ms >= start {
            paragraph += "<" + stamp(ms) + ">"
        } else if elementName == "br" { paragraph += " " }
    }

    func parser(_ parser:XMLParser,foundCharacters string:String) {
        guard body,blockedDepth == nil else { return }
        buffered += string.utf8.count
        guard buffered <= LyricSheet.maxBytes else { parser.abortParsing(); return }
        paragraph += string
    }

    func parser(_ parser:XMLParser,didEndElement name:String,namespaceURI:String?,qualifiedName qName:String?) {
        defer { depth -= 1 }
        if let blockedDepth {
            if depth == blockedDepth { self.blockedDepth = nil }
            return
        }
        if name == "body" { body = false }
        guard body,name == "p" else { return }
        var line = paragraph.trimmingCharacters(in:.whitespacesAndNewlines)
        if !line.isEmpty {
            line = line.replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
            if let start, useTiming { line = "[" + stamp(start) + "]" + line }
            else { line = line.replacingOccurrences(of:#"<[0-9:.]+>"#,with:"",options:.regularExpression) }
            rows.append(line)
        }
        start = nil
        paragraph = ""
    }
}
