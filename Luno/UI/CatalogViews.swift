import SwiftUI

// Parts of the home, search and library screens that show the open song catalogue.

/// A remote picture with a plain sleeve until it arrives.
struct RemoteCover: View {
    let url: URL?
    var pixels = 400
    var radius: CGFloat = 4
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Color.clear.aspectRatio(1,contentMode:.fit)
            .overlay { if model.online, let url { LoadedCover(url:url,pixels:pixels) } else { PlainSleeve() } }
            .clipShape(RoundedRectangle(cornerRadius:radius,style:.continuous))
            .accessibilityHidden(true)
    }
}

// MARK: New releases

struct NewReleaseCard: View {
    let release: SongCatalog.Release
    @State private var session: SongSession?
    @State private var busy = false
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            VStack(alignment:.leading,spacing:1) {
                Text("Новий реліз від").font(.footnote).foregroundStyle(.secondary)
                Text(release.artist).font(.title2.bold()).lineLimit(1)
            }
            NavigationLink { ReleaseSongs(release:release) } label: {
                HStack(spacing:0) {
                    RemoteCover(url:release.cover,radius:0).frame(width:150,height:150)
                    VStack(alignment:.leading,spacing:5) {
                        Text(release.title).font(.headline).lineLimit(2)
                        Text((release.single ? "Сингл" : "Альбом") + " • " + release.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                        Spacer(minLength:0)
                    }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                }
                .frame(height:150).background(Color.primary.opacity(0.1)).clipShape(RoundedRectangle(cornerRadius:22,style:.continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .overlay(alignment:.bottomTrailing) {
                Button { play() } label: {
                    ZStack { if busy { ProgressView().tint(.black) } else { Image(systemName:"play.fill").font(.body) } }
                        .foregroundStyle(.black).frame(width:36,height:36).background(Color.primary,in:Circle())
                        .environment(\.colorScheme,.dark).frame(width:56,height:56)
                }.buttonStyle(.plain).disabled(busy).accessibilityLabel("Слухати \(release.title)")
            }
        }
        .plays($session)
    }

    private func play() {
        busy = true
        Task {
            if let songs = try? await release.songs(), !songs.isEmpty { session = SongSession(songs:songs,name:release.title) }
            busy = false
        }
    }
}

struct ReleaseSongs: View {
    let release: SongCatalog.Release
    @EnvironmentObject private var model: AppModel
    @State private var songs = [SongReference]()
    @State private var failed = false
    @State private var session: SongSession?
    private var note: String {
        let kind = release.single ? "Сингл" : "Альбом"
        guard !songs.isEmpty else { return kind }
        let seconds: Double = songs.reduce(0) { $0 + $1.seconds }
        return kind + " · " + PageLength.text(count:songs.count,seconds:seconds)
    }
    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:14) {
                AlbumHead(title:release.title,artist:release.artist,
                          note:note) {
                    RemoteCover(url:release.cover,pixels:640,radius:0)
                } controls: {
                    Group {
                        Button { session = SongSession(songs:songs,name:release.title) } label: { ListenLabel() }
                        Button { session = SongSession(songs:songs.shuffled(),name:release.title) } label: { RoundIcon(symbol:"shuffle") }.accessibilityLabel("Перемішати")
                    }.buttonStyle(.plain).disabled(songs.isEmpty).opacity(songs.isEmpty ? 0.4 : 1)
                }.padding(.bottom,14)
                if songs.isEmpty {
                    if failed { Text("Не вдалося завантажити список пісень.").foregroundStyle(.secondary) } else { ProgressView().frame(maxWidth:.infinity) }
                }
                SongRows(songs:songs,name:release.title)
                YearMark(date:release.date)
            }.padding(17)
        }
        .background { MusicBackdrop() }.navigationBarTitleDisplayMode(.inline)
        .plays($session)
        .task { if songs.isEmpty { songs = (try? await release.songs()) ?? []; failed = songs.isEmpty } }
    }
}

