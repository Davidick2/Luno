import Foundation
import SwiftUI

/// The listener's own collection on a computer at home, reached through Navidrome or any other OpenSubsonic server.
/// It stands before the open sources and needs an account, so it is not in `MusicProviders.all`.
/// The engine reads the original files through `JellyfinStream`: an address with a login never leaves the loader.
struct NavidromeProvider: MusicProvider {
    let name = "Мій сервер"
    let quality = "Оригінал без перекодування"
    let terms = "Твоя власна колекція на комп’ютері"
    let client: SubsonicClient
    init(_ client: SubsonicClient = .shared) { self.client = client }

    func owns(_ track: Track) -> Bool { track.isSubsonic }
    func search(_ text: String) async throws -> [Track] { try await client.search(text) }
    func stream(_ track: Track) async throws -> URL { throw MediaIssue.unsupported }
    func open(_ track: Track) async throws -> JellyfinStream {
        guard owns(track), let id = track.remoteID else { throw SubsonicIssue.account }
        return try await client.stream(for:id,fileExtension:track.ext)
    }
    func artwork(_ track: Track) async throws -> Data { try await picture(track,size:900) }
    func picture(_ track: Track,size: Int) async throws -> Data {
        guard owns(track), let id = track.remoteID else { throw SubsonicIssue.account }
        return try await client.artwork(for:id,cover:track.serverCoverID,size:size)
    }
}

/// The sound and the sleeves of the listener's Google Drive folder, next to Navidrome.
struct DriveProvider: MusicProvider {
    let name = "Google Drive"
    let quality = "Оригінал без перекодування"
    let terms = "Твої власні файли"
    func owns(_ track: Track) -> Bool { track.isDrive }
    func search(_ text: String) async throws -> [Track] {
        let words = Recording.words(text).split(separator:" ").map(String.init), all = await ServerIndex.drive.tracks
        return words.isEmpty ? [] : ServerLibrary.select(all,words)
    }
    func stream(_ track: Track) async throws -> URL { throw MediaIssue.unsupported }
    func open(_ track: Track) async throws -> JellyfinStream {
        guard owns(track) else { throw DriveIssue.signedOut }
        return try await DriveClient.shared.stream(track)
    }
    func artwork(_ track: Track) async throws -> Data {
        guard owns(track) else { throw DriveIssue.signedOut }
        return try await DriveClient.shared.artwork(track)
    }
}

/// The list of everything on the own server or in the own Drive folder. Only names are kept on the iPhone, never sound and never a password.
@MainActor final class ServerIndex: ObservableObject {
    typealias Load = @Sendable (String,[Track],Bool,@escaping @Sendable (Int) -> Void) async throws -> SourcePart
    static let shared = ServerIndex()
    static let drive = ServerIndex(file:URL.applicationSupportDirectory.appendingPathComponent("Luno/drive-v1.json"),life:3600,
                                   silence:DriveIssue.unavailable.localizedDescription) { scope,known,fresh,progress in
        try await DriveClient.shared.catalogue(scope:scope,known:known,fresh:fresh,progress:progress)
    }

    struct Saved: Codable {
        var scope: String
        var date: Date
        var tracks: [Track]
    }

    @Published private(set) var tracks = [Track]()
    @Published private(set) var date: Date?
    @Published private(set) var syncing = false
    @Published private(set) var count = 0
    @Published private(set) var problem: String?
    private(set) var scope: String?
    private var keys = [String:[Track]]()
    private var book = OwnBook([])
    private var silentUntil: Date?
    private var work: Task<Void,Never>?
    /// Only the newest reading may change the list.
    private var round = 0
    private let file: URL?
    private let life: Double
    private let silence: String
    private let read: Load

    init(file: URL?,life: Double,silence: String,read: @escaping Load) {
        self.file = file
        self.life = life
        self.silence = silence
        self.read = read
    }

    convenience init(file: URL? = URL.applicationSupportDirectory.appendingPathComponent("Luno/server-v1.json"),client: SubsonicClient = .shared) {
        self.init(file:file,life:43_200,silence:SubsonicIssue.unavailable.localizedDescription) { scope,_,_,progress in
            SourcePart(tracks:try await client.catalogue(scope:scope,progress:progress))
        }
    }

