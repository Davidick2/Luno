import SwiftUI

/// What Luno takes on the iPhone, the limit of the cache and the button that empties it.
struct StorageView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(CacheLimit.key) private var limit = CacheLimit.normal.rawValue
    @State private var report: StorageReport?
    @State private var busy = false
    @State private var freed: Int?

    private func size(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style:.file).locale(Locale(identifier:"uk_UA"))) }

    private static func parts(_ report: StorageReport) -> [StorageBar.Part] {
        [StorageBar.Part(id:"Моя музика на iPhone",bytes:report.music,color:Color(hex:"1ED760")),
         StorageBar.Part(id:"Застосунок",bytes:report.app,color:Color(hex:"70B6FF")),
         StorageBar.Part(id:"Медіатека, каталог і налаштування",bytes:report.data,color:Color(hex:"B49AFF")),
         StorageBar.Part(id:"Кеш музики",bytes:report.sound,color:Color(hex:"F2B753")),
         StorageBar.Part(id:"Кеш обкладинок",bytes:report.covers,color:Color(hex:"FF785F")),
         StorageBar.Part(id:"Інші тимчасові дані",bytes:report.other,color:Color(hex:"8E8E93"))]
    }

    var body: some View {
        List {
            Section {
                if let report {
                    let parts = Self.parts(report)
                    VStack(alignment:.leading,spacing:12) {
                        Text(size(report.counted)).font(.wide(.largeTitle,.bold))
                        StorageBar(parts:parts,whole:CacheLimit.budget)
                        Text("із 500 МБ, які Luno собі дозволяє").font(.footnote).foregroundStyle(.secondary)
                    }.padding(.vertical,10)
                    ForEach(parts) { part in
                        LabeledContent {
                            Text(size(part.bytes))
                        } label: { HStack(spacing:10) { Circle().fill(part.color).frame(width:9,height:9); Text(part.id) } }
                    }
                    LabeledContent("Місце для нових файлів",value:size(report.spaceForFiles)).fontWeight(.semibold)
                } else { ProgressView() }
            } header: { Text("Використання пам’яті") } footer: {
                Text("500 МБ включають застосунок, твої файли й кеш. Збережені пісні можна видалити в медіатеці, кеш очищається автоматично. Для відтворення залишається резерв 30 МБ.")
            }
            Section {
                Picker("Максимальний розмір кешу",selection:$limit) {
                    ForEach(CacheLimit.allCases) { Text($0.name).tag($0.rawValue) }
                }.pickerStyle(.inline).labelsHidden()
            } header: { Text("Максимальний розмір кешу") } footer: {
                if let report, let choice = CacheLimit(rawValue:limit) {
                    let allowed = choice.allowed(app:report.app,data:report.data + report.music)
                    if allowed < choice.bytes {
                        Text("У межах 500 МБ кеш зараз обмежено до \(size(allowed)).")
                    } else {
                        Text("Коли місце закінчується, першою зникає пісня, яку ти найдовше не слухав. Цілу пісню Luno тримає, лише поки вона грає або стоїть наступною. Після прослуховування файл зникає.")
                    }
                }
            }
            Section {
                Button(role:.destructive) {
                    busy = true
                    let before = report?.cache ?? 0
                    Task {
                        let playing = (model.catalog.track ?? model.current).flatMap { model.engine.cached($0) }
                        let after = await CacheKeeper.shared.clear(model.store,playing:playing)
                        report = after
                        freed = max(0,before - after.cache)
                        busy = false
                    }
                } label: { HStack { Text("Очистити кеш"); if busy { Spacer(); ProgressView() } } }.disabled(busy || report == nil)
                if let freed { Text("Звільнено \(size(freed)).").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .scrollContentBackground(.hidden).background { MusicBackdrop() }
        .navigationTitle("Пам’ять і кеш").navigationBarTitleDisplayMode(.inline)
        .onAppear { limit = CacheLimit.chosen().rawValue }
        .task(id:limit) {
            let playing = (model.catalog.track ?? model.current).flatMap { model.engine.cached($0) }
            report = await CacheKeeper.shared.tidy(model.store,playing:playing)
        }
    }
}

/// Where the music comes from, what each source can really do, and the switches for them.
struct SourcesView: View {
    @State private var off = OpenSources.off()
    @State private var counts = SongVault.Counts()
    var body: some View {
        List {
            PlaylistSources()
            DriveConnection()
            ServerConnection()
            Section { NavigationLink("Музика мого сервера") { ServerLibrary() } }
            Section {
                ForEach(MusicProviders.all,id:\.name) { source in
                    Toggle(isOn:Binding(get:{ !off.contains(source.name) },set:{ OpenSources.set(source.name,$0); off = OpenSources.off() })) {
                        row(source.name,source.quality,source.terms)
                    }
                }
            } header: { Text("Відкриті джерела") } footer: {
                Text("Вимкнене джерело Luno не питає й не підставляє до пісень. Плейлисти та улюблені не змінюються.")
            }
            Section("Завжди доступно") {
                row("Мої файли","Оригінал, до 24 біт","Файли залишаються на iPhone")
                row("Jellyfin","Оригінал із твого сервера","Підключення в налаштуваннях")
                row("Apple Music","Потребує платної підписки Apple","Необов’язково: кнопка «Інші джерела» біля пісні")
                row("Радіо","AAC або MP3, бітрейт станції","Каталог Radio Browser, потоки самих станцій")
            }
            Section("Каталог") {
                LabeledContent("Можна слухати повністю",value:String(counts.playable))
                LabeledContent("Аудіоджерело ще не знайдено",value:String(counts.songs - counts.playable))
            }
            Section { } footer: {
                Text("Для кожної пісні Luno спершу бере твій файл, Google Drive або власний сервер, далі перевірене відкрите джерело, далі шукає такий самий запис в інших. Серед однакових записів перемагає підтверджений Hi-Res, потім Lossless, MP3 320 чи AAC 256 і решта. Усі джерела грають у фоні та із заблокованим екраном.")
            }
        }
        .scrollContentBackground(.hidden).background { MusicBackdrop() }
        .navigationTitle("Музичні джерела").navigationBarTitleDisplayMode(.inline)
        .task { counts = await SongVault.shared.counts() }
    }

    private func row(_ name: String,_ quality: String,_ terms: String) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(name).font(.body.weight(.semibold))
            Text(quality).font(.subheadline)
            Text(terms).font(.footnote).foregroundStyle(.secondary)
        }.padding(.vertical,2)
    }
}
