import CoreTransferable
import Foundation
import UniformTypeIdentifiers

/// The listener's own recordings (files, own server, Google Drive), ready to be compared with hundreds of playlist songs at once.
/// A version is never swapped: "Song (Slowed)" and "Song" are two recordings, so the whole title and the length have to fit.
struct OwnBook: Sendable {
    private var titles = [String:[Track]]()
    /// Artist and title in one word, for files without tags and names in the wrong order.
    private var whole = [String:[Track]]()
    private var codes = [String:[Track]]()
    private var lengths = [Int:[Track]]()
    let count: Int

    init(_ tracks: [Track]) {
        count = tracks.count
        for track in tracks {
            titles[LyricMatch.titleKey(track.title),default:[]].append(track)
            whole[LyricMatch.titleKey(track.artist == FileTags.nobody ? track.title : track.artist + " " + track.title),default:[]].append(track)
            if let code = Self.code(track.isrc) { codes[code,default:[]].append(track) }
            if track.duration > 0 { lengths[Int(track.duration),default:[]].append(track) }
        }
    }

    /// "US-UG1-19-04206" and "usug11904206" are one code.
    static func code(_ text: String?) -> String? {
        guard let text else { return nil }
        let clean = text.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return clean.range(of:"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$",options:.regularExpression) == nil ? nil : clean
    }

    /// Every fitting recording, the best quality first.
    func matches(_ song: SongReference) -> [Track] {
        guard count > 0 else { return [] }
        var found = [Track]()
        // The same code is the same recording. A shop may cut the silence at the end.
        if let code = Self.code(song.isrc) {
            found = (codes[code] ?? []).filter { song.seconds == 0 || $0.duration == 0 || abs($0.duration - song.seconds) <= 12 }
        }
        if found.isEmpty {
            found = (titles[LyricMatch.titleKey(song.title)] ?? []).filter { fits($0,song) && LyricMatch.sameArtist($0.artist,song.artist) }
        }
        if found.isEmpty, song.seconds > 0 {
            // A file without tags is called "Artist - Song" or "Song - Artist".
            let people = LyricMatch.names(song.artist).prefix(4)
            for name in people where found.isEmpty {
                for text in [name + " " + song.title,song.title + " " + name] {
                    found += (whole[LyricMatch.titleKey(text)] ?? []).filter { fits($0,song) }
                }
            }
        }
        if found.isEmpty, song.seconds > 0 {
            // Another alphabet: "Жить в кайф" and "Zhit v kayf".
            let place = Int(song.seconds), other = !LyricMatch.cyrillic(song.title)
            for second in (place - 4)...(place + 4) {
                found += (lengths[second] ?? []).filter { LyricMatch.cyrillic($0.title) == other && fits($0,song) &&
                    LyricMatch.title($0.title,song.title) && LyricMatch.sameArtist($0.artist,song.artist) }
            }
        }
        return found.sorted { SongIndex.prefer($0,to:$1) }
    }

    private func fits(_ track: Track,_ song: SongReference) -> Bool { Recording.compatible(song.seconds,track.duration) }

    // MARK: The last pool is kept

    private static let lock = NSLock()
    nonisolated(unsafe) private static var last: (mark: Int,book: OwnBook)?

    /// Views ask with the same files again and again.
    static func of(_ tracks: [Track]) -> OwnBook {
        var hasher = Hasher()
        for track in tracks { hasher.combine(track.id); hasher.combine(track.title); hasher.combine(track.artist); hasher.combine(track.duration); hasher.combine(track.audio.rank); hasher.combine(track.local) }
        let mark = hasher.finalize()
        if let known = lock.withLock({ last?.mark == mark ? last?.book : nil }) { return known }
        let book = OwnBook(tracks)
        lock.withLock { last = (mark,book) }
        return book
    }
}

/// How much of the playlists can really be played, and what the last change of the sources brought.
@MainActor final class PlaylistAudit: ObservableObject {
    static let shared = PlaylistAudit()
    static let key = "luno.audit.ready"

    struct Count: Equatable, Sendable {
        var total = 0
        var ready = 0
        var missing: Int { total - ready }
    }