    /// Called when an account appears, changes or goes.
    func attach(_ scope: String?) {
        guard scope != self.scope else { return }
        work?.cancel()
        work = nil
        round += 1
        syncing = false
        problem = nil
        silentUntil = nil
        self.scope = scope
        guard let scope else {
            show([],nil)
            if let file { try? FileManager.default.removeItem(at:file) }
            return
        }
        let saved = file.flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode(Saved.self,from:$0) }
        if let saved, saved.scope == scope { show(saved.tracks,saved.date) } else { show([],nil) }
    }

    private func show(_ rows: [Track],_ date: Date?) {
        // Lists that were kept before 2.18 do not know yet that a song from Drive can be saved.
        let list = rows.map { row in
            var row = row
            if row.isDrive { row.canDownload = true }
            return row
        }
        tracks = list
        self.date = date
        count = list.count
        keys = Dictionary(grouping:list) { SongIndex.recordingKey($0.artist,$0.title) }
        book = OwnBook(list)
    }

    var old: Bool { date.map { Date().timeIntervalSince($0) > life } ?? true }
    func track(_ id: String) -> Track? { tracks.first { $0.id == id } }

    func sync() {
        guard scope != nil, !syncing else { return }
        work = Task { [weak self] in await self?.load() }
    }

    /// Another folder was chosen: the songs of the old one go at once, also when they are being read right now.
    func restart() {
        work?.cancel()
        round += 1
        syncing = false
        silentUntil = nil
        show([],nil)
        if let file { try? FileManager.default.removeItem(at:file) }
        sync()
    }

    func load() async {
        guard let scope, !syncing, !Task.isCancelled else { return }
        round += 1
        let mine = round
        syncing = true
        problem = nil
        defer { if round == mine { syncing = false } }
        do {
            var more = true, first = true
            while more {
                let part = try await read(scope,tracks,first) { number in
                    Task { @MainActor [weak self] in if self?.syncing == true, self?.round == mine { self?.count = number } }
                }
                guard !Task.isCancelled, round == mine else { return }
                let list = part.tracks
                more = part.more
                first = false
                // A half-read folder stays "old", so the next start goes on with it.
                let now = more ? Date.distantPast : Date()
                show(list,now)
                silentUntil = nil
                guard let file else { continue }
                let saved = Saved(scope:scope,date:now,tracks:list)
                await Task.detached(priority:.utility) {
                    guard let data = try? JSONEncoder().encode(saved) else { return }
                    try? FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
                    try? data.write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
                }.value
            }
        } catch {
            guard !Task.isCancelled, round == mine else { return }
            // The old list stays: the computer may only be asleep.
            count = tracks.count
            problem = (error as? SubsonicIssue)?.localizedDescription ?? (error as? DriveIssue)?.localizedDescription ?? silence
        }
    }

    /// The best copy of a song on the server. Nothing while the server does not answer.
    func match(_ song: SongReference,now: Date = Date()) -> Track? {
        guard !tracks.isEmpty, silentUntil.map({ $0 < now }) ?? true else { return nil }
        let people = [song.artist,Recording.lead(song.artist)], titles = [song.title,SongCatalog.base(song.title)]
        for artist in people {
            for title in titles {
                let found = (keys[SongIndex.recordingKey(artist,title)] ?? []).filter { Recording.compatible(song.seconds,$0.duration) }
                if let best = found.sorted(by:{ SongIndex.prefer($0,to:$1) }).first { return best }
            }
        }
        return book.matches(song).first
    }

    /// The server did not answer: for two minutes songs go straight to the other sources.
    func rest(_ now: Date = Date()) {
        silentUntil = now.addingTimeInterval(120)
        problem = silence
    }
}

/// All songs of the own server with search, sorted by artist and album.
struct ServerLibrary: View {
    /// The folder in Google Drive instead of the server.
    let drive: Bool
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var index: ServerIndex
    @State private var filter = ""
    @State private var shown = 100
    @State private var found = [Track]()

    init(drive: Bool = false) {
        self.drive = drive
        _index = ObservedObject(wrappedValue:drive ? ServerIndex.drive : ServerIndex.shared)
    }

