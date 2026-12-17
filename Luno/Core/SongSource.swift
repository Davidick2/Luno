import Foundation

/// Where the whole sound of a catalogue song comes from, written as "audius:G0wyE" or "jamendo:214".
/// Every source in the bundled list answered with real audio bytes before it got there.
struct SongSource: Equatable, Sendable {
    enum Service: String, Sendable, CaseIterable { case audius, jamendo }
    let service: Service
    let id: String
    var text: String { service.rawValue + ":" + id }
    var page: String { service == .jamendo ? "https://www.jamendo.com/track/" + id : "https://audius.co/embed/track/" + id }
    /// A steady number for lists. Deezer's numbers are positive, these are negative.
    var number: Int {
        if service == .jamendo { return -(Int(id) ?? 0) }
        let letters = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        return id.reduce(0) { $0 &* 63 &- ((letters.firstIndex(of:$1) ?? 0) + 1) }
    }

    init?(_ text: String?) {
        guard let parts = text?.split(separator:":",omittingEmptySubsequences:false), parts.count == 2,
              let service = Service(rawValue:String(parts[0])) else { return nil }
        let id = String(parts[1])
        guard (1...32).contains(id.utf8.count), id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              service == .audius || OpenJamendo.valid(id) else { return nil }
        self.service = service
        self.id = id
    }

    /// The stream for the own engine. Only public names enter it, the address is asked for at the start.
    func track(for song: SongReference) -> Track {
        var item = Track(id:service.rawValue + "-" + id,title:song.title,artist:song.artist)
        item.streamID = id
        item.duration = song.seconds
        item.artworkURL = song.artwork(large:true)
        switch service {
        case .audius:
            item.streamSource = "Audius"
            item.ext = "mp3"
        case .jamendo:
            item.streamSource = OpenJamendo.source
            item.ext = "flac"
            item.webURL = URL(string:page)
        }
        return item
    }

    var enabled: Bool { OpenSources.enabled(service == .audius ? "Audius" : OpenJamendo.source) }
}

/// Open sources the listener switched off in the settings are neither searched nor played.
enum OpenSources {
    static let key = "luno.sources.off"
    static func off(_ defaults: UserDefaults = .standard) -> Set<String> { Set(defaults.stringArray(forKey:key) ?? []) }
    static func enabled(_ name: String,in defaults: UserDefaults = .standard) -> Bool { !off(defaults).contains(name) }
    static func set(_ name: String,_ on: Bool,in defaults: UserDefaults = .standard) {
        var all = off(defaults)
        if on { all.remove(name) } else { all.insert(name) }
        defaults.set(all.sorted(),forKey:key)
    }
}

/// `ready` has whole sound, `missing` was looked for without success, `unknown` was not looked for yet.
enum SourceState: Sendable { case ready, missing, unknown }

/// Remembers for every catalogue song which permitted source has it, or that none did. Names and lists never change here.
@MainActor final class SourceBook: ObservableObject {
    static let shared = SourceBook()

    struct Entry: Codable {
        var track: Track?
        var date: Date
    }

    @Published private(set) var entries: [String:Entry]
    private let file: URL?
    private var saving: Task<Void,Never>?

    init(file: URL? = URL.applicationSupportDirectory.appendingPathComponent("Luno/sources-v1.json")) {
        self.file = file
        entries = file.flatMap { try? Data(contentsOf:$0) }.flatMap { try? JSONDecoder().decode([String:Entry].self,from:$0) } ?? [:]
    }

    func track(_ song: SongReference) -> Track? {
        guard let track = entries[song.key]?.track, Recording.compatible(song.seconds,track.duration) || track.duration == 0,
              OpenSources.enabled(track.source) else { return nil }
        return track
    }

    func state(_ song: SongReference,now: Date = Date()) -> SourceState {
        if SongSource(song.open)?.enabled == true { return .ready }
        guard let entry = entries[song.key] else { return song.unavailable == true ? .missing : .unknown }
        if track(song) != nil { return .ready }
        // New recordings appear, so an old "nothing" is asked again.
        return entry.track == nil && now.timeIntervalSince(entry.date) < 14 * 86_400 ? .missing : .unknown
    }

    /// The listener asks to look once more.
    func forget(_ song: SongReference) { entries[song.key] = nil }

    func remember(_ track: Track?,for song: SongReference,now: Date = Date()) {
        guard !song.key.isEmpty else { return }
        entries[song.key] = Entry(track:track,date:now)
        if entries.count > 4000 { for old in entries.sorted(by:{ $0.value.date < $1.value.date }).prefix(500) { entries[old.key] = nil } }
        guard let file, saving == nil else { return }
        // A search through a whole playlist writes the file only now and then.
        saving = Task { [weak self] in
            try? await Task.sleep(for:.seconds(2))
            guard let self else { return }
            self.saving = nil
            self.write(to:file)
        }
    }

    private func write(to file: URL) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try? data.write(to:file,options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
    }
}
