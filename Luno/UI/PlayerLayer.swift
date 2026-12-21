import SwiftUI

extension View {
    /// Every list starts its songs here, so one player and one bar serve the whole app.
    func plays(_ session: Binding<SongSession?>,closing: (() -> Void)? = nil) -> some View {
        modifier(SongLaunch(session:session,closing:closing))
    }

    /// Like a sheet: pulling the page down past its top closes it.
    func playerScroll(_ collapsed: Binding<Bool>,after height: CGFloat,close: @escaping () -> Void) -> some View {
        onScrollGeometryChange(for:Bool.self) { $0.contentOffset.y + $0.contentInsets.top > height } action: { _,value in
            collapsed.wrappedValue = value
        }
        .onScrollPhaseChange { old,new,context in
            let top = context.geometry.contentOffset.y + context.geometry.contentInsets.top
            if old == .interacting, new != .interacting, top < -80 { close() }
        }
    }
}

private struct SongLaunch: ViewModifier {
    @Binding var session: SongSession?
    let closing: (() -> Void)?
    @EnvironmentObject private var model: AppModel
    func body(content: Content) -> some View {
        content.onChange(of:session?.id) { _,id in
            guard id != nil, let chosen = session else { return }
            session = nil
            closing?()
            model.listen(chosen)
        }
    }
}

/// Both full players, above the tabs.
struct PlayerLayer: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var catalog: SongPlayback
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack {
            if let song = catalog.song {
                if catalog.open {
                    SongPage(song:song,clock:catalog.clock).transition(reduced ? .opacity : .move(edge:.bottom))
                }
            } else if model.showPlayer, model.current != nil {
                NowPlayingView().transition(reduced ? .opacity : .move(edge:.bottom))
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .animation(reduced ? nil : .spring(duration:0.4,bounce:0),value:catalog.open)
        .animation(reduced ? nil : .spring(duration:0.4,bounce:0),value:model.showPlayer)
        .ignoresSafeArea(.keyboard)
    }
}

/// The look of the bar above the tabs. A file, a lossless stream and a catalogue song all use it.
struct DockBar<Art: View,Heart: View>: View {
    let id: String
    let title: String
    let artist: String
    var lossless = false
    let shade: CoverShade
    let progress: Double
    let loading: Bool
    let playing: Bool
    let open: () -> Void
    let send: (PlaybackEngine.Command) -> Void
    @ViewBuilder let art: Art
    @ViewBuilder let heart: Heart
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing:0) {
            Button(action:open) {
                HStack(spacing:10) {
                    art.frame(width:42,height:42)
                    VStack(alignment:.leading,spacing:2) {
                        Text(title).font(.subheadline.bold()).lineLimit(1)
                        HStack(spacing:4) {
                            Text(artist).lineLimit(1).foregroundStyle(.white.opacity(0.78))
                            if lossless {
                                Text("• Lossless").fontWeight(.semibold).foregroundStyle(Color(hex:"1ED760")).fixedSize()
                                    .accessibilityLabel("Lossless")
                            }
                        }.font(.footnote)
                    }
                    Spacer(minLength:0)
                }
                .id(id).transition(.opacity).contentShape(Rectangle())
            }
            .accessibilityHint("Відкрити плеєр").buttonStyle(.plain)
            RoutePicker(dark:true).frame(width:30,height:42).padding(.horizontal,4).accessibilityLabel("Вибрати аудіовихід")
            heart
            Button { send(.toggle) } label: {
                ZStack {
                    if loading { ProgressView().tint(.white) }
                    else { Image(systemName:playing ? "pause.fill" : "play.fill").font(.system(size:22,weight:.bold)) }
                }.frame(width:44,height:46).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel(playing ? "Пауза" : "Відтворити")
        }
        .padding(.leading,7).padding(.trailing,4).padding(.vertical,7)
        .foregroundStyle(.white).background { shade.deep }
        .overlay(alignment:.bottom) { ThinProgress(value:progress).padding(.horizontal,20) }
        .clipShape(RoundedRectangle(cornerRadius:22,style:.continuous))
        .animation(reduced ? nil : .easeInOut(duration:0.22),value:id)
        .animation(reduced ? nil : .easeInOut(duration:0.4),value:shade)
        .simultaneousGesture(DragGesture(minimumDistance:28).onEnded { value in
            let dx = value.translation.width, dy = value.translation.height
            if abs(dx) > 55, abs(dx) > abs(dy) * 1.4 { send(dx < 0 ? .next : .previous) }
            else if dy < -42, abs(dy) > abs(dx) { open() }
        })
        .accessibilityAction(named:"Наступний трек") { send(.next) }
        .accessibilityAction(named:"Попередній трек") { send(.previous) }
        .padding(.horizontal,8)
    }
}

