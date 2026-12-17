import SwiftUI

/// Songs of the open music catalogue, with sleeves, shown directly in the main search.
struct CatalogSongs: View {
    let query: String
    @EnvironmentObject private var model: AppModel
    @State private var session: SongSession?
    @AppStorage("luno.storeRegion") private var region = DiscoveryLinks.deviceRegion
    @State private var songs = [SongReference]()
    /// Luno's own catalogue answers at once, also for another alphabet, a small mistake, an album, a genre or a year.
    @State private var own = [SongReference]()
    @State private var loading = false
    @State private var note = ""
    @ObservedObject private var book = SourceBook.shared
    @AppStorage("luno.search.onlyPlayable") private var only = false

    static func ordered(_ found: [SongReference],targets: [SongReference]) -> [SongReference] {
        var seen = Set<String>()
        let unique = found.filter { seen.insert($0.key + "|\(Int($0.seconds / 3))").inserted }
            .filter { song in song.seconds > 0 || !found.contains { $0.key == song.key && $0.seconds > 0 } }
        guard !targets.isEmpty else { return unique }
        let exact = unique.filter { song in targets.contains { Recording.exact(song.lyricItem,for:$0) } }
        let ids = Set(exact.map(\.id))
        return exact + unique.filter { !ids.contains($0.id) }
    }

    /// Saved playlists answer at once, the catalogue follows a moment later.
    private var list: [SongReference] {
        let targets = SpotifyShelf.personal(query)
        var found = targets
        // The open catalogues lead when they understood the question, otherwise the own one does.
        let words = SongCatalog.split(query)
        let sure = songs.first.map { SongCatalog.tier(words,title:$0.title,artist:$0.artist) < 2 } ?? false
        let special = SongGenre.named(words.filter { Int($0) == nil }.joined(separator:" ")) != nil || (words.count == 1 && Int(words[0]).map { (2000...2099).contains($0) } == true)
        // The name of an artist: songs with a known recording come before namesakes.
        let named = own.filter { SongFinder.names(query,$0.artist) }
        if named.count > 2 { found.append(contentsOf:named) }
        if sure && !special { found.append(contentsOf:songs); found.append(contentsOf:own) }
        else { found.append(contentsOf:own); found.append(contentsOf:songs) }
        found.append(contentsOf:SpotifyShelf.matches(query).prefix(4))
        return Self.ordered(found,targets:targets)
    }

    private func play(_ song: SongReference,_ list: [SongReference],_ copy: Track?) {
        if let copy { model.play(copy,among:[copy]) }
        else { session = SongSession(songs:list,index:list.firstIndex { $0.id == song.id },name:"Пошук «\(query)»") }
    }

    private func top(_ song: SongReference,_ list: [SongReference],_ copy: Track?) -> some View {
        Button { play(song,list,copy) } label: {
            HStack(spacing:14) {
                SongCover(song:song,large:true).frame(width:92,height:92)
                VStack(alignment:.leading,spacing:6) {
                    Text(song.title).font(.title3.bold()).lineLimit(2)
                    Text("Пісня · " + song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    if copy == nil { SourceMark(song:song,book:book) }
                }
                Spacer(minLength:0)
                Image(systemName:"play.fill").font(.title3).foregroundStyle(.black)
                    .frame(width:48,height:48).background(.tint,in:Circle())
            }
            .padding(12).background(Color.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:12))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("Слухати \(song.title), \(song.artist)")
    }

    var body: some View {
        let every = self.list
        let copies = SongIndex.localMatches(model.all,songs:every)
        let list = only ? every.filter { copies[$0.id] != nil || model.sourceState(of:$0) == .ready } : every
        VStack(alignment:.leading,spacing:12) {
            FilterPill(title:"Доступно для прослуховування",selected:only) { only.toggle() }
            if only && list.isEmpty && !loading {
                Text("За цим запитом немає пісень із дозволеним аудіоджерелом.").font(.footnote).foregroundStyle(.secondary)
            }
            if let first = list.first {
                RowHeading(title:"Найкращий результат")
                top(first,list,copies[first.id])
            }
            if list.count > 1 || loading {
                HStack {
                    RowHeading(title:"Пісні")
                    if loading { ProgressView() }
                }
            }
            if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.secondary) }
            ForEach(list.dropFirst()) { song in
                ReferenceRow(song:song,copy:copies[song.id],start:{ play(song,list,nil) })
            }
            if !songs.isEmpty { Text("Каталог і обкладинки · Deezer та iTunes").font(.caption2).foregroundStyle(.secondary) }
        }
        .plays($session)
        .task(id:query + "|" + region) {
            songs = []; own = []; note = ""
            loading = true
            own = await SongVault.shared.search(query,limit:40)
            do {
                try await Task.sleep(for:.milliseconds(420))
                async let store = try? await StoreCatalog.shared.search(term:query,region:region)
                var quick = try? await SongCatalog.search(query)
                try Task.checkCancellation()
                // Nothing in this alphabet: ask once more in Latin letters.
                if quick?.isEmpty == true, SongCatalog.cyrillic(query) { quick = try? await SongCatalog.search(Latin.plain(query)) }
                try Task.checkCancellation()
                let first = quick
                // iTunes may have to wait its turn. Show the first catalogue after a moment.
                let early = Task {
                    try await Task.sleep(for:.milliseconds(1200))
                    if let first, !first.isEmpty { songs = SongCatalog.merge(query,first,[]) }
                }
                let more = await store
                early.cancel()
                try Task.checkCancellation()
                songs = SongCatalog.merge(query,quick ?? [],more ?? [])
                if quick == nil && more == nil { note = "Каталог пісень тимчасово недоступний." }
                else if songs.isEmpty && own.isEmpty && SpotifyShelf.matches(query).isEmpty { note = "У каталозі немає збігів. Спробуй назву разом із виконавцем." }
            } catch {}
            if !Task.isCancelled { loading = false }
        }
    }
}
