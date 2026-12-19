import Foundation
import Combine
import Network
import Security
import SwiftUI
import UIKit

@MainActor
final class AppModel: ObservableObject {
    @Published var library = LibraryState()
    @Published var account: JellyfinAccount?
    @Published var subsonic: SubsonicAccount?
    @Published var drive: DriveAccount?
    /// A song that was touched but has no sound yet. Its card appears instead of an empty player.
    @Published var absent: AbsentSong?
    /// Grows whenever a source of own music changes, so that every list on screen looks again.
    @Published private(set) var sources = 0
    /// Copies the listener chose by hand, by song.
    @Published private(set) var chosen = [String:String]()
    private var seeking: Task<Void,Never>?
    private var links = Set<AnyCancellable>()
    static let chosenKey = "luno.chosenCopies"
    var servers: MusicServers { MusicServers(jellyfin:account?.scope,subsonic:subsonic?.scope) }
    @Published var connected = true
    @Published var privateSession = false
    @Published var notice: String?
    @Published var importing: String?
    @Published var downloading: Set<String> = []
    @Published private(set) var batch: OfflineBatch?
    private var batchTask: Task<Void,Never>?
    private var batchCurrent: String?
    @Published var showImporter = false
    @Published var showSettings = false
    @Published var showPlayer = false
    @Published var showDrawer = false
    @Published var selectedTab = 0
    @Published var searchQuery = ""
    @Published var createPlaylist = false
    @Published private(set) var locked = false

    let engine: PlaybackEngine
    /// Songs of the open catalogue. Either this list or the library queue sounds, never both.
    let catalog: SongPlayback
    let store: MediaStore
    private let monitor = NWPathMonitor()
    private var downloads: [String: Task<Void, Never>] = [:]
    private var downloadOwners = [String:String]()
    private var artTask: Task<Void, Never>?
    private let nextSong = NextSong()
    /// Own servers are asked about a catalogue song only once.
    private var serverCopies = [String: Track?]()
    /// Streams that already got a replacement from another source.
    private var rescued = Set<String>()
    private let settings: UserDefaults?
    /// Recordings the listener has as files, read again after every change of the library.
    private var ownFiles: (revision: UUID,book: OwnBook)?
    private var isStreaming = false
    private var revision = UUID()

