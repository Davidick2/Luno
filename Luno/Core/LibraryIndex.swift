import Foundation

struct LibraryGroup: Identifiable {
    struct Key: Hashable {
        let title: String
        let owner: String
    }
    let id: Key
    let name: String
    let owner: String
    let songs: [Track]

    static func sections(_ items: [Track], albums: Bool) -> [LibraryGroup] {
        let whitespace = CharacterSet.whitespacesAndNewlines
        func artist(_ track: Track) -> String {
            let artist = track.artist.trimmingCharacters(in:whitespace)
            return artist.isEmpty ? "Невідомий виконавець" : artist
        }
        func title(_ track: Track) -> String {
            if !albums { return artist(track) }
            let album = track.album.trimmingCharacters(in:whitespace)
            return album.isEmpty ? "Без альбому" : album
        }
        func owner(_ track: Track) -> String {
            guard albums else { return "" }
            let credit = track.albumArtist?.trimmingCharacters(in:whitespace) ?? ""
            return credit.isEmpty ? artist(track) : credit
        }
        let groups = Dictionary(grouping:items) { track in
            Key(title:title(track).lowercased(),owner:owner(track).lowercased())
        }
        return groups.compactMap { key, records -> LibraryGroup? in
            guard let first = records.first else { return nil }
            let songs = albums ? records.sorted {
                let left = max(1,$0.discNumber ?? 1)
                let right = max(1,$1.discNumber ?? 1)
                if left != right { return left < right }
                return ($0.trackNumber ?? Int.max) < ($1.trackNumber ?? Int.max)
            } : records
            return LibraryGroup(id:key,name:title(first),owner:owner(first),songs:songs)
        }.sorted { lhs,rhs in
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order == .orderedSame { return lhs.owner.localizedStandardCompare(rhs.owner) == .orderedAscending }
            return order == .orderedAscending
        }
    }

    static func matching(_ items: [Track], query: String) -> [Track] {
        let words = query.split(whereSeparator:\.isWhitespace).map(String.init)
        guard !words.isEmpty else { return items }
        return items.filter { track in
            let fields = [track.title, track.artist, track.album, track.albumArtist ?? ""]
            return words.allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
        }
    }
}
