import SwiftUI

enum LunoMix {
    static func priority(_ track:Track) -> Int {
        if track.audio.lossless { return 4 }
        if ["FLAC","ALAC","PCM"].contains(track.audio.codec.uppercased()) { return 3 }
        return track.local ? 2 : 1
    }
    static func rank(seed:[Track],history:[Track],favorites:[Track],pool:[Track],name:String) -> [Track] {
        func key(_ t:Track) -> String { (t.artist + "\u{1f}" + t.title).lowercased() }
        var seen = Set(seed.map(key))
        var weight = [String:Int]()
        for t in seed { weight[t.artist.lowercased(),default:0] += 18 }
        for t in favorites { weight[t.artist.lowercased(),default:0] += 4 }
        for (i,t) in history.prefix(12).enumerated() { weight[t.artist.lowercased(),default:0] += 12-i }
        let recent = Set(history.prefix(8).map(key))
        let salt = name.utf8.reduce(0) { ($0 * 31 + Int($1)) % 997 }
        let items:[(Track,Int)] = pool.compactMap { track in
            guard seen.insert(key(track)).inserted else { return nil }
            let variation = key(track).utf8.reduce(salt) { ($0 * 17 + Int($1)) % 997 } % 7
            let score = (weight[track.artist.lowercased()] ?? 0) + variation + priority(track)
            return (track,score - (recent.contains(key(track)) ? 10 : 0))
        }
        return items.sorted { $0.1 > $1.1 }.prefix(6).map { $0.0 }
    }
}

struct MixFooter:View {
    @EnvironmentObject private var model:AppModel
    let seed:[Track]
    let name:String
    var excluded:Set<String> = []
    @State private var online = [Track]()
    private var genre:String? {
        let n = name.lowercased()
        if n.contains("gym") || n.contains("спорт") { return "Electronic" }
        if n.contains("sleep") || n.contains("сон") { return "Ambient" }
        if n.contains("face") || n.contains("реп") { return "Hip-Hop/Rap" }
        return nil
    }
    var body: some View {
        let candidates = (model.visible + (model.online ? online : [])).filter {
            model.playable($0) && !excluded.contains(($0.artist + " " + $0.title).lowercased().replacingOccurrences(of:"ё",with:"е"))
        }
        let picks = LunoMix.rank(seed:seed,history:model.history,favorites:model.favorites,pool:candidates,name:name)
        Section {
            if picks.isEmpty { Text("Додай інші треки або підключися до мережі для рекомендацій.").font(.footnote) }
            ForEach(picks) { track in TrackRow(track:track,collection:picks) }
        } header: {
            VStack(alignment:.leading,spacing:4) {
                Text("Ще для тебе").font(.headline)
                Text(seed.isEmpty ? "За історією Luno та доступними добірками" : "За виконавцями плейлиста й історією Luno").font(.caption)
            }.textCase(nil)
            .task(id:model.online) {
                guard model.online else { online = []; return }
                let hits = try? await StreamCatalog.trending(genre:genre)
                if !Task.isCancelled { online = hits ?? [] }
            }
        }
    }
}
