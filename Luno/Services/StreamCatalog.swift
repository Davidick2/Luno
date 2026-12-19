import Foundation

/// Read-only Audius access. Likes and playlists belong to the local Luno library.
/// Only persistent public metadata enters Track. Streaming grants stay in memory.
enum StreamCatalog {
    enum Failure: LocalizedError {
        case unavailable, busy, malformed, connection

        var errorDescription: String? {
            switch self {
            case .unavailable: return "Цей трек більше не доступний для відкритого прослуховування."
            case .busy: return "Джерело музики тимчасово обмежило запити. Спробуйте трохи пізніше."
            case .malformed: return "Не вдалося прочитати відповідь джерела музики."
            case .connection: return "Не вдалося з’єднатися з джерелом музики. Перевірте мережу або виберіть інший трек."
            }
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()

    static func search(_ query: String) async throws -> [Track] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        let url = try pageURL(query: String(term.prefix(160)), genre: nil)
        return try decodePage(try await json(url))
    }

    static func find(_ song: SongReference, using fetch: (String) async throws -> [Track]) async throws -> [Track] {
        let first = try await fetch(song.artist + " " + song.title)
        let matches = Recording.candidates(first,for:song)
        guard matches.isEmpty else { return matches }
        try Task.checkCancellation()
        return Recording.candidates(try await fetch(song.title),for:song)
    }

    static func trending(genre: String? = nil) async throws -> [Track] {
        let url = try pageURL(query: nil, genre: genre)
        return try decodePage(try await json(url))
    }

    static func verifiedTrack(id: String, artist: String, title: String, seconds: Double) async throws -> Track {
        struct Details: Decodable { let data: Row }
        guard validID(id) else { throw Failure.malformed }
        let response = try await json(try endpoint(id))
        let row = try JSONDecoder().decode(Details.self,from:response).data
        guard row.id == id, let track = row.track, track.official == true,
              Recording.words(track.artist) == Recording.words(artist),
              Recording.words(track.title) == Recording.words(title),
              abs(track.duration - seconds) <= 3 else { throw Failure.unavailable }
        return track
    }

    static func pageURL(query: String?, genre: String?) throws -> URL {
        var fields = [URLQueryItem(name: "limit", value: "40")]
        if let query {
            fields.append(URLQueryItem(name: "query", value: query))
        } else {
            fields.append(URLQueryItem(name: "time", value: "week"))
            if let genre, !genre.isEmpty { fields.append(URLQueryItem(name: "genre", value: genre)) }
        }
        return try endpoint(query == nil ? "trending" : "search", fields: fields)
    }

