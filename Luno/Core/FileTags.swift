import AVFoundation
import Foundation

/// Container tags enrich library ordering. The decoder remains authoritative for audio quality.
enum FileTags {
    static let nobody = "Невідомий виконавець"

    /// "07. Artist - Song" is how most files without tags are called.
    static func split(_ name: String) -> (artist: String,title: String) {
        var text = name.contains(" ") ? name : name.replacingOccurrences(of:"_",with:" ")
        text = text.replacingOccurrences(of:#"^\s*\d{1,3}(?:\.|\)|\s-)\s+"#,with:"",options:.regularExpression).trimmingCharacters(in:.whitespacesAndNewlines)
        if text.isEmpty { text = name }
        guard let place = text.range(of:#"\s[-–—]\s"#,options:.regularExpression) else { return (nobody,text) }
        let artist = text[..<place.lowerBound].trimmingCharacters(in:.whitespacesAndNewlines)
        let title = text[place.upperBound...].trimmingCharacters(in:.whitespacesAndNewlines)
        return artist.isEmpty || title.isEmpty ? (nobody,text) : (artist,title)
    }

    static func apply(_ tags: [String:String],to base: Track) -> Track {
        var track = base
        if let title = tags["TITLE"] { track.title = title }
        if let artist = tags["ARTIST"] { track.artist = artist }
        if let album = tags["ALBUM"] { track.album = album }
        if let credit = tags["ALBUMARTIST"] { track.albumArtist = credit }
        if let number = tags["TRACKNUMBER"].flatMap(position) { track.trackNumber = number }
        if let disc = tags["DISCNUMBER"].flatMap(position) { track.discNumber = disc }
        if let code = OwnBook.code(tags["ISRC"]) { track.isrc = code }
        return track
    }

    /// Names from the container. What the file does not say stays as it was.
    static func named(_ base: Track,asset: AVURLAsset) async -> Track {
        var track = base
        for field in (try? await asset.load(.commonMetadata)) ?? [] {
            guard let text = try? await field.load(.stringValue), !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { continue }
            switch field.commonKey {
            case .commonKeyTitle: track.title = text
            case .commonKeyArtist: track.artist = text
            case .commonKeyAlbumName: track.album = text
            default: break
            }
        }
        return await enriched(track,asset:asset)
    }

    static func position(_ field: String) -> Int? {
        let first = field.prefix { $0 != "/" }.trimmingCharacters(in:.whitespacesAndNewlines)
        guard first.count <= 5, let value = Int(first), (1...65535).contains(value) else { return nil }
        return value
    }

    static func index(_ data: Data) -> Int? {
        // iTunes trkn and disk contain a reserved word, index and total, in that order.
        guard (6...8).contains(data.count) else { return nil }
        let bytes = data.dropFirst(2)
        let value = Int(bytes[bytes.startIndex]) * 256 + Int(bytes[bytes.startIndex + 1])
        return value > 0 ? value : nil
    }

    static func enriched(_ base:Track, asset:AVURLAsset) async -> Track {
        var track = base
        if base.audio.codec == "FLAC" {
            if let tags = try? flac(asset.url) { track = apply(tags,to:track) }
        } else if let tags = try? await asset.load(.metadata) {
            for field in tags.prefix(1024) {
                guard let id = field.identifier else { continue }
                switch id {
                case .iTunesMetadataAlbumArtist, .id3MetadataBand:
                    if let value = try? await field.load(.stringValue),
                       !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
                       value.utf8.count <= 4096 {
                        track.albumArtist = value
                    }
                case .iTunesMetadataTrackNumber, .iTunesMetadataDiscNumber,
                     .id3MetadataTrackNumber, .id3MetadataPartOfASet:
                    var number: Int?
                    if let value = try? await field.load(.stringValue) { number = position(value) }
                    if number == nil, id == .iTunesMetadataTrackNumber || id == .iTunesMetadataDiscNumber,
                       let bytes = try? await field.load(.dataValue) { number = index(bytes) }
                    if let number {
                        if id == .id3MetadataTrackNumber || id == .iTunesMetadataTrackNumber {
                            track.trackNumber = number
                        } else { track.discNumber = number }
                    }
                case .id3MetadataInternationalStandardRecordingCode:
                    if let value = try? await field.load(.stringValue), let code = OwnBook.code(value) { track.isrc = code }
                default: continue
                }
            }
        }
        if track.artist == "Невідомий виконавець",
           let split = track.title.range(of:" - ") {
            let artist = track.title[..<split.lowerBound].trimmingCharacters(in:.whitespacesAndNewlines)
            let title = track.title[split.upperBound...].trimmingCharacters(in:.whitespacesAndNewlines)
            if !artist.isEmpty, !title.isEmpty {
                track.artist = artist
                track.title = title
            }
        }
        return track
    }

    // RFC 9639 §8.6. Read only the bounded comment block, never audio frames or pictures.
    static func flac(_ url: URL) throws -> [String:String] {
        let handle = try FileHandle(forReadingFrom:url)
        defer { try? handle.close() }
        guard try handle.read(upToCount:4) == Data("fLaC".utf8) else { return [:] }
        for _ in 0..<128 {
            guard let head = try handle.read(upToCount:4), head.count == 4 else { break }
            let size = Int(head[1]) << 16 | Int(head[2]) << 8 | Int(head[3])
            if head[0] & 0x7f == 4 {
                guard size >= 8, size <= 2 * 1024 * 1024,
                      let block = try handle.read(upToCount:size), block.count == size else { break }
                return comments(block)
            }
            if head[0] & 0x80 != 0 { break }
            let next = try handle.offset() + UInt64(size)
            guard next <= 64 * 1024 * 1024 else { break }
            try handle.seek(toOffset:next)
        }
        return [:]
    }

    static func comments(_ block: Data) -> [String:String] {
        var offset = block.startIndex
        func number() -> Int? {
            guard block.endIndex - offset >= 4 else { return nil }
            defer { offset += 4 }
            let low = Int(block[offset]) + 256 * Int(block[offset+1])
            let high = Int(block[offset+2]) + 256 * Int(block[offset+3])
            return low + 65536 * high
        }
        guard let vendor = number(), vendor <= block.endIndex - offset else { return [:] }
        offset += vendor
        guard let count = number(), count <= 4096 else { return [:] }
        var result = [String:String]()
        let fields: Set<String> = ["TITLE","ARTIST","ALBUM","ALBUMARTIST","TRACKNUMBER","DISCNUMBER","ISRC",
                                   "LYRICS","SYNCEDLYRICS","UNSYNCEDLYRICS","UNSYNCEDLYRIC"]
        for _ in 0..<count {
            guard let size = number(), size <= block.endIndex - offset else { return [:] }
            let field = block[offset..<(offset+size)]
            offset += size
            guard let separator = field.prefix(48).firstIndex(of:61) else { continue }
            let key = String(decoding:field[..<separator],as:UTF8.self).uppercased()
                .replacingOccurrences(of:" ",with:"").replacingOccurrences(of:"_",with:"")
            guard fields.contains(key), result[key] == nil else { continue }
            let bytes = field[(separator+1)...]
            let limit = key.contains("LYRIC") ? LyricSheet.maxBytes : 4096
            guard bytes.count <= limit, !bytes.contains(0),
                  let text = String(data:bytes,encoding:.utf8)?.trimmingCharacters(in:.whitespacesAndNewlines),
                  !text.isEmpty else { continue }
            result[key] = text
        }
        return result
    }
}
