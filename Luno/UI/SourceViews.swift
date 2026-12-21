import AuthenticationServices
import SwiftUI

/// A song that was touched while nobody has its sound.
struct AbsentSong: Identifiable {
    let song: SongReference
    let session: SongSession
    var searching = false
    /// The sources were asked just now, not some days ago.
    var asked = false
    var id: UUID { session.id }
}

/// The card over the tabs. What plays now plays on behind it.
struct AbsentLayer: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var sources = false
    @State private var more: SongReference?

    var body: some View {
        ZStack(alignment:.bottom) {
            if let card = model.absent {
                Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { model.dropAbsent() }.accessibilityHidden(true)
                VStack(alignment:.leading,spacing:14) {
                    HStack(spacing:13) {
                        SongCover(song:card.song).frame(width:60,height:60)
                        VStack(alignment:.leading,spacing:4) {
                            Text(card.song.title).font(.headline).lineLimit(2)
                            Text(card.song.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength:0)
                        Button { model.dropAbsent() } label: { Image(systemName:"xmark").font(.body.bold()).frame(width:44,height:44) }
                            .buttonStyle(.plain).accessibilityLabel("Закрити")
                    }
                    if card.searching {
                        HStack(spacing:10) { ProgressView(); Text("Шукаю аудіоджерело…").font(.subheadline) }.frame(minHeight:44)
                    } else {
                        Text(card.asked ? "У підключених джерелах запису не знайдено." : "Для фонового відтворення потрібен аудіофайл або доступний потік.")
                            .font(.subheadline.weight(.semibold))
                        ArtistPageButton(song:card.song,songs:card.session.songs)
                        Text("Вона лишається в плейлисті й сама стане доступною, щойно її файл з’явиться на Google Drive, на твоєму сервері або в Luno.")
                            .font(.footnote).foregroundStyle(.secondary)
                        HStack(spacing:10) {
                            Button("Шукати ще раз") { model.seek(card,again:true) }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                            Button("Джерела") { sources = true }.buttonStyle(.bordered)
                            Button("Додати файл") { model.dropAbsent(); model.showImporter = true }.buttonStyle(.bordered)
                        }.font(.footnote.bold()).lineLimit(1).minimumScaleFactor(0.8)
                        Button("Вибрати зі своєї музики або відкрити інші варіанти") { more = card.song }.font(.footnote)
                    }
                }
                .padding(18).frame(maxWidth:560)
                .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:18,style:.continuous))
                .padding(.horizontal,10).padding(.bottom,8)
                .accessibilityAddTraits(.isModal).accessibilityAction(.escape) { model.dropAbsent() }
                .transition(reduced ? .opacity : .move(edge:.bottom).combined(with:.opacity))
            }
        }
        .animation(reduced ? nil : .easeOut(duration:0.22),value:model.absent?.id)
        .sheet(isPresented:$sources) { ProfileSheet(page:.sources).lunoAccent() }
        .sheet(item:$more) { ReferencePlayer(song:$0).lunoAccent() }
    }
}

/// The listener's own recording for one song, chosen by hand when names in the file are different.
struct OwnCopyPicker: View {
    let song: SongReference
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var filter = ""
    @State private var found = [Track]()
    private var pool: [Track] {
        model.all.filter(\.local) + (model.subsonic == nil ? [] : ServerIndex.shared.tracks) + (model.drive?.folder == nil ? [] : ServerIndex.drive.tracks)
    }
    var body: some View {
        List {
            Section {
                ForEach(found.prefix(150)) { track in
                    Button { model.choose(track,for:song); dismiss() } label: {
                        VStack(alignment:.leading,spacing:3) {
                            Text(track.title).foregroundStyle(.primary)
                            Text("\(track.artist) · \(track.duration > 0 ? track.duration.clock : "тривалість невідома") · \(track.source)").font(.caption)
                                .foregroundStyle(Recording.compatible(song.seconds,track.duration) ? Color.secondary : Color.orange)
                        }
                    }
                }
            } header: { Text("\(song.title) · \(song.seconds.clock)") } footer: {
                Text(found.isEmpty ? "Нічого не знайдено. Додай файл або під’єднай Google Drive чи власний сервер." : "Помаранчева тривалість означає, що це інша версія запису.")
            }
        }
        .scrollContentBackground(.hidden).background { MusicBackdrop() }
        .navigationTitle("Моя музика").navigationBarTitleDisplayMode(.inline).searchable(text:$filter,prompt:"Назва або виконавець")
        .toolbar { if model.chosen[PlaylistAudit.name(song)] != nil { Button("Скинути") { model.choose(nil,for:song); dismiss() } } }
        .task(id:filter) {
            let all = pool, words = Recording.words(filter).split(separator:" ").map(String.init), seconds = song.seconds
            found = await Task.detached(priority:.userInitiated) {
                let rows = ServerLibrary.select(all,words)
                // Recordings of the same length first.
                return words.isEmpty ? rows.sorted { abs($0.duration - seconds) < abs($1.duration - seconds) } : rows
            }.value
        }
    }
}

