import SwiftUI

// One look for every album, whether it comes from the catalogue, from the Internet Archive or from the library.

/// Sleeve, names, length and the row of controls.
struct AlbumHead<Sleeve: View,Controls: View>: View {
    let title: String
    let artist: String
    var note = ""
    @ViewBuilder let sleeve: () -> Sleeve
    @ViewBuilder let controls: () -> Controls
    var body: some View {
        VStack(spacing:0) {
            sleeve().aspectRatio(1,contentMode:.fit).frame(maxWidth:310)
                .clipShape(RoundedRectangle(cornerRadius:28,style:.continuous))
                .shadow(color:.black.opacity(0.4),radius:24,y:12)
            Text(title).font(.wide(.title2)).multilineTextAlignment(.center).padding(.top,22)
            if !artist.isEmpty {
                NavigationLink { ArtistView(name:Recording.lead(artist)) } label: {
                    Text(artist).font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                        .frame(minHeight:36).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("Сторінка виконавця")
            }
            if !note.isEmpty { Text(note).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
            HStack(spacing:12) { controls() }.padding(.top,18)
        }.frame(maxWidth:.infinity)
    }
}

/// The wide white button that starts a page.
struct ListenLabel: View {
    var body: some View {
        Label("Слухати",systemImage:"play.fill").font(.headline).foregroundStyle(Color(uiColor:.systemBackground))
            .padding(.horizontal,30).frame(minHeight:52).background(Color.primary,in:Capsule()).contentShape(Capsule())
    }
}

struct RoundIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName:symbol).font(.system(size:19,weight:.semibold)).frame(width:52,height:52)
            .background(Color.primary.opacity(0.10),in:Circle()).contentShape(Circle())
    }
}

/// Controls for files and streams of the library.
struct TrackControls: View {
    let items: [Track]
    @EnvironmentObject private var model: AppModel
    var body: some View {
        let playable = items.filter(model.playable)
        Group {
            Button { if let first = playable.first { model.play(first,among:playable) } } label: { ListenLabel() }
            Button { model.playShuffled(playable) } label: { RoundIcon(symbol:"shuffle") }.accessibilityLabel("Перемішати")
        }.buttonStyle(.plain).disabled(playable.isEmpty).opacity(playable.isEmpty ? 0.4 : 1)
        SaveCollection(items:playable)
    }
}

enum PageLength {
    static func text(count: Int,seconds: Double) -> String {
        let songs = "Пісень: \(count)"
        guard seconds >= 60 else { return songs }
        let minutes = Int((seconds / 60).rounded())
        return songs + " · " + (minutes < 60 ? "\(minutes) хв" : "\(minutes / 60) год \(minutes % 60) хв")
    }
}

/// The year of a release in letters made of thin lines, at the end of its page.
struct YearMark: View {
    /// "2023-06-02"
    let date: String
    private var year: String? {
        let head = String(date.prefix(4))
        return head.count == 4 && Int(head).map { $0 > 1900 } == true ? head : nil
    }
    var body: some View {
        if let year {
            VStack(alignment:.leading,spacing:6) {
                GeometryReader { geo in
                    Canvas { context,size in
                        var lines = Path()
                        for y in stride(from:CGFloat(0),to:size.height,by:5) {
                            lines.addRect(CGRect(x:0,y:y,width:size.width,height:2.4))
                        }
                        context.fill(lines,with:.color(.primary.opacity(0.42)))
                    }
                    .mask {
                        Text(verbatim:year).font(.system(size:160,weight:.black)).fontWidth(.expanded)
                            .lineLimit(1).minimumScaleFactor(0.2).frame(width:geo.size.width,height:geo.size.height)
                    }
                }.frame(height:130)
                Text(SongCredits.day(date)).font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.top,30).accessibilityElement(children:.ignore).accessibilityLabel("Дата виходу: \(SongCredits.day(date))")
        }
    }
}

/// Photo, the songs of the listener, popular songs, the last release and a few words.
struct ArtistView: View {
    let name: String
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var followed = FollowedArtists.shared
    @State private var note: ArtistNotes.Note?
    @State private var story: String?
    @State private var page: URL?
    @State private var newest: SongCatalog.Release?
    @State private var mine = [SongReference]()
    @State private var loading = true
    @State private var whole = false
    @State private var session: SongSession?