struct ThinProgress: View {
    let value: Double
    var body: some View {
        GeometryReader { geo in
            Capsule().fill(.white.opacity(0.25))
                .overlay(alignment:.leading) { Capsule().fill(.white).frame(width:geo.size.width * max(0,min(1,value))) }
        }.frame(height:2)
    }
}

/// The bar for a catalogue song.
struct SongDock: View {
    let song: SongReference
    @ObservedObject var clock: SongClock
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var catalog: SongPlayback
    @State private var shade = CoverShade.neutral
    var body: some View {
        DockBar(id:song.id,title:song.title,artist:song.artist,lossless:catalog.track != nil && model.engine.liveInfo?.lossless == true,shade:shade,
                progress:clock.length > 0 ? clock.seconds / clock.length : 0,
                loading:catalog.wanted && !clock.playing,playing:catalog.wanted,
                open:{ catalog.open = true },send:catalog.command) {
            SongCover(song:song)
        } heart: { SongHeart(song:song,size:22) }
            .task(id:song.artwork(large:false)) { shade = await CoverShade.load(song.artwork(large:false)) }
    }
}

// MARK: Parts of both full players

/// Stays on top once the controls have scrolled away.
struct PlayerTopBar<Heart: View>: View {
    let title: String
    let artist: String
    let shade: CoverShade
    let progress: Double
    let playing: Bool
    let toggle: () -> Void
    @ViewBuilder let heart: Heart
    var body: some View {
        HStack(spacing:4) {
            VStack(alignment:.leading,spacing:2) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(artist).font(.footnote).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            }
            Spacer(minLength:0)
            heart
            Button(action:toggle) {
                Image(systemName:playing ? "pause.fill" : "play.fill").font(.title3.bold()).frame(width:44,height:44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(playing ? "Пауза" : "Відтворити")
        }
        .foregroundStyle(.white).padding(.leading,20).padding(.trailing,10).padding(.vertical,5)
        .background { ZStack { Color(hex:"121212"); shade.deep }.ignoresSafeArea(edges:.top) }
        .overlay(alignment:.bottom) { ThinProgress(value:progress) }
        .transition(.opacity)
    }
}

extension View {
    func playerCard() -> some View {
        frame(maxWidth:.infinity,alignment:.leading).background(Color(hex:"242424"))
            .clipShape(RoundedRectangle(cornerRadius:12,style:.continuous))
    }
}

struct NextCard<Art: View>: View {
    let title: String
    let artist: String
    let queue: () -> Void
    let play: () -> Void
    @ViewBuilder let art: Art
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("Що далі").font(.headline)
                Spacer()
                Button("Відкрити чергу",action:queue).font(.footnote.bold()).foregroundStyle(Color.accentColor)
            }
            Button(action:play) {
                HStack(spacing:12) {
                    art.frame(width:50,height:50)
                    VStack(alignment:.leading,spacing:3) {
                        Text(title).font(.body.weight(.medium)).lineLimit(1)
                        Text(artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength:0)
                }.contentShape(Rectangle())
            }.accessibilityHint("Увімкнути наступну пісню")
        }.buttonStyle(.plain).padding(16).playerCard()
    }
}

/// Everything below the lyrics, the same for every kind of song.
struct PlayerStory: View {
    let song: SongReference
    let close: () -> Void
    @EnvironmentObject private var model: AppModel
    var body: some View {
        let name = Recording.lead(song.artist)
        ArtistCard(name:name,song:song.title,close:close).id(name)
        SongCredits(song:song) { person in model.find(person); close() }
    }
}

