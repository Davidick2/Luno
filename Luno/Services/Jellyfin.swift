import AVFoundation
import CryptoKit
import Foundation
import Security
import UniformTypeIdentifiers

struct JellyfinSong: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let fileExtension: String
    let codec: String?
    let sampleRate: Int?
    let bitDepth: Int?
    let bitRate: Int?
    let canDownload: Bool
    var albumArtist: String?
    var trackNumber: Int?
    var discNumber: Int?
}

struct JellyfinAccount: Equatable, Sendable {
    let server: String
    let username: String
    let canDownload: Bool
    let scope: String
}

enum JellyfinError: LocalizedError, Equatable {
    case address, login, signedOut, differentAccount, denied, downloadDenied
    case keychain, invalidResponse, unsupported, range, redirect, http(Int)

    var errorDescription: String? {
        switch self {
        case .address: return "Потрібна адреса HTTPS без логіна, пароля або параметрів, наприклад https://music.example.org."
        case .login: return "Не вдалося увійти в Jellyfin. Перевірте ім’я та пароль."
        case .signedOut: return "Увійдіть у Jellyfin знову."
        case .differentAccount: return "Трек належить іншій бібліотеці Jellyfin. Увійдіть у відповідний акаунт."
        case .denied: return "Сервер Jellyfin заборонив доступ."
        case .downloadDenied: return "Jellyfin не дозволяє завантажити цей оригінал."
        case .keychain: return "Не вдалося зберегти сеанс у В’язці ключів iPhone."
        case .invalidResponse: return "Некоректна відповідь Jellyfin. Перевірте адресу й доступ до сервера."
        case .unsupported: return "Потрібен сумісний з iOS оригінал, наприклад FLAC або ALAC у M4A."
        case .range: return "Сервер або проксі не підтримує запити частин файлу HTTP Range."
        case .redirect: return "Jellyfin перенаправляє запит. Вкажіть кінцеву HTTPS-адресу сервера."
        case .http(404): return "Трек або адресу Jellyfin не знайдено."
        case .http(let code): return "Jellyfin повернув помилку HTTP \(code)."
        }
    }
}

protocol ServerSession: Codable {
    static var keychainService: String { get }
}

private struct JFSession: ServerSession {
    static let keychainService = ".jellyfin"
    let server: URL
    let userID: String
    let username: String
    let token: String
    let deviceID: String
    let canDownload: Bool
    let scope: String

    var account: JellyfinAccount {
        JellyfinAccount(server: server.absoluteString, username: username, canDownload: canDownload, scope: scope)
    }

    // Queue entries from other servers or users never resolve in this session.
    func itemID(_ id: String) throws -> String {
        guard id.hasPrefix(scope), let value = jfGUID(String(id.dropFirst(scope.count))) else {
            throw JellyfinError.differentAccount
        }
        return value
    }
}

private func jfGUID(_ text: String) -> String? {
    let clean = text.replacingOccurrences(of: "-", with: "").lowercased()
    return clean.count == 32 && clean.allSatisfy(\.isHexDigit) ? clean : nil
}

private typealias JFKeychain = ServerKeychain<JFSession>

struct ServerKeychain<Session: ServerSession> {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Luno") + Session.keychainService,
         kSecAttrAccount as String: "session"]
    }

    static func read() -> Session? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Session.self, from: data)
    }

    static func write(_ value: Session) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(value),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var result = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            let item = query.merging(attributes) { _, new in new }
            result = SecItemAdd(item as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw JellyfinError.keychain }
    }

    @discardableResult static func clear() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

private struct JFUser: Decodable {
    struct Rules: Decodable {
        let EnableContentDownloading: Bool?
    }
    let Name: String?
    let Id: String
    let Policy: Rules?
}

private struct JFLogin: Decodable {
    let AccessToken: String
    let User: JFUser
    let ServerId: String?
}

private struct JFResults: Decodable {
    let Items: [JFItem]
    let TotalRecordCount: Int?
}

