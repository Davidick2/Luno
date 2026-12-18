import Combine
import Foundation

struct SongSession: Identifiable {
    let id = UUID()
    let songs: [SongReference]
    /// The song that was touched. Without one the whole list plays, and songs without a source are passed over.
    var index: Int? = nil
    /// Shown on top of the song page: a playlist, a search or a chart.
    var name = ""
}

/// The catalogue songs that play now, one list for the whole app. The bar above the tabs, the rows and
/// the song page all read it, so they can never show two different songs.
/// Only Luno's own engine makes the sound, so everything here goes on with the screen locked. The best copy
/// comes first: a file, an own server, the song's known open source, then a search in the other permitted sources.
@MainActor final class SongPlayback: ObservableObject {
    static let storeKey = "luno.songSession"

    struct Saved: Codable {
        var songs: [SongReference]
        var index: Int
        var name: String
        var seconds: Double
    }

    private struct Next {
        let index: Int
        let key: String
        let track: Track
    }

    @Published private(set) var songs = [SongReference]()
    @Published private(set) var index = 0
    @Published private(set) var name = ""
    @Published private(set) var loop = LoopMode.off
    @Published private(set) var shuffled = false
    /// The file or the stream that the engine plays.
    @Published private(set) var track: Track?
    /// Changes whenever a song starts, so the same song may follow itself.
    @Published private(set) var turn = 0
    /// What the listener asked for. The engine itself may still be loading.
    @Published private(set) var wanted = false
    /// No permitted source has the current song. It stays in every list.
    @Published private(set) var missing = false
    @Published private(set) var note = ""
    @Published private(set) var clock = SongClock()
    @Published var open = false

    /// Where the song starts: after a restart of the app or a lost connection.
    private(set) var resume = 0.0
    /// Remote sources need a connection. Local copies can play without one.
    var online: () -> Bool = { true }
    /// Files and own servers, the best copy of the song.
    var copy: (SongReference) async -> Track? = { _ in nil }
    /// The open sources. Told which copies already failed.
    var spare: (SongReference,Set<String>) async -> Track? = { _,_ in nil }
    /// What is already known about a song, without asking anybody.
    var state: (SongReference) -> SourceState = { SongSource($0.open) == nil ? .unknown : .ready }
    /// Starts and stops Luno's own engine.
    var sound: (Track,Double) -> Void = { _,_ in }
    var silence: () -> Void = {}
    weak var engine: PlaybackEngine?
    /// Told once a song was heard for thirty seconds.
    var onListen: ((SongReference,String) -> Void)?
    private var nextFile: Next?
    private var heard = 0.0
    private let defaults: UserDefaults?
    private var original = [SongReference]()
    private var tried = Set<String>()
    /// +1 and -1 while the list moves by itself: songs without a source are passed over.
    private var step = 0
    private var asked = 0
    private var work: Task<Void,Never>?
    private var ahead: Task<Void,Never>?
    private var links = Set<AnyCancellable>()
    private var dropped: Date?

