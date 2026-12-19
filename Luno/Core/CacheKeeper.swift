import CryptoKit
import Foundation
import WebKit

/// How much temporary data Luno may keep. The listener chooses it in the settings.
enum CacheLimit: Int, CaseIterable, Identifiable {
    case none = 0, normal = 100, medium = 250, large = 500
    static let key = "luno.cacheLimit"
    /// Application, library, offline files and temporary data share a single budget.
    static let budget = 500_000_000
    static let reserve = 30_000_000

    var id: Int { rawValue }
    var bytes: Int { rawValue * 1_000_000 }
    var name: String {
        switch self {
        case .none: return "Без постійного кешування"
        case .normal: return "100 МБ · стандартно"
        case .large: return "500 МБ · максимум"
        default: return "\(rawValue) МБ"
        }
    }

    static func chosen(_ defaults: UserDefaults = .standard) -> CacheLimit {
        guard let saved = defaults.object(forKey:key) as? Int else { return .normal }
        // Older versions also offered 750 MB.
        return CacheLimit(rawValue:saved) ?? (saved > large.rawValue ? .large : .normal)
    }

    /// Other data grows, so the cache has to give way.
    func allowed(app: Int,data: Int) -> Int { max(0,min(bytes,Self.budget - Self.reserve - app - data)) }
    /// Sleeves are small and needed on every screen. Sound takes the rest.
    static func covers(of allowed: Int) -> Int { min(60_000_000,allowed * 3 / 10) }
}

/// Streams that were loaded ahead. The one that was not played for the longest time goes first.
struct AudioCache: Sendable {
    static let shared = AudioCache(folder:URL.cachesDirectory.appendingPathComponent("LunoAudio",isDirectory:true))
    let folder: URL

    private func name(_ track: Track,_ ext: String) -> String {
        SHA256.hash(data:Data((track.id + "|" + ext).utf8)).prefix(16).map { String(format:"%02x",$0) }.joined() + "." + ext
    }

    /// A lossless and a light copy of one song are different files.
    static func format(_ track: Track,expensive: Bool) -> String {
        StreamQuality.format(for:track,expensive:expensive)
    }

    func file(_ track: Track,ext: String) -> URL? {
        guard ["mp3","flac","m4a","wav","aif","aiff","aac"].contains(ext) else { return nil }
        let url = folder.appendingPathComponent(name(track,ext))
        guard FileManager.default.fileExists(atPath:url.path) else { return nil }
        touch(url)
        return url
    }

    private func touch(_ url: URL,_ date: Date = Date()) {
        try? FileManager.default.setAttributes([.modificationDate:date],ofItemAtPath:url.path)
    }

    @discardableResult
    func keep(_ temporary: URL,for track: Track,ext: String,now: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,
                                                attributes:[.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication])
        let url = folder.appendingPathComponent(name(track,ext))
        try? FileManager.default.removeItem(at:url)
        try FileManager.default.moveItem(at:temporary,to:url)
        try? FileManager.default.setAttributes([.protectionKey:FileProtectionType.completeUntilFirstUserAuthentication],ofItemAtPath:url.path)
        touch(url,now)
        return url
    }

    private func entries() -> [(url: URL,size: Int,used: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey,.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:keys)) ?? []
        return files.map { url in
            let values = try? url.resourceValues(forKeys:Set(keys))
            return (url,values?.fileSize ?? 0,values?.contentModificationDate ?? .distantPast)
        }
    }

    var size: Int { entries().reduce(0) { $0 + $1.size } }

    /// A whole song stays only while it plays or is the next one. After that its file goes.
    func prune(keeping tracks: [Track]) {
        let kept = Set(tracks.flatMap { track in ["mp3","flac","m4a","wav","aif","aiff","aac"].map { name(track,$0) } })
        for entry in entries() where !kept.contains(entry.url.lastPathComponent) { try? FileManager.default.removeItem(at:entry.url) }
    }

    func trim(to limit: Int,sparing playing: URL? = nil) {
        let all = entries().sorted { $0.used < $1.used }
        var total = all.reduce(0) { $0 + $1.size }
        for entry in all where total > limit {
            if entry.url.lastPathComponent == playing?.lastPathComponent { continue }
            if (try? FileManager.default.removeItem(at:entry.url)) != nil { total -= entry.size }
        }
    }
}

/// What Luno takes on the iPhone, counted from the real files.
struct StorageReport: Equatable, Sendable {
    var app = 0
    /// Library, playlists, sleeves of saved songs, history and settings.
    var data = 0
    /// Files the listener imported or saved for offline.
    var music = 0
    var sound = 0
    var covers = 0
    var other = 0
    var cache: Int { sound + covers + other }
    var counted: Int { app + data + music + cache }
    var spaceForFiles: Int { max(0,CacheLimit.budget - CacheLimit.reserve - counted) }

    static func bytes(_ folder: URL) -> Int {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey,.fileSizeKey,.isRegularFileKey]
        guard let files = FileManager.default.enumerator(at:folder,includingPropertiesForKeys:Array(keys)) else { return 0 }
        var total = 0
        for case let url as URL in files {
            guard let values = try? url.resourceValues(forKeys:keys), values.isRegularFile == true else { continue }
            total += max(values.totalFileAllocatedSize ?? 0,values.fileSize ?? 0)
        }
        return total
    }

    static func measure(_ store: MediaStore,audio: AudioCache = .shared) -> StorageReport {
        var report = StorageReport()
        let home = URL(fileURLWithPath:NSHomeDirectory(),isDirectory:true)
        report.app = bytes(Bundle.main.bundleURL)
        report.music = bytes(store.root.appendingPathComponent("Audio",isDirectory:true))
        report.sound = bytes(audio.folder)
        report.covers = bytes(CoverThumbnails.folder)
        let caches = bytes(URL.cachesDirectory) + bytes(FileManager.default.temporaryDirectory)
        report.other = max(0,caches - report.sound - report.covers)
        let whole = bytes(home.appendingPathComponent("Library")) + bytes(home.appendingPathComponent("Documents")) + bytes(FileManager.default.temporaryDirectory)
        report.data = max(0,whole - caches - report.music)
        return report
    }
}