private struct JFItem: Decodable {
    struct Stream: Decodable {
        let mediaType: String?
        let Codec: String?
        let SampleRate: Int?
        let BitDepth: Int?
        let BitRate: Int?

        private enum CodingKeys: String, CodingKey {
            case mediaType = "Type"
            case Codec, SampleRate, BitDepth, BitRate
        }
    }
    struct Source: Decodable {
        let Container: String?
        let MediaStreams: [Stream]?
        let Size: Int64?
    }
    let Id: String
    let Name: String?
    let Artists: [String]?
    let AlbumArtist: String?
    let IndexNumber: Int?
    let ParentIndexNumber: Int?
    let Album: String?
    let AlbumId: String?
    let AlbumPrimaryImageTag: String?
    let ImageTags: [String: String]?
    let RunTimeTicks: Int64?
    let Container: String?
    let MediaStreams: [Stream]?
    let MediaSources: [Source]?
    let CanDownload: Bool?
    let PlayAccess: String?

    func song(for session: JFSession) -> JellyfinSong? {
        guard let item = jfGUID(Id), PlayAccess?.lowercased() != "none" else { return nil }
        let source = MediaSources?.first
        let stream = (source?.MediaStreams ?? []).first { $0.mediaType == "Audio" }
            ?? MediaStreams?.first { $0.mediaType == "Audio" }
        let artists = Artists?.joined(separator: ", ") ?? ""
        // A container such as M4A can hold either AAC or ALAC. Only the media
        // stream supplies the codec. The suffix is just an AVFoundation hint.
        let container = (source?.Container ?? Container ?? "").lowercased()
        var ext = container.split(separator: ",").first.map(String.init) ?? ""
        if ["mov", "mp4", "alac"].contains(ext) || (ext.isEmpty && stream?.Codec == "alac") { ext = "m4a" }
        if ext.isEmpty && stream?.Codec == "flac" { ext = "flac" }
        if ext.isEmpty || ext.count > 8 || !ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            ext = "bin"
        }
        return JellyfinSong(
            id: session.scope + item, title: Name ?? "Без назви",
            artist: artists.isEmpty ? (AlbumArtist ?? "Невідомий виконавець") : artists,
            album: Album ?? "", duration: Double(max(0, RunTimeTicks ?? 0)) / 10_000_000,
            fileExtension: ext, codec: stream?.Codec, sampleRate: stream?.SampleRate,
            bitDepth: stream?.BitDepth, bitRate: stream?.BitRate,
            canDownload: session.canDownload && CanDownload == true,
            albumArtist: AlbumArtist, trackNumber: IndexNumber, discNumber: ParentIndexNumber
        )
    }
}

// Refuse redirects, including 307/308 redirects of the login body.
class JFEndpoint: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func validate(_ response: URLResponse, login: Bool = false) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw JellyfinError.invalidResponse }
        switch http.statusCode {
        case 200...299: return http
        case 300...399: throw JellyfinError.redirect
        case 401: throw login ? JellyfinError.login : JellyfinError.signedOut
        case 403: throw JellyfinError.denied
        default: throw JellyfinError.http(http.statusCode)
        }
    }
}