/// What the playlists can play, the search for new sources and the list of what is missing.
struct PlaylistSources: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var audit = PlaylistAudit.shared
    @AppStorage("luno.hideMissing") private var hide = false
    var body: some View {
        Section {
            ForEach(SpotifyShelf.index.lists.prefix(6)) { list in
                let count = audit.counts[list.id.absoluteString] ?? .init(total:list.tracks.count)
                NavigationLink { ReferenceSongs(songs:list.tracks,name:list.name,source:list.url) } label: {
                    LabeledContent(list.name.trimmingCharacters(in:.whitespaces),value:"\(count.ready) із \(count.total)")
                }
            }
            LabeledContent("Унікальних пісень",value:String(audit.all.total))
            LabeledContent("Доступно",value:String(audit.all.ready)).fontWeight(.semibold)
            LabeledContent("Без аудіоджерела",value:String(audit.all.missing))
            if audit.freshTotal > 0 { LabeledContent("Знайдено нових джерел",value:String(audit.freshTotal)) }
            Button("Перевірити плейлисти ще раз") { model.refreshSources(); model.reviewPlaylists() }
            MissingExport(name:"Мої плейлисти",songs:SpotifyShelf.own)
            Toggle("Приховувати недоступні композиції",isOn:$hide)
        } header: { Text("Мої плейлисти") } footer: {
            Text("Після кожної зміни джерел Luno сама зіставляє твої файли з плейлистами за ISRC, назвою, виконавцем, версією та тривалістю. Приховані пісні лишаються в плейлистах.")
        }
        .onAppear { if audit.date == nil { model.reviewPlaylists() } }
    }
}

/// Sends the songs without a source as a table or as plain text.
struct MissingExport: View {
    let name: String
    let songs: [SongReference]
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Menu {
            let list = MissingSongs(name:name,songs:songs.filter { model.sourceState(of:$0) != .ready })
            ShareLink(item:MissingSongs.Table(list:list),preview:SharePreview("Відсутні пісні · CSV")) { Label("Таблиця CSV · \(list.songs.count)",systemImage:"tablecells") }
            ShareLink(item:MissingSongs.Plain(list:list),preview:SharePreview("Відсутні пісні · TXT")) { Label("Текст TXT · \(list.songs.count)",systemImage:"doc.plaintext") }
        } label: { Label("Експорт відсутніх",systemImage:"square.and.arrow.up") }
    }
}

// MARK: Google Drive

/// Sign-in, the folder and the state of the listener's music on Google Drive.
struct DriveConnection: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.webAuthenticationSession) private var browser
    @AppStorage("luno.drive.clientID") private var clientID = ""
    @ObservedObject private var index = ServerIndex.drive
    @State private var busy = false
    @State private var problem: String?
    @State private var leaving = false

    var body: some View {
        Section {
            if let account = model.drive {
                LabeledContent("Акаунт",value:account.name)
                NavigationLink { DriveFolders(id:"root",name:"Мій диск") } label: {
                    LabeledContent("Папка",value:account.folder == nil ? "Вибрати" : account.folderName)
                }
                if account.folder != nil {
                    NavigationLink { ServerLibrary(drive:true) } label: { LabeledContent("Пісень",value:String(index.count)) }
                    Button { index.sync() } label: { HStack { Text("Оновити каталог"); if index.syncing { Spacer(); ProgressView() } } }
                        .disabled(index.syncing || !model.online)
                    if let trouble = index.problem { Text(trouble).font(.footnote).foregroundStyle(.orange) }
                }
                Button("Від’єднати Google Drive",role:.destructive) { leaving = true }.disabled(busy)
                    .confirmationDialog("Від’єднати Google Drive?",isPresented:$leaving,titleVisibility:.visible) {
                        Button("Від’єднати",role:.destructive) { busy = true; Task { await model.disconnectDrive(); busy = false } }
                    } message: { Text("Файли на Диску, плейлисти й завантажені на iPhone копії залишаться.") }
            } else {
                TextField("Client ID для iOS",text:$clientID).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable)
                Button { signIn() } label: { HStack { Text("Увійти через Google"); if busy { Spacer(); ProgressView() } } }
                    .disabled(busy || !model.online || clientID.trimmingCharacters(in:.whitespaces).isEmpty)
            }
            NavigationLink("Як під’єднати") { DriveHelp() }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
        } header: { Text("Google Drive") } footer: {
            Text("Luno просить лише перегляд файлів. Пароль вводиться у вікні Google, токени лежать у В’язці ключів. Пісні грають потоком в оригінальній якості. На iPhone зберігаються лише ті, біля яких ти натиснеш стрілку завантаження.")
        }
    }

    private func signIn() {
        busy = true
        problem = nil
        Task {
            defer { busy = false }
            do {
                let login = try DriveLogin(clientID)
                let answer = try await browser.authenticate(using:login.address,callback:.customScheme(login.scheme),additionalHeaderFields:[:])
                model.useDrive(try await DriveClient.shared.finish(login,answer:answer))
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            } catch { problem = (error as? DriveIssue ?? .unavailable).localizedDescription }
        }
    }
}

