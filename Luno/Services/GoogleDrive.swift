import AVFoundation
import CryptoKit
import Foundation
import Security

/// The listener's own music in a folder of Google Drive. Only reading is asked for, the tokens stay in the Keychain,
/// and the sound is read in byte ranges while it plays. A whole file is kept on the iPhone only when the listener saves that song.
struct DriveAccount: Equatable, Sendable {
    let name: String
    let scope: String
    let folder: String?
    let folderName: String
}

enum DriveIssue: LocalizedError, Equatable {
    case clientID, denied, scope, signedOut, storage, folder, notEnabled, quota, unavailable, invalid, gone, space, damaged

    var errorDescription: String? {
        switch self {
        case .clientID: return "Це не Client ID для iOS. Він має вигляд 1234567890-abc.apps.googleusercontent.com."
        case .denied: return "Google не дав доступу. Увійди ще раз і дозволь перегляд файлів."
        case .scope: return "Постав позначку біля дозволу на перегляд файлів Google Drive і спробуй ще раз."
        case .signedOut: return "Сеанс Google закінчився. Увійди ще раз."
        case .storage: return "Не вдалося зберегти сеанс Google у В’язці ключів iPhone."
        case .folder: return "Вибери папку з музикою."
        case .notEnabled: return "У твоєму проєкті Google Cloud ще не увімкнено Google Drive API."
        case .quota: return "Google тимчасово обмежив запити. Спробуй трохи пізніше."
        case .unavailable: return "Google Drive зараз не відповідає. Перевір мережу."
        case .invalid: return "Google Drive дав незрозумілу відповідь."
        case .gone: return "Цього файлу або папки вже немає на Google Drive. Онови список."
        case .space: return "На iPhone замало вільного місця для цього файлу."
        case .damaged: return "Файл завантажився з помилкою, тому Luno його не зберегла. Спробуй ще раз."
        }
    }
}

/// The official sign-in for installed apps: the system's own browser window, PKCE and no client secret.
struct DriveLogin: Sendable {
    static let permission = "https://www.googleapis.com/auth/drive.readonly"
    let clientID: String
    let verifier: String
    let state: String

    init(_ text: String) throws {
        let id = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard id.range(of:#"^[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com$"#,options:.regularExpression) != nil else { throw DriveIssue.clientID }
        clientID = id
        verifier = Self.random(48)
        state = Self.random(24)
    }

    private static func random(_ count: Int) -> String {
        var bytes = [UInt8](repeating:0,count:count)
        if SecRandomCopyBytes(kSecRandomDefault,count,&bytes) != errSecSuccess { bytes = bytes.map { _ in UInt8.random(in:.min ... .max) } }
        return web(Data(bytes))
    }

    static func web(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }

    var scheme: String { "com.googleusercontent.apps." + clientID.replacingOccurrences(of:".apps.googleusercontent.com",with:"") }
    var redirect: String { scheme + ":/oauth2redirect" }
    var challenge: String { Self.web(Data(SHA256.hash(data:Data(verifier.utf8)))) }

    var address: URL {
        var parts = URLComponents(string:"https://accounts.google.com/o/oauth2/v2/auth")!
        parts.queryItems = [("client_id",clientID),("redirect_uri",redirect),("response_type","code"),("scope",Self.permission),
                            ("code_challenge",challenge),("code_challenge_method","S256"),("state",state)].map { URLQueryItem(name:$0.0,value:$0.1) }
        return parts.url!
    }

    func code(from answer: URL) throws -> String {
        guard answer.scheme?.lowercased() == scheme, let items = URLComponents(url:answer,resolvingAgainstBaseURL:false)?.queryItems else { throw DriveIssue.invalid }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == state else { throw DriveIssue.invalid }
        guard value("error") == nil, let code = value("code"), !code.isEmpty else { throw DriveIssue.denied }
        return code
    }
}

private struct DriveSession: ServerSession, Sendable {
    static let keychainService = ".gdrive"
    let clientID: String
    let refresh: String
    var access: String
    var expires: Date
    let name: String
    let scope: String
    var folder: String?
    var folderName = ""
    var account: DriveAccount { DriveAccount(name:name,scope:scope,folder:folder,folderName:folderName) }

