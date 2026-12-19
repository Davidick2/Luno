import SwiftUI
import UniformTypeIdentifiers

@main
struct LunoApp: App {
    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
                Color.clear
            } else {
                LunoSession()
            }
        }
    }
}

private struct LunoSession: View {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase
    @State private var away = false

    var body: some View {
        RootView()
            .environmentObject(model)
            .environmentObject(model.engine)
            .environmentObject(model.catalog)
            .environment(\.locale, Locale(identifier: "uk_UA"))
            .preferredColorScheme(scheme)
            .onChange(of: phase) { _, value in
                if value != .active { model.save() }
                if value == .background {
                    away = true
                    model.catalog.leave()
                    let playing = (model.catalog.track ?? model.current).flatMap { model.engine.cached($0) }
                    Task { await CacheKeeper.shared.tidy(model.store,playing:playing) }
                }
                if value == .active, away { away = false; model.returned() }
            }
            #if DEBUG
            .task { await BackgroundCheck.run(model) }
            #endif
            .task(id: phase) {
                if phase == .active {
                    let playing = (model.catalog.track ?? model.current).flatMap { model.engine.cached($0) }
                    await CacheKeeper.shared.tidy(model.store,playing:playing)
                    await model.importUSB()
                }
            }
            .task(id: phase) {
                // New songs arrive without a new version of the app.
                guard phase == .active else { return }
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled, model.online else { return }
                model.refreshSources()
                await SongVault.shared.refreshDaily(expensive: model.engine.expensive)
            }
    }

    private var scheme: ColorScheme? {
        switch model.library.appearance {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

#if DEBUG
/// Started by Tools/test-ios.sh only. Plays songs of the public Navidrome demo through the loader that Google Drive uses too,
/// and writes down every second how the sound goes on while another app is in front.
@MainActor private enum BackgroundCheck {
    static func run(_ model: AppModel) async {
        guard ProcessInfo.processInfo.environment["LUNO_BACKGROUND_CHECK"] == "1" else { return }
        let file = URL.documentsDirectory.appendingPathComponent("luno-background.txt")
        var lines = [String]()
        func note(_ text: String) { lines.append(text); try? Data(lines.joined(separator: "\n").utf8).write(to: file) }
        note("start")
        do {
            let account = try await SubsonicClient.shared.login(server: "https://demo.navidrome.org", username: "demo", password: "demo", remember: false)
            model.subsonic = account
            let songs = Array(try await SubsonicClient.shared.search("").filter { $0.duration > 90 }.prefix(3))
            guard let first = songs.first, songs.count > 1 else { return note("no songs") }
            model.play(first, among: songs)
            for second in 0..<60 {
                try await Task.sleep(for: .seconds(1))
                let state = UIApplication.shared.applicationState == .background ? "background" : "front"
                note("\(second) \(state) song \(songs.firstIndex { $0.id == model.current?.id } ?? -1) at \(Int(model.engine.time)) playing \(model.engine.playing)")
                // The next song has to begin while Luno is not on screen.
                if second == 25 { model.command(.seek(first.duration - 8)) }
            }
            note("done")
        } catch { note("failed \(error.localizedDescription)") }
    }
}
#endif

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var catalog: SongPlayback
    @Environment(\.colorScheme) private var scheme
    @State private var artworkColor: String?
    @State private var newName = ""
    @State private var page: ProfilePage?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var accent: Color {
        let hex = model.library.adaptive ? artworkColor ?? model.library.accent : model.library.accent
        return Palette.accent(hex, dark: scheme == .dark)
    }

    var body: some View {
        Group {
            if model.locked {
                ContentUnavailableView("Медіатеку не відкрито", systemImage: "lock.fill",
                                       description: Text(MediaIssue.locked.localizedDescription))
            } else {
                TabView(selection: $model.selectedTab) {
                    tabPage { HomeView() }.tag(0)
                    tabPage { SearchView() }.tag(2)
                    tabPage { LibraryView() }.tag(1)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    dock
                }
                .accessibilityHidden(catalog.open || model.showPlayer || model.absent != nil)
                .overlay { drawer }
                .overlay(alignment: .bottom) { AbsentLayer() }
                .overlay { PlayerLayer() }
            }
        }
        .sheet(item: $page) { ProfileSheet(page: $0).accentColor(accent).tint(accent) }
        .onChange(of: catalog.open) { _, open in if open { page = nil } }
        .onChange(of: model.showPlayer) { _, open in if open { page = nil } }
        .onChange(of: model.absent?.id) { _, id in if id != nil { page = nil } }
        .alert("Новий плейлист", isPresented: $model.createPlaylist) {
            TextField("Назва плейлиста", text: $newName)
            Button("Створити") {
                model.addPlaylist(newName)
                newName = ""
                model.selectedTab = 1
            }.disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("Скасувати", role: .cancel) { newName = "" }
        }
        .sheet(isPresented: $model.showSettings) { SettingsView().accentColor(accent).tint(accent) }
        .fileImporter(isPresented: $model.showImporter,
                      allowedContentTypes: [.audio, UTType(filenameExtension: "flac") ?? .audio,
                                            UTType(filenameExtension: "lrc") ?? .plainText],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await model.importFiles(urls) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { model.notice = error.localizedDescription }
            }
        }
        .alert("Luno", isPresented: Binding(get: { model.notice != nil && !model.showPlayer && !model.showSettings },
                                             set: { if !$0 { model.notice = nil } })) {
            Button("Закрити") { model.notice = nil }
        } message: { Text(model.notice ?? "") }
        .task(id: model.current.flatMap { $0.hasArt && model.library.adaptive ? $0.id : nil }) {
            artworkColor = nil
            guard let item = model.current, item.hasArt, model.library.adaptive else { return }
            let file = model.store.art(item.id)
            let hue = await Task.detached(priority: .utility) { Palette.extract(file) }.value
            if !Task.isCancelled { artworkColor = hue }
        }
        .accentColor(accent)
        .tint(accent)
    }

    private var drawer: some View {
        ZStack(alignment: .leading) {
            if model.showDrawer {
                Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { model.showDrawer = false }
                    .transition(.opacity).accessibilityHidden(true)
                ProfileDrawer { target in
                    model.showDrawer = false
                    page = target
                }
                .containerRelativeFrame(.horizontal) { width, _ in min(380, width * 0.86) }
                .transition(reduced ? .opacity : .move(edge: .leading))
                .gesture(DragGesture(minimumDistance: 25).onEnded { if $0.translation.width < -50 { model.showDrawer = false } })
            }
        }.animation(reduced ? nil : .easeOut(duration: 0.24), value: model.showDrawer)
    }

    private func tabPage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack { content() }.toolbar(.hidden, for: .tabBar)
    }

