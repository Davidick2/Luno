import CryptoKit
import Foundation

struct SubsonicAccount: Equatable, Sendable {
    let server: String
    let username: String
    let scope: String
    let canDownload: Bool
}

enum SubsonicIssue: LocalizedError, Equatable {
    case access, unavailable, permissions, account, invalid, limited, storage, noStream
    var errorDescription: String? {
        switch self {
        case .access: return "Сервер не підтвердив вхід. Перевір ім’я та пароль Navidrome."
        case .unavailable: return "Твій сервер не відповідає. Перевір, чи комп’ютер увімкнений і чи працюють Navidrome та Tailscale на комп’ютері й на iPhone."
        case .permissions: return "Сервер не підтвердив право на завантаження."
        case .account: return "Під’єднай сервер, на якому лежить ця пісня."
        case .invalid: return "Не вдалося прочитати відповідь сервера."
        case .limited: return "Сервер не підтримує повний перегляд. Знайдіть трек за назвою."
        case .storage: return "Не вдалося оновити В’язку ключів iPhone."
        case .noStream: return "Цей користувач не має права на відтворення на сервері."
        }
    }
}

private func subHash(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
}

private struct SubSession: ServerSession, Sendable {
    static let keychainService = ".subsonic"
    let server: URL
    let username: String
    let password: String
    var id = UUID()
    var canDownload = false
    var scope: String { "sub:" + subHash(server.absoluteString + "\n" + username) + ":" }
    var account: SubsonicAccount {
        .init(server: server.absoluteString, username: username, scope: scope, canDownload: canDownload)
    }

    func item(_ scoped: String) throws -> String {
        guard scoped.hasPrefix(scope), scoped.utf8.count > scope.utf8.count else { throw SubsonicIssue.account }
        return String(scoped.dropFirst(scope.count))
    }

    func request(_ endpoint: String, _ extra: [String:String] = [:]) throws -> URLRequest {
        // Subsonic v1.13 token authentication requires MD5(password + random salt).
        // Never send p=, never retry with a clear password, never reuse the nonce across ranges.
        let salt = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let token = Insecure.MD5.hash(data: Data((password + salt).utf8))
            .map { String(format: "%02x", $0) }.joined()
        let auth = ["u":username, "t":token, "s":salt, "c":"Luno", "v":"1.13.0", "f":"json"]
        let address = server.appendingPathComponent("rest").appendingPathComponent(endpoint + ".view")
        guard var parts = URLComponents(url:address, resolvingAgainstBaseURL:false) else { throw SubsonicIssue.invalid }
        parts.queryItems = auth.merging(extra) { old, _ in old }.map { URLQueryItem(name:$0.key,value:$0.value) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        guard let url = parts.url else { throw SubsonicIssue.invalid }
        var result = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:25)
        result.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        return result
    }
}

private struct SubID: Decodable {
    let value: String
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let string = try? c.decode(String.self) { value = string }
        else { value = String(try c.decode(Int64.self)) }
    }
}

private struct SubFlag: Decodable {
    let value: Bool
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        value = (try? c.decode(Bool.self)) ?? ((try? c.decode(String.self)) == "true")
    }
}

/// OpenSubsonic sends a list, some servers one text.
private struct SubCodes: Decodable {
    let first: String?
    init(from decoder: Decoder) throws {
        let box = try decoder.singleValueContainer()
        first = (try? box.decode([String].self))?.first ?? (try? box.decode(String.self))
    }
}

private struct SubSong: Decodable {
    let id: SubID
    let title, artist, album, albumArtist, suffix, contentType, type: String?
    let duration: Double?
    let track, discNumber, bitRate, bitDepth, samplingRate: Int?
    let coverArt: SubID?
    let isVideo, isDir: SubFlag?
    let isrc: SubCodes?

    func makeTrack(_ session: SubSession) -> Track? {
        guard !id.value.isEmpty, id.value.utf8.count <= 512,
              let title, !title.isEmpty, isVideo?.value != true, isDir?.value != true,
              !(contentType ?? "").hasPrefix("video/"), type != "video" else { return nil }
        let ext = (suffix ?? "").lowercased()
        guard ["flac","mp3","m4a","alac","aac","wav","aiff","aif","m4b","mp4","caf"].contains(ext)
        else { return nil }
        let scoped = session.scope + id.value
        var item = Track(id:"ss-" + subHash(scoped),title:title,artist:artist ?? albumArtist ?? "Невідомий виконавець")
        item.album = album ?? ""
        item.albumArtist = albumArtist
        item.trackNumber = track
        item.discNumber = discNumber
        item.isrc = OwnBook.code(isrc?.first)
        item.remoteID = scoped
        item.serverCoverID = coverArt?.value
        if let duration, duration.isFinite, (0..<1e9).contains(duration) { item.duration = duration }
        item.ext = ext == "alac" ? "m4a" : ext
        item.canDownload = session.canDownload
        let codec = ["flac":"FLAC","alac":"ALAC","aac":"AAC","mp3":"MP3"][ext] ?? ""
        let bitrate = bitRate.flatMap { (1...999_999).contains($0) ? $0 * 1000 : nil }
        item.audio = AudioInfo(codec:codec,rate:samplingRate,depth:bitDepth,bitrate:bitrate)
        return item
    }
}

