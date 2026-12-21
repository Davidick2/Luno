import SwiftUI
import AVKit
import AVFoundation

/// The bar above the tabs for a file or a lossless stream.
struct MiniPlayer: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var engine: PlaybackEngine
    @State private var shade = CoverShade.neutral
    let item: Track

    var body: some View {
        DockBar(id: item.id, title: item.title, artist: engine.heard.isEmpty ? item.artist : engine.heard, lossless: engine.quality(for: item).lossless, shade: shade,
                progress: engine.duration > 0 ? engine.time / engine.duration : 0, loading: engine.loading, playing: engine.playing,
                open: { model.showPlayer = true }, send: model.command) {
            Cover(item: item, radius: 4)
        } heart: {
            TrackHeart(item: item, size: 22, activeColor: Color(hex: "1ED760"), inactiveColor: .white)
        }
        .task(id: model.sleeve(item)) { shade = await CoverShade.load(model.sleeve(item)) }
    }
}

extension AppModel {
    /// The picture that the covers show for this track, if there is one.
    func sleeve(_ item: Track) -> URL? { item.hasArt ? store.art(item.id) : (online ? item.artworkURL : nil) }
}

struct NowPlayingView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var engine: PlaybackEngine
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("lyrics.automaticPrivateLookup") private var automatic = true
    @State private var queue = false
    @State private var quality = false
    @State private var lyrics = false
    @State private var collapsed = false
    @State private var scrub: Double?
    @State private var offset: CGFloat = 0
    @State private var shade = CoverShade.neutral
    @State private var words: LyricSheet?
    @State private var note = ""

    var body: some View {
        GeometryReader { geo in
            if let item = model.current {
                let inset: CGFloat = geo.size.height < 705 ? 19 : 24
                let side = max(136, min(geo.size.width - 2 * inset, geo.size.height - 400))
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 22) {
                        VStack(spacing: 10) {
                            header(item)
                            Spacer(minLength: 0)
                            sleeve(item, side: side)
                            LyricPeek(document: words, time: position(item)) { lyrics = true }
                            Spacer(minLength: 0)
                            songInfo(item)
                            if item.live == true { OnAir(engine: engine) } else { timeline }
                            transport
                            extras(item)
                        }.frame(minHeight: max(500, geo.size.height - 74))
                        if item.live != true {
                            LyricCard(document: words, note: note, time: position(item), shade: shade, link: item.webURL,
                                      seek: { model.command(.seek(max(0, $0 + LyricShift.load(item.id)))) },
                                      align: { LyricShift.save(engine.time - $0, for: item.id) }) { lyrics = true }
                        }
                        if let next = following {
                            NextCard(title: next.title, artist: next.artist, queue: { queue = true }, play: { model.command(.next) }) {
                                Cover(item: next, radius: 4)
                            }
                        }
                        if item.live != true { PlayerStory(song: reference(item), close: close) }
                    }
                    .frame(maxWidth: 530)
                    .padding(.horizontal, inset).padding(.top, 10).padding(.bottom, 30)
                    .frame(maxWidth: .infinity)
                }
                .playerScroll($collapsed, after: geo.size.height * 0.8, close: close)
                .overlay(alignment: .top) {
                    if collapsed {
                        PlayerTopBar(title: item.title, artist: item.artist, shade: shade, progress: engine.duration > 0 ? engine.time / engine.duration : 0,
                                     playing: engine.playing, toggle: { model.command(.toggle) }) { TrackHeart(item: item, size: 22) }
                    }
                }
                .animation(.easeOut(duration: 0.2), value: collapsed)
                .background { ShadeBackdrop(shade: shade) }
                .onChange(of: item.id) { _, _ in scrub = nil; offset = 0 }
                .sheet(isPresented: $quality) { details(item).lunoAccent() }
                .sheet(isPresented: $queue) { QueueView().lunoAccent() }
                .sheet(isPresented: $lyrics) { LyricsView().lunoAccent() }
                .task(id: model.sleeve(item)) { shade = await CoverShade.load(model.sleeve(item)) }
                .task(id: item.id) { await findWords(item) }
            }
        }
        .lunoAccent().environment(\.colorScheme, .dark)
        .accessibilityAddTraits(.isModal)
        .alert("Luno", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
            Button("Закрити") { model.notice = nil }
        } message: { Text(model.notice ?? "") }
    }

    private func close() { model.showPlayer = false }

    private var following: Track? {
        let queue = model.library.queue
        guard queue.entries.indices.contains(queue.cursor + 1) else { return nil }
        return model.library.tracks[queue.entries[queue.cursor + 1].track]
    }

    private func reference(_ item: Track) -> SongReference {
        SongReference(title: item.title, artist: item.artist, link: item.id, suffix: -1, durationMS: Int(item.duration * 1000))
    }

    private func position(_ item: Track) -> Double { (scrub ?? engine.time) - LyricShift.load(item.id) }

    private func findWords(_ item: Track) async {
        words = nil
        guard item.live != true else { return }
        note = "Шукаємо текст пісні…"
        do {
            let result = try await LyricsRace.lookup(item, store: model.store, online: model.online, publicSearch: automatic, cached: nil) { words = $0 }
            if !Task.isCancelled { words = result }
        } catch { if !Task.isCancelled { note = "Тексту не знайдено. Уточнити пошук можна кнопкою тексту внизу плеєра." } }
    }

    private func header(_ item: Track) -> some View {
        HStack(spacing: 6) {
            Button(action: close) {
                Image(systemName: "chevron.down").font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Згорнути")
            Spacer(minLength: 0)
            Text(item.album.isEmpty ? item.source : item.album).font(.subheadline.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 0)
            TrackMenu(item: item)
        }
    }

    private func sleeve(_ item: Track, side: CGFloat) -> some View {
        ZStack {
            Cover(item: item, radius: 8)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.30), radius: 18, y: 8)
                .id(item.id)
                .transition(.opacity)
        }
        .animation(reduced ? nil : .easeInOut(duration: 0.35), value: item.id)
        .offset(x: reduced ? 0 : offset)
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 22)
            .onChanged { movement in
                if abs(movement.translation.width) > abs(movement.translation.height) {
                    offset = movement.translation.width * 0.5
                }
            }
            .onEnded { movement in
                let dx = movement.translation.width
                withAnimation(reduced ? nil : .spring(duration: 0.38, bounce: 0.12)) { offset = 0 }
                if abs(dx) > 60 && abs(dx) > abs(movement.translation.height) {
                    model.command(dx < 0 ? .next : .previous)
                }
            })
    }

    private func songInfo(_ item: Track) -> some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.title2.bold()).lineLimit(2).minimumScaleFactor(0.8)
                Text(item.artist).font(.body).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            AddToPlaylistButton(item: item)
            TrackHeart(item: item, size: 27)
        }
    }

    private var timeline: some View {
        PlayTimeline(time: engine.time, duration: engine.duration, scrub: $scrub) { model.command(.seek($0)) }
            .tint(.primary)
            .disabled(engine.duration <= 0)
            .accessibilityLabel("Позиція відтворення")
            .accessibilityValue((scrub ?? engine.time).clock)
    }

    private var transport: some View {
        let shuffled = model.library.queue.shuffled, loop = model.library.queue.mode
        return HStack(spacing: 0) {
            Button { model.shuffleUpcoming() } label: {
                Image(systemName: "shuffle").font(.title3).foregroundStyle(shuffled ? Color.accentColor : Color.primary)
                    .frame(width: 44, height: 54, alignment: .leading)
            }.accessibilityLabel(model.library.queue.shuffleLabel)
                .disabled(!model.library.queue.canShuffle)
            Spacer(minLength: 0)
            Button { model.command(.previous) } label: {
                Image(systemName: "backward.end.fill").font(.system(size: 30)).frame(width: 54, height: 54)
            }.accessibilityLabel("Попередній трек")
            Spacer(minLength: 0)
            Button { model.command(.toggle) } label: {
                ZStack {
                    if engine.loading { ProgressView().tint(.black) }
                    else { Image(systemName: engine.playing ? "pause.fill" : "play.fill").font(.system(size: 27, weight: .bold)) }
                }
                .foregroundStyle(.black).frame(width: 66, height: 66).background(.white, in: Circle())
            }.accessibilityLabel(engine.playing ? "Пауза" : "Відтворити")
            Spacer(minLength: 0)
            Button { model.command(.next) } label: {
                Image(systemName: "forward.end.fill").font(.system(size: 30)).frame(width: 54, height: 54)
            }.accessibilityLabel("Наступний трек")
            Spacer(minLength: 0)
            Button { model.cycleLoop() } label: {
                Image(systemName: loop == .one ? "repeat.1" : "repeat").font(.title3)
                    .foregroundStyle(loop == .off ? Color.primary : Color.accentColor)
                    .frame(width: 44, height: 54, alignment: .trailing)
            }.accessibilityLabel(loop.label)
                .accessibilityHint("Змінити режим повтору")
        }
        .buttonStyle(.plain)
    }

    private func extras(_ item: Track) -> some View {
        let audio = engine.quality(for: item)
        return HStack(spacing: 4) {
            RoutePicker(dark: true).frame(width: 32, height: 44).accessibilityLabel("Вибрати аудіовихід")
            Button { quality = true } label: {
                Text(engine.waiting ? "Чекаємо на мережу" : audio.short)
                    .font(.footnote.weight(.semibold)).foregroundStyle(audio.lossless ? Color(hex: "1ED760") : Color.primary.opacity(0.8))
                    .lineLimit(1).frame(minHeight: 44).contentShape(Rectangle())
            }.accessibilityHint("Якість джерела й аудіовихід")
            Spacer(minLength: 0)
            if item.networkSource && !item.local && item.canDownload && model.playable(item) {
                if model.downloading.contains(item.id) { ProgressView().frame(width: 44, height: 44) }
                else {
                    Button { model.download(item) } label: {
                        Image(systemName: "arrow.down.circle").font(.title3).frame(width: 44, height: 44)
                    }.accessibilityLabel("Завантажити оригінал")
                }
            } else if item.local {
                Image(systemName: "arrow.down.circle.fill").font(.title3).foregroundStyle(Color(hex: "1ED760"))
                    .frame(width: 44, height: 44).accessibilityLabel("На iPhone")
            }
            if let link = item.webURL {
                ShareLink(item: link) { Image(systemName: "square.and.arrow.up").font(.body).frame(width: 44, height: 44) }
                    .accessibilityLabel("Поділитися піснею")
            }
            if item.live != true {
                SpeedMenu(engine: engine)
                Button { lyrics = true } label: { Image(systemName: "quote.bubble").font(.body).frame(width: 44, height: 44) }
                    .accessibilityLabel("Текст")
            }
            Button { queue = true } label: { Image(systemName: "list.bullet").font(.title3).frame(width: 44, height: 44, alignment: .trailing) }
                .accessibilityLabel("Черга")
        }
        .buttonStyle(.plain)
    }
    private func details(_ item: Track) -> some View {
        let audio = engine.quality(for:item)
        return NavigationStack {
            List {
                LabeledContent("Джерело", value: item.source)
                if let url = item.webURL, url.scheme == "https" {
                    Link(destination: url) { Label("Сторінка треку", systemImage: "arrow.up.right.square") }
                }
                if !item.album.isEmpty { LabeledContent("Альбом", value: item.album) }
                LabeledContent("Формат", value: audio.description)
                if audio.verified && audio.codec == "MP3" {
                    Text((audio.bitrate ?? 0) >= 256000 ? "Високий бітрейт MP3 · зі втратами" : "MP3 · зі втратами").font(.subheadline.bold())
                }
                if !audio.lossless {
                    if let alternative = model.all.first(where:{ $0.id != item.id && $0.audio.lossless && model.playable($0) && $0.matchesRecording(item) }) {
                        Button("Слухати \(alternative.audio.codec) · \(alternative.source)") {
                            quality = false
                            model.play(alternative,among:[alternative])
                        }
                    } else {
                        Text("Для Lossless додай оригінал FLAC або ALAC через «Файли», Jellyfin або Subsonic. Зміна формату MP3 не відновить звук.").font(.footnote)
                    }
                }
                if let file = model.store.file(for:item) {
                    IntroCompareButton(source:file).id(item.id)
                }
                LabeledContent("Вихід", value: AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "iPhone")
                Text("Lossless позначає перевірений кодек джерела. Luno не може визначити історію перекодувань. iOS, Bluetooth або аудіопристрій можуть змінити сигнал.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .navigationTitle("Якість джерела").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { quality = false } }
        }.presentationDetents([.medium, .large])
    }
}

/// A broadcast has no length, so the seek bar gives way to what the station says.
struct OnAir: View {
    @ObservedObject var engine: PlaybackEngine
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(engine.heard.isEmpty ? " " : engine.heard).font(.body.weight(.semibold)).lineLimit(2)
            HStack(spacing: 6) {
                Circle().fill(.red).frame(width: 8, height: 8)
                Text("Прямий ефір").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).accessibilityElement(children: .combine)
    }
}

