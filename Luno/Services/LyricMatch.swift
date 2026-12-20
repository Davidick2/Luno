import Foundation

/// Decides whether a found text belongs to the song on screen. Catalogues write one artist in two
/// alphabets ("Max Korzh", "Макс Корж") and list the guests differently, so names are compared loosely.
/// Titles are not: another song with a similar name must never pass.
enum LyricMatch {
    private static let letters: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ж": "zh", "з": "z", "и": "i", "й": "y", "к": "k", "л": "l",
        "м": "m", "н": "n", "о": "o", "п": "p", "р": "r", "с": "s", "т": "t", "у": "u", "ф": "f", "х": "kh", "ц": "ts", "ч": "ch",
        "ш": "sh", "щ": "shch", "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya", "і": "i", "ї": "yi", "є": "ye", "ґ": "g"]

    /// Stage names whose second spelling is not a letter by letter copy.
    private static let stage = [
        ("max korzh", "макс корж"), ("skryptonite", "скриптонит"), ("eldzhey", "элджей"), ("poshlaya molly", "пошлая молли"),
        ("alyona shvets", "алена швец"), ("aigel", "аигел"), ("endspiel", "эндшпиль"), ("egor kreed", "егор крид"),
        ("feduk", "федук"), ("maybe baby", "мэйби бэйби"), ("morgenshtern", "моргенштерн"), ("macan", "макан"),
        ("basta", "баста"), ("zivert", "зиверт"), ("jony", "джони"), ("timati", "тимати"), ("guf", "гуф"), ("serebro", "серебро"),
        ("t fest", "т фест"), ("kizaru", "кизару"), ("peremotka", "перемотка"), ("okean elzy", "океан ельзи"), ("boombox", "бумбокс")]

    static func cyrillic(_ text: String) -> Bool { text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) } }

    /// Lowercase words in Latin letters: "Жить в кайф" becomes "zhit v kayf".
    static func latin(_ text: String) -> String {
        var out = ""
        for letter in Recording.words(text.precomposedStringWithCanonicalMapping) { out += letters[letter] ?? String(letter) }
        return out.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// A library is compared with a thousand playlist songs at once, so every name is converted only once.
    private static let keys: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 6000
        return cache
    }()

    private static func key(_ text: String, title: Bool = false) -> String {
        let name = ((title ? "t" : "a") + text) as NSString
        if let known = keys.object(forKey: name) { return known as String }
        let value = latin(title ? core(text) : text).replacingOccurrences(of: "x", with: "ks").replacingOccurrences(of: " ", with: "")
        keys.setObject(value as NSString, forKey: name)
        return value
    }

    static func titleKey(_ title: String) -> String {
        let value = key(title, title: true)
        return value.isEmpty ? title.lowercased() : value
    }

    /// The title without guests, producers, "Remastered" and other notes that do not change the words.
    static func core(_ title: String) -> String {
        let notes = [#"(?i)\s*[\[(](?:feat\.?|ft\.?|featuring|with|prod\.?(?:\s+by)?|from)\s+[^()\[\]]+[\])]"#,
                     #"(?i)\s+(?:feat\.?|ft\.?|featuring)\s+[^()\[\]]+$"#,
                     #"(?i)\s*(?:\s[-–—]\s|[\[(])(?:(?!\s[-–—]\s)[^()\[\]])*\b(?:remaster(?:ed)?|soundtrack|(?:single|album|original)\s+(?:version|mix)|explicit|bonus track|from\s+the\s+(?:\w+\s+)?(?:series|film|movie|motion\s+picture|game))\b[^()\[\]]*[\])]?\s*$"#]
        var text = title
        for pattern in notes { text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression) }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return Recording.words(text).isEmpty ? title : text
    }

    static func title(_ found: String, _ wanted: String) -> Bool {
        let a = key(found, title: true), b = key(wanted, title: true)
        if a.isEmpty || b.isEmpty { return found.lowercased() == wanted.lowercased() }
        return a == b || (cyrillic(found) != cyrillic(wanted) && min(a.count, b.count) >= 6 && likeness(a, b) >= 0.85)
    }

    static func names(_ artist: String) -> [String] {
        let split = artist.replacingOccurrences(of: #"(?i)\s*(?:[,;/&×+、]|\s(?:feat\.?|ft\.?|featuring|x|and|with)\s)\s*"#,
                                                with: "\u{1f}", options: .regularExpression)
        return ([artist] + split.split(separator: "\u{1f}").map(String.init)).filter { !Recording.words($0).isEmpty }
    }

    /// The listener's own file is the catalogue song, also when a shop writes "Макс Корж" instead of "Max Korzh"
    /// or names only the main artist. Nobody else may be credited in the file. The caller compares the length.
    static func file(_ track: Track, is song: SongReference) -> Bool {
        guard title(track.title, song.title) else { return false }
        let mine = names(track.artist), theirs = names(song.artist)
        let credited = mine.count > 2 ? Array(mine.dropFirst()) : Array(mine.prefix(1))
        return !credited.isEmpty && credited.allSatisfy { name in theirs.contains { same($0, name) } }
    }

    /// The main artist of one side is credited on the other one. A shop may add or leave out the guests.
    static func sameArtist(_ found: String, _ wanted: String) -> Bool {
        let a = names(found), b = names(wanted)
        func lead(_ all: [String]) -> String? { all.count > 1 ? all[1] : all.first }
        guard let first = lead(a), let second = lead(b) else { return false }
        return same(first, second) || same(found, wanted) || (b.contains { same(first, $0) } && a.contains { same(second, $0) })
    }

    /// One shared artist is enough: the title and the length are compared as well.
    static func artist(_ found: String, _ wanted: String) -> Bool {
        let a = names(found), b = names(wanted)
        return a.contains { left in b.contains { same($0, left) } }
    }

    private static func same(_ left: String, _ right: String) -> Bool {
        let a = key(left), b = key(right)
        if a == b { return true }
        let x = Recording.words(left), y = Recording.words(right)
        if stage.contains(where: { ($0.0 == x && $0.1 == y) || ($0.0 == y && $0.1 == x) }) { return true }
        // Only two alphabets explain different letters. "Luna" never becomes "Luno".
        return cyrillic(left) != cyrillic(right) && min(a.count, b.count) >= 5 && likeness(a, b) >= 0.7
    }

    /// How a Cyrillic and a Latin site may spell this artist.
    static func spellings(_ artist: String) -> [String] {
        let name = Recording.words(artist)
        guard !name.isEmpty else { return [] }
        if let pair = stage.first(where: { $0.0 == name || $0.1 == name }) { return name == pair.0 ? [name, pair.1] : [name, pair.0] }
        if cyrillic(name) { return [name, latin(name)] }
        var text = name
        for (from, to) in [("shch", "щ"), ("zh", "ж"), ("kh", "х"), ("ts", "ц"), ("ch", "ч"), ("sh", "ш"), ("yu", "ю"), ("ya", "я"), ("x", "кс")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        let back: [Character: String] = ["a": "а", "b": "б", "v": "в", "g": "г", "d": "д", "e": "е", "z": "з", "i": "и", "y": "й", "k": "к", "l": "л",
            "m": "м", "n": "н", "o": "о", "p": "п", "r": "р", "s": "с", "t": "т", "u": "у", "f": "ф", "h": "х", "c": "к", "j": "дж", "q": "к", "w": "в"]
        return [name, text.map { back[$0] ?? String($0) }.joined()]
    }

    private static func likeness(_ a: String, _ b: String) -> Double {
        let left = Array(a.prefix(80)), right = Array(b.prefix(80))
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        var row = Array(0...right.count)
        for i in 1...left.count {
            var corner = row[0]
            row[0] = i
            for j in 1...right.count {
                let change = corner + (left[i - 1] == right[j - 1] ? 0 : 1)
                corner = row[j]
                row[j] = min(change, row[j] + 1, row[j - 1] + 1)
            }
        }
        return 1 - Double(row[right.count]) / Double(max(left.count, right.count))
    }

    /// Line times belong to one recording. A slowed version plays the same lines evenly later, and a video may
    /// start with a few more seconds: keep such times, marked as approximate. Drop them for any other length.
    static func fit(_ sheet: LyricSheet, from found: Double, to wanted: Double, variant: Bool = false) throws -> LyricSheet {
        guard sheet.timed else { return sheet }
        guard found > 0, wanted > 0 else { return variant ? try sheet.untimed() : sheet }
        if Recording.compatible(wanted, found) { return sheet }
        let ratio = wanted / found
        guard ratio.isFinite, variant ? (0.6...1.8).contains(ratio) : (0.75...1.34).contains(ratio) else { return try sheet.untimed() }
        var result = variant ? sheet.stretched(ratio) : sheet
        result.approximate = true
        return result
    }
}
