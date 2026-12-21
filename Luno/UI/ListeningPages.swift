import SwiftUI

/// How songs follow each other and how they sound. Every switch here changes what is really heard.
struct PlaybackView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("luno.crossfade") private var crossfade = 0.0
    @AppStorage("luno.crossfade.last") private var last = 6.0
    @AppStorage(SoundShape.monoKey) private var mono = false
    @AppStorage(SoundShape.evenKey) private var even = false

    var body: some View {
        List {
            Section {
                Toggle(isOn:Binding(get:{ crossfade > 0 },set:{ crossfade = $0 ? max(1,last) : 0 })) { name("Плавний перехід","Одна пісня стихає, поки починається наступна.") }
                if crossfade > 0 {
                    HStack(spacing:14) {
                        Slider(value:Binding(get:{ crossfade },set:{ crossfade = $0; last = $0 }),in:1...12,step:1) { Text("Тривалість переходу") }
                            .accessibilityValue("\(Int(crossfade)) с")
                        Text("\(Int(crossfade)) с").font(.subheadline.monospacedDigit()).frame(width:46,alignment:.trailing)
                    }
                }
            } footer: { Text("Діє з наступної пісні. Для дуже коротких записів перехід не вмикається.") }
            Section { SpeedPicker(engine:model.engine) } footer: {
                Text("Slowed робить пісню повільнішою й нижчою, Speed Up швидшою й вищою. Distorted навмисно перевантажує звук. Не діє на радіо та YouTube. Після перезапуску Luno звук знову звичайний.")
            }
            Section {
                Toggle(isOn:$mono) { name("Моно","Обидва навушники грають той самий звук.") }
                Toggle(isOn:$even) { name("Вирівнювання гучності","Тихі пісні стають гучнішими, а гучні тихішими.") }
            } footer: {
                Text("Коли обидва перемикачі вимкнено, а швидкість звичайна, Luno не змінює звук і файл грає як є. Гучність підлаштовується за перші секунди пісні. На радіо ці перемикачі не діють.")
            }
        }
        .scrollContentBackground(.hidden).background { MusicBackdrop() }
        .navigationTitle("Відтворення").navigationBarTitleDisplayMode(.inline)
        .onChange(of:mono) { _,_ in model.engine.shapeSound() }
        .onChange(of:even) { _,_ in model.engine.shapeSound() }
    }

    private func name(_ title: String,_ note: String) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(title)
            Text(note).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

/// Every way to bring own music into Luno, on one page.
struct ImportMusicView: View {
    @EnvironmentObject private var model: AppModel
    @State private var confirm = false
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                Text("Звідки взяти музику?").font(.wide(.title2)).accessibilityAddTraits(.isHeader)
                Text("Luno копіює або програє лише ті записи, до яких ти маєш доступ.").font(.subheadline).foregroundStyle(.secondary).padding(.bottom,12)
                Button { model.showImporter = true } label: { row("Файли","FLAC, ALAC, MP3, AAC, WAV і тексти LRC","folder.fill") }
                    .disabled(model.importing != nil)
                Button { confirm = true } label: { row("Музика на iPhone","Пісні без захисту з програми «Музика»","music.note.house.fill") }
                    .disabled(model.importing != nil || model.locked)
                NavigationLink { page("Google Drive") { DriveConnection() } } label: { row("Google Drive",model.drive?.folder == nil ? "Папка з твоєю музикою" : "Під’єднано","externaldrive.fill") }
                NavigationLink { page("Мій сервер") { ServerConnection() } } label: { row("Мій сервер",model.subsonic == nil ? "Navidrome або інший OpenSubsonic" : "Під’єднано","server.rack") }
                NavigationLink { SiteHub(title:"") } label: { row("Сайти з музикою","Bandcamp, Jamendo, Internet Archive та інші","arrow.down.circle.fill") }
                if let message = model.importing { HStack(spacing:10) { ProgressView(); Text(message).font(.footnote) }.padding(.top,8) }
            }.buttonStyle(.plain).padding(17)
        }
        .background { MusicBackdrop() }.navigationTitle("Додати музику").navigationBarTitleDisplayMode(.inline)
        .alert("Додати музику з iPhone?",isPresented:$confirm) {
            Button("Перевірити медіатеку") { Task { await model.scanPhoneMusic() } }
            Button("Скасувати",role:.cancel) {}
        } message: { Text("Luno збереже назви й посилання на локальні пісні без захисту. Аудіо залишиться в програмі «Музика».") }
    }

    private func page<Content: View>(_ title: String,@ViewBuilder _ content: () -> Content) -> some View {
        List { content() }.scrollContentBackground(.hidden).background { MusicBackdrop() }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ title: String,_ note: String,_ symbol: String) -> some View {
        HStack(spacing:14) {
            VStack(alignment:.leading,spacing:4) {
                Text(title).font(.headline)
                Text(note).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.leading)
            }
            Spacer(minLength:0)
            Image(systemName:symbol).font(.title2).frame(width:34)
        }
        .padding(.horizontal,18).frame(maxWidth:.infinity,minHeight:78,alignment:.leading)
        .background(Color.primary.opacity(0.07),in:RoundedRectangle(cornerRadius:22,style:.continuous))
        .contentShape(RoundedRectangle(cornerRadius:22,style:.continuous))
    }
}

/// The parts of the used space in one bar. The colours repeat in the list below it.
struct StorageBar: View {
    struct Part: Identifiable {
        let id: String
        let bytes: Int
        let color: Color
    }
    let parts: [Part]
    let whole: Int
    var body: some View {
        GeometryReader { geo in
            HStack(spacing:2) {
                ForEach(parts.filter { $0.bytes > 0 }) { part in
                    part.color.frame(width:max(3,geo.size.width * CGFloat(part.bytes) / CGFloat(max(whole,1))))
                }
                Spacer(minLength:0)
            }
        }
        .frame(height:14).background(Color.primary.opacity(0.10)).clipShape(Capsule()).accessibilityHidden(true)
    }
}
