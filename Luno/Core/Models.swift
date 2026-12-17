import Foundation

struct AudioInfo: Codable, Equatable, Sendable {
    var codec: String = ""
    var rate: Int?
    var depth: Int?
    var bitrate: Int?
    var verified = false

    var lossless: Bool { verified && ["FLAC", "ALAC", "PCM"].contains(codec) }
    /// Only a checked stream earns this name: more than 16 bits or more than 48 kHz.
    var hires: Bool { lossless && ((depth ?? 0) > 16 || (rate ?? 0) > 48_000) }

    /// Which of two copies of one song is better. Nothing is promised about an unknown format.
    var rank: Int {
        let name = codec.uppercased(), bits = bitrate ?? 0
        if hires { return 7 }
        if lossless { return 6 }
        if ["FLAC", "ALAC", "PCM"].contains(name) { return 4 }
        if name == "MP3" && bits >= 310_000 || name.hasPrefix("AAC") && bits >= 250_000 { return 3 }
        return 2
    }

    /// For the line under the player controls.
    var short: String {
        if codec.isEmpty { return "Якість невідома" }
        if lossless { return hires ? "Hi-Res Lossless" : "Lossless" }
        guard let bitrate, bitrate > 0 else { return codec }
        return "\(codec) · \(bitrate / 1000) кбіт/с"
    }

    var description: String {
        var parts = [codec.isEmpty ? "Якість невідома" : codec]
        if lossless { parts.append(hires ? "Hi-Res Lossless" : "Lossless") }
        if let depth, depth > 0 { parts.append("\(depth) біт") }
        if let rate, rate > 0 {
            parts.append(String(format: "%g кГц", Double(rate) / 1000))
        }
        if !lossless, let bitrate, bitrate > 0 { parts.append("\(bitrate / 1000) кбіт/с") }
        if !verified && !codec.isEmpty { parts.append("за даними сервера") }
        return parts.joined(separator: " · ")
    }
}

struct Track: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var title: String
    var artist: String
    var album = ""
    var albumArtist: String?
    var trackNumber: Int?
    var discNumber: Int?
    var duration = 0.0
    var audio = AudioInfo()
    var fileName: String?
    // Reference only. No audio, account credentials or temporary asset URL is persisted.
    var deviceSongID: UInt64?
    var remoteID: String?
    var serverCoverID: String?
    var isSubsonic: Bool { remoteID?.hasPrefix("sub:") == true }
    /// A file in the listener's own Google Drive folder.
    var isDrive: Bool { remoteID?.hasPrefix("gd:") == true }
    /// The international code of the recording, if the file or the server names it.
    var isrc: String?
    var ext = ""
    var canDownload = false
    var hasArt = false
    // Optional so an existing v1 library (including a queued track) decodes without migration.
    var directURL: URL?
    /// A smaller copy of the same recording, if the source keeps one.
    var lightURL: URL?
    var streamID: String?
    var streamSource: String?
    var artworkURL: URL?
    var webURL: URL?
    /// False when the source did not confirm that the account belongs to the artist.
    var official: Bool?
    /// A radio station: it has no length, no place to seek and nothing to save.
    var live: Bool?
    var isPublicStream: Bool { streamID != nil && remoteID == nil }
    var source: String { deviceSongID != nil ? "Музика на iPhone" : streamSource ?? (remoteID == nil ? "Файли" : (isSubsonic ? "Мій сервер" : isDrive ? "Google Drive" : "Jellyfin")) }
    var networkSource: Bool { remoteID != nil || isPublicStream || directURL != nil }
    var local: Bool { fileName != nil || deviceSongID != nil }

    init(id: String = UUID().uuidString, title: String, artist: String) {
        self.id = id
        self.title = title
        self.artist = artist
    }

    init(_ song: JellyfinSong) {
        self.init(id: "jf-" + song.id, title: song.title, artist: song.artist)
        album = song.album
        albumArtist = song.albumArtist
        trackNumber = song.trackNumber
        discNumber = song.discNumber
        duration = song.duration.isFinite ? max(0, song.duration) : 0
        audio = AudioInfo(codec: song.codec?.uppercased() ?? "", rate: song.sampleRate,
                          depth: song.bitDepth, bitrate: song.bitRate)
        remoteID = song.id
        ext = song.fileExtension
        canDownload = song.canDownload
    }
}

struct Playlist: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var tracks: [String] = []
}

struct QueueEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var track: String
}

enum LoopMode: Int, Codable, CaseIterable {
    case off, all, one
    var label: String {
        switch self {
        case .off: return "Без повтору"
        case .all: return "Повторити чергу"
        case .one: return "Повторити трек"
        }
    }
}

struct PlayQueue: Codable, Equatable {
    var entries: [QueueEntry] = []
    var cursor = 0
    var mode: LoopMode = .off
    var seconds: Double = 0
    // Optional for v1–2.6. Use occurrence IDs, not song IDs, when restoring a shuffle.
    private(set) var originalUpcoming: [UUID]?
    var shuffled: Bool { originalUpcoming != nil }
    var canShuffle: Bool { shuffled || entries.count - cursor > 2 }
    var shuffleLabel: String { shuffled ? "Відновити порядок решти" : "Перемішати решту" }
    var current: QueueEntry? { entries.indices.contains(cursor) ? entries[cursor] : nil }

    mutating func replace(_ tracks: [String], start: Int, shuffled: Bool = false) {
        originalUpcoming = nil
        entries = tracks.map { QueueEntry(track: $0) }
        cursor = entries.indices.contains(start) ? start : 0
        seconds = 0
        if shuffled, entries.count > 1 {
            let first = entries.remove(at:cursor)
            originalUpcoming = entries.map(\.id)
            entries.shuffle()
            entries.insert(first,at:0)
            cursor = 0
        }
    }