    func item(_ id: String) throws -> String {
        let value = String(id.dropFirst(scope.count))
        guard id.hasPrefix(scope), DriveFile.valid(value) else { throw DriveIssue.signedOut }
        return value
    }
}

struct DriveFile: Codable, Equatable, Sendable {
    let id: String
    let name: String
    let mimeType: String
    var size: String? = nil
    var md5Checksum: String? = nil
    var modifiedTime: String? = nil

    static let folderType = "application/vnd.google-apps.folder"
    static func valid(_ id: String) -> Bool { id.range(of:"^[A-Za-z0-9_-]{4,128}$",options:.regularExpression) != nil }
    var isFolder: Bool { mimeType == Self.folderType }
    /// Changes with the content, so a file is read again only after it was replaced.
    var mark: String { String((md5Checksum ?? (modifiedTime ?? "") + (size ?? "")).prefix(48)) }

    /// The formats of the iPhone's own decoder. Anything else is no music for Luno.
    var ext: String? {
        guard !isFolder, Int64(size ?? "1") ?? 1 > 0 else { return nil }
        let end = (name as NSString).pathExtension.lowercased()
        if ["flac","m4a","mp3","aac","wav","aiff","aif","caf"].contains(end) { return end }
        if end == "alac" { return "m4a" }
        guard end.isEmpty || end.count > 5 || end.contains(" ") else { return nil }
        return ["audio/mpeg":"mp3","audio/mp3":"mp3","audio/mp4":"m4a","audio/x-m4a":"m4a","audio/aac":"aac","audio/flac":"flac","audio/x-flac":"flac",
                "audio/wav":"wav","audio/x-wav":"wav"][mimeType]
    }

    func track(_ scope: String) -> Track? {
        guard let ext, Self.valid(id) else { return nil }
        let end = (name as NSString).pathExtension
        let stem = !end.isEmpty && end.count < 6 ? (name as NSString).deletingPathExtension : name
        let names = FileTags.split(stem)
        var track = Track(id:"gd-" + id,title:names.title,artist:names.artist)
        track.remoteID = scope + id
        track.serverCoverID = mark
        track.ext = ext
        track.canDownload = true
        return track
    }
}

/// The current access token. The loader of the player reads it for every byte range, the client renews it.
private final class DriveToken: @unchecked Sendable {
    private let lock = NSLock()
    private var value = ""
    private var expires = Date.distantPast
    func set(_ value: String,_ expires: Date) { lock.withLock { self.value = value; self.expires = expires } }
    /// The player retries after this error, and every new start renews the token.
    func current() throws -> String {
        try lock.withLock {
            guard !value.isEmpty, expires > Date() else { throw URLError(.userAuthenticationRequired) }
            return value
        }
    }
}

struct SourcePart: Sendable {
    var tracks: [Track]
    /// Some songs are known by name only. The next call reads on.
    var more = false
}

/// One level of the Drive: the folders to open and the number of songs right here.
struct DriveShelf: Equatable, Sendable {
    var folders = [DriveFile]()
    var songs = 0