struct ReleaseRow: View {
    let release: SongCatalog.Release
    var body: some View {
        HStack(spacing:12) {
            RemoteCover(url:release.cover,pixels:180).frame(width:62,height:62)
            VStack(alignment:.leading,spacing:3) {
                Text(release.title).font(.headline).lineLimit(1)
                Text((release.single ? "Сингл" : "Альбом") + " • " + release.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Text(SongCredits.day(release.date)).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength:0)
        }.contentShape(Rectangle())
    }
}

struct ReleaseList: View {
    @State private var releases = [SongCatalog.Release]()
    @State private var loading = true
    var body: some View {
        List {
            ForEach(releases) { release in
                NavigationLink { ReleaseSongs(release:release) } label: { ReleaseRow(release:release) }.listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background { MusicBackdrop() }
        .overlay {
            if loading { ProgressView() }
            else if releases.isEmpty { Text("Зараз немає даних про нові релізи.").foregroundStyle(.secondary) }
        }
        .navigationTitle("Ваші оновлення")
        .task { releases = await ReleaseNews.shared.load(); loading = false }
    }
}

// MARK: Stations

extension SongCatalog {
    /// A mix of songs by this artist and by similar ones.
    static func station(_ artist: Int) async throws -> [SongReference] {
        try await load("artist/\(artist)/radio",as:Page<Song>.self).data.map { $0.reference() }
    }
}

// MARK: Lists of songs

struct PlayBadge: View {
    var size: CGFloat = 50
    var body: some View {
        Image(systemName:"play.fill").font(.system(size:size * 0.4)).foregroundStyle(.black)
            .frame(width:size,height:size).background(Color.accentColor,in:Circle())
    }
}

/// Rows of catalogue songs that play as one list.
struct SongRows: View {
    let songs: [SongReference]
    let name: String
    @EnvironmentObject private var model: AppModel
    @State private var session: SongSession?
    var body: some View {
        let copies = SongIndex.localMatches(model.all,songs:songs)
        ForEach(Array(songs.enumerated()),id:\.offset) { place,song in
            ReferenceRow(song:song,copy:copies[song.id],start:{ session = SongSession(songs:songs,index:place,name:name) })
        }
        .plays($session)
    }
}

/// The songs a genre plays most right now.
struct ChartSongs: View {
    let genre: Int
    let name: String
    @EnvironmentObject private var model: AppModel
    @State private var songs = [SongReference]()
    @State private var session: SongSession?
    @State private var loading = true
    @State private var all = false
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                RowHeading(title:"Популярне зараз")
                if loading { ProgressView() }
                if !songs.isEmpty {
                    Button { session = SongSession(songs:songs,name:name) } label: { PlayBadge() }
                        .buttonStyle(.plain).accessibilityLabel("Слухати \(name)")
                }
            }
            SongRows(songs:all ? songs : Array(songs.prefix(10)),name:name)
            if songs.count > 10 && !all { Button("Показати всі \(songs.count)") { all = true }.font(.subheadline.bold()) }
        }
        .plays($session)
        .task(id:model.online) {
            guard model.online, songs.isEmpty else { loading = false; return }
            songs = (try? await SongCatalog.chart(genre)) ?? []
            loading = false
        }
    }
}

/// Covers for the genre tiles: real sleeves from the charts, loaded once.
actor GenreCovers {
    static let shared = GenreCovers()
    private var charts = [Int:[URL]]()
    func cover(_ mix: Mix) async -> URL? {
        let genre = mix.chart ?? 0
        if charts[genre] == nil, let songs = try? await SongCatalog.chart(genre) {
            charts[genre] = songs.compactMap { $0.artwork(large:false) }
        }
        let peers = Mix.allCases.filter { $0.chart == mix.chart }
        let place = peers.firstIndex(of:mix) ?? 0
        let covers = charts[genre] ?? []
        return covers.indices.contains(place) ? covers[place] : covers.first
    }
}

/// Bright tile with a tilted sleeve in the corner.
struct GenreTile: View {
    let title: String
    let tint: Color
    var cover: URL?
    var symbol = "music.note"
    var body: some View {
        tint
            .overlay(alignment:.bottomTrailing) {
                Group {
                    if let cover { RemoteCover(url:cover,pixels:180) }
                    else { RoundedRectangle(cornerRadius:4).fill(.black.opacity(0.25)).overlay { Image(systemName:symbol).font(.title).foregroundStyle(.white) } }
                }
                .frame(width:74,height:74).rotationEffect(.degrees(25)).shadow(color:.black.opacity(0.3),radius:6,y:2).offset(x:17,y:6)
            }
            .overlay(alignment:.topLeading) {
                Text(title).font(.headline.bold()).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.8)
                    .padding(12).padding(.trailing,34)
            }
            .frame(height:100).clipShape(RoundedRectangle(cornerRadius:20,style:.continuous)).contentShape(Rectangle())
    }
}

struct MixTile: View {
    let mix: Mix
    @EnvironmentObject private var model: AppModel
    @State private var cover: URL?
    var body: some View {
        GenreTile(title:mix.name,tint:mix.tile,cover:cover)
            .task(id:model.online) { if model.online, cover == nil { cover = await GenreCovers.shared.cover(mix) } }
    }
}
