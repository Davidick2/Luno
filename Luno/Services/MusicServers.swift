import Foundation

// Only connected private servers take part. Each checks its own account and credentials.
struct MusicServers: Equatable, Sendable {
    let jellyfin: String?
    let subsonic: String?
    var connected: Bool { jellyfin != nil || subsonic != nil }
    var name: String {
        if jellyfin != nil && subsonic != nil { return "Мої сервери" }
        return subsonic != nil ? "Мій сервер" : "Jellyfin"
    }

    struct Matches: Sendable {
        var tracks = [Track]()
        var failed = [String]()
        var note: String {
            failed.isEmpty ? "" : "Не вдалося перевірити " + failed.sorted().joined(separator:", ") + "."
        }
    }

    func lookup(_ text: String = "", scan keys: Set<String>? = nil) async throws -> Matches {
        let answers = await withTaskGroup(of: (String,[Track]?).self) { group in
            if let jellyfin {
                group.addTask {
                    do {
                        if let keys {
                            return ("Jellyfin",try await JellyfinClient.shared.scanRecordings(scope:jellyfin,keys:keys))
                        }
                        let songs = try await JellyfinClient.shared.search(text)
                        return ("Jellyfin", songs.filter { $0.id.hasPrefix(jellyfin) }.map { Track($0) })
                    } catch { return ("Jellyfin",nil) }
                }
            }
            if let subsonic {
                group.addTask {
                    do {
                        if let keys {
                            return ("Navidrome",try await SubsonicClient.shared.scanRecordings(scope:subsonic,keys:keys))
                        }
                        let songs = try await SubsonicClient.shared.search(text)
                        return ("Navidrome", songs.filter { $0.remoteID?.hasPrefix(subsonic) == true })
                    } catch { return ("Navidrome",nil) }
                }
            }
            var matches = Matches()
            for await (source, items) in group {
                if let items { matches.tracks += items }
                else { matches.failed.append(source) }
            }
            var seen = Set<String>()
            matches.tracks = matches.tracks.filter { seen.insert($0.id).inserted }
                .sorted { ($0.source,$0.title,$0.id) < ($1.source,$1.title,$1.id) }
            return matches
        }
        try Task.checkCancellation()
        return answers
    }

    static func lyrics(id: String) async throws -> LyricSheet {
        if id.hasPrefix("gd:") { throw MediaIssue.missing }
        if id.hasPrefix("sub:") { return try await SubsonicClient.shared.lyrics(for:id) }
        return try await JellyfinClient.shared.lyrics(for:id)
    }
}