actor JellyfinClient {
    static let shared = JellyfinClient()

    private let network: URLSession
    private let persistent: Bool
    private var current: JFSession?
    private var attempt = UUID()
    private var albumCovers = [String: String]()
    private weak var playing: JellyfinStream?

    // A custom transport always starts a separate, memory-only session.
    init(transport: URLSessionConfiguration? = nil) {
        let config = transport ?? URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        network = URLSession(configuration: config, delegate: JFEndpoint(), delegateQueue: nil)
        persistent = transport == nil
        current = transport == nil ? JFKeychain.read() : nil
    }

    deinit { network.invalidateAndCancel() }

    func account() -> JellyfinAccount? { current?.account }

    static func normalizedServer(_ input: String) throws -> URL {
        let address = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: address),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              !parts.path.split(separator: "/").contains("..") else { throw JellyfinError.address }
        parts.scheme = "https"
        parts.host = host.lowercased()
        while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        guard let url = parts.url else { throw JellyfinError.address }
        return url
    }

    private func request(_ path: String, _ session: JFSession, query: [String: String] = [:]) throws -> URLRequest {
        let url = session.server.appendingPathComponent(path)
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw JellyfinError.address }
        if !query.isEmpty {
            parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let endpoint = parts.url else { throw JellyfinError.address }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let token = session.token.addingPercentEncoding(withAllowedCharacters: safe) ?? ""
        let header = "MediaBrowser Client=\"Luno\", Device=\"iPhone\", DeviceId=\"\(session.deviceID)\", Version=\"1.0\", Token=\"\(token)\""
        request.setValue(header, forHTTPHeaderField: "Authorization")
        return request
    }

    private func active() throws -> JFSession {
        guard let current else { throw JellyfinError.signedOut }
        return current
    }

    private func check(_ session: JFSession) throws {
        try Task.checkCancellation()
        guard current?.token == session.token, current?.scope == session.scope else { throw CancellationError() }
    }

    private func get<T: Decodable>(_ path: String, _ session: JFSession, query: [String: String] = [:]) async throws -> T {
        let (data, response) = try await network.data(for: request(path, session, query: query))
        try check(session)
        _ = try JFEndpoint.validate(response)
        guard let object = try? JSONDecoder().decode(T.self, from: data) else { throw JellyfinError.invalidResponse }
        return object
    }

    @discardableResult
    func login(server: String, username: String, password: String) async throws -> JellyfinAccount {
        let base = try Self.normalizedServer(server)
        let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw JellyfinError.login }
        let nonce = UUID()
        attempt = nonce
        let device = current?.deviceID ?? UUID().uuidString
        let guest = JFSession(server: base, userID: "", username: name, token: "",
                              deviceID: device, canDownload: false, scope: "")
        var login = try request("Users/AuthenticateByName", guest)
        login.httpMethod = "POST"
        login.setValue("application/json", forHTTPHeaderField: "Content-Type")
        login.httpBody = try JSONEncoder().encode(["Username": name, "Pw": password])
        let (data, response) = try await network.data(for: login)
        _ = try JFEndpoint.validate(response, login: true)
        guard let result = try? JSONDecoder().decode(JFLogin.self, from: data),
              let userID = jfGUID(result.User.Id), !result.AccessToken.isEmpty else { throw JellyfinError.invalidResponse }
        let namespace = (result.ServerId ?? base.absoluteString) + "|" + userID
        let scope = SHA256.hash(data: Data(namespace.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let saved = JFSession(server: base, userID: userID, username: result.User.Name ?? name,
                              token: result.AccessToken, deviceID: device,
                              canDownload: result.User.Policy?.EnableContentDownloading == true, scope: scope)
        guard attempt == nonce, !Task.isCancelled else { throw CancellationError() }
        if persistent { try JFKeychain.write(saved) }
        playing?.cancel()
        albumCovers.removeAll()
        current = saved
        return saved.account
    }

    func logout() async {
        attempt = UUID()
        let old = current
        current = nil
        playing?.cancel()
        albumCovers.removeAll()
        if persistent { JFKeychain.clear() }
        guard let old, var logout = try? request("Sessions/Logout", old) else { return }
        logout.httpMethod = "POST"
        logout.timeoutInterval = 5
        _ = try? await network.data(for: logout)
    }

    // Enumerate the user's own library. No playlist names or track queries leave the phone.
    func scanRecordings(scope:String, keys:Set<String>) async throws -> [Track] {
        let session = try active()
        guard session.scope == scope else { throw JellyfinError.differentAccount }
        var offset = 0
        var found = [String:Track]()
        var pages = Set<String>()
        while !keys.isEmpty {
            try check(session)
            let page:JFResults = try await get("Items",session,query:[
                "userId":session.userID,"recursive":"true","includeItemTypes":"Audio",
                "fields":"MediaStreams,MediaSources,CanDownload,PlayAccess",
                "sortBy":"SortName","sortOrder":"Ascending","startIndex":String(offset),
                "limit":"100","enableTotalRecordCount":"true"])
            try check(session)
            guard let first = page.Items.first else {
                if offset < (page.TotalRecordCount ?? 0) { throw JellyfinError.invalidResponse }
                break
            }
            guard pages.insert(first.Id).inserted else { throw JellyfinError.invalidResponse }
            for item in page.Items {
                guard let song = item.song(for:session) else { continue }
                let key = SongIndex.recordingKey(song.artist,song.title)
                guard keys.contains(key) else { continue }
                let track = Track(song)
                if let old = found[key], !SongIndex.prefer(track,to:old) { continue }
                found[key] = track
            }
            offset += page.Items.count
            if let total = page.TotalRecordCount, offset >= total { break }
        }
        return Array(found.values)
    }

    func search(_ query: String) async throws -> [JellyfinSong] {
        let session = try active()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var params = ["userId": session.userID, "recursive": "true", "includeItemTypes": "Audio",
                      "fields": "MediaStreams,MediaSources,CanDownload,PlayAccess", "limit": "80",
                      "enableTotalRecordCount": "false"]
        if term.isEmpty {
            params["sortBy"] = "DateCreated"
            params["sortOrder"] = "Descending"
        } else {
            params["searchTerm"] = term
        }
        let page: JFResults = try await get("Items", session, query: params)
        return page.Items.compactMap { item in
            guard let song = item.song(for: session) else { return nil }
            if item.ImageTags?["Primary"] == nil, item.AlbumPrimaryImageTag != nil,
               let album = item.AlbumId.flatMap(jfGUID) {
                albumCovers[song.id] = album
            }
            return song
        }
    }

    func lyrics(for id:String) async throws -> LyricSheet {
        struct Lines: Decodable {
            struct Line:Decodable { let Text:String; let Start:Int64? }
            let Lyrics:[Line]
        }
        let session = try active()
        let key = try session.itemID(id)
        let req = try request("Audio/\(key)/Lyrics",session)
        let (data,reply) = try await network.data(for:req)
        try check(session)
        guard (reply as? HTTPURLResponse)?.statusCode == 200, data.count < 1_000_000 else { throw MediaIssue.missing }
        let entries = try JSONDecoder().decode(Lines.self,from:data).Lyrics
        let text = entries.map { line -> String in
            guard let ticks = line.Start, ticks >= 0 else { return line.Text }
            let cs = Int(ticks / 100000)
            return String(format:"[%02d:%02d.%02d]",cs/6000,cs/100%60,cs%100) + line.Text
        }.joined(separator:"\n")
        return try LyricSheet(text,source:.server)
    }

    func artwork(for id: String) async throws -> Data {
        let session = try active()
        let item = try session.itemID(id)
        let imageID = albumCovers[id] ?? item
        let req = try request("Items/\(imageID)/Images/Primary", session,
                              query: ["maxWidth": "900", "maxHeight": "900", "format": "Jpg"])
        let (data, response) = try await network.data(for: req)
        try check(session)
        let http = try JFEndpoint.validate(response)
        guard http.mimeType?.hasPrefix("image/") == true, data.count <= 8_388_608 else {
            throw JellyfinError.invalidResponse
        }
        return data
    }

    func stream(for id: String, fileExtension: String) throws -> JellyfinStream {
        try Task.checkCancellation()
        let session = try active()
        let item = try session.itemID(id)
        var req = try request("Audio/\(item)/stream", session, query: ["static": "true"])
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let stream = try JellyfinStream(req, fileExtension: fileExtension, config: network.configuration)
        playing = stream
        return stream
    }

    func download(id: String, to destination: URL) async throws {
        let session = try active()
        let item = try session.itemID(id)
        guard session.canDownload else { throw JellyfinError.downloadDenied }
        // Check fresh permissions as well as asking the server's protected
        // download endpoint. A playback request is never saved as a fallback.
        let user: JFUser = try await get("Users/Me", session)
        guard jfGUID(user.Id) == session.userID, user.Policy?.EnableContentDownloading == true else {
            throw JellyfinError.downloadDenied
        }
        let page: JFResults = try await get("Items", session, query: [
            "userId": session.userID, "ids": item, "recursive": "true", "includeItemTypes": "Audio",
            "fields": "CanDownload,MediaSources,PlayAccess"
        ])
        guard let info = page.Items.first(where: { jfGUID($0.Id) == item }),
              info.song(for: session)?.canDownload == true else { throw JellyfinError.downloadDenied }
        var req = try request("Items/\(item)/Download", session)
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let (file, response) = try await network.download(for: req)
        defer { try? FileManager.default.removeItem(at: file) }
        try check(session)
        let http = try JFEndpoint.validate(response)
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let expected = info.MediaSources?.first?.Size ?? 0
        guard http.statusCode == 200, size > 0, expected <= 0 || Int64(size) == expected,
              http.expectedContentLength < 0 || http.expectedContentLength == Int64(size),
              http.mimeType?.hasPrefix("text/") != true, http.mimeType != "application/json" else {
            throw JellyfinError.invalidResponse
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: file, to: destination)
    }
}