    init(store: MediaStore = MediaStore(), monitorNetwork: Bool = true, systemControls: Bool = true) {
        self.store = store
        engine = PlaybackEngine(systemControls: systemControls)
        catalog = SongPlayback(defaults: systemControls ? .standard : nil)
        settings = systemControls ? .standard : nil
        do {
            library = try store.load()
            revision = library.checkpointID ?? UUID()
            // 2.11 moved to a green accent. A colour the listener chose stays.
            if systemControls && !UserDefaults.standard.bool(forKey:"luno.greenAccent") {
                UserDefaults.standard.set(true,forKey:"luno.greenAccent")
                if library.accent == "70B6FF" { library.accent = "1ED760"; library.adaptive = false }
            }
            engine.reset(position: library.queue.seconds, length: current?.duration ?? 0)
        } catch { locked = true }
        catalog.online = { [weak self] in self?.online ?? false }
        catalog.engine = engine
        catalog.copy = { [weak self] song in await self?.ownCopy(of: song) }
        catalog.state = { [weak self] song in self?.sourceState(of: song) ?? .unknown }
        catalog.sound = { [weak self] file, place in self?.sound(file, at: place) }
        catalog.silence = { [weak self] in
            guard let self else { return }
            self.engine.reset(position: self.library.queue.seconds, length: self.current?.duration ?? 0)
        }
        catalog.onListen = { [weak self] song, _ in
            guard let self, !self.privateSession, self.settings != nil else { return }
            ListeningDiary.shared.add(song)
        }
        engine.online = { [weak self] in self?.online ?? false }
        engine.cached = { [weak self] track in
            guard !track.local, let self else { return nil }
            return AudioCache.shared.file(track, ext: AudioCache.format(track, expensive: self.engine.expensive))
        }
        engine.onApproach = { [weak self] in self?.prepareNext() }
        engine.onCommand = { [weak self] in self?.command($0) }
        engine.onCheckpoint = { [weak self] in self?.checkpoint(); self?.loadAhead() }
        engine.onListen = { [weak self] id in
            guard let self, !self.privateSession, self.catalog.track == nil, let item = self.current, item.id == id,
                  item.live != true else { return }
            self.library.recordListen(id,at:Date())
            self.save()
        }
        engine.onEnd = { [weak self] in
            guard let self else { return }
            if self.catalog.track != nil { self.catalog.fileEnded() } else { self.step(ended: true) }
        }
        engine.onError = { [weak self] error in
            guard let self else { return }
            if let file = self.catalog.track {
                if file.isSubsonic, self.online { ServerIndex.shared.rest() }
                if file.isDrive, self.online { ServerIndex.drive.rest() }
                self.catalog.fileFailed(error.localizedDescription)
                return
            }
            if monitorNetwork, self.rescue(error) { return }
            self.notice = error.localizedDescription
            if self.isStreaming && !self.online { self.step(ended: true) }
            else { self.save() }
        }
        engine.onFormat = { [weak self] id, audio, duration in
            guard let self else { return }
            // A stream probe can finish after a different original was downloaded.
            if self.isStreaming && self.library.tracks[id]?.local == true { return }
            guard var item = self.library.tracks[id] else { return }
            item.audio = audio
            if duration.isFinite, duration > 0 { item.duration = duration }
            guard self.library.tracks[id] != item else { return }
            self.library.tracks[id] = item
            self.save()
        }
        if monitorNetwork {
            catalog.spare = { song, used in await MusicProviders.look(song, excluding: used) }
            // Whole songs that were only streamed do not outlive the listening.
            AudioCache.shared.prune(keeping: [])
            forgetOldKey()
            chosen = UserDefaults.standard.dictionary(forKey: Self.chosenKey) as? [String:String] ?? [:]
            // A new file, a new song on the server or in Drive: the playlists find it by themselves.
            ServerIndex.shared.$date.map { _ in }
                .merge(with: ServerIndex.drive.$date.map { _ in }, $library.map { $0.tracks.values.filter(\.local).count }.removeDuplicates().map { _ in },
                       SourceBook.shared.$entries.map { $0.count }.removeDuplicates().map { _ in })
                .debounce(for: .seconds(1), scheduler: RunLoop.main)
                .sink { [weak self] in self?.reviewPlaylists() }.store(in: &links)
            monitor.pathUpdateHandler = { [weak self] path in
                let reachable = path.status != .unsatisfied, expensive = path.isExpensive
                Task { @MainActor in
                    guard let self else { return }
                    let wasOnline = self.online
                    self.connected = reachable
                    self.engine.expensive = expensive
                    if self.online {
                        if !wasOnline { self.catalog.reconnect(); self.reviewPlaylists() }
                        self.engine.networkReturned()
                    } else if wasOnline { self.connectionLost() }
                }
            }
            monitor.start(queue: DispatchQueue(label: "luno.connection"))
            Task {
                account = await JellyfinClient.shared.account()
                useServer(await SubsonicClient.shared.account())
                useDrive(await DriveClient.shared.account())
            }
        }
    }

    deinit { monitor.cancel() }

    /// The own server belongs to the app from now on: its list is read again when it is older than half a day.
    func useServer(_ profile: SubsonicAccount?) {
        subsonic = profile
        serverCopies = [:]
        ServerIndex.shared.attach(profile?.scope)
        if profile != nil, online, !engine.expensive, ServerIndex.shared.old { ServerIndex.shared.sync() }
    }

    /// The same for the Drive folder, read again when the list is older than an hour. Only new files are opened.
    func useDrive(_ profile: DriveAccount?) {
        drive = profile
        ServerIndex.drive.attach(profile?.folder == nil ? nil : profile?.scope)
        refreshSources()
    }

    /// The folder stays chosen after a restart. The songs of another folder never stand for the new one.
    func chooseDrive(_ id: String, _ name: String) async throws {
        let old = drive?.folder
        useDrive(try await DriveClient.shared.choose(folder: id, name: name))
        if old == id { ServerIndex.drive.sync() } else { ServerIndex.drive.restart() }
    }

    func disconnectDrive() async {
        disconnect(scope: drive?.scope)
        useDrive(nil)
        await DriveClient.shared.logout()
    }

    /// New files of the own collection appear without a question, but never at the cost of mobile data.
    func refreshSources() {
        guard online, !engine.expensive else { return }
        if subsonic != nil, ServerIndex.shared.old { ServerIndex.shared.sync() }
        if drive?.folder != nil, ServerIndex.drive.old { ServerIndex.drive.sync() }
    }

    /// Compares every saved playlist with the sources of this moment. Nothing in the playlists themselves changes.
    func reviewPlaylists() {
        sources += 1
        // A temporary loss of service must not erase the last online inventory.
        guard online else { return }
        PlaylistAudit.shared.review(Array(SpotifyShelf.index.lists.prefix(6))) { sourceState(of: $0) == .ready }
    }

    // MARK: Own copies

    private var files: OwnBook {
        if let ownFiles, ownFiles.revision == revision { return ownFiles.book }
        let book = OwnBook(library.tracks.values.filter(\.local).sorted { $0.id < $1.id })
        ownFiles = (revision, book)
        return book
    }