/// Keeps temporary files within the budget after accounting for saved files.
actor CacheKeeper {
    static let shared = CacheKeeper()

    func report(_ store: MediaStore) -> StorageReport { StorageReport.measure(store) }

    /// How many bytes one more song may take. Zero means: stream it and keep nothing.
    func room(_ store: MediaStore) -> Int {
        let now = StorageReport.measure(store)
        let allowed = CacheLimit.chosen().allowed(app:now.app,data:now.data + now.music)
        return min(now.spaceForFiles,max(0,allowed - CacheLimit.covers(of:allowed)) / 3)
    }

    @discardableResult
    func tidy(_ store: MediaStore,playing: URL? = nil) async -> StorageReport {
        let before = StorageReport.measure(store)
        let allowed = CacheLimit.chosen().allowed(app:before.app,data:before.data + before.music)
        let covers = CacheLimit.covers(of:allowed)
        CoverThumbnails.disk.diskCapacity = covers
        if before.covers > covers + covers / 5 { CoverThumbnails.disk.removeAllCachedResponses() }
        // The pages of music shops have their own cache.
        if before.other > max(40_000_000,allowed / 4) || allowed == 0 { await Self.clearWeb() }
        removeLeftovers()
        let rest = StorageReport.measure(store)
        AudioCache.shared.trim(to:max(0,allowed - rest.covers - rest.other),sparing:playing)
        return StorageReport.measure(store)
    }

    func clear(_ store: MediaStore,playing: URL? = nil) async -> StorageReport {
        AudioCache.shared.trim(to:0,sparing:playing)
        CoverThumbnails.disk.removeAllCachedResponses()
        URLCache.shared.removeAllCachedResponses()
        await Self.clearWeb()
        removeLeftovers()
        return StorageReport.measure(store)
    }

    @MainActor private static func clearWeb() async {
        let kinds: Set<String> = [WKWebsiteDataTypeDiskCache,WKWebsiteDataTypeMemoryCache,WKWebsiteDataTypeOfflineWebApplicationCache,WKWebsiteDataTypeFetchCache]
        await WKWebsiteDataStore.default().removeData(ofTypes:kinds,modifiedSince:.distantPast)
    }

    /// Interrupted downloads stay in the temporary folder. A day later nobody needs them.
    private func removeLeftovers(_ now: Date = Date()) {
        let folder = FileManager.default.temporaryDirectory
        let files = (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.contentModificationDateKey])) ?? []
        for url in files {
            let date = (try? url.resourceValues(forKeys:[.contentModificationDateKey]))?.contentModificationDate ?? now
            if now.timeIntervalSince(date) > 86_400 { try? FileManager.default.removeItem(at:url) }
        }
    }
}

/// Loads the next open stream as a file: it starts at once and does not need the network twice.
@MainActor final class NextSong {
    private var task: Task<Void,Never>?
    private(set) var loading: String?
    /// A song that could not be saved is not asked for again and again.
    private var asked: String?
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.allowsExpensiveNetworkAccess = false
        config.allowsConstrainedNetworkAccess = false
        config.timeoutIntervalForResource = 240
        return URLSession(configuration:config)
    }()

    func cancel() { task?.cancel(); task = nil; loading = nil; asked = nil }

    /// `done` runs in any case, so the caller can prepare the player either from the file or from the network.
    func load(_ track: Track?,store: MediaStore,expensive: Bool,done: @escaping () -> Void) {
        guard let track, track.live != true, !track.local, track.directURL != nil || track.isPublicStream, !expensive else { cancel(); return }
        let ext = AudioCache.format(track,expensive:expensive)
        guard asked != track.id, AudioCache.shared.file(track,ext:ext) == nil else { return }
        cancel()
        loading = track.id
        asked = track.id
        let session = self.session
        task = Task { [weak self] in
            let file = await Self.fetch(track,ext:ext,store:store,session:session)
            guard !Task.isCancelled, let self, self.loading == track.id else { return }
            self.loading = nil
            if let file { await CacheKeeper.shared.tidy(store,playing:file) }
            done()
        }
    }

    private nonisolated static func fetch(_ track: Track,ext: String,store: MediaStore,session: URLSession) async -> URL? {
        let room = await CacheKeeper.shared.room(store)
        guard room > 2_000_000, ["mp3","flac","m4a","aac"].contains(ext) else { return nil }
        do {
            let url: URL
            if let direct = StreamQuality.url(for:track,expensive:false) { url = direct } else { var wanted = track; wanted.ext = ext; url = try await MusicProviders.stream(wanted) }
            guard url.scheme == "https" else { return nil }
            var ask = URLRequest(url:url,timeoutInterval:12)
            ask.httpMethod = "HEAD"
            if let (_,head) = try? await session.data(for:ask), head.expectedContentLength > Int64(room) { return nil }
            let (temporary,reply) = try await session.download(for:URLRequest(url:url,timeoutInterval:20))
            defer { try? FileManager.default.removeItem(at:temporary) }
            let size = try temporary.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
            guard let http = reply as? HTTPURLResponse, StreamCatalog.completeAudio(http,bytes:size), size > 50_000, size <= room else { return nil }
            return try AudioCache.shared.keep(temporary,for:track,ext:ext)
        } catch { return nil }
    }
}