    var song: SongReference? { songs.indices.contains(index) ? songs[index] : nil }
    var upcoming: [SongReference] { Array(songs.dropFirst(index + 1)) }
    var canGoForward: Bool { index + 1 < songs.count || (loop == .all && songs.count > 1) }
    var key: String { song?.key ?? "" }

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        guard let data = defaults?.data(forKey:Self.storeKey), let saved = try? JSONDecoder().decode(Saved.self,from:data),
              saved.songs.indices.contains(saved.index) else { return }
        songs = saved.songs
        index = saved.index
        name = saved.name
        show(at:saved.seconds)
    }

    // MARK: Control

    func listen(_ session: SongSession) {
        guard !session.songs.isEmpty else { return }
        songs = session.songs
        name = session.name
        original = []
        shuffled = false
        loop = .off
        open = true
        go(session.index.flatMap { session.songs.indices.contains($0) ? $0 : nil } ?? 0)
        if session.index == nil { step = 1 }
    }

    /// A file or a stream of the library takes over.
    func close() {
        guard song != nil else { return }
        dropped = nil
        halt()
        songs = []
        original = []
        index = 0
        name = ""
        open = false
        defaults?.removeObject(forKey:Self.storeKey)
    }

    func command(_ action: PlaybackEngine.Command) {
        switch action {
        case .toggle: wanted ? pause() : play()
        case .play: play()
        case .pause: pause()
        case .next: next()
        case .previous: previous()
        case .seek(let value): seek(value)
        }
    }

    func play() {
        guard song != nil else { return }
        if track != nil, engine?.selected == nil { resume = clock.seconds; begin() }
        else if track != nil { wanted = true; clock.play() }
        else { begin() }
    }

    func pause() {
        guard song != nil else { return }
        dropped = nil
        wanted = false
        clock.stop()
        if track == nil { work?.cancel(); engine?.keepAlive(false) }
        save()
    }

    func seek(_ seconds: Double) {
        guard seconds.isFinite, seconds >= 0 else { return }
        clock.seconds = seconds
        if track == nil { resume = seconds } else { wanted = true; clock.seek(seconds) }
    }

    func next() {
        guard canGoForward else { return }
        if loop != .one, let found = prepared { advance(to:found); return }
        step = 1
        asked = 0
        move(index + 1 < songs.count ? index + 1 : 0)
    }

    func previous() {
        guard clock.seconds <= 3, index > 0 else { seek(0); return }
        step = -1
        asked = 0
        move(index - 1)
    }

    /// A song the listener touched. It stays on screen even if no source has it.
    func go(_ place: Int) {
        guard songs.indices.contains(place) else { return }
        step = 0
        asked = 0
        move(place)
    }

    func cycle() {
        loop = LoopMode(rawValue:(loop.rawValue + 1) % 3) ?? .off
        if track != nil { lookAhead() }
    }

    func shuffle() {
        guard let song else { return }
        if original.isEmpty {
            guard songs.count > 1 else { return }
            original = songs
            var rest = songs
            rest.remove(at:index)
            songs = [song] + rest.shuffled()
            index = 0
        } else {
            songs = original
            original = []
            index = songs.firstIndex { $0.id == song.id } ?? 0
        }
        shuffled = !original.isEmpty
        lookAhead()
        save()
    }

    /// Without a connection a song that was still being looked for continues later.
    func disconnect(_ now: Date = Date()) {
        ahead?.cancel()
        nextFile = nil
        // The engine plays from its buffer and waits for the network by itself.
        if track != nil {
            if !online() { lookAhead() }
            return
        }
        guard wanted else { return }
        dropped = now
        show(at:clock.seconds)
    }

    /// The listener switched Luno to offline: a stream stops at once, a file plays on.
    func dropStream() {
        dropped = nil
        guard let track, !track.local else { return }
        // A copy may have finished downloading while its stream was playing.
        if !online(), wanted {
            step = 0
            resume = clock.seconds
            begin()
        } else { show(at:clock.seconds) }
    }

    func reconnect(_ now: Date = Date()) {
        guard online() else { return }
        if track != nil { lookAhead(); return }
        guard let dropped else { return }
        self.dropped = nil
        if song != nil, track == nil, now.timeIntervalSince(dropped) < 180 { play() }
    }

    // MARK: Leaving and coming back

    func leave() { save() }

    /// Music that still sounds means that the listener wants to see its page.
    func returned() { if track != nil, wanted { open = true } }

    func save() {
        guard let defaults, !songs.isEmpty else { return }
        // A long list is kept around the current song, the setting must stay small.
        let first = max(0,index - 40), last = min(songs.count,first + 200)
        let saved = Saved(songs:Array(songs[first..<last]),index:index - first,name:name,seconds:clock.seconds)
        if let data = try? JSONEncoder().encode(saved) { defaults.set(data,forKey:Self.storeKey) }
    }

    // MARK: Sources

    private func move(_ place: Int) {
        index = place
        note = ""
        resume = 0
        begin()
    }

    private func halt() {
        work?.cancel()
        ahead?.cancel()
        links = []
        clock.stop()
        nextFile = nil
        if track != nil { track = nil; silence() }
        wanted = false
        missing = false
        engine?.keepAlive(false)
    }

    /// Show the song without playing it.
    private func show(at seconds: Double) {
        halt()
        clock = SongClock()
        clock.seconds = seconds.isFinite ? max(0,seconds) : 0
        resume = clock.seconds
        clock.length = song?.seconds ?? 0
    }

    private func begin() {
        guard let song else { return }
        dropped = nil
        // Every start may use every copy again: the last failure could have been the connection.
        tried = []
        let from = resume
        show(at:from)
        save()
        guard online() else {
            note = "Немає копії на iPhone. Під’єднайся до мережі або вибери завантажений трек."
            // A saved file needs no network.
            work = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                let file = await self.copy(song)
                guard !Task.isCancelled else { return }
                if let file, file.local {
                    self.note = ""
                    self.launch(file,song)
                } else if self.step != 0 {
                    self.nothing()
                }
            }
            return
        }
        search(song)
    }

    private func search(_ song: SongReference) {
        wanted = true
        turn += 1
        // Between two songs there is no sound, and iOS would put a silent app to sleep.
        engine?.keepAlive(true)
        work = Task { [weak self] in
            guard let self else { return }
            let file = await self.find(song,self.tried)
            guard !Task.isCancelled else { return }
            if let file { self.launch(file,song) } else { self.nothing() }
        }
    }

    private func direct(_ song: SongReference) -> Track? {
        guard let source = SongSource(song.open), source.enabled else { return nil }
        return source.track(for:song)
    }

    private func find(_ song: SongReference,_ used: Set<String>) async -> Track? {
        if let file = await copy(song), !used.contains(file.id), file.local || online() { return file }
        guard !Task.isCancelled, online() else { return nil }
        if let open = direct(song), !used.contains(open.id) { return open }
        return await spare(song,used)
    }

    /// Luno's own engine plays this copy. The clock mirrors it, so every screen works the same way.
    private func launch(_ file: Track,_ song: SongReference) {
        links = []
        missing = false
        let next = SongClock()
        next.seconds = resume
        next.length = song.seconds
        next.drive = { [weak self] action in self?.drive(action) }
        clock = next
        turn += 1
        track = file
        wanted = true
        // The lock screen shows the song from the list, not the spelling of the source.
        var shown = file
        shown.title = song.title
        shown.artist = song.artist
        if !shown.hasArt, let cover = song.artwork(large:true) { shown.artworkURL = cover }
        sound(shown,resume)
        count(next,song,file.source)
        if let engine {
            engine.$time.dropFirst().sink { [weak next] value in next?.seconds = value }.store(in:&links)
            engine.$duration.sink { [weak next] value in if value > 0 { next?.length = value } }.store(in:&links)
            engine.$playing.combineLatest(engine.$loading).sink { [weak self,weak next] playing,loading in
                guard let next else { return }
                next.playing = playing && !loading
                self?.after(next) { player in
                    guard let engine = player.engine, player.track != nil else { return }
                    player.wanted = engine.playing
                    if engine.playing && !engine.loading { player.note = ""; player.step = 0; player.asked = 0 }
                }
            }.store(in:&links)
        }
        lookAhead()
        save()
    }

    private func drive(_ action: PlaybackEngine.Command) {
        guard let engine, engine.selected != nil else { return }
        switch action {
        case .pause: engine.pause()
        case .seek(let place):
            engine.seek(place)
            if !engine.playing { engine.resume() }
        default: engine.resume()
        }
    }

    private var prepared: Next? {
        guard let nextFile, nextFile.track.local || online(), songs.indices.contains(nextFile.index),
              songs[nextFile.index].key == nextFile.key else { return nil }
        return nextFile
    }

    /// The copy that comes next, so the engine can open it before this one ends.
    var following: Track? {
        if loop == .one { return track?.local == true || online() ? track : nil }
        return prepared?.track
    }

    private func advance(to found: Next) {
        index = found.index
        note = ""
        resume = 0
        tried = []
        step = 1
        asked = 0
        launch(found.track,songs[index])
    }

    func fileEnded() {
        guard let file = track, let song else { return }
        if loop == .one {
            resume = 0
            if file.local || online() { launch(file,song) }
            else { step = 0; begin() }
        }
        else if let found = prepared { advance(to:found) }
        else if canGoForward { next() }
        else { resume = 0; show(at:0); save() }
    }

    /// The source stopped answering. The song goes on from the same second in another one.
    func fileFailed(_ reason: String) {
        guard let file = track, let song else { return }
        tried.insert(file.id)
        show(at:clock.seconds)
        note = reason
        if online() { search(song) }
    }

    /// Counts the seconds that really sounded.
    private func count(_ clock: SongClock,_ song: SongReference,_ source: String) {
        heard = 0
        var last = clock.seconds
        clock.$seconds.dropFirst().sink { [weak self] value in
            let delta = value - last
            last = value
            guard let self, delta > 0, delta <= 1, self.heard < 30 else { return }
            self.heard += delta
            if self.heard >= 30 { self.onListen?(song,source) }
        }.store(in:&links)
    }

    /// The engine reports while its own value changes. Act a moment later, and only if it is still the current song.
    private func after(_ source: SongClock,_ action: @escaping @MainActor (SongPlayback) -> Void) {
        Task { @MainActor [weak self, weak source] in
            guard let self, let source, source === self.clock else { return }
            action(self)
        }
    }

    /// No source has this song. A list that moves by itself passes it over: known gaps at once,
    /// three more songs are asked about, then it goes straight to the next one with sound.
    private func nothing() {
        if step != 0 {
            asked += 1
            var place = index + step
            while songs.indices.contains(place) {
                let known = state(songs[place])
                if known == .ready || (known == .unknown && asked < 4) { move(place); return }
                place += step
            }
        }
        step = 0
        wanted = false
        missing = true
        engine?.keepAlive(false)
    }

    /// Finds the next song with sound while this one plays, so there is no pause between them.
    private func lookAhead() {
        ahead?.cancel()
        nextFile = nil
        guard track != nil else { return }
        var places = Array(songs.indices.dropFirst(index + 1))
        if loop == .all { places += songs.indices.prefix(index) }
        ahead = Task { [weak self] in
            var questions = 0
            for place in places {
                guard let self, !Task.isCancelled, self.songs.indices.contains(place) else { return }
                let next = self.songs[place], known = self.state(next)
                if known == .missing { continue }
                if known == .unknown {
                    if questions >= 8 { continue }
                    questions += 1
                }
                let file = await self.find(next,[])
                guard !Task.isCancelled else { return }
                if let file { self.nextFile = Next(index:place,key:next.key,track:file); return }
            }
        }
    }
}