struct ArtistCard: View {
    let name: String
    var song = ""
    let close: () -> Void
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var followed = FollowedArtists.shared
    @State private var note: ArtistNotes.Note?
    @State private var whole = false

    var body: some View {
        VStack(spacing:18) {
            if let note {
                about(note)
                if !note.top.isEmpty || note.id != nil { shelf(note) }
                if let id = note.id { SimilarMusic(artist:id,song:song) }
            }
        }
        .task(id:"\(name)|\(model.online)") {
            guard model.online, note == nil else { return }
            let found = await ArtistNotes.shared.find(name)
            guard !Task.isCancelled else { return }
            note = found
            guard var full = found, full.text == nil else { return }
            (full.text,full.page) = await ArtistNotes.shared.story(full)
            if !Task.isCancelled { note = full }
        }
    }

    private func about(_ note: ArtistNotes.Note) -> some View {
        VStack(alignment:.leading,spacing:0) {
            if let photo = note.photo {
                LoadedCover(url:photo,pixels:640).frame(height:250).clipped()
                    .overlay { LinearGradient(colors:[.black.opacity(0.45),.clear],startPoint:.top,endPoint:.center) }
                    .overlay(alignment:.topLeading) { Text("Про виконавця").font(.headline).padding(16) }
                    .accessibilityHidden(true)
            } else { Text("Про виконавця").font(.headline).padding([.top,.horizontal],16) }
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    VStack(alignment:.leading,spacing:3) {
                        Text(note.name).font(.title3.bold())
                        if let fans = note.fans {
                            Text("Шанувальників у Deezer: " + fans.formatted(.number.locale(Locale(identifier:"uk_UA"))))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength:8)
                    let mine = followed.contains(note.name)
                    Button(mine ? "Ви підписані" : "Підписатися") { followed.toggle(note.name) }
                        .font(.footnote.bold()).buttonStyle(.plain).padding(.horizontal,14).frame(minHeight:34)
                        .overlay { Capsule().stroke(Color.primary.opacity(mine ? 0.9 : 0.4)) }
                        .frame(minHeight:44).contentShape(Rectangle()).sensoryFeedback(.selection,trigger:mine)
                }
                if let text = note.text {
                    Button { whole.toggle() } label: {
                        Text(text).font(.subheadline).foregroundStyle(.secondary).lineLimit(whole ? nil : 3)
                            .multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityHint(whole ? "Згорнути" : "Показати більше")
                    if let page = note.page { Link("Вікіпедія · CC BY-SA",destination:page).font(.caption2).foregroundStyle(.secondary) }
                }
            }.padding(16)
        }.playerCard()
    }

    private func shelf(_ note: ArtistNotes.Note) -> some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Огляд \(note.name)").font(.headline).padding(.horizontal,16)
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:12) {
                    if !note.top.isEmpty {
                        tile("Пісні\n\(note.name)",note.top.first?.artwork(large:false)) {
                            model.listen(SongSession(songs:note.top,name:"Популярне · \(note.name)"))
                        }
                    }
                    tile("Усі пісні\nв пошуку",note.top.dropFirst().first?.artwork(large:false)) { model.find(note.name); close() }
                }.padding(.horizontal,16)
            }
        }.padding(.vertical,16).playerCard()
    }

    private func tile(_ title: String,_ cover: URL?,_ action: @escaping () -> Void) -> some View {
        Button(action:action) {
            RemoteCover(url:cover,pixels:400,radius:0).frame(width:124,height:124).frame(width:124,height:190)
                .scaleEffect(1.55).frame(width:124,height:190).clipped()
                .overlay { LinearGradient(colors:[.clear,.black.opacity(0.8)],startPoint:.center,endPoint:.bottom) }
                .overlay(alignment:.bottomLeading) {
                    Text(title).font(.footnote.bold()).foregroundStyle(.white).lineLimit(3).multilineTextAlignment(.leading).padding(10)
                }
                .clipShape(RoundedRectangle(cornerRadius:8,style:.continuous)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(title.replacingOccurrences(of:"\n",with:" "))
    }
}