    /// What to say when there is nothing to open.
    var note: String? {
        guard folders.isEmpty else { return songs == 0 ? nil : "Треків у цій папці: \(songs)." }
        return songs == 0 ? "Тут поки немає ні папок, ні музики." : "Треків у цій папці: \(songs). Інших папок усередині немає."
    }
    static func hint(_ account: String?) -> String {
        "Папка має лежати на Диску акаунта \(account ?? "Google"), під яким ти ввійшов у Luno. Додай у неї MP3 або FLAC і натисни «Оновити»."
    }
}

actor DriveClient {
    #if DEBUG
    /// The tests put a client with prepared answers here.
    nonisolated(unsafe) static var shared = DriveClient()
    #else
    static let shared = DriveClient()
    #endif
    private typealias Vault = ServerKeychain<DriveSession>

    private let network: URLSession
    private let persistent: Bool
    private let token = DriveToken()
    private var current: DriveSession?
    private var renewing: Task<DriveSession,Error>?
    private var watch: Task<Void,Never>?
    private weak var playing: JellyfinStream?
    private var listed: (folder: String,date: Date,files: [DriveFile])?
    /// Files that could not be read. They are tried again after the next start of the app.
    private var broken = Set<String>()

    /// `kept` uses the Keychain with a prepared transport too, so a test can start the app again.
    init(transport: URLSessionConfiguration? = nil,kept: Bool = false) {
        let config = transport ?? .ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        network = URLSession(configuration:config,delegate:JFEndpoint(),delegateQueue:nil)
        let stored = transport == nil || kept
        persistent = stored
        let saved = stored ? Vault.read() : nil
        current = saved
        if let saved { token.set(saved.access,saved.expires) }
    }

    deinit { network.invalidateAndCancel() }

    func account() -> DriveAccount? { current?.account }

    // MARK: Sign in

    private struct Answer: Decodable {
        let access_token: String
        let expires_in: Double
        var refresh_token: String? = nil
        var scope: String? = nil
    }
    private struct Refusal: Decodable { let error: String }

    private func ask(_ fields: [String:String]) async throws -> Answer {
        var request = URLRequest(url:URL(string:"https://oauth2.googleapis.com/token")!,timeoutInterval:20)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        let safe = CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        request.httpBody = Data(fields.map { $0.key + "=" + ($0.value.addingPercentEncoding(withAllowedCharacters:safe) ?? "") }.sorted().joined(separator:"&").utf8)
        let data: Data, reply: URLResponse
        do { (data,reply) = try await network.data(for:request) }
        catch { try Task.checkCancellation(); throw DriveIssue.unavailable }
        guard let http = reply as? HTTPURLResponse else { throw DriveIssue.invalid }
        if http.statusCode >= 500 { throw DriveIssue.unavailable }
        if http.statusCode != 200 {
            let reason = (try? JSONDecoder().decode(Refusal.self,from:data))?.error
            throw reason == "invalid_client" ? DriveIssue.clientID : DriveIssue.signedOut
        }
        guard let answer = try? JSONDecoder().decode(Answer.self,from:data), !answer.access_token.isEmpty, answer.expires_in > 0 else { throw DriveIssue.invalid }
        return answer
    }

    @discardableResult func finish(_ login: DriveLogin,answer url: URL) async throws -> DriveAccount {
        let answer = try await ask(["client_id":login.clientID,"code":try login.code(from:url),"code_verifier":login.verifier,
                                    "grant_type":"authorization_code","redirect_uri":login.redirect])
        // The listener may take the only permission away in Google's window.
        guard answer.scope?.split(separator:" ").contains(Substring(DriveLogin.permission)) == true else { throw DriveIssue.scope }
        guard let refresh = answer.refresh_token, !refresh.isEmpty else { throw DriveIssue.invalid }
        struct About: Decodable {
            struct User: Decodable { let displayName: String?; let emailAddress: String?; let permissionId: String? }
            let user: User
        }
        let about: About = try await get("about",["fields":"user(displayName,emailAddress,permissionId)"],token:answer.access_token)
        let owner = about.user.permissionId ?? about.user.emailAddress ?? ""
        guard !owner.isEmpty else { throw DriveIssue.invalid }
        let hash = SHA256.hash(data:Data(owner.utf8)).prefix(8).map { String(format:"%02x",$0) }.joined()
        var session = DriveSession(clientID:login.clientID,refresh:refresh,access:answer.access_token,expires:Date().addingTimeInterval(answer.expires_in - 30),
                                   name:about.user.emailAddress ?? about.user.displayName ?? "Google",scope:"gd:" + hash + ":")
        if let current, current.scope == session.scope { session.folder = current.folder; session.folderName = current.folderName }
        try keep(session)
        listed = nil
        broken = []
        return session.account
    }

    private func keep(_ session: DriveSession) throws {
        if persistent { do { try Vault.write(session) } catch { throw DriveIssue.storage } }
        current = session
        token.set(session.access,session.expires)
    }

    func choose(folder id: String,name: String) throws -> DriveAccount {
        guard var session = current, id == "root" || DriveFile.valid(id) else { throw DriveIssue.signedOut }
        session.folder = id
        session.folderName = name
        try keep(session)
        listed = nil
        return session.account
    }

    /// Luno forgets the account at once and then tells Google that the token is not needed any more.
    func logout() async {
        let old = current
        current = nil
        listed = nil
        renewing?.cancel()
        watch?.cancel()
        playing?.cancel()
        token.set("",.distantPast)
        if persistent { Vault.clear() }
        guard let old else { return }
        var request = URLRequest(url:URL(string:"https://oauth2.googleapis.com/revoke")!,timeoutInterval:5)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type")
        request.httpBody = Data(("token=" + (old.refresh.addingPercentEncoding(withAllowedCharacters:.alphanumerics) ?? "")).utf8)
        _ = try? await network.data(for:request)
    }

    /// A session whose token lives for at least ten more minutes. Several callers share one renewal.
    private func active(_ spare: Double = 600) async throws -> DriveSession {
        guard let session = current else { throw DriveIssue.signedOut }
        if session.expires.timeIntervalSinceNow > spare { return session }
        if let renewing { return try await renewing.value }
        let work = Task { () throws -> DriveSession in
            let answer = try await self.ask(["client_id":session.clientID,"grant_type":"refresh_token","refresh_token":session.refresh])
            guard var fresh = self.current, fresh.scope == session.scope else { throw DriveIssue.signedOut }
            fresh.access = answer.access_token
            fresh.expires = Date().addingTimeInterval(answer.expires_in - 30)
            try self.keep(fresh)
            return fresh
        }
        renewing = work
        defer { renewing = nil }
        return try await work.value
    }

    // MARK: Requests

    private static func address(_ path: String,_ query: [String:String]) throws -> URL {
        var parts = URLComponents(string:"https://www.googleapis.com/drive/v3/" + path)
        parts?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name:$0.key,value:$0.value) }
        let encoded = parts?.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        parts?.percentEncodedQuery = encoded
        guard let url = parts?.url else { throw DriveIssue.invalid }
        return url
    }

    private struct Problem: Decodable {
        struct Body: Decodable { struct Item: Decodable { let reason: String? }; let errors: [Item]?; let status: String? }
        let error: Body
    }

    static func issue(_ code: Int,_ data: Data) -> DriveIssue {
        let reasons = (try? JSONDecoder().decode(Problem.self,from:data))?.error.errors?.compactMap(\.reason) ?? []
        if code == 401 { return .signedOut }
        if code == 429 || reasons.contains(where:{ $0.lowercased().contains("ratelimit") || $0.lowercased().contains("quota") }) { return .quota }
        if reasons.contains("accessNotConfigured") || reasons.contains("SERVICE_DISABLED") { return .notEnabled }
        if code == 403 { return .denied }
        if code == 404 { return .gone }
        return code >= 500 ? .unavailable : .invalid
    }

    private func data(_ request: URLRequest,limit: Int) async throws -> (Data,HTTPURLResponse) {
        for round in 0..<3 {
            let data: Data, reply: URLResponse
            do { (data,reply) = try await network.data(for:request) }
            catch { try Task.checkCancellation(); throw DriveIssue.unavailable }
            guard let http = reply as? HTTPURLResponse, data.count <= limit else { throw DriveIssue.invalid }
            if (200...299).contains(http.statusCode) { return (data,http) }
            let issue = Self.issue(http.statusCode,data)
            guard issue == .quota, round < 2 else { throw issue }
            try await Task.sleep(for:.seconds(1.5 * Double(round + 1)))
        }
        throw DriveIssue.quota
    }

    private func get<T: Decodable>(_ path: String,_ query: [String:String],token: String) async throws -> T {
        var request = URLRequest(url:try Self.address(path,query),cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:25)
        request.setValue("Bearer " + token,forHTTPHeaderField:"Authorization")
        let (body,_) = try await data(request,limit:8_000_000)
        guard let value = try? JSONDecoder().decode(T.self,from:body) else { throw DriveIssue.invalid }
        return value
    }

    private struct Page: Decodable { let files: [DriveFile]; var nextPageToken: String? = nil }

    private func files(_ condition: String,limit: Int = 20_000) async throws -> [DriveFile] {
        var all = [DriveFile](), next: String?
        repeat {
            var query = ["q":condition,"pageSize":"1000","orderBy":"folder,name","spaces":"drive",
                         "fields":"nextPageToken,files(id,name,mimeType,size,md5Checksum,modifiedTime)"]
            query["pageToken"] = next
            let page: Page = try await get("files",query,token:try await active().access)
            all += page.files
            guard page.nextPageToken != next else { break }
            next = page.nextPageToken
        } while next != nil && all.count < limit
        return all
    }

    /// Asked anew every time, so a folder that was made a moment ago is there. Folders come before files.
    func look(in parent: String) async throws -> DriveShelf {
        guard parent == "root" || DriveFile.valid(parent) else { throw DriveIssue.invalid }
        let all = try await files("'\(parent)' in parents and trashed = false",limit:3000)
        return DriveShelf(folders:all.filter { $0.isFolder && DriveFile.valid($0.id) },songs:all.filter { $0.ext != nil }.count)
    }

    /// Every sound file in the folder and in the folders inside it.
    private func songs(_ session: DriveSession) async throws -> [DriveFile] {
        guard let folder = session.folder else { throw DriveIssue.folder }
        if let listed, listed.folder == folder, Date().timeIntervalSince(listed.date) < 600 { return listed.files }
        var waiting = [folder], seen: Set = [folder], found = [String:DriveFile]()
        while !waiting.isEmpty, seen.count < 3000, found.count < 20_000 {
            let group = waiting.prefix(25)
            waiting.removeFirst(group.count)
            let parents = group.map { "'\($0)' in parents" }.joined(separator:" or ")
            for file in try await files("(\(parents)) and trashed = false") {
                if file.isFolder { if DriveFile.valid(file.id), seen.insert(file.id).inserted { waiting.append(file.id) } }
                else if file.ext != nil { found[file.id] = file }
            }
        }
        let all = found.values.sorted { ($0.name,$0.id) < ($1.name,$1.id) }
        listed = (folder,Date(),all)
        return all
    }

    /// Known songs stay as they are, new and replaced files are opened for their tags, a few at a time.
    func catalogue(scope: String,known: [Track],fresh: Bool,progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws -> SourcePart {
        let session = try await active()
        guard session.scope == scope else { throw DriveIssue.signedOut }
        if fresh { listed = nil }
        let old = Dictionary(known.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
        var tracks = [Track](), unread = [(place: Int,track: Track)]()
        for file in try await songs(session) {
            guard let base = file.track(scope) else { continue }
            if let saved = old[base.id], saved.serverCoverID == base.serverCoverID, saved.duration > 0 { tracks.append(saved); continue }
            if !broken.contains(base.id) { unread.append((tracks.count,base)) }
            tracks.append(base)
        }
        progress(tracks.count)
        let now = unread.prefix(24)
        var start = now.startIndex
        while start < now.endIndex {
            let part = now[start..<min(start + 4,now.endIndex)]
            let answers = await withTaskGroup(of:(Int,Track?).self) { group in
                for item in part { group.addTask { (item.place,try? await self.tags(item.track)) } }
                var all = [(Int,Track?)]()
                for await answer in group { all.append(answer) }
                return all
            }
            try Task.checkCancellation()
            for (place,track) in answers {
                if let track { tracks[place] = track } else { broken.insert(tracks[place].id) }
            }
            start = part.endIndex
        }
        guard current?.scope == scope else { throw DriveIssue.signedOut }
        return SourcePart(tracks:tracks,more:unread.count > now.count)
    }

    // MARK: Sound

    private func request(_ file: String) throws -> URLRequest {
        var request = URLRequest(url:try Self.address("files/" + file,["alt":"media"]),cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:30)
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        return request
    }

    private func open(_ track: Track) async throws -> JellyfinStream {
        guard let remote = track.remoteID else { throw DriveIssue.signedOut }
        let session = try await active(), plain = try request(session.item(remote)), token = self.token
        try Task.checkCancellation()
        return try JellyfinStream(fileExtension:track.ext,config:network.configuration) {
            var next = plain
            next.setValue("Bearer " + (try token.current()),forHTTPHeaderField:"Authorization")
            return next
        }
    }

    func stream(_ track: Track) async throws -> JellyfinStream {
        let stream = try await open(track)
        playing = stream
        watch?.cancel()
        // A long song or a pause may outlive the hour that Google gives.
        watch = Task { [weak self] in
            while !Task.isCancelled, let wait = await self?.untilRenewal() {
                try? await Task.sleep(for:.seconds(max(20,wait)))
                guard !Task.isCancelled else { return }
                await self?.renew()
            }
        }
        return stream
    }

    private func untilRenewal() -> Double? {
        guard playing != nil, let current else { return nil }
        return current.expires.timeIntervalSinceNow - 400
    }
    private func renew() async { _ = try? await active(420) }

    private func part(_ track: Track,_ start: Int,_ count: Int) async throws -> Data {
        guard let remote = track.remoteID else { throw DriveIssue.signedOut }
        let session = try await active()
        var ask = try request(session.item(remote))
        ask.setValue("Bearer " + session.access,forHTTPHeaderField:"Authorization")
        ask.setValue("bytes=\(start)-\(start + count - 1)",forHTTPHeaderField:"Range")
        let (body,http) = try await data(ask,limit:count)
        guard http.statusCode == 206 else { throw DriveIssue.invalid }
        return body
    }

    /// The original file of one song that the listener chose. It is kept only if size and checksum are the ones Google names.
    func download(_ track: Track,to destination: URL, maxBytes: Int = CacheLimit.budget) async throws {
        guard let remote = track.remoteID else { throw DriveIssue.signedOut }
        struct Facts: Decodable { var size: String? = nil; var md5Checksum: String? = nil }
        let session = try await active(), id = try session.item(remote)
        let facts: Facts = try await get("files/" + id,["fields":"size,md5Checksum"],token:session.access)
        let size = Int64(facts.size ?? "") ?? 0
        guard size > 0, size <= Int64(maxBytes) else { throw MediaIssue.storage }
        let free = try? destination.deletingLastPathComponent().resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        guard Self.fits(size,free:free) else { throw DriveIssue.space }
        var ask = try request(id)
        ask.setValue("Bearer " + session.access,forHTTPHeaderField:"Authorization")
        let file: URL, reply: URLResponse
        do { (file,reply) = try await network.download(for:ask) }
        catch { try Task.checkCancellation(); throw DriveIssue.unavailable }
        defer { try? FileManager.default.removeItem(at:file) }
        try Task.checkCancellation()
        guard current?.scope == session.scope else { throw DriveIssue.signedOut }
        guard let http = reply as? HTTPURLResponse else { throw DriveIssue.invalid }
        let length = Int64(try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0)
        guard http.statusCode == 200 else {
            throw Self.issue(http.statusCode,length < 1_000_000 ? (try? Data(contentsOf:file)) ?? Data() : Data())
        }
        guard length > 0, size <= 0 || length == size else { throw DriveIssue.damaged }
        if let sum = facts.md5Checksum, try Self.checksum(file) != sum.lowercased() { throw DriveIssue.damaged }
        try FileManager.default.moveItem(at:file,to:destination)
    }

    /// Some room has to stay for the rest of the iPhone. An unknown amount of free space forbids nothing.
    static func fits(_ size: Int64,free: Int64?) -> Bool {
        guard let free, free > 0 else { return true }
        return free - size > 200_000_000
    }

    private static func checksum(_ file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        var hash = Insecure.MD5(), more = true
        while more {
            try autoreleasepool {
                let part = try handle.read(upToCount:1_048_576) ?? Data()
                hash.update(data:part)
                more = !part.isEmpty
            }
        }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }

    /// The name, the artist, the length and the format from the file itself.
    private func tags(_ base: Track) async throws -> Track {
        if base.ext == "flac", let head = try? await FlacHead.read({ try await self.part(base,$0,$1) }), head.seconds > 0 {
            var track = base
            track.duration = head.seconds
            track.audio = AudioInfo(codec:"FLAC",rate:head.rate,depth:head.depth,verified:true)
            return FileTags.apply(head.tags,to:track)
        }
        let stream = try await open(base)
        let limit = Task { try await Task.sleep(for:.seconds(25)); stream.cancel() }
        defer { limit.cancel(); stream.cancel() }
        var track = base
        guard let audio = try await MediaStore.probe(stream.asset) else { throw MediaIssue.unsupported }
        track.audio = audio
        let length = try await stream.asset.load(.duration).seconds
        guard length.isFinite, length > 0 else { throw MediaIssue.unsupported }
        track.duration = length
        return await FileTags.named(track,asset:stream.asset)
    }

    /// The sleeve inside the file.
    func artwork(_ track: Track) async throws -> Data {
        if track.ext == "flac" {
            guard let head = try await FlacHead.read({ try await self.part(track,$0,$1) }), let place = head.picture, place.count < 6_000_000,
                  let picture = FlacHead.image(try await part(track,place.lowerBound,place.count)) else { throw MediaIssue.missing }
            return picture
        }
        let stream = try await open(track)
        let limit = Task { try await Task.sleep(for:.seconds(20)); stream.cancel() }
        defer { limit.cancel(); stream.cancel() }
        for field in try await stream.asset.load(.commonMetadata) where field.commonKey == .commonKeyArtwork {
            if let data = try await field.load(.dataValue), data.count < 8_000_000 { return data }
        }
        throw MediaIssue.missing
    }
}

/// The beginning of a FLAC file (RFC 9639): format, length, tags and where the picture is.
struct FlacHead {
    var rate = 0, depth = 0, seconds = 0.0
    var tags = [String:String]()
    var picture: Range<Int>?

    static func read(_ part: @escaping @Sendable (Int,Int) async throws -> Data) async throws -> FlacHead? {
        var window = try await part(0,65_536), base = 0
        func take(_ start: Int,_ count: Int) async throws -> Data? {
            if start < base || start + count > base + window.count {
                window = try await part(start,max(count,65_536))
                base = start
            }
            guard start + count <= base + window.count else { return nil }
            let first = window.startIndex + start - base
            return window[first..<(first + count)]
        }
        guard let sign = try await take(0,4), Data(sign) == Data("fLaC".utf8) else { return nil }
        var head = FlacHead(), place = 4
        for _ in 0..<64 {
            guard let raw = try await take(place,4) else { break }
            let top = [UInt8](raw), size = Int(top[1]) << 16 | Int(top[2]) << 8 | Int(top[3])
            switch top[0] & 0x7f {
            case 0:
                guard size >= 34, let block = try await take(place + 4,size) else { return nil }
                let b = [UInt8](block)
                head.rate = Int(b[10]) << 12 | Int(b[11]) << 4 | Int(b[12]) >> 4
                head.depth = Int((b[12] & 1) << 4 | b[13] >> 4) + 1
                let samples = Int(b[13] & 0x0f) << 32 | Int(b[14]) << 24 | Int(b[15]) << 16 | Int(b[16]) << 8 | Int(b[17])
                if head.rate > 0 { head.seconds = Double(samples) / Double(head.rate) }
            case 4:
                if (8...2_097_152).contains(size), let block = try await take(place + 4,size) { head.tags = FileTags.comments(Data(block)) }
            case 6: if head.picture == nil, size > 32 { head.picture = (place + 4)..<(place + 4 + size) }
            default: break
            }
            if top[0] & 0x80 != 0 { break }
            place += 4 + size
        }
        return head
    }

    static func image(_ block: Data) -> Data? {
        let b = [UInt8](block)
        var place = 4
        func number() -> Int? {
            guard place + 4 <= b.count else { return nil }
            defer { place += 4 }
            return Int(b[place]) << 24 | Int(b[place + 1]) << 16 | Int(b[place + 2]) << 8 | Int(b[place + 3])
        }
        guard let type = number(), type < b.count else { return nil }
        place += type
        guard let note = number(), note < b.count else { return nil }
        place += note + 16
        guard let size = number(), size > 0, place + size <= b.count else { return nil }
        return Data(b[place..<(place + size)])
    }
}