    private var dock: some View {
        VStack(spacing: 4) {
            if let message = model.importing {
                HStack { ProgressView(); Text(message).font(.footnote.weight(.medium)) }
                    .padding(9).background(.regularMaterial, in: Capsule())
            }
            if let batch = model.batch {
                HStack(spacing:10) {
                    Image(systemName:"arrow.down.circle.fill").foregroundStyle(.tint)
                    ProgressView(value:Double(batch.processed),total:Double(batch.total))
                    Text("\(batch.processed) із \(batch.total)").font(.caption.monospacedDigit())
                    Button { model.cancelBatch() } label: {
                        Image(systemName:"xmark.circle.fill").frame(width:44,height:44)
                    }.accessibilityLabel("Зупинити завантаження")
                }.padding(.leading,16).padding(.trailing,6)
            }
            if let song = catalog.song { SongDock(song: song, clock: catalog.clock) }
            else if let item = model.current { MiniPlayer(item: item) }
            HStack(spacing: 0) {
                tab(0, "Головна", "house", "house.fill")
                tab(2, "Пошук", "magnifyingglass", "magnifyingglass")
                tab(1, "Моя бібліотека", "books.vertical", "books.vertical.fill")
                Menu {
                    Button { model.createPlaylist = true } label: { Label("Новий плейлист", systemImage: "music.note.list") }
                    ImportButton()
                    Button { page = .sources } label: { Label("Мій музичний сервер", systemImage: "server.rack") }
                } label: {
                    tabIcon("Створити", "plus", selected: false)
                }
            }
            .padding(.horizontal, 4)
            .padding(.top, 4)
        }
        .padding(.top, 10)
        .background {
            LinearGradient(stops: [.init(color: backdrop.opacity(0), location: 0), .init(color: backdrop.opacity(0.88), location: 0.16),
                                   .init(color: backdrop, location: 1)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
        }
    }

    private var backdrop: Color { scheme == .dark ? Color(hex: "121212") : Color(hex: "F8F8F8") }

    private func tab(_ index: Int, _ title: String, _ symbol: String, _ active: String) -> some View {
        let selected = model.selectedTab == index
        return Button { model.selectedTab = index } label: {
            tabIcon(title, selected ? active : symbol, selected: selected)
        }.buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func tabIcon(_ title: String, _ symbol: String, selected: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 22, weight: selected ? .bold : .medium))
                .frame(height: 25)
            Text(title).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
        }
        .foregroundStyle(selected ? Color.primary : Color.secondary)
        .frame(maxWidth: .infinity, minHeight: 49)
        .contentShape(Rectangle())
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}