private struct SubReply: Decodable {
    struct Body: Decodable {
        struct Role: Decodable {
            let username: String?
            let downloadRole, streamRole: SubFlag?
        }
        struct Matches: Decodable { let song: [SubSong]? }
        struct Words: Decodable {
            struct Sheet: Decodable {
                struct Line: Decodable { let start: Int?; let value: String }
                let line: [Line]?
                let synced: Bool?
                let offset: Int?
                let kind: String?
            }
            let structuredLyrics: [Sheet]?
        }
        let status: String
        let user: Role?
        let searchResult3: Matches?
        let lyricsList: Words?
    }
    let body: Body
    enum CodingKeys: String, CodingKey { case body = "subsonic-response" }
}

actor SubsonicClient {
    static let shared = SubsonicClient()
    private typealias Vault = ServerKeychain<SubSession>
    private var current: SubSession?
    private var attempt = UUID()
    private let network: URLSession
    private let persistent: Bool
    private weak var playing: JellyfinStream?

    init(transport: URLSessionConfiguration? = nil) {
        let config = transport ?? URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.httpMaximumConnectionsPerHost = 4
        network = URLSession(configuration:config, delegate:JFEndpoint(), delegateQueue:nil)
        persistent = transport == nil
        current = transport == nil ? Vault.read() : nil
    }
    deinit { network.invalidateAndCancel() }
    func account() -> SubsonicAccount? { current?.account }

    private func check(_ session: SubSession) throws {
        try Task.checkCancellation()
        guard current?.id == session.id else { throw CancellationError() }
    }
    private func active() throws -> SubSession {
        guard let current else { throw SubsonicIssue.account }
        return current
    }

    private func bytes(_ request: URLRequest, limit: Int) async throws -> (Data, HTTPURLResponse) {
        do {
            let (stream, response) = try await network.bytes(for:request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  response.expectedContentLength <= limit else { throw SubsonicIssue.invalid }
            var result = Data()
            if response.expectedContentLength > 0 { result.reserveCapacity(Int(response.expectedContentLength)) }
            for try await byte in stream {
                guard result.count < limit else { throw SubsonicIssue.invalid }
                result.append(byte)
            }
            try Task.checkCancellation()
            return (result, http)
        } catch is SubsonicIssue { throw SubsonicIssue.invalid }
        catch { try Task.checkCancellation(); throw SubsonicIssue.unavailable }
    }

    private func get(_ method: String, _ session: SubSession, _ args: [String:String] = [:], login: Bool = false) async throws -> SubReply.Body {
        if !login { try check(session) }
        let (data, _) = try await bytes(session.request(method,args), limit:2_097_152)
        if !login { try check(session) }
        guard let reply = try? JSONDecoder().decode(SubReply.self,from:data) else { throw SubsonicIssue.invalid }
        guard reply.body.status == "ok" else { throw SubsonicIssue.access }
        return reply.body
    }

    func login(server: String, username: String, password: String, remember: Bool) async throws -> SubsonicAccount {
        let requestID = UUID()
        attempt = requestID
        let base = try JellyfinClient.normalizedServer(server)
        let user = username.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !user.isEmpty, !password.isEmpty, user.utf8.count <= 256, !user.contains(where:\.isNewline)
        else { throw SubsonicIssue.access }
        var session = SubSession(server:base,username:user,password:password)
        _ = try await get("ping",session,login:true)
        // Some servers don't expose getUser to ordinary users. In that case stream
        // access is enforced by stream.view and there is no download button.
        let roles = try? await get("getUser",session,["username":user],login:true).user
        if roles?.streamRole?.value == false { throw SubsonicIssue.noStream }
        session.canDownload = roles?.username == user && roles?.downloadRole?.value == true
        try Task.checkCancellation()
        guard requestID == attempt else { throw CancellationError() }
        if persistent {
            if remember { try Vault.write(session) }
            else if !Vault.clear() { throw SubsonicIssue.storage }
        }
        playing?.cancel()
        current = session
        return session.account
    }

    func logout() throws {
        attempt = UUID()
        playing?.cancel()
        current = nil
        if persistent && !Vault.clear() { throw SubsonicIssue.storage }
    }

    private func page(_ term: String, _ session: SubSession, offset: Int, count: Int = 100) async throws -> [SubSong] {
        let reply = try await get("search3",session,["query":term,"artistCount":"0","albumCount":"0",
                                                      "songCount":String(count),"songOffset":String(offset)])
        return reply.searchResult3?.song ?? []
    }

    func search(_ query: String) async throws -> [Track] {
        let session = try active()
        let rows = try await page(query.trimmingCharacters(in:.whitespacesAndNewlines),session,offset:0)
        var seen = Set<String>()
        return rows.filter { seen.insert($0.id.value).inserted }.compactMap { $0.makeTrack(session) }
    }

    /// Everything on the server, read in pages. Tells after every page how many songs are known.
    func catalogue(scope: String, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> [Track] {
        let session = try active()
        guard session.scope == scope else { throw SubsonicIssue.account }
        var result = [Track](), seen = Set<String>(), offset = 0
        while offset < 100_000 {
            let rows = try await page("",session,offset:offset,count:500)
            guard !rows.isEmpty else { break }
            let fresh = rows.filter { seen.insert($0.id.value).inserted }
            // A server that ignores the offset would repeat the first page for ever.
            guard !fresh.isEmpty else { break }
            result += fresh.compactMap { $0.makeTrack(session) }
            offset += rows.count
            progress(result.count)
        }
        return result
    }

    func scanRecordings(scope: String, keys: Set<String>) async throws -> [Track] {
        let session = try active()
        guard session.scope == scope else { throw SubsonicIssue.account }
        var result = [String:Track]()
        var offset = 0
        var pages = Set<String>()
        while !keys.isEmpty {
            let rows = try await page("",session,offset:offset)
            guard let first = rows.first else { break }
            guard pages.insert(first.id.value).inserted, offset < 100_000 else { throw SubsonicIssue.limited }
            for row in rows {
                guard let track = row.makeTrack(session) else { continue }
                let key = SongIndex.recordingKey(track.artist,track.title)
                guard keys.contains(key) else { continue }
                if let old = result[key], !SongIndex.prefer(track,to:old) { continue }
                result[key] = track
            }
            offset += rows.count
        }
        return Array(result.values)
    }

    func stream(for id: String, fileExtension: String) throws -> JellyfinStream {
        try Task.checkCancellation()
        let session = try active()
        let key = try session.item(id)
        let stream = try JellyfinStream(fileExtension:fileExtension,config:network.configuration) {
            try session.request("stream",["id":key,"format":"raw"])
        }
        playing = stream
        return stream
    }

    func artwork(for id: String, cover: String?, size: Int = 900) async throws -> Data {
        let session = try active()
        let key = try session.item(id)
        let request = try session.request("getCoverArt",["id":cover ?? key, "size":String(size)])
        let (data,http) = try await bytes(request,limit:8_388_608)
        try check(session)
        guard http.mimeType?.hasPrefix("image/") == true else { throw SubsonicIssue.invalid }
        return data
    }

    func lyrics(for id: String) async throws -> LyricSheet {
        let session = try active()
        let reply = try await get("getLyricsBySongId",session,["id":try session.item(id)])
        let main = (reply.lyricsList?.structuredLyrics ?? []).filter { $0.kind == nil || $0.kind == "main" }
        for sheet in main.sorted(by:{ ($0.synced == true) && ($1.synced != true) }) {
            guard let lines = sheet.line, !lines.isEmpty, lines.count <= 3000 else { continue }
            let timed = sheet.synced == true && lines.allSatisfy {
                guard let value = $0.start else { return false }
                return (0...59_999_999).contains(value)
            }
            var output = timed ? "[offset:\(sheet.offset ?? 0)]\n" : ""
            for line in lines {
                if timed, let ms = line.start {
                    output += String(format:"[%02d:%02d.%03d]",ms/60_000,ms/1000%60,ms%1000)
                }
                output += line.value + "\n"
            }
            if let result = try? LyricSheet(output,source:.subsonic) { return result }
        }
        throw MediaIssue.missing
    }

    func download(id: String, to destination: URL) async throws {
        let session = try active()
        let key = try session.item(id)
        guard session.canDownload else { throw SubsonicIssue.permissions }
        let role = try await get("getUser",session,["username":session.username]).user
        guard role?.username == session.username, role?.downloadRole?.value == true else {
            throw SubsonicIssue.permissions
        }
        let request = try session.request("download",["id":key])
        let file: URL
        let response: URLResponse
        do { (file, response) = try await network.download(for:request) }
        catch { try Task.checkCancellation(); throw SubsonicIssue.unavailable }
        defer { try? FileManager.default.removeItem(at:file) }
        try check(session)
        let length = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let type = http.mimeType, type.hasPrefix("audio/") || type == "application/octet-stream" || type == "application/x-flac",
              length > 0, http.expectedContentLength < 0 || http.expectedContentLength == Int64(length)
        else { throw SubsonicIssue.invalid }
        // No fallback to a stream. The caller also decodes the file before adding it.
        try FileManager.default.moveItem(at:file,to:destination)
    }
}