/// Folders of the Drive, one level after another.
struct DriveFolders: View {
    let id: String
    let name: String
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var phase
    @State private var shelf: DriveShelf?
    @State private var loading = false
    @State private var problem: String?
    var body: some View {
        List {
            Section {
                Button { choose() } label: { Label("Вибрати «\(name)»",systemImage:"checkmark.circle.fill").font(.body.weight(.semibold)) }
            } footer: { Text("Luno прочитає музику в цій папці та в усіх папках усередині.") }
            Section {
                if let problem { Text(problem).foregroundStyle(.orange) }
                ForEach(shelf?.folders ?? [],id:\.id) { folder in
                    NavigationLink { DriveFolders(id:folder.id,name:folder.name) } label: { Label(folder.name,systemImage:"folder") }
                }
                if problem == nil, let note = shelf?.note { Text(note).foregroundStyle(.secondary) }
                Button { Task { await look() } } label: { HStack { Text("Оновити"); if loading { Spacer(); ProgressView() } } }.disabled(loading)
            } footer: { Text("Не бачиш своєї папки? " + DriveShelf.hint(model.drive?.name)) }
        }
        .refreshable { await look() }
        .scrollContentBackground(.hidden).background { MusicBackdrop() }
        .navigationTitle(name).navigationBarTitleDisplayMode(.inline)
        .overlay(alignment:.bottom) {
            if model.drive?.folder == id { Text("Цю папку вибрано").font(.footnote.bold()).padding(12).background(.thinMaterial,in:Capsule()).padding() }
        }
        .task { await look() }
        // Back from the Drive app, where the folder was made or filled.
        .onChange(of:phase) { _,now in if now == .active, shelf != nil { Task { await look() } } }
    }

    private func look() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do { shelf = try await DriveClient.shared.look(in:id); problem = nil }
        catch { if !Task.isCancelled { problem = (error as? DriveIssue ?? .unavailable).localizedDescription } }
    }

    private func choose() {
        Task {
            do {
                try await model.chooseDrive(id,name)
                problem = nil
            } catch { problem = (error as? DriveIssue ?? .storage).localizedDescription }
        }
    }
}

/// The steps that only the owner of the Google account can do.
struct DriveHelp: View {
    private let steps = [
        "Відкрий console.cloud.google.com під своїм акаунтом Google і створи проєкт, наприклад Luno. Це безкоштовно, картка не потрібна.",
        "У розділі «APIs & Services» → «Library» знайди Google Drive API й натисни «Enable».",
        "У «Google Auth Platform» заповни назву застосунку та свою пошту. Аудиторія: External.",
        "У розділі «Audience» натисни «Publish app», щоб був стан «In production». У стані «Testing» Google закінчує вхід через 7 днів.",
        "У розділі «Clients» створи клієнт типу iOS. Bundle ID: com.example.luno.iphone17.",
        "Скопіюй Client ID, він закінчується на .apps.googleusercontent.com, і встав його в Luno.",
        "Натисни «Увійти через Google». Google попередить, що застосунок не перевірено: це твій власний проєкт. Відкрий «Advanced», продовж і дозволь перегляд файлів.",
        "Вибери папку з музикою. Нові файли Luno знайде сама."
    ]
    var body: some View {
        List {
            Section {
                ForEach(Array(steps.enumerated()),id:\.offset) { number,text in
                    HStack(alignment:.firstTextBaseline,spacing:12) { Text("\(number + 1)").font(.headline).foregroundStyle(.tint); Text(text) }.padding(.vertical,3)
                }
            }
            Section { Link("Google Cloud Console ↗",destination:URL(string:"https://console.cloud.google.com")!) } footer: {
                Text("Клади на Диск лише файли, на які маєш право: куплені, власні або дозволені для завантаження. Підходять MP3, M4A (AAC, ALAC), FLAC, WAV, AAC та AIFF.")
            }
        }
        .scrollContentBackground(.hidden).background { MusicBackdrop() }
        .navigationTitle("Як під’єднати").navigationBarTitleDisplayMode(.inline)
    }
}