    private static func endpoint(_ path: String, fields: [URLQueryItem] = []) throws -> URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.audius.co"
        components.path = "/v1/tracks/" + path
        components.queryItems = [URLQueryItem(name: "app_name", value: "Luno")] + fields
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw Failure.malformed }
        return url
    }

    private static func json(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Luno/2.21", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw Failure.connection }
        switch http.statusCode {
        case 200 where data.count <= 8_000_000: return data
        case 401, 403, 404, 410: throw Failure.unavailable
        case 429: throw Failure.busy
        default: throw Failure.connection
        }
    }

    static func decodePage(_ data: Data) throws -> [Track] {
        // A single malformed upload should not blank the entire page.
        struct Entry: Decodable {
            let row: Row?
            init(from decoder: Decoder) throws { row = try? Row(from: decoder) }
        }
        struct Page: Decodable { let data: [Entry] }
        guard let page = try? JSONDecoder().decode(Page.self, from: data) else { throw Failure.malformed }
        var seen = Set<String>()
        return page.data.compactMap { entry in
            guard let track = entry.row?.track, seen.insert(track.id).inserted else { return nil }
            return track
        }
    }

    /// Fetch current permissions and short-lived playback URLs even for a saved song.
    static func playbackURL(for track: Track) async throws -> URL {
        guard track.isPublicStream, let id = track.streamID, validID(id),
              track.id == "audius-" + id else { throw Failure.unavailable }
        let data = try await json(try endpoint(id))
        let candidates = try playbackCandidates(data, expectedID: id)
        // Some nodes redirect to regional storage which is occasionally unreachable.
        // Probe only two bytes and stagger mirror requests to avoid racing healthy nodes.
        let winner = await withTaskGroup(of: URL?.self, returning: URL?.self) { group in
            for (index, url) in candidates.enumerated() {
                group.addTask {
                    do {
                        if index > 0 { try await Task.sleep(for: .milliseconds(index * 450)) }
                        try Task.checkCancellation()
                        var request = URLRequest(url: url, timeoutInterval: 6)
                        request.setValue("bytes=0-1", forHTTPHeaderField: "Range")
                        let (bytes, response) = try await session.bytes(for: request)
                        guard let http = response as? HTTPURLResponse, http.statusCode == 206,
                              http.url?.scheme == "https",
                              http.value(forHTTPHeaderField: "Content-Range")?.lowercased().hasPrefix("bytes 0-1/") == true,
                              ["audio/mpeg", "audio/mp3"].contains(http.mimeType ?? "") else { return nil }
                        var count = 0
                        for try await _ in bytes {
                            count += 1
                            if count == 2 { return url }
                        }
                    } catch { /* Another advertised node may be reachable. */ }
                    return nil
                }
            }
            for await result in group {
                if let result { group.cancelAll(); return result }
            }
            return nil
        }
        try Task.checkCancellation()
        guard let winner else { throw Failure.connection }
        return winner
    }

    static func playbackCandidates(_ data: Data, expectedID: String) throws -> [URL] {
        struct Details: Decodable { let data: Row }
        guard let row = try? JSONDecoder().decode(Details.self, from: data).data,
              row.id == expectedID, row.track != nil else { throw Failure.unavailable }
        guard let address = row.stream?.url, let primary = URL(string: address),
              contentURL(primary), primary.path.hasPrefix("/tracks/cidstream/"),
              var parts = URLComponents(url: primary, resolvingAgainstBaseURL: false) else {
            return [try endpoint(expectedID + "/stream")]
        }
        var candidates = [primary]
        for mirror in (row.stream?.mirrors ?? []).prefix(3) {
            guard let origin = URL(string: mirror), contentURL(origin), let host = origin.host,
                  origin.path.isEmpty || origin.path == "/", origin.query == nil else { continue }
            parts.host = host
            if let url = parts.url, !candidates.contains(url) { candidates.append(url) }
        }
        return candidates
    }

    static func original(_ item: Track, store: MediaStore) async throws -> URL {
        struct Details: Decodable { let data: Row }
        guard let id = item.streamID, validID(id), item.id == "audius-" + id else { throw Failure.unavailable }
        let bytes = try await json(try endpoint(id))
        let row = try JSONDecoder().decode(Details.self,from:bytes).data
        guard row.id == id, row.track?.canDownload == true else { throw Failure.unavailable }
        return try await saveOriginal(try endpoint(id + "/download"),store:store)
    }

    static func saveOriginal(_ url: URL, store: MediaStore) async throws -> URL {
        guard url.scheme == "https", url.user == nil, url.password == nil, url.host != nil else {
            throw Failure.unavailable
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 300
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        let available = StorageReport.measure(store).spaceForFiles
        guard available > 0 else { throw MediaIssue.storage }
        let download = URLSession(configuration:config,delegate:SecureDownload(maxBytes:available),delegateQueue:nil)
        defer { download.invalidateAndCancel() }
        var request = URLRequest(url:url)
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        let (temp,reply) = try await download.download(for:request)
        defer { try? FileManager.default.removeItem(at:temp) }
        let length = try temp.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard length <= available else { throw MediaIssue.storage }
        guard let http = reply as? HTTPURLResponse, completeAudio(http, bytes: length) else {
            throw Failure.unavailable
        }
        try Task.checkCancellation()
        var ext = ((reply.suggestedFilename ?? "") as NSString).pathExtension.lowercased()
        if ext.isEmpty || ext == "bin" { ext = url.pathExtension.lowercased() }
        guard ["mp3","flac","m4a","wav","aif","aiff","aac","caf","mp4"].contains(ext) else { throw MediaIssue.unsupported }
        let file = try store.destination(ext:ext)
        try FileManager.default.moveItem(at:temp,to:file)
        return file
    }

    private final class SecureDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let maxBytes: Int64
        init(maxBytes: Int) { self.maxBytes = Int64(maxBytes) }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesWritten > maxBytes || totalBytesExpectedToWrite > maxBytes { downloadTask.cancel() }
        }

        func urlSession(_ session:URLSession, task:URLSessionTask, willPerformHTTPRedirection response:HTTPURLResponse,
                        newRequest request:URLRequest, completionHandler:@escaping @Sendable (URLRequest?) -> Void) {
            guard let url = request.url, url.scheme == "https", url.user == nil, url.password == nil else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    static func completeAudio(_ reply: HTTPURLResponse, bytes: Int) -> Bool {
        guard reply.statusCode == 200, reply.url?.scheme == "https", bytes > 0,
              reply.expectedContentLength < 0 || reply.expectedContentLength == Int64(bytes) else { return false }
        let type = reply.mimeType?.lowercased() ?? ""
        return !type.hasPrefix("text/") && !type.hasPrefix("image/") &&
            !type.contains("json") && !type.contains("xml") && !type.contains("mpegurl")
    }

    static func artwork(for track: Track) async throws -> Data {
        guard let url = track.artworkURL, contentURL(url) else { throw Failure.unavailable }
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.mimeType?.hasPrefix("image/") == true,
              (1...6_000_000).contains(data.count) else { throw Failure.malformed }
        return data
    }

    private static func validID(_ id: String) -> Bool {
        (1...32).contains(id.utf8.count) && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    // Restrict both image hosts and mirror destinations to public Audius node domains.
    static func contentURL(_ url: URL) -> Bool {
        guard url.scheme == "https", url.port == nil, url.user == nil, url.password == nil,
              url.fragment == nil, let host = url.host?.lowercased() else { return false }
        let domains = ["audius.co", "open-audio-validator.com", "staked.cloud", "figment.io",
                       "theblueprint.xyz", "mainnet.audiusindex.org", "monophonic.digital",
                       "audius-nodes.com", "audius.rickyrombo.com", "audius.zeogrid.com",
                       "validator.soundmaxx.xyz", "altego.net", "audiusindex.org", "rickyrombo.com", "zeogrid.com", "soundmaxx.xyz", "stuffisup.com"]
        return domains.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    private struct Row: Decodable {
        struct Artist: Decodable { let name: String; var is_verified: Bool? = nil }
        struct Access: Decodable { let stream: Bool; let download: Bool? }
        struct Stream: Decodable { let url: String?; let mirrors: [String]? }
        struct Album: Decodable { let playlist_name: String? }
        struct Restriction: Decodable { init(from decoder: Decoder) throws {} }
        struct Art: Decodable {
            let medium: String?
            let large: String?
            let small: String?
            enum CodingKeys: String, CodingKey {
                case medium = "480x480", large = "1000x1000", small = "150x150"
            }
        }

        let id: String
        let title: String
        let user: Artist
        let duration: Double
        let album_backlink: Album?
        let permalink: String?
        let artwork: Art?
        let access: Access
        let is_downloadable: Bool?
        let is_download_gated: Bool?
        let download_conditions: Restriction?
        let is_streamable: Bool
        let is_stream_gated: Bool
        let is_unlisted: Bool
        let is_delete: Bool
        let is_available: Bool
        let allowed_api_keys: Restriction?
        let stream_conditions: Restriction?
        let stream: Stream?

        var track: Track? {
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = user.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard validID(id), !name.isEmpty, !artist.isEmpty, duration > 0, duration.isFinite,
                  access.stream, is_streamable, is_available, !is_stream_gated, !is_unlisted, !is_delete,
                  stream_conditions == nil, allowed_api_keys == nil else { return nil }
            var value = Track(id: "audius-" + id, title: name, artist: artist)
            value.streamID = id
            value.official = user.is_verified == true
            value.canDownload = is_downloadable == true && access.download == true &&
                is_download_gated == false && download_conditions == nil
            value.streamSource = "Audius"
            value.album = album_backlink?.playlist_name ?? ""
            value.duration = duration
            value.ext = "mp3"
            if let path = permalink, path.hasPrefix("/"), !path.hasPrefix("//"),
               let link = URL(string: "https://audius.co" + path), link.host == "audius.co" {
                value.webURL = link
            }
            if let artwork {
                value.artworkURL = [artwork.large, artwork.medium, artwork.small]
                    .compactMap { $0 }.compactMap { URL(string: $0) }
                    .first { contentURL($0) && $0.query == nil && $0.path.hasPrefix("/content/") }
            }
            return value
        }
    }
}