    var body: some View {
        let key = Recording.words(name)
        let tracks = model.visible.filter { Recording.words(Recording.lead($0.artist)) == key }
        let ready = mine.filter { model.sourceState(of:$0) == .ready }
        ScrollView {
            LazyVStack(alignment:.leading,spacing:24) {
                head
                HStack(spacing:12) {
                    Button {
                        if !ready.isEmpty { session = SongSession(songs:ready,name:name) }
                        else if let first = tracks.first(where:model.playable) { model.play(first,among:tracks) }
                        else if let note, !note.top.isEmpty { session = SongSession(songs:note.top,name:"Популярне · \(name)") }
                    } label: { ListenLabel() }
                    .disabled(ready.isEmpty && tracks.isEmpty && note?.top.isEmpty != false)
                    let known = followed.contains(name)
                    Button { followed.toggle(name) } label: { RoundIcon(symbol:known ? "checkmark" : "plus") }
                        .accessibilityLabel(known ? "Не стежити" : "Стежити")
                    Button { model.find(name) } label: { RoundIcon(symbol:"magnifyingglass") }.accessibilityLabel("Усі пісні в пошуку")
                }.buttonStyle(.plain).frame(maxWidth:.infinity)
                if !model.online { OfflineHint() }
                if !mine.isEmpty { SongShelf(title:"У твоїх плейлистах",songs:mine) }
                if !tracks.isEmpty {
                    RowHeading(title:"У бібліотеці",count:tracks.count)
                    TrackList(items:tracks)
                }
                if let newest {
                    VStack(alignment:.leading,spacing:12) {
                        RowHeading(title:"Останній реліз")
                        NavigationLink { ReleaseSongs(release:newest) } label: { ReleaseRow(release:newest) }.buttonStyle(.plain)
                    }
                }
                if let note, !note.top.isEmpty {
                    RowHeading(title:"Популярне")
                    SongRows(songs:Array(note.top.prefix(10)),name:"Популярне · \(name)")
                }
                if let story {
                    VStack(alignment:.leading,spacing:8) {
                        RowHeading(title:"Про виконавця")
                        Text(story).font(.subheadline).foregroundStyle(.secondary).lineLimit(whole ? nil : 5)
                        HStack(spacing:18) {
                            Button(whole ? "Згорнути" : "Читати далі") { whole.toggle() }
                            if let page { Link("Вікіпедія ↗",destination:page) }
                        }.font(.footnote.bold())
                    }
                }
                if loading { ProgressView().frame(maxWidth:.infinity) }
            }.padding(17).padding(.bottom,20)
        }
        .background { MusicBackdrop() }.navigationBarTitleDisplayMode(.inline).plays($session)
        .task(id:model.online) {
            mine = SpotifyShelf.own.filter { Recording.words(Recording.lead($0.artist)) == key }
            guard model.online, note == nil else { loading = false; return }
            loading = true
            let found = await ArtistNotes.shared.find(name)
            guard !Task.isCancelled else { return }
            note = found
            newest = await SongCatalog.latest(of:name)
            loading = false
            if let found {
                let words = await ArtistNotes.shared.story(found)
                if !Task.isCancelled { story = words.0; page = words.1 }
            }
        }
    }

    private var head: some View {
        VStack(spacing:14) {
            Group {
                if let photo = note?.photo { RemoteCover(url:photo,pixels:640,radius:120) }
                else if let song = mine.first { SongCover(song:song,large:true).clipShape(Circle()) }
                else { PlainSleeve(symbol:"music.mic").clipShape(Circle()) }
            }.frame(width:210,height:210)
            Text(name).font(.wide(.title,.bold)).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            if let fans = note?.fans, fans > 0 {
                Text("Слухачів на Deezer: \(fans.formatted(.number.locale(Locale(identifier:"uk_UA"))))").font(.footnote).foregroundStyle(.secondary)
            }
        }.frame(maxWidth:.infinity)
    }
}