    /// The copy the listener chose, a file, or the best of the own server and Google Drive. Asks nobody.
    func ownTrack(for song: SongReference) -> Track? {
        if let id = chosen[PlaylistAudit.name(song)],
           let mine = library.tracks[id] ?? ServerIndex.shared.track(id) ?? ServerIndex.drive.track(id), playable(mine) { return mine }
        if let file = files.matches(song).first { return file }
        guard online else { return nil }
        return [subsonic == nil ? nil : ServerIndex.shared.match(song), drive?.folder == nil ? nil : ServerIndex.drive.match(song)]
            .compactMap { $0 }.filter(playable).min { SongIndex.prefer($0, to: $1) }
    }

    /// The listener says which own recording belongs to this song. Nil forgets the choice.
    func choose(_ track: Track?, for song: SongReference) {
        chosen[PlaylistAudit.name(song)] = track?.id
        settings?.set(chosen, forKey: Self.chosenKey)
        reviewPlaylists()
    }

    /// Versions up to 2.15 could keep a key for a video search that is gone.
    private func forgetOldKey() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Luno") + ".youtube"] as CFDictionary)
    }

    /// What can be said about a song at once: an own file, the own server, a known open source or nothing.
    func sourceState(of song: SongReference) -> SourceState {
        guard online else { return ownTrack(for: song)?.local == true ? .ready : .missing }
        let known = SourceBook.shared.state(song)
        guard known != .ready else { return known }
        return ownTrack(for: song) == nil ? known : .ready
    }

    var online: Bool { connected && !library.offline }
    var current: Track? { library.queue.current.flatMap { library.tracks[$0.track] } }
    var all: [Track] { library.order.compactMap { library.tracks[$0] } }
    var visible: [Track] { all.filter { online || $0.local } }
    var favorites: [Track] { all.filter { library.likes.contains($0.id) } }
    var history: [Track] { library.recent.compactMap { library.tracks[$0] }.filter(playable) }

    func find(_ text: String = "") {
        searchQuery = text
        selectedTab = 2
    }

    func resolved(_ item: Track) -> Track {
        guard var known = library.tracks[item.id] else { return item }
        if item.networkSource && !item.local {
            known.canDownload = item.canDownload
            if !known.local && !item.ext.isEmpty {
                if known.ext != item.ext || item.audio.verified || !known.audio.verified {
                    known.audio = item.audio
                }
                known.ext = item.ext
            }
        }
        return known
    }

    func playable(_ track: Track) -> Bool {
        if track.local { return true }
        if track.isPublicStream || track.directURL != nil { return online }
        guard online, let remote = track.remoteID else { return false }
        let scope = track.isSubsonic ? subsonic?.scope : track.isDrive ? drive?.scope : account?.scope
        guard let scope, !scope.isEmpty else { return false }
        return remote.hasPrefix(scope)
    }

    private let checkpoints = DispatchQueue(label: "luno.checkpoints", qos: .utility)
    /// The saved place of the library queue. A catalogue song in the same engine must not change it.
    private var place: Double { catalog.track == nil ? engine.time : library.queue.seconds }
    private func checkpoint() {
        guard !locked, catalog.track == nil, let entry = library.queue.current?.id else { return }
        let position = engine.time
        checkpoints.async { [weak self, store, revision] in
            do { try store.checkpoint(id: revision, entry: entry, seconds: position) }
            catch { Task { @MainActor in self?.notice = "Не вдалося зберегти позицію." } }
        }
    }

    func save() {
        guard !locked else { return }
        if library.queue.seconds != place { library.queue.seconds = place }
        _ = persist(library)
    }

    private func persist(_ state: LibraryState) -> Bool {
        guard !locked else { return false }
        var snapshot = state
        let next = UUID()
        snapshot.checkpointID = next
        do {
            try checkpoints.sync { try store.save(snapshot) }
            revision = next
            return true
        } catch {
            notice = "Не вдалося зберегти зміни. Перевірте вільне місце на iPhone."
            return false
        }
    }

    func importUSB() async {
        guard !locked, importing == nil else { return }
        let folder = URL.documentsDirectory
        let defaults = UserDefaults.standard
        let done = defaults.dictionary(forKey: USBInbox.key) as? [String:String] ?? [:]
        let first = await Task.detached(priority:.utility) { USBInbox.snapshot(folder) }.value
        let pending = first.filter { done[$0.key.lastPathComponent] != $0.value }
        guard !pending.isEmpty else { return }
        do { try await Task.sleep(for:.seconds(3)) } catch { return }
        let second = await Task.detached(priority:.utility) { USBInbox.snapshot(folder) }.value
        let stable = pending.filter { second[$0.key] == $0.value }
        guard !Task.isCancelled, !stable.isEmpty else { return }
        await importFiles(stable.keys.sorted { $0.path < $1.path }, usb:stable)
    }

    func importFiles(_ urls: [URL], usb: [URL:String] = [:]) async {
        guard importing == nil, !locked else { return }
        defer { importing = nil }
        let audio = urls.filter { $0.pathExtension.lowercased() != "lrc" }
        let lyrics = urls.filter { $0.pathExtension.lowercased() == "lrc" }
        // Only pair URLs explicitly selected together. Never search the user's folders.
        func key(_ url: URL) -> String {
            let folder = url.deletingLastPathComponent().standardizedFileURL.path
            return folder + "/" + url.deletingPathExtension().lastPathComponent.lowercased()
        }
        let selected = Dictionary(grouping:lyrics,by:key)
        let recordings = Dictionary(grouping:audio,by:key)
        var used = 0
        var failed: [String] = []
        for (i, url) in audio.enumerated() {
            if Task.isCancelled { return }
            importing = "Імпорт \(i + 1) з \(audio.count)"
            do {
                if let expected = usb[url], USBInbox.stamp(url) != expected { continue }
                let item = try await store.importFile(url)
                if let expected = usb[url], USBInbox.stamp(url) != expected {
                    if let file = store.file(for:item) { try? FileManager.default.removeItem(at:file) }
                    try? FileManager.default.removeItem(at:store.art(item.id))
                    continue
                }
                let stem = key(url)
                if recordings[stem]?.count == 1, let pairs = selected[stem], pairs.count == 1,
                   (try? await store.importLyrics(from:pairs[0],for:item.id)) != nil { used += 1 }
                var next = library
                next.add(item)
                next.queue.seconds = place
                guard persist(next) else {
                    if let file = store.file(for:item) { try? FileManager.default.removeItem(at:file) }
                    try? FileManager.default.removeItem(at:store.art(item.id))
                    try? FileManager.default.removeItem(at:store.importedLyricsURL(for:item.id))
                    return
                }
                library = next
                if let stamp = usb[url] {
                    let defaults = UserDefaults.standard
                    var completed = defaults.dictionary(forKey: USBInbox.key) as? [String:String] ?? [:]
                    completed[url.lastPathComponent] = stamp
                    defaults.set(completed, forKey:USBInbox.key)
                }
            } catch MediaIssue.storage {
                notice = MediaIssue.storage.localizedDescription
                return
            } catch { failed.append(url.lastPathComponent) }
        }
        var messages = [String]()
        if !failed.isEmpty {
            let examples = failed.prefix(3).joined(separator:", ")
            messages.append("Не вдалося імпортувати \(failed.count) файлів (\(examples)). Перевір формат, доступ і захист DRM.")
        }
        if lyrics.count > used {
            messages.append("Не під’єднано текстів LRC — \(lyrics.count - used). Вибери одночасно аудіо й один LRC із такою ж назвою в одній папці або додай текст у плеєрі.")
        }
        if !messages.isEmpty { notice = messages.joined(separator:"\n") }
    }

    private func register(_ item: Track) {
        let saved = resolved(item)
        if !library.order.contains(item.id) { library.add(saved) }
    }

    func playShuffled(_ items: [Track]) {
        let playableItems = items.map(resolved).filter(playable)
        guard let start = playableItems.indices.randomElement() else {
            notice = "У добірці немає доступних треків."
            return
        }
        play(playableItems[start],among:playableItems,at:start,shuffled:true)
    }

    func play(_ item: Track, among items: [Track], at occurrence: Int? = nil, shuffled: Bool = false) {
        let indexed = items.enumerated().map { ($0.offset, resolved($0.element)) }.filter { playable($0.1) }
        guard let start = indexed.firstIndex(where: {
            $0.1.id == item.id && (occurrence == nil || $0.0 == occurrence)
        }) else {
            if item.isPublicStream || item.directURL != nil { notice = MediaIssue.offline.localizedDescription }
            else { notice = item.remoteID == nil ? MediaIssue.missing.localizedDescription : "Увійдіть у відповідну бібліотеку \(item.source) і перевірте мережу." }
            return
        }
        // Keep the search context in the queue, but add only played or saved tracks to the library.
        let playableItems = indexed.map { $0.1 }
        var known = library.tracks
        for track in playableItems { known[track.id] = track }
        library.tracks = known
        library.queue.replace(playableItems.map(\.id), start: start, shuffled: shuffled)
        library.pruneTransientTracks()
        begin()
        showPlayer = true
    }

    func select(_ index: Int) {
        guard library.queue.entries.indices.contains(index),
              let track = library.tracks[library.queue.entries[index].track], playable(track)
        else { notice = "Трек зараз недоступний."; return }
        library.queue.cursor = index
        begin()
    }

    func enqueue(_ item: Track, next: Bool) {
        register(item)
        let empty = current == nil
        library.queue.enqueue(item.id, next: next)
        if empty && catalog.track == nil { engine.reset(length: item.duration) }
        save()
    }

    func editQueue(_ change: (inout [QueueEntry]) -> Void) {
        let old = library.queue.current?.id
        let playing = engine.playing && catalog.track == nil
        library.queue.edit(change)
        library.pruneTransientTracks()
        if old != library.queue.current?.id { changeCurrent(wasPlaying:playing) }
        save()
    }

    private func changeCurrent(wasPlaying: Bool) {
        guard catalog.track == nil else { return }
        engine.reset(length: current?.duration ?? 0)
        isStreaming = false
        if current == nil { showPlayer = false }
        else if wasPlaying {
            if let current, playable(current) { begin() }
            else { step(ended: true) }
        }
    }

    func shuffleUpcoming() {
        guard library.queue.canShuffle else { return }
        library.queue.toggleShuffle()
        save()
    }

    func cycleLoop() {
        library.queue.mode = LoopMode(rawValue: (library.queue.mode.rawValue + 1) % 3) ?? .off
        save()
    }

    private func begin(at position: Double = 0, waiting: Bool = false) {
        guard var item = current else { return }
        if item.fileName != nil && store.file(for: item) == nil {
            item.fileName = nil
            item.audio = AudioInfo()
            library.tracks[item.id] = item
        }
        guard waiting || playable(item) else {
            engine.reset(length: item.duration)
            isStreaming = false
            save()
            notice = item.remoteID == nil && !item.isPublicStream ? MediaIssue.missing.localizedDescription : MediaIssue.offline.localizedDescription
            return
        }
        isStreaming = !item.local
        catalog.close()
        // A radio station stays in the library only if the listener saves it.
        if item.live != true {
            register(item)
            if !privateSession { library.remember(item.id) }
        }
        nextSong.cancel()
        if settings != nil { AudioCache.shared.prune(keeping: [item]) }
        engine.fade = settings?.double(forKey: "luno.crossfade") ?? 0
        engine.start(item, store: store, position: position, network: online || waiting)
        loadArtwork(for: item)
        save()
    }

    func playLyricLine(at seconds:Double) {
        guard let current, playable(current), seconds.isFinite, seconds >= 0,
              engine.duration <= 0 || seconds < engine.duration else { return }
        if engine.selected == current.id {
            engine.seek(seconds)
            if !engine.playing { command(.play) }
        } else { begin(at:seconds) }
    }

    func command(_ action: PlaybackEngine.Command) {
        if catalog.song != nil {
            catalog.command(action)
            return
        }
        switch action {
        case .toggle: command(engine.playing ? .pause : .play)
        case .pause: engine.pause()
        case .play:
            guard let current else { return }
            if engine.selected == current.id && (!isStreaming || !current.local) { engine.resume() }
            else if !playable(current) {
                let entries = library.queue.entries
                let flags: [UInt8] = entries.map { entry in
                    guard let track = library.tracks[entry.track], playable(track) else { return 0 }
                    return 1
                }
                let index = luno_restore(flags, Int32(entries.count), Int32(library.queue.cursor))
                if index >= 0 { select(Int(index)) }
                else { notice = "У черзі немає доступних треків. Перевірте офлайн-копії та підключення до мережі." }
            }
            else { begin(at: engine.time) }
        case .next: step()
        case .previous:
            if engine.time > 3 { engine.seek(0) }
            else { step(forward: false) }
        case .seek(let value): engine.seek(value)
        }
    }

    func step(forward: Bool = true, ended: Bool = false) {
        let index = library.queue.destination(forward: forward, ended: ended) { id in
            guard let item = library.tracks[id] else { return false }
            return playable(item)
        }
        if let index { select(index) }
        else if !forward { engine.seek(0) }
        else if ended, !connected, !library.offline, isStreaming,
                let next = library.queue.destination(forward: true, ended: true, playable: { library.tracks[$0] != nil }) {
            // The next stream waits for the network and then starts by itself.
            library.queue.cursor = next
            begin(waiting: true)
        }
        else if ended {
            isStreaming = false
            engine.reset(length: current?.duration ?? 0)
            save()
        }
    }

    /// Starts catalogue songs in the same player and the same bar as everything else.
    /// A song without sound never opens the player: it is looked for first, and the music that plays goes on meanwhile.
    func listen(_ session: SongSession) {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),to:nil,from:nil,for:nil)
        showDrawer = false
        seeking?.cancel()
        absent = nil
        let touched = session.index.flatMap { session.songs.indices.contains($0) ? $0 : nil }
        let place = touched ?? session.songs.firstIndex { sourceState(of: $0) == .ready } ?? session.songs.firstIndex { sourceState(of: $0) == .unknown } ?? 0
        guard online, session.songs.indices.contains(place) else { open(session); return }
        let song = session.songs[place], start = touched == nil ? SongSession(songs: session.songs, index: place, name: session.name) : session
        switch sourceState(of: song) {
        case .ready: open(start)
        case .missing: absent = AbsentSong(song: song, session: start)
        // A whole list looks for its first song by itself, a touched song is looked for before anything opens.
        case .unknown: if touched == nil { open(session) } else { seek(AbsentSong(song: song, session: start)) }
        }
    }

    private func open(_ session: SongSession) {
        absent = nil
        showPlayer = false
        yieldToCatalog()
        catalog.listen(session)
    }

    /// Looks for the song and plays it as soon as a permitted source has it.
    func seek(_ wanted: AbsentSong, again: Bool = false) {
        seeking?.cancel()
        var card = wanted
        card.searching = true
        absent = card
        if again { SourceBook.shared.forget(card.song) }
        seeking = Task {
            let copy = await ownCopy(of: card.song)
            let found = copy != nil ? true : await catalog.spare(card.song, []) != nil
            guard !Task.isCancelled, absent?.id == card.id else { return }
            if found { open(card.session) } else { card.searching = false; card.asked = true; absent = card }
        }
    }

    func dropAbsent() { seeking?.cancel(); absent = nil }

    /// iOS opens the app from the lock screen or the Dynamic Island without saying so.
    /// Music that still sounds means that the listener wants to see its player.
    func returned() {
        if catalog.song != nil { catalog.returned(); return }
        guard engine.playing, current != nil, !showSettings else { return }
        showDrawer = false
        showPlayer = true
    }

    func yieldToCatalog() {
        catalog.pause()
        if catalog.track == nil { engine.reset(position: engine.time, length: engine.duration) }
        isStreaming = false
        save()
    }

    func setOffline(_ enabled: Bool) {
        let changed = library.offline != enabled
        library.offline = enabled
        if enabled {
            NotificationCenter.default.post(name: Notification.Name("LunoLocalWillPlay"), object: nil)
            stopNetworking()
        } else if changed && online {
            catalog.reconnect()
            engine.networkReturned()
            reviewPlaylists()
        }
        save()
    }

    /// A stream plays on from its buffer and then waits for the network.
    private func connectionLost() {
        cancelBatch()
        for task in downloads.values { task.cancel() }
        artTask?.cancel()
        nextSong.cancel()
        engine.prepare(nil, store: store, network: false)
        catalog.disconnect()
    }

    private func stopNetworking() {
        connectionLost()
        catalog.dropStream()
        if isStreaming {
            let playing = engine.playing
            let time = engine.time
            yieldToCatalog()
            if playing {
                if current?.local == true { begin(at: time) }
                else if let index = library.queue.destination(forward: true, ended: false, playable: {
                    guard let track = library.tracks[$0] else { return false }
                    return playable(track)
                }) { select(index) }
                // With no alternative, keep the position for the next connection.
            }
        }
    }

    private func disconnect(scope: String?) {
        guard let scope else { return }
        for (id,owner) in downloadOwners where owner.hasPrefix(scope) { downloads[id]?.cancel() }
        guard current?.remoteID?.hasPrefix(scope) == true else { return }
        artTask?.cancel()
        if isStreaming { yieldToCatalog() }
    }

    func logout() async {
        disconnect(scope:account?.scope)
        account = nil
        await JellyfinClient.shared.logout()
    }

    func disconnectSubsonic() async throws {
        disconnect(scope:subsonic?.scope)
        useServer(nil)
        try await SubsonicClient.shared.logout()
    }

    func like(_ item: Track) {
        register(item)
        if !library.likes.insert(item.id).inserted { library.likes.remove(item.id) }
        save()
    }

    func addPlaylist(_ name: String, with item: Track? = nil) {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let item { register(item) }
        library.playlists.append(Playlist(name: text, tracks: item.map { [$0.id] } ?? []))
        save()
    }

    func add(_ item: Track, to id: UUID) {
        guard let idx = library.playlists.firstIndex(where: { $0.id == id }),
              !library.playlists[idx].tracks.contains(item.id) else { return }
        register(item)
        library.playlists[idx].tracks.append(item.id)
        save()
    }

    func remove(_ item: Track, onlyCopy: Bool) {
        guard !locked, !downloading.contains(item.id), let track = library.tracks[item.id] else { return }
        let old = library.queue.current?.id
        let keep = onlyCopy && track.networkSource
        var next = library
        next.queue.seconds = place
        if keep {
            next.tracks[item.id]?.fileName = nil
            next.tracks[item.id]?.audio = AudioInfo()
        } else {
            next.order.removeAll { $0 == item.id }
            next.likes.remove(item.id)
            next.played.remove(item.id)
            next.recent.removeAll { $0 == item.id }
            for i in next.playlists.indices { next.playlists[i].tracks.removeAll { $0 == item.id } }
            next.tracks[item.id] = nil
            next.queue.edit { $0.removeAll { $0.track == item.id } }
            next.pruneTransientTracks()
        }
        // A failed catalog write must leave the playable copy, links and queue intact.
        guard persist(next) else { return }
        library = next
        if old != next.queue.current?.id { changeCurrent(wasPlaying:engine.playing) }
        else if keep && current?.id == item.id && !isStreaming {
            engine.reset(position:next.queue.seconds,length:track.duration)
        }
        if !keep {
            try? FileManager.default.removeItem(at: store.art(item.id))
            try? FileManager.default.removeItem(at: store.importedLyricsURL(for: item.id))
        }
        if let url = store.file(for: track), !next.tracks.values.contains(where:{ $0.fileName == track.fileName }) {
            do { try FileManager.default.removeItem(at:url) }
            catch { notice = "Медіатеку оновлено, але iOS не вдалося звільнити місце для цього файлу." }
        }
    }

    func loadArtwork(for item: Track) {
        artTask?.cancel()
        guard online, !item.hasArt, item.live != true, item.isPublicStream || item.remoteID != nil || OpenLossless.owns(item) else { return }
        let store = self.store
        artTask = Task { [weak self] in
            let image: Data?
            if item.isPublicStream || OpenLossless.owns(item) {
                image = try? await MusicProviders.artwork(item)
            } else if let id = item.remoteID {
                if item.isSubsonic { image = try? await NavidromeProvider().artwork(item) }
                else if item.isDrive { image = try? await DriveProvider().artwork(item) }
                else { image = try? await JellyfinClient.shared.artwork(for: id) }
            } else { return }
            guard let data = image, !Task.isCancelled else { return }
            let success = await Task.detached(priority: .utility) { store.storeArt(data, for: item.id) }.value
            guard success, !Task.isCancelled, let self, var saved = self.library.tracks[item.id] else { return }
            saved.hasArt = true
            self.library.tracks[item.id] = saved
            self.engine.updateCover(saved, store: store)
            self.save()
        }
    }

    // MARK: Catalogue songs in the own engine

    private func sound(_ file: Track, at position: Double) {
        isStreaming = false
        nextSong.cancel()
        if settings != nil { AudioCache.shared.prune(keeping: [file]) }
        engine.fade = settings?.double(forKey: "luno.crossfade") ?? 0
        engine.start(file, store: store, position: position, network: online)
    }

    private var jellyfinOnly: MusicServers? {
        guard let account else { return nil }
        return ServerIndex.shared.date == nil ? servers : MusicServers(jellyfin: account.scope, subsonic: nil)
    }

    /// The listener's own file, a lossless recording played before or a copy on an own server.
    private func ownCopy(of song: SongReference) async -> Track? {
        if let mine = ownTrack(for: song) { return mine }
        guard online else { return nil }
        let played = library.tracks.values.filter { !$0.local && playable($0) && ($0.remoteID != nil || OpenLossless.owns($0)) }
        let known = SongIndex.localMatches([], songs: [song], server: played)[song.id]
        guard servers.connected else { return known }
        // A read list answers for the own server, only Jellyfin still has to be asked.
        if jellyfinOnly == nil, ServerIndex.shared.date != nil { return known }
        let servers = jellyfinOnly ?? self.servers, key = "\(servers.jellyfin ?? "")|\(servers.subsonic ?? "")|\(song.key)"
        if let answer = serverCopies[key] { return answer ?? known }
        let title = SongCatalog.base(song.title)
        let hits = await withTaskGroup(of: [Track]?.self) { group in
            group.addTask { try? await servers.lookup(title).tracks }
            group.addTask { try? await Task.sleep(for: .seconds(2.5)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard !Task.isCancelled, let hits else { return known }
        let best = SongIndex.localMatches([], songs: [song], server: hits.filter(playable))[song.id]
        if serverCopies.count > 500 { serverCopies = [:] }
        serverCopies[key] = .some(best)
        return best ?? known
    }

    // MARK: The next song

    private var upNext: Track? {
        if catalog.song != nil { return catalog.following }
        let index = library.queue.destination(forward: true, ended: true) { id in library.tracks[id].map(playable) ?? false }
        return index.flatMap { library.tracks[library.queue.entries[$0].track] }
    }

    private func prepareNext() { engine.prepare(upNext, store: store, network: online) }

    /// Once a song plays safely, the next open stream is fetched as a file. Never more than one ahead.
    private func loadAhead() {
        guard settings != nil, online, engine.playing, engine.time > 8 else { return }
        nextSong.load(upNext, store: store, expensive: engine.expensive) { }
    }

    /// Looks for the same recording in another open source when this one stopped answering.
    private func rescue(_ error: Error) -> Bool {
        guard isStreaming, online, let item = current, item.remoteID == nil, item.live != true, rescued.insert(item.id).inserted else { return false }
        let position = engine.time
        let song = SongReference(title: item.title, artist: item.artist, link: item.id, suffix: -1, durationMS: Int(item.duration * 1000))
        Task {
            let other = await MusicProviders.find(song, excluding: [item.id])
            guard current?.id == item.id, engine.selected == nil, catalog.song == nil else { return }
            guard let other else { notice = error.localizedDescription; save(); return }
            library.tracks[other.id] = other
            library.queue.entries[library.queue.cursor].track = other.id
            begin(at: position)
            notice = "Джерело \(item.source) не відповіло. Той самий запис грає з \(other.source)."
        }
        return true
    }

    struct OfflineBatch {
        var total: Int
        var processed = 0
        var saved = 0
    }

    func downloadCandidates(_ items: [Track]) -> [Track] {
        guard online else { return [] }
        var seen = Set<String>()
        return items.compactMap { track in
            let item = resolved(track)
            guard item.networkSource, item.canDownload, !item.local, playable(item),
                  !downloading.contains(item.id), seen.insert(item.id).inserted else { return nil }
            return item
        }
    }

    func startBatch(_ items: [Track]) {
        guard batch == nil, !locked else { return }
        let candidates = downloadCandidates(items)
        guard !candidates.isEmpty else { return }
        batch = OfflineBatch(total:candidates.count)
        // Sequential transfers bound memory use and let a user stop between originals.
        batchTask = Task {
            defer {
                if !Task.isCancelled, let final = batch, final.saved < final.total {
                    notice = "Збережено \(final.saved) із \(final.total). Для решти перевір доступ, формат і вільне місце."
                }
                batchCurrent = nil
                batch = nil
                batchTask = nil
            }
            for item in candidates {
                guard !Task.isCancelled, online else { return }
                if !resolved(item).local, !downloading.contains(item.id), playable(item) {
                    batchCurrent = item.id
                    download(item, grouped:true)
                    await downloads[item.id]?.value
                    batchCurrent = nil
                }
                if library.tracks[item.id]?.local == true { batch?.saved += 1 }
                batch?.processed += 1
            }
        }
    }

    func cancelBatch() {
        batchTask?.cancel()
        if let batchCurrent { cancelDownload(batchCurrent) }
    }

    func download(_ item: Track, grouped: Bool = false) {
        guard online, item.networkSource, item.canDownload, playable(item), !resolved(item).local,
              downloading.insert(item.id).inserted else { return }
        let store = self.store
        downloadOwners[item.id] = item.remoteID
        downloads[item.id] = Task {
            defer {
                downloading.remove(item.id)
                downloads[item.id] = nil
                downloadOwners[item.id] = nil
            }
            do {
                let available = StorageReport.measure(store).spaceForFiles
                guard available > 0 else { throw MediaIssue.storage }
                let url: URL
                if let direct = item.directURL, DirectAudio.accepts(direct) {
                    url = try await StreamCatalog.saveOriginal(direct,store:store)
                } else if item.isPublicStream {
                    url = try await StreamCatalog.original(item,store:store)
                } else {
                    url = try store.destination(ext:item.ext)
                }
                do {
                    if let remote = item.remoteID {
                        if item.isSubsonic { try await SubsonicClient.shared.download(id:remote,to:url) }
                        else if item.isDrive { try await DriveClient.shared.download(item,to:url,maxBytes:available) }
                        else { try await JellyfinClient.shared.download(id:remote,to:url) }
                    }
                    guard StorageReport.measure(store).counted <= CacheLimit.budget - CacheLimit.reserve else { throw MediaIssue.storage }
                    var track = try await store.inspect(url, base: item)
                    try Task.checkCancellation()
                    track.hasArt = track.hasArt || resolved(item).hasArt
                    library.add(track)
                    if isStreaming && engine.selected == track.id {
                        if engine.playing { begin(at: engine.time) }
                        else { yieldToCatalog() }
                    } else { save() }
                } catch {
                    try? FileManager.default.removeItem(at: url)
                    throw error
                }
            } catch {
                if !Task.isCancelled && !grouped { notice = error.localizedDescription }
            }
        }
    }

    func cancelDownload(_ id: String) { downloads[id]?.cancel() }
}
