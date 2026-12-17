import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("luno.artMotion") private var animatedArt = true
    @AppStorage("luno.deepBlack") private var deepBlack = false
    @AppStorage("luno.crossfade") private var crossfade = 0.0
    @AppStorage("luno.hideMissing") private var hideMissing = false
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var errorText: String?
    @State private var logout = false
    @AppStorage("lyrics.automaticPrivateLookup") private var automaticPrivateLookup = true

    var body: some View {
        NavigationStack {
            Form {
                Section("Прослуховування") {
                    Toggle("Не записувати історію та статистику",isOn:$model.privateSession)
                    NavigationLink("Статистика за тижнями") { ListeningWeeks() }
                    NavigationLink("Якість медіафайлів") { QualityView() }
                    NavigationLink("Пам’ять і кеш") { StorageView() }
                    NavigationLink("Музичні джерела") { SourcesView() }
                    Toggle("Приховувати недоступні композиції",isOn:$hideMissing)
                    Picker("Плавний перехід",selection:$crossfade) {
                        Text("Вимкнено").tag(0.0)
                        ForEach([3.0,6.0,9.0,12.0],id:\.self) { Text("\(Int($0)) с").tag($0) }
                    }
                    NavigationLink("Перевірка Luno") { LibraryCheck() }
                }
                Section {
                    Toggle("Офлайн-режим", isOn: Binding(get: { model.library.offline }, set: model.setOffline))
                        .disabled(busy)
                    LabeledContent("Треків на iPhone", value: String(model.all.filter(\.local).count))
                } footer: {
                    Text("В офлайн-режимі Luno відтворює імпортовані файли й завантажені оригінали. У черзі треки без копії пропускаються.")
                }
                Section("Вигляд") {
                    Picker("Тема", selection: $model.library.appearance) {
                        ForEach(Appearance.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                    }.pickerStyle(.segmented)
                    Toggle("Чорне тло темної теми",isOn:$deepBlack)
                    Toggle("Рухомий фон плеєра",isOn:$animatedArt)
                    Toggle("Акцент під обкладинку", isOn: $model.library.adaptive)
                    Text(model.library.adaptive ? "Акцент без обкладинки" : "Колір акценту")
                        .font(.subheadline).foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 32), spacing: 6)]) {
                        ForEach(Palette.colors, id: \.self) { color in
                            Button { model.library.accent = color } label: {
                                Circle().fill(Color(hex: color)).frame(width: 32, height: 32)
                                    .overlay {
                                        if model.library.accent == color {
                                            Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.black)
                                        }
                                    }.frame(height: 44)
                            }
                            .accessibilityLabel(colorName(color))
                            .accessibilityAddTraits(model.library.accent == color ? .isSelected : [])
                            .buttonStyle(.plain)
                        }
                    }
                }
                Section {
                    if let account = model.account {
                        LabeledContent("Користувач", value: account.username)
                        Text(account.server).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                        LabeledContent("Завантаження", value: account.canDownload ? "За дозволом треку" : "Заборонено")
                        Button("Вийти з Jellyfin", role: .destructive) { logout = true }.disabled(busy || model.library.offline)
                    } else {
                        TextField("https://music.example.org", text: $server)
                            .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        TextField("Користувач", text: $username)
                            .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Пароль", text: $password).textContentType(.password)
                        if let errorText { Text(errorText).font(.footnote).foregroundStyle(.red) }
                        Button { signIn() } label: {
                            HStack {
                                Text("Під’єднати Jellyfin")
                                if busy { Spacer(); ProgressView() }
                            }
                        }.disabled(!model.online || busy || server.isEmpty || username.isEmpty)
                    }
                } header: {
                    Text("Jellyfin")
                } footer: {
                    Text(model.library.offline ? "Вимкніть офлайн-режим, щоб керувати підключенням." :
                         "Вкажіть HTTPS-адресу свого сервера. Токен зберігається у В’язці ключів. Після входу відкрийте «Пошук».")
                }
                Section {
                    Toggle("Автопошук текстів для моїх файлів і серверів", isOn: $automaticPrivateLookup)
                } header: {
                    Text("Тексти пісень")
                } footer: {
                    Text("Коли відкрито текст пісні, Luno спочатку читає ваш LRC, TXT або вбудований текст. Для Jellyfin та OpenSubsonic також перевіряє тексти сервера. Потім Luno одночасно питає до 10 сайтів: LRCLIB, Lyrics.ovh, Unison, NetEase, KuGou, AZLyrics, SongLyrics, Vagalume, Lyrics On Demand і Paroles.net, а для пісень кирилицею ще Text-You. Перший текст порівнює з іншими. Пошук триває до 5 секунд. Сайти отримують назву й виконавця, а LRCLIB і KuGou також тривалість.")
                }
                Section("Відтворення") {
                    Text("Audius надає відкриті потоки. Пошукові запити з «Усе» та «Онлайн» надходять в Audius і на під’єднані музичні сервери. Лайки й плейлисти зберігаються у Luno.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("Перехід між піснями без паузи й плавний перехід працюють для файлів, власного сервера та відкритих потоків.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("Luno читає оригінальні файли без перекодування. Натисніть формат у плеєрі, щоб перевірити кодек і поточний аудіовихід.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Налаштування")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() }.disabled(busy) }
            .interactiveDismissDisabled(busy)
            .onChange(of: model.library.appearance) { _, _ in model.save() }
            .onChange(of: model.library.accent) { _, _ in model.save() }
            .onChange(of: model.library.adaptive) { _, _ in model.save() }
            .confirmationDialog("Вийти з Jellyfin?", isPresented: $logout, titleVisibility: .visible) {
                Button("Вийти", role: .destructive) {
                    busy = true
                    Task { await model.logout(); busy = false }
                }
            } message: { Text("Завантажені копії залишаться на iPhone. Їх можна вилучити в меню треку.") }
        }
    }

    private func colorName(_ hex: String) -> String {
        let names = ["Яскраво-зелений", "Кораловий", "Бурштиновий", "Зелений", "Бірюзовий", "Блакитний", "Фіолетовий", "Рожевий"]
        return names[Palette.colors.firstIndex(of: hex) ?? 0]
    }

    private func signIn() {
        busy = true
        errorText = nil
        Task {
            defer { password = ""; busy = false }
            do {
                model.account = try await JellyfinClient.shared.login(server: server, username: username, password: password)
            } catch {
                errorText = (error as? JellyfinError)?.localizedDescription ?? "Не вдалося підключитися. Перевірте адресу, мережу та сертифікат HTTPS."
            }
        }
    }
}