/// The real source and format of a catalogue song.
struct SourceLabel: View {
    @ObservedObject var engine: PlaybackEngine
    let track: Track?
    var body: some View {
        if let track {
            let audio = engine.quality(for: track)
            VStack(alignment: .leading, spacing: 1) {
                Text(engine.waiting ? "Чекаємо на мережу" : audio.short).font(.footnote.weight(.semibold))
                    .foregroundStyle(audio.lossless ? Color(hex: "1ED760") : Color.primary.opacity(0.8))
                Text(track.source).font(.caption2).foregroundStyle(.secondary)
            }.lineLimit(1).accessibilityElement(children: .combine)
        }
    }
}

struct RoutePicker: UIViewRepresentable {
    let dark: Bool
    func makeUIView(context: Context) -> AVRoutePickerView { AVRoutePickerView() }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = dark ? .white : .black
    }
}

struct QueueView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { model.shuffleUpcoming() } label: { Label(model.library.queue.shuffleLabel, systemImage: "shuffle") }
                        .disabled(!model.library.queue.canShuffle)
                    Button { model.cycleLoop() } label: { Label(model.library.queue.mode.label, systemImage: "repeat") }
                }
                Section("Позиція \(model.library.queue.cursor + 1) із \(model.library.queue.entries.count)") {
                    ForEach(model.library.queue.entries) { entry in
                        if let item = model.library.tracks[entry.track] {
                            Button {
                                if let index = model.library.queue.entries.firstIndex(of: entry) { model.select(index) }
                            } label: {
                                HStack(spacing: 11) {
                                    Cover(item: item).frame(width: 42, height: 42)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.title).lineLimit(1)
                                        SourceLine(item: item)
                                    }
                                    Spacer()
                                    if entry.id == model.library.queue.current?.id {
                                        Image(systemName: "waveform").foregroundStyle(.tint)
                                    }
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(!model.playable(item))
                                .listRowBackground(entry.id == model.library.queue.current?.id
                                                   ? Color.accentColor.opacity(0.13)
                                                   : Color(uiColor: .secondarySystemGroupedBackground))
                        }
                    }
                    .onMove { offsets, target in
                        model.editQueue { $0.move(fromOffsets: offsets, toOffset: target) }
                    }
                    .onDelete { indexes in model.editQueue { $0.remove(atOffsets: indexes) } }
                }
                Button("Залишити тільки поточний") {
                    let active = model.library.queue.current?.id
                    model.editQueue { $0.removeAll { $0.id != active } }
                }
            }
            .navigationTitle("Черга").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Закрити") { dismiss() } }
                ToolbarItem(placement: .primaryAction) { EditButton() }
            }
        }
    }
}
