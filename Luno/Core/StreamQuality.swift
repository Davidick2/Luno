import Foundation

/// Which copy of an open recording to stream. Only sources that really offer two copies are affected:
/// the Internet Archive and Jamendo keep an MP3 next to the FLAC original. Downloads always take the original.
enum StreamQuality: String, CaseIterable {
    case lossless = "Lossless", high = "Висока"

    static let wifiKey = "luno.quality.wifi"
    static let mobileKey = "luno.quality.mobile"

    var note: String {
        switch self {
        case .lossless: return "FLAC, без втрат. Близько 30 МБ на пісню."
        case .high: return "MP3. Близько 7 МБ на пісню, швидше починає грати."
        }
    }

    static func chosen(expensive: Bool,in defaults: UserDefaults = .standard) -> StreamQuality {
        // Without a choice: the best sound on Wi-Fi, the light copy on mobile data.
        defaults.string(forKey:expensive ? mobileKey : wifiKey).flatMap(StreamQuality.init) ?? (expensive ? .high : .lossless)
    }

    /// The format that will really be asked for.
    static func format(for track: Track,expensive: Bool,in defaults: UserDefaults = .standard) -> String {
        if OpenJamendo.owns(track) { return track.ext == "flac" && chosen(expensive:expensive,in:defaults) == .lossless ? "flac" : "mp3" }
        return (url(for:track,expensive:expensive,in:defaults)?.pathExtension ?? track.ext).lowercased()
    }

    static func url(for track: Track,expensive: Bool,in defaults: UserDefaults = .standard) -> URL? {
        guard chosen(expensive:expensive,in:defaults) == .high, let light = track.lightURL else { return track.directURL }
        return light
    }
}