struct ServerConnection: View {
    @EnvironmentObject private var model: AppModel
    @State private var busy = false
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var remember = true
    @State private var problem: String?
    @State private var confirm = false

    var body: some View {
        Section {
            if let profile = model.subsonic {
                LabeledContent("Користувач",value:profile.username)
                Text(profile.server).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                LabeledContent("Завантаження",value:profile.canDownload ? "Дозволено" : "Не підтверджено")
                Button("Від’єднати сервер",role:.destructive) { confirm = true }
                    .disabled(busy)
                    .confirmationDialog("Від’єднати сервер?",isPresented:$confirm,titleVisibility:.visible) {
                        Button("Від’єднати",role:.destructive) { connect(false) }
                    } message: { Text("Завантажені копії та плейлисти залишаться на iPhone.") }
            } else {
                Group {
                    TextField("https://ноутбук.мережа.ts.net",text:$address)
                        .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Користувач",text:$username)
                        .textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Пароль сервера",text:$password).textContentType(.password)
                    Toggle("Зберегти пароль у В’язці ключів цього iPhone",isOn:$remember)
                    Button { connect(true) } label: { HStack { Text("Під’єднати сервер"); if busy { Spacer(); ProgressView() } } }
                        .disabled(busy || !model.online || address.isEmpty || username.isEmpty || password.isEmpty)
                }
            }
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red) }
            else if model.subsonic != nil { ServerStatus() }
        } header: {
            Text("Мій сервер · Navidrome")
        } footer: {
            Text("Адреса починається з https://, без /rest у кінці. Її показує скрипт налаштування або команда tailscale serve status. Пароль лежить лише у В’язці ключів цього iPhone. Підходить будь-який сервер з OpenSubsonic.")
        }
    }

    private func connect(_ login: Bool) {
        busy = true
        problem = nil
        Task {
            defer { password = ""; busy = false }
            do {
                if login {
                    model.useServer(try await SubsonicClient.shared.login(server:address,username:username,password:password,remember:remember))
                } else { try await model.disconnectSubsonic() }
            } catch {
                problem = (error as? SubsonicIssue)?.localizedDescription ??
                    (error as? JellyfinError)?.localizedDescription ?? "Не вдалося оновити підключення."
            }
        }
    }
}

/// How much of the own server Luno knows, and whether the server answers.
private struct ServerStatus: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var index = ServerIndex.shared
    var body: some View {
        LabeledContent("Пісень у каталозі",value:String(index.count))
        if let problem = index.problem { Text(problem).font(.footnote).foregroundStyle(.orange) }
        Button { index.sync() } label: { HStack { Text("Синхронізувати каталог"); if index.syncing { Spacer(); ProgressView() } } }
            .disabled(index.syncing || !model.online)
    }
}