    mutating func enqueue(_ id: String, next: Bool) {
        let index = next && entries.indices.contains(cursor) ? cursor + 1 : entries.count
        let entry = QueueEntry(track: id)
        entries.insert(entry, at: index)
        if next { originalUpcoming?.insert(entry.id, at: 0) }
        else { originalUpcoming?.append(entry.id) }
    }

    mutating func toggleShuffle() {
        let start = entries.indices.contains(cursor) ? cursor + 1 : entries.count
        if let original = originalUpcoming {
            var rank = [UUID: Int]()
            for (index, id) in original.enumerated() { rank[id] = index }
            // Keep the part already played unchanged, including the current occurrence.
            entries[start...].sort { (rank[$0.id] ?? -1) < (rank[$1.id] ?? -1) }
            originalUpcoming = nil
        } else if entries.count - start > 1 {
            let ids = entries[start...].map(\.id)
            originalUpcoming = ids
            entries[start...].shuffle()
            if entries[start...].map(\.id) == ids { entries.swapAt(start, start + 1) }
        }
    }

    mutating func edit(_ change: (inout [QueueEntry]) -> Void) {
        if !entries.indices.contains(cursor) { cursor = 0; seconds = 0 }
        let old = current?.id
        let previous = entries
        change(&entries)
        if originalUpcoming != nil, entries != previous {
            let kept = Set(entries.map(\.id))
            // A manual reorder becomes the new ordering. Deletion alone is reversible.
            if previous.filter({ kept.contains($0.id) }) != entries { originalUpcoming = nil }
            else { originalUpcoming?.removeAll { !kept.contains($0) } }
        }
        if let old, let index = entries.firstIndex(where: { $0.id == old }) {
            cursor = index
        } else {
            let remaining = Set(entries.map(\.id))
            let next = previous.dropFirst(min(previous.count, max(0, cursor) + 1))
                .first { remaining.contains($0.id) }
            cursor = next.flatMap { entries.firstIndex(of: $0) } ?? max(0, min(entries.count - 1, cursor))
            seconds = 0
        }
    }

    func destination(forward: Bool, ended: Bool, playable: (String) -> Bool) -> Int? {
        let flags: [UInt8] = entries.map { playable($0.track) ? 1 : 0 }
        let result = luno_step(flags, Int32(flags.count), Int32(cursor),
                               forward ? 1 : -1, Int32(mode.rawValue), ended ? 1 : 0)
        return result < 0 ? nil : Int(result)
    }

    mutating func restore(library: [String: Track], playable: (String) -> Bool) {
        edit { $0.removeAll { library[$0.track] == nil } }
        let flags: [UInt8] = entries.map { playable($0.track) ? 1 : 0 }
        let result = Int(luno_restore(flags, Int32(flags.count), Int32(cursor)))
        if result >= 0 && result != cursor { cursor = result; seconds = 0 }
        seconds = luno_position(seconds, current.flatMap { library[$0.track]?.duration } ?? 0)
    }
}

enum Appearance: String, Codable, CaseIterable {
    case dark = "Темна", light = "Світла", system = "Системна"
}

struct LibraryState: Codable {
    var checkpointID: UUID?
    var weeklyPlays: [String:[String:Int]]?
    mutating func recordListen(_ id:String, at date:Date) {
        let calendar = Calendar(identifier:.iso8601)
        let key = String(format:"%04d-W%02d",calendar.component(.yearForWeekOfYear,from:date),calendar.component(.weekOfYear,from:date))
        var stats = weeklyPlays ?? [:]
        stats[key,default:[:]][id,default:0] += 1
        for old in stats.keys.sorted().dropLast(12) { stats.removeValue(forKey:old) }
        weeklyPlays = stats
    }
    var tracks: [String: Track] = [:]
    var order: [String] = []
    var recent: [String] = []
    var played: Set<String> = []
    var likes: Set<String> = []
    var playlists: [Playlist] = []
    var queue = PlayQueue()
    var offline = false
    var appearance: Appearance = .dark
    var accent = "1ED760"
    var adaptive = false

    mutating func add(_ track: Track) {
        if !order.contains(track.id) { order.insert(track.id, at: 0) }
        tracks[track.id] = track
    }

    // Only repair relationships in memory. Loading must not overwrite the original file.
    mutating func validateReferences() throws {
        guard tracks.allSatisfy({ !$0.key.isEmpty && $0.key == $0.value.id }) else { throw MediaIssue.locked }
        let known = Set(tracks.keys)
        var seen = Set<String>()
        order.removeAll { !known.contains($0) || !seen.insert($0).inserted }
        recent.removeAll { !known.contains($0) }
        played.formIntersection(known)
        likes.formIntersection(known)
        var playlistIDs = Set<UUID>()
        for i in playlists.indices {
            if !playlistIDs.insert(playlists[i].id).inserted { playlists[i].id = UUID() }
            playlists[i].tracks.removeAll { !known.contains($0) }
        }
        var entries = Set<UUID>()
        queue.edit { rows in
            for i in rows.indices where !entries.insert(rows[i].id).inserted {
                rows[i].id = UUID()
            }
        }
    }

    mutating func pruneTransientTracks() {
        let kept = Set(order).union(queue.entries.map(\.track))
        tracks = tracks.filter { kept.contains($0.key) }
    }

    mutating func remember(_ id: String) {
        played.insert(id)
        recent.removeAll { $0 == id }
        recent.insert(id, at: 0)
        recent = Array(recent.prefix(40))
    }
}

extension Double {
    var clock: String {
        guard isFinite && self >= 0 && self < 1e9 else { return "–:––" }
        let value = Int(self)
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}