struct JellyfinContentRange {
    let start: Int64
    let end: Int64
    let total: Int64

    init?(_ value: String) {
        let fields = value.split(separator: " ")
        guard fields.count == 2, fields[0].lowercased() == "bytes" else { return nil }
        let parts = fields[1].split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let length = Int64(parts[1]) else { return nil }
        let bounds = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let first = Int64(bounds[0]), let last = Int64(bounds[1]),
              first >= 0, first <= last, last < length else { return nil }
        start = first
        end = last
        total = length
    }
}

/// Keep alive alongside the AVPlayerItem. AVAssetResourceLoader holds a weak delegate.
final class JellyfinStream: @unchecked Sendable {
    let asset: AVURLAsset
    private let network: URLSession
    private let delegate: JFRangeLoader
    private let queue = DispatchQueue(label: "luno.jellyfin.audio")

    fileprivate convenience init(_ request: URLRequest, fileExtension: String, config: URLSessionConfiguration) throws {
        try self.init(fileExtension: fileExtension, config: config) { request }
    }

    // One fresh authenticated request per byte range. AVPlayer only sees an opaque asset URL.
    init(fileExtension: String, config: URLSessionConfiguration, makeRequest: @escaping @Sendable () throws -> URLRequest) throws {
        let ext = fileExtension.lowercased()
        guard ["flac", "m4a", "m4b", "mp3", "mp4", "aac", "wav", "aiff", "aif", "caf"].contains(ext),
              let type = UTType(filenameExtension: ext),
              let url = URL(string: "luno-jellyfin://media/\(UUID().uuidString).\(ext)") else {
            throw JellyfinError.unsupported
        }
        asset = AVURLAsset(url: url)
        let callbacks = OperationQueue()
        callbacks.maxConcurrentOperationCount = 1
        callbacks.underlyingQueue = queue
        delegate = JFRangeLoader(makeRequest: makeRequest, type: type.identifier)
        network = URLSession(configuration: config, delegate: delegate, delegateQueue: callbacks)
        delegate.network = network
        asset.resourceLoader.setDelegate(delegate, queue: queue)
    }