    /// Songs with all the words, in the order of the albums.
    nonisolated static func select(_ all: [Track],_ words: [String]) -> [Track] {
        var rows = [(key: String,track: Track)]()
        for track in all {
            let text: String = Recording.words([track.title,track.artist,track.album].joined(separator:" "))
            guard words.allSatisfy({ text.contains($0) }) else { continue }
            let owner: String = track.albumArtist ?? track.artist
            let place = String(format:"%03d %05d",track.discNumber ?? 0,track.trackNumber ?? 0)
            rows.append(([owner,track.album,place].joined(separator:"\u{1}"),track))
        }
        rows.sort { $0.key < $1.key }
        return rows.map(\.track)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:14) {
                if drive && model.drive?.folder == nil {
                    Text("Під’єднай папку з музикою на Google Drive у розділі «Музичні джерела».").font(.subheadline).foregroundStyle(.secondary)
                } else if !drive && model.subsonic == nil {
                    Text("Постав Navidrome на свій комп’ютер, і вся твоя колекція гратиме тут без копіювання на iPhone. Звук іде в оригіналі, у фоні й із заблокованим екраном.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    NavigationLink { Form { ServerConnection() }.navigationTitle("Мій сервер") } label: {
                        Label("Під’єднати сервер",systemImage:"server.rack").frame(minHeight:30)
                    }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                } else {
                    HStack {
                        VStack(alignment:.leading,spacing:3) {
                            Text("Пісень \(index.count)").font(.title3.bold())
                            if index.syncing { Text("Синхронізую каталог…").font(.footnote).foregroundStyle(.secondary) }
                            else if let date = index.date, date > .distantPast {
                                Text("Оновлено " + date.formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier:"uk_UA"))))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if index.syncing { ProgressView().frame(width:44,height:44) }
                        else {
                            Button { index.sync() } label: { Image(systemName:"arrow.clockwise").font(.title3).frame(width:44,height:44) }
                                .buttonStyle(.plain).accessibilityLabel("Синхронізувати каталог").disabled(!model.online)
                        }
                    }
                    if let problem = index.problem { Text(problem).font(.footnote).foregroundStyle(.orange) }
                    let page = Array(found.prefix(shown))
                    if !page.isEmpty { StartCollection(items:Array(found.prefix(500)),saving:!drive) }
                    TrackList(items:page)
                    if shown < found.count { Button("Показати ще") { shown += 200 }.buttonStyle(.bordered) }
                    if found.isEmpty, !index.syncing, index.problem == nil {
                        Text(!filter.isEmpty ? "Такої пісні тут немає." : drive ? "У папці «\(model.drive?.folderName ?? "")» поки немає музики. " + DriveShelf.hint(model.drive?.name) :
                            "На сервері поки немає музики. Додай файли в папку Navidrome й онови каталог.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        if filter.isEmpty { Button("Оновити") { index.sync() }.buttonStyle(.bordered).disabled(!model.online) }
                    }
                }
            }.padding(17)
        }
        .background { MusicBackdrop() }
        .navigationTitle(drive ? "Google Drive" : "Мій сервер").navigationBarTitleDisplayMode(.inline)
        .searchable(text:$filter,prompt:"Пісня, виконавець або альбом")
        .task(id:"\(filter)|\(index.date?.timeIntervalSince1970 ?? 0)|\(index.scope ?? "")") {
            let words = Recording.words(filter).split(separator:" ").map(String.init), all = index.tracks
            found = await Task.detached(priority:.userInitiated) { ServerLibrary.select(all,words) }.value
            shown = 100
        }
        .onAppear { if model.online, index.old || index.tracks.isEmpty { index.sync() } }
    }
}

/// A sleeve from the own server. It needs the login, so the usual loader of public pictures cannot fetch it.
struct ServerCover: View {
    let track: Track
    @State private var image: UIImage?
    @MainActor private static let known: NSCache<NSString,UIImage> = {
        let cache = NSCache<NSString,UIImage>()
        cache.countLimit = 200
        return cache
    }()
    private var key: NSString { ((track.serverCoverID ?? track.id) + "|" + String((track.remoteID ?? "").prefix(68))) as NSString }

    var body: some View {
        Group {
            if let picture = image ?? Self.known.object(forKey:key) { Color.clear.aspectRatio(1,contentMode:.fit).overlay { Image(uiImage:picture).resizable().scaledToFill() }.clipped() }
            else { PlainSleeve() }
        }
        .task(id:track.id) {
            image = Self.known.object(forKey:key)
            guard image == nil, let data = try? await NavidromeProvider().picture(track,size:300),
                  let made = await Task.detached(priority:.utility,operation:{ UIImage(data:data)?.preparingForDisplay() }).value, !Task.isCancelled else { return }
            Self.known.setObject(made,forKey:key)
            image = made
        }
    }
}

