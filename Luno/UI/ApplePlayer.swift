import SwiftUI
import MediaPlayer

struct ApplePlayer: View {
    let song: StoreSong
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var active = false
    @State private var waiting = false
    @State private var playing = false
    @State private var message = ""
    @State private var position = 0.0
    @State private var duration = 0.0
    @State private var preview: Double?
    @State private var lyrics = false
    @State private var token = UUID()
    private var player: MPMusicPlayerController { .applicationMusicPlayer }
    private var track: Track {
        var t = Track(id:"apple-\(song.trackId)",title:song.trackName,artist:song.artistName)
        t.duration = duration > 0 ? duration : song.seconds
        t.streamID = String(song.trackId)
        return t
    }
    var body: some View {
        NavigationStack {
            VStack(spacing:18) {
                Spacer()
                Image(systemName:"music.note").font(.system(size:72,weight:.bold))
                    .frame(width:164,height:164).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:36))
                Text(song.trackName).font(.title2.bold()).multilineTextAlignment(.center)
                Text(song.artistName).foregroundStyle(.secondary)
                Text("Apple Music · потрібен доступ до запису. Якість визначає сервіс.").font(.footnote).foregroundStyle(.secondary)
                if !message.isEmpty { Text(message).font(.callout) }
                if duration > 0 {
                    SeekBar(time:position,duration:duration,preview:$preview) { player.currentPlaybackTime = $0 }
                    Text((preview ?? position).clock + " / " + duration.clock).monospacedDigit()
                }
                HStack(spacing:36) {
                    if waiting { ProgressView() }
                    else {
                        Button { toggle() } label: {
                            Image(systemName:playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size:66))
                        }.accessibilityLabel(playing ? "Пауза" : "Слухати")
                    }
                    Button { lyrics = true } label: { Label("Текст",systemImage:"quote.bubble") }
                }
                Spacer()
            }.padding(24).background { MusicBackdrop() }
            .navigationTitle("Apple Music").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Закрити") { dismiss() } }
        }
        .sheet(isPresented:$lyrics) { SongWords(item:track,time:position) { if active { player.currentPlaybackTime = $0; if !playing { player.play() } } } }
        .onDisappear { token = UUID(); if active { player.stop() } }
        .onChange(of:model.online) { _,online in if !online { dismiss() } }
        .onReceive(NotificationCenter.default.publisher(for:Notification.Name("LunoLocalWillPlay"))) { _ in
            if active { player.pause() }
        }
        .task(id:scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                if active && !waiting {
                    playing = player.playbackState == .playing
                    let now = player.currentPlaybackTime
                    if now.isFinite { position = max(0,now) }
                    if let length = player.nowPlayingItem?.playbackDuration, length.isFinite { duration = length }
                }
                do { try await Task.sleep(for:.milliseconds(350)) } catch { break }
            }
        }
    }

    private func toggle() {
        if active {
            if playing { player.pause() } else { model.yieldToCatalog(); player.play() }
            return
        }
        let ticket = UUID()
        token = ticket
        waiting = true
        message = ""
        MPMediaLibrary.requestAuthorization { status in
            Task { @MainActor in
                guard ticket == token else { return }
                guard status == .authorized else {
                    waiting = false
                    message = "Дозволь доступ до медіатеки в параметрах iOS."
                    return
                }
                model.yieldToCatalog()
                active = true
                player.setQueue(with:[String(song.trackId)])
                player.prepareToPlay { error in
                    Task { @MainActor in
                        guard token == ticket else { return }
                        waiting = false
                        guard error == nil else {
                            active = false
                            message = "Не вдалося відкрити цей запис. Перевір підписку Apple Music та регіон каталогу."
                            return
                        }
                        player.play()
                    }
                }
            }
        }
    }
}

struct SongWords: View {
    let item:Track
    let time:Double
    var seek: ((Double)->Void)?
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model:AppModel
    @State private var sheet:LyricSheet?
    @State private var message = ""
    @State private var busy = true
    var body: some View {
        NavigationStack {
            VStack {
                if busy { ProgressView("Шукаємо текст…").frame(maxHeight:.infinity) }
                else if let sheet {
                    if let seek {
                        LyricLines(document:sheet,time:time,externalSeek:seek)
                    } else {
                        ScrollView {
                            Text(sheet.lines.map(\.text).joined(separator:"\n\n")).font(.title2.bold()).padding()
                        }
                    }
                    LyricsAttribution(sheet:sheet)
                } else { Text(message).padding().frame(maxHeight:.infinity) }
                if model.online { LyricsLinks(item:item) }
            }.background { MusicBackdrop() }
            .navigationTitle(item.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() } }
        }.task(id:model.online) {
            busy = true
            defer { busy = false }
            guard model.online else { message = "Потрібне з’єднання з інтернетом."; return }
            do { sheet = try await LRCLib.lookup(item) }
            catch { message = error.localizedDescription }
        }
    }
}