    /// New sources since the check before, by playlist. Empty once the listener saw a later check.
    @Published private(set) var fresh = [String:Int]()
    @Published private(set) var counts = [String:Count]()
    @Published private(set) var all = Count()
    @Published private(set) var freshTotal = 0
    @Published private(set) var date: Date?
    private var known: Set<String>
    private let defaults: UserDefaults?

    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        known = Set(defaults?.stringArray(forKey:Self.key) ?? [])
    }

    /// Songs are told apart by name and length, so the slowed version counts for itself.
    nonisolated static func name(_ song: SongReference) -> String { song.key + "|\(Int(song.seconds))" }

    func review(_ lists: [ReferenceList],ready: (SongReference) -> Bool) {
        var now = Set<String>(), checked = [String:Bool](), part = [String:Count](), new = [String:Int]()
        for list in lists {
            var count = Count(total:list.tracks.count)
            for song in list.tracks {
                let name = Self.name(song), good = checked[name] ?? ready(song)
                checked[name] = good
                guard good else { continue }
                count.ready += 1
                now.insert(name)
                if !known.contains(name) { new[list.id.absoluteString,default:0] += 1 }
            }
            part[list.id.absoluteString] = count
        }
        counts = part
        all = Count(total:checked.count,ready:now.count)
        date = Date()
        guard now != known else { return }
        let added = now.subtracting(known).count
        // A server that sleeps takes songs away for a while. That is no news.
        if added > 0 { fresh = new; freshTotal = added }
        known.formUnion(now)
        defaults?.set(known.sorted(),forKey:Self.key)
    }
}

/// Songs without a source as a file for a shop, for a friend or for the own list.
struct MissingSongs: Sendable {
    let name: String
    let songs: [SongReference]

    private static func cell(_ text: String) -> String {
        // A table program must never read a title as a formula.
        let safe = text.first.map { "=+-@".contains($0) } == true ? "'" + text : text
        return "\"" + safe.replacingOccurrences(of:"\"",with:"\"\"") + "\""
    }

    /// The part of the title that makes it another recording.
    static func version(_ title: String) -> String {
        let words = SongCatalog.split(title)
        guard let first = words.firstIndex(where:{ SongCatalog.edits.contains($0) }) else { return "Оригінал" }
        if let part = title.range(of:" - ",options:.backwards), SongCatalog.split(String(title[part.upperBound...])).contains(where:{ SongCatalog.edits.contains($0) }) {
            return String(title[part.upperBound...])
        }
        if let open = title.lastIndex(where:{ $0 == "(" || $0 == "[" }) { return String(title[title.index(after:open)...].prefix { $0 != ")" && $0 != "]" }) }
        return words[max(0,first - 1)...].joined(separator:" ")
    }

    var csv: String {
        let head = ["Назва","Виконавець","Альбом","Тривалість","ISRC","Версія","Посилання"]
        let rows = songs.map { song in
            [song.title,song.artist,song.album ?? "",song.seconds.clock,song.isrc ?? "",Self.version(song.title),
             song.url.map { $0.absoluteString.components(separatedBy:"?")[0] } ?? ""]
        }
        return "\u{FEFF}" + ([head] + rows).map { $0.map(Self.cell).joined(separator:",") }.joined(separator:"\r\n") + "\r\n"
    }

    var text: String {
        ([name + ": без аудіоджерела \(songs.count)",""] + songs.map { "\($0.artist) - \($0.title) (\($0.seconds.clock))" }).joined(separator:"\r\n") + "\r\n"
    }

    func file(_ ending: String) throws -> URL {
        let safe = name.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }.trimmingCharacters(in:.whitespaces)
        let folder = URL.temporaryDirectory.appendingPathComponent("LunoExport",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let url = folder.appendingPathComponent("Luno - " + (safe.isEmpty ? "плейлист" : safe) + " - без джерела." + ending)
        try Data((ending == "csv" ? csv : text).utf8).write(to:url,options:.atomic)
        return url
    }

    struct Table: Transferable {
        let list: MissingSongs
        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(exportedContentType:.commaSeparatedText) { SentTransferredFile(try $0.list.file("csv")) }
        }
    }
    struct Plain: Transferable {
        let list: MissingSongs
        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(exportedContentType:.plainText) { SentTransferredFile(try $0.list.file("txt")) }
        }
    }
}