    func cancel() {
        queue.async { [delegate, network] in
            guard delegate.network != nil else { return }
            delegate.network = nil
            network.invalidateAndCancel()
        }
    }
    deinit { cancel() }
}

// Both AVFoundation and URLSession delegate calls run on the same serial queue.
// Each request feeds its own byte range incrementally. A seek cancels only
// the obsolete task. No stream bytes or authenticated URLs are persisted.
private final class JFRangeLoader: JFEndpoint, URLSessionDataDelegate, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private final class Transfer {
        let loading: AVAssetResourceLoadingRequest
        let task: URLSessionDataTask
        let start: Int64
        let end: Int64?
        var remaining: Int64 = 0

        init(_ loading: AVAssetResourceLoadingRequest, task: URLSessionDataTask, start: Int64, end: Int64?) {
            self.loading = loading
            self.task = task
            self.start = start
            self.end = end
        }
    }

    weak var network: URLSession?
    private let makeRequest: @Sendable () throws -> URLRequest
    private let type: String
    private var length: Int64?
    private var pending = [Int: Transfer]()

    init(makeRequest: @escaping @Sendable () throws -> URLRequest, type: String) {
        self.makeRequest = makeRequest
        self.type = type
        super.init()
    }

    private func fill(_ loading: AVAssetResourceLoadingRequest, length: Int64) {
        let info = loading.contentInformationRequest
        info?.contentType = type
        info?.contentLength = length
        info?.isByteRangeAccessSupported = true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource loading: AVAssetResourceLoadingRequest) -> Bool {
        guard let network else { return false }
        let data = loading.dataRequest
        let start = max(data?.requestedOffset ?? 0, data?.currentOffset ?? 0)
        let toEnd = data?.requestsAllDataToEndOfResource == true
        let needsData = toEnd || (data?.requestedLength ?? 0) > 0
        if let length {
            fill(loading, length: length)
            if !needsData || start >= length {
                loading.finishLoading()
                return true
            }
        }
        var end: Int64? = start // Metadata-only request probes one byte.
        if toEnd {
            end = nil
        } else if let data, needsData {
            let (limit, overflow) = data.requestedOffset.addingReportingOverflow(Int64(data.requestedLength))
            if !overflow && limit <= start {
                loading.finishLoading()
                return true
            }
            end = overflow ? nil : limit - 1
        }
        var request: URLRequest
        do { request = try makeRequest() }
        catch { loading.finishLoading(with: error); return true }
        request.setValue("bytes=\(start)-\(end.map { String($0) } ?? "")", forHTTPHeaderField: "Range")
        let task = network.dataTask(with: request)
        pending[task.taskIdentifier] = Transfer(loading, task: task, start: start, end: end)
        task.resume()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loading: AVAssetResourceLoadingRequest) {
        guard let id = pending.first(where: { $0.value.loading === loading })?.key else { return }
        pending.removeValue(forKey: id)?.task.cancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        let id = dataTask.taskIdentifier
        guard let transfer = pending[id], !transfer.loading.isCancelled else {
            completionHandler(.cancel)
            return
        }
        do {
            let http = try Self.validate(response)
            guard http.statusCode == 206, let header = http.value(forHTTPHeaderField: "Content-Range"),
                  let range = JellyfinContentRange(header), range.start == transfer.start,
                  range.end == min(transfer.end ?? Int64.max, range.total - 1),
                  length == nil || length == range.total else { throw JellyfinError.range }
            length = range.total
            transfer.remaining = range.end - range.start + 1
            fill(transfer.loading, length: range.total)
            completionHandler(.allow)
        } catch {
            pending.removeValue(forKey: id)
            transfer.loading.finishLoading(with: error)
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let transfer = pending[dataTask.taskIdentifier], !transfer.loading.isCancelled else { return }
        guard Int64(data.count) <= transfer.remaining else {
            pending.removeValue(forKey: dataTask.taskIdentifier)
            dataTask.cancel()
            transfer.loading.finishLoading(with: JellyfinError.range)
            return
        }
        transfer.remaining -= Int64(data.count)
        if let request = transfer.loading.dataRequest,
           request.requestsAllDataToEndOfResource || request.requestedLength > 0 {
            request.respond(with: data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let transfer = pending.removeValue(forKey: task.taskIdentifier), !transfer.loading.isCancelled else { return }
        if let error {
            transfer.loading.finishLoading(with: error)
        } else if transfer.remaining != 0 {
            transfer.loading.finishLoading(with: JellyfinError.range)
        } else {
            transfer.loading.finishLoading()
        }
    }
}
