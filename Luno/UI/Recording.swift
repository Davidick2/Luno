import Foundation

/// A catalogue match is a candidate, never proof that two audio signals are identical.
/// Keep edit names (e.g. slowed, live, VIP, instrumental) and every credited artist.
enum Recording {
    static func words(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of:"ё",with:"е")
            .replacingOccurrences(of:"’",with:"").replacingOccurrences(of:"'",with:"")
            .split(whereSeparator:{ !$0.isLetter && !$0.isNumber }).joined(separator:" ")
    }

    /// The first artist without the guests.
    static func lead(_ artist: String) -> String {
        let end = artist.range(of:#"(?i)\s+(?:feat\.?|ft\.?|featuring|&|×|x)\s+|;\s*|,\s+"#,options:.regularExpression)
        return end.map { String(artist[..<$0.lowerBound]) } ?? artist
    }

    static func artist(_ text: String) -> String {
        LRCLib.credits(text).map {
            $0.replacingOccurrences(of:"’",with:"'").split(whereSeparator:\.isWhitespace).joined(separator:" ")
        }.sorted().joined(separator:"\u{1e}")
    }

    static func key(_ artistName: String,_ title: String) -> String {
        let t = words(title)
        return artist(artistName) + "\u{1f}" + (t.isEmpty ? title.lowercased() : t)
    }

    static func compatible(_ expected: Double,_ actual: Double) -> Bool {
        guard expected.isFinite, actual.isFinite, expected >= 0, actual >= 0 else { return false }
        return expected == 0 || (actual > 0 && abs(actual - expected) <= 3)
    }

    static func exact(_ track: Track, for song: SongReference) -> Bool {
        let target = key(song.artist,song.title)
        guard !song.title.isEmpty, !song.artist.isEmpty,
              compatible(song.seconds,track.duration) else { return false }
        if key(track.artist,track.title) == target { return true }
        // An uploader does not become an artist just by using their name in a file name.
        let cleaned = LRCLib.cleaned(track, recoverUpload:false)
        return artist(cleaned.artist) == artist(track.artist.replacingOccurrences(of:" - Topic",with:"")) &&
            key(cleaned.artist,cleaned.title) == target
    }

    static func results(_ items:[Track], targets:[SongReference]) -> [Track] {
        guard !targets.isEmpty else { return items }
        return items.filter { track in targets.contains { exact(track,for:$0) } }
            .sorted { SongIndex.prefer($0,to:$1) }
    }

    static func candidates(_ tracks: [Track], for song: SongReference) -> [Track] {
        var seen = Set<String>()
        return tracks.filter { exact($0,for:song) && seen.insert($0.id).inserted }
            .sorted { SongIndex.prefer($0,to:$1) }
    }
}

extension Track {
    func matchesRecording(_ other: Track) -> Bool {
        let a = LRCLib.cleaned(self,recoverUpload:false), b = LRCLib.cleaned(other,recoverUpload:false)
        // "Song ft. Guest" and "Song" by the same artist are one recording. Other edits are not.
        func plain(_ title: String) -> String {
            title.replacingOccurrences(of:#"(?i)\s+(?:[\[(](?:feat\.?|ft\.?|featuring)\s+[^()\[\]]+[\])]|(?:feat\.?|ft\.?|featuring)\s+[^()\[\]\-–—]+)$"#,
                                       with:"",options:.regularExpression)
        }
        return !a.artist.isEmpty && !a.title.isEmpty &&
            Recording.key(a.artist,plain(a.title)) == Recording.key(b.artist,plain(b.title)) &&
            (a.duration == 0 || b.duration == 0 || Recording.compatible(a.duration,b.duration))
    }
}
