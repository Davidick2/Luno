import SwiftUI

extension SongReference {
    var spotifyCode: String? {
        guard let parsed = URL(string:link),parsed.host == "open.spotify.com",parsed.scheme == "https",
              parsed.path == "/track/" + parsed.lastPathComponent,
              parsed.lastPathComponent.range(of:"^[A-Za-z0-9]{22}$",options:.regularExpression) != nil else { return nil }
        return parsed.lastPathComponent
    }
    var lyricItem: Track {
        var song = Track(title:title,artist:artist)
        song.streamID = spotifyCode
        song.duration = seconds
        return song
    }
}

struct ReferencePlayer: View {
    let song:SongReference
    @EnvironmentObject private var model:AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var words = false
    @State private var jelly = [Track]()
    @State private var status = ""
    @State private var fetching = false
    @State private var retry = 0
    @State private var apple = [StoreSong]()
    @State private var selectedApple:StoreSong?
    @State private var searching = false
    @State private var storeNote = ""
    @State private var openHits = [Track]()
    @State private var publicNote = ""
    @State private var findingAudio = false
    @State private var rerun = 0
    @State private var session:SongSession?
    @AppStorage("luno.storeRegion") private var region = DiscoveryLinks.deviceRegion
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    SongCover(song:song,large:true).frame(maxWidth:250).frame(maxWidth:.infinity)
                        .shadow(color:.black.opacity(0.35),radius:18,y:8)
                    VStack(alignment:.leading,spacing:6) {
                        Text(song.title).font(.title.bold())
                        Text(song.artist + (song.seconds > 0 ? "  ·  " + song.seconds.clock : ""))
                            .foregroundStyle(.secondary)
                    }
                    if model.online {
                        HStack(spacing:10) {
                            Button { session = SongSession(songs:[song]) } label: {
                                Label("Слухати в Luno",systemImage:"play.fill").frame(maxWidth:.infinity,minHeight:30)
                            }.buttonStyle(.borderedProminent)
                            Button { words = true } label: {
                                Label("Текст",systemImage:"quote.bubble.fill").frame(minHeight:30)
                            }.buttonStyle(.bordered)
                        }
                        Text("Luno бере твій файл, власний сервер або дозволене відкрите джерело. Усе це грає у фоні й із заблокованим екраном.")
                            .font(.caption).foregroundStyle(.secondary)
                        if song.image != nil, let url = song.url { Link("Сторінка в Apple Music ↗",destination:url).font(.footnote) }
                        NavigationLink { OwnCopyPicker(song:song) } label: { Label("Вибрати зі своєї музики",systemImage:"music.note.list") }
                        Divider()
                        if model.servers.connected {
                            Text("Мої оригінали").font(.headline)
                            if fetching { ProgressView() }
                            if !status.isEmpty { Text(status).font(.footnote) }
                            if !jelly.isEmpty {
                                ForEach(jelly) { item in
                                    Button { dismiss(); model.play(item,among:jelly) } label: {
                                        Label(item.source + " · " + item.artist + " · " + item.audio.description,systemImage:"play.circle.fill")
                                    }.disabled(!model.playable(item))
                                }
                            } else if !fetching { Button("Перевірити ще раз") { retry += 1 } }
                        }
                        Divider()
                        Label("Apple Music · за підпискою",systemImage:"music.note").font(.headline)
                        if searching { ProgressView() }
                        if !storeNote.isEmpty { Text(storeNote).font(.footnote).foregroundStyle(.secondary) }
                        ForEach(apple) { match in
                            Button { selectedApple = match } label: {
                                Label(match.trackName + " · " + match.artistName + "  " + match.seconds.clock,
                                      systemImage:"play.circle.fill")
                            }
                        }
                        Divider()
                        Text("Audius").font(.headline)
                        if findingAudio { ProgressView() }
                        if !publicNote.isEmpty { Text(publicNote).font(.footnote).foregroundStyle(.secondary) }
                        ForEach(openHits) { hit in
                            Button {
                                dismiss()
                                model.play(hit,among:[hit])
                            } label: {
                                Label(hit.title + " · " + hit.artist + "  " + hit.duration.clock,systemImage:"play.circle.fill")
                            }
                        }
                        if !searching && !findingAudio {
                            Button("Оновити результати") { rerun += 1 }.font(.subheadline)
                        }
                        Divider()
                        SiteList(title:song.title,artist:song.artist,reference:song)
                    } else { Text("На iPhone немає копії цього треку. Додай файл для офлайн-прослуховування.") }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(20)
            }.background { MusicBackdrop() }
            .navigationTitle("Luno").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Закрити") { dismiss() } }
        }
        .plays($session) { dismiss() }
        .sheet(isPresented:$words) { SongWords(item:song.lyricItem,time:0,seek:nil) }
        .sheet(item:$selectedApple) { ApplePlayer(song:$0) }
        .task(id:"\(rerun)-\(model.online)") {
            openHits = []; publicNote = ""
            guard model.online else { return }
            findingAudio = true
            defer { if !Task.isCancelled { findingAudio = false } }
            do {
                let hits = try await StreamCatalog.find(song,using:StreamCatalog.search)
                try Task.checkCancellation()
                openHits = Array(hits.prefix(5))
                publicNote = hits.isEmpty ? "Не знайшли цієї версії. Інших виконавців відсіяно." :
                    "Збіг за метаданими · MP3. Звук не звірено."
            } catch { if !Task.isCancelled { publicNote = "Не вдалося перевірити Audius." } }
        }
        .task(id:"\(region)-\(model.online)-\(rerun)") {
            apple = []; storeNote = ""
            guard model.online else { return }
            searching = true
            defer { if !Task.isCancelled { searching = false } }
            do {
                let lead = song.artist.components(separatedBy:", ").first ?? song.artist
                let hits = try await StoreCatalog.shared.search(term:lead + " " + song.title,region:region)
                try Task.checkCancellation()
                apple = Array(hits.filter { $0.matches(song) }.prefix(3))
                storeNote = apple.isEmpty ? "Немає точного збігу в каталозі \(region)." :
                    "Збіг за метаданими. Для відтворення в Luno потрібен доступ до Apple Music."
            } catch { if !Task.isCancelled { storeNote = "Каталог тимчасово недоступний." } }
        }
        .task(id:"\(retry)-\(model.online)") {
            guard model.online, model.servers.connected else { return }
            fetching = true
            defer { fetching = false }
            do {
                let hits = try await model.servers.lookup(song.title)
                try Task.checkCancellation()
                jelly = Recording.candidates(hits.tracks,for:song)
                status = !hits.failed.isEmpty ? hits.note : (jelly.isEmpty ? "Точного збігу на сервері немає." : "")
            } catch { if !Task.isCancelled { status = "Не вдалося перевірити сервер." } }
        }
    }

}
