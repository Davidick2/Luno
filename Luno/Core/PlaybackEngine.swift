import AVFoundation
import Combine
import MediaPlayer
import UIKit

/// Slowed, Speed Up and Distorted. Kept apart from the engine, whose clock ticks five times a second.
@MainActor final class PlayEffects: ObservableObject {
    @Published fileprivate(set) var speed = 1.0
    @Published fileprivate(set) var distorted = false
}

@MainActor
final class PlaybackEngine: ObservableObject {
    let effects = PlayEffects()
    enum Command { case play, pause, toggle, next, previous, seek(Double) }
    var onCommand: ((Command) -> Void)?
    var onEnd: (() -> Void)?
    var onError: ((Error) -> Void)?
    var onFormat: ((String, AudioInfo, Double) -> Void)?
    var onCheckpoint: (() -> Void)?
    var onListen: ((String) -> Void)?
    private var listened = 0.0

    @Published private(set) var playing = false
    @Published private(set) var loading = false
    @Published private(set) var time: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var liveInfo: AudioInfo?
    /// No connection: the place in the song is kept until the network is back.
    @Published private(set) var waiting = false
    /// What a radio station says about the song on the air.
    @Published private(set) var heard = ""
    /// Mobile data or a personal hotspot.
    var expensive = false
    /// Set by the app: false while there is no connection at all.
    var online: () -> Bool = { true }
    /// A copy of an open stream that is already in the cache.
    var cached: (Track) -> URL? = { _ in nil }
    /// Asked shortly before the end, so the next song can be prepared.
    var onApproach: (() -> Void)?
    /// Seconds in which one song fades into the next one. Zero means no fade.
    var fade = 0.0
    private(set) var selected: String?
    private var player = AVPlayer()

    private struct Source { let track: Track; let store: MediaStore; let network: Bool }
    private struct Made { let item: AVPlayerItem; var stream: JellyfinStream? = nil }
    private struct Standby { let id: String; let player: AVPlayer; let item: AVPlayerItem; let stream: JellyfinStream? }
    private var source: Source?
    private var attempts = 0
    private var stalls = 0
    private var restarted = 0.0
    private var lost: Date?
    private var watchdog: Task<Void, Never>?
    private var grace = UIBackgroundTaskIdentifier.invalid
    private var radio: RadioText?
    private var standby: Standby?
    private var standbyStatus: NSKeyValueObservation?
    private var standbyTask: Task<Void, Never>?
    private var preparing: String?
    private var approached = false
    private var crossing = false
    /// A paused radio station has to join the broadcast again.
    private var stale = false
    /// The song that is fading out.
    private var tail: AVPlayer?
    private var tailStream: JellyfinStream?
    private var ramp: Task<Void, Never>?
    #if DEBUG
    var decodedPosition: Double { player.currentTime().seconds }
    var commandMetadata: [String:Any] { info }
    var heardRate: Float { player.rate }
    #endif
    private var activeStream: JellyfinStream?
    private var session = AVAudioSession.sharedInstance()
    private var generation = UUID()
    private var setupTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var status: NSKeyValueObservation?
    private var rateObserver: NSKeyValueObservation?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var failureObserver: NSObjectProtocol?
    private var observers: [NSObjectProtocol] = []
    private var commands: [(MPRemoteCommand, Any)] = []
    private var info: [String: Any] = [:]
    private var lastSave = 0.0
    private var interrupted = false
    private var pendingSeek: UUID?
    private let systemControls: Bool

    init(systemControls: Bool = true) {
        self.systemControls = systemControls
        adopt(player)
        if systemControls { installControls() }
    }

    /// Every player that becomes the current one reports its time and its state here.
    private func adopt(_ next: AVPlayer) {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        player = next
        next.actionAtItemEnd = .pause
        timeObserver = next.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.20, preferredTimescale: 600),
                                                    queue: .main) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        rateObserver = next.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.stateChanged() }
        }
    }

    deinit {
        setupTask?.cancel()
        probeTask?.cancel()
        standbyTask?.cancel()
        watchdog?.cancel()
        ramp?.cancel()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        for token in observers { NotificationCenter.default.removeObserver(token) }
        for (command, token) in commands { command.removeTarget(token) }
    }

    private func tick() {
        guard pendingSeek == nil, playing, !loading, player.currentItem != nil else { return }
        let seconds = player.currentTime().seconds
        if seconds.isFinite && seconds >= 0 {
            let delta = seconds - time
            if delta > 0, delta <= 1, listened < 30, let id = selected {
                listened += delta
                if listened >= 30 { onListen?(id) }
            }
            time = seconds
            if attempts > 0, time - restarted > 10 { attempts = 0 }
        }
        if abs(time - lastSave) >= 5 {
            lastSave = time
            onCheckpoint?()
            publish()
        }
        guard duration > 0 else { return }
        let left = duration - time
        if !approached, left < max(25, fade + 15) {
            approached = true
            onApproach?()
        }
        if fade > 0, !crossing, left <= fade, left > 0.3, duration > fade * 3, let standby, standby.item.status == .readyToPlay {
            crossing = true
            playing = false
            onEnd?()
            // Nothing followed after all: the song plays to its own end.
            if crossing { crossing = false; playing = true }
        }
    }

    /// Lets go of the current item but keeps the song, the place in it and the wish to play.
    private func detach() {
        generation = UUID()
        pendingSeek = nil
        setupTask?.cancel()
        probeTask?.cancel()
        watchdog?.cancel()
        player.pause()
        status = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
        endObserver = nil
        failureObserver = nil
        radio = nil
        player.replaceCurrentItem(with: nil)
        activeStream = nil
    }

    func reset(position: Double = 0, length: Double = 0) {
        detach()
        dropStandby()
        endTail()
        keepAlive(false)
        crossing = false
        approached = false
        stale = false
        source = nil
        attempts = 0
        stalls = 0
        lost = nil
        waiting = false
        heard = ""
        playing = false
        loading = false
        selected = nil
        liveInfo = nil
        interrupted = false
        duration = length.isFinite && length > 0 ? length : 0
        time = luno_position(position, duration)
        lastSave = time
        info = [:]
        if systemControls { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
    }

    func start(_ track: Track, store: MediaStore, position: Double, network: Bool) {
        let ready = position <= 0 && standby?.id == track.id && standby?.item.status == .readyToPlay ? standby : nil
        if ready != nil { standby = nil }
        let old = crossing ? player : nil
        let oldStream = activeStream
        if old != nil {
            crossing = false
            // The old song keeps its item while it fades, so only its observers go.
            status = nil
            if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
            if let failureObserver { NotificationCenter.default.removeObserver(failureObserver) }
            endObserver = nil
            failureObserver = nil
            adopt(AVPlayer())
        }
        listened = 0
        reset(position: position, length: track.duration)
        let token = generation
        selected = track.id
        source = Source(track: track, store: store, network: network)
        liveInfo = track.local ? track.audio : nil
        loading = true
        playing = true
        info = [MPMediaItemPropertyTitle: track.title, MPMediaItemPropertyArtist: track.artist,
                MPMediaItemPropertyAlbumTitle: track.album]
        if track.live == true { info[MPNowPlayingInfoPropertyIsLiveStream] = true }
        updateCover(track, store: store)
        if let ready {
            adopt(ready.player)
            activeStream = ready.stream
            attach(ready.item, token: token)
            if let old { fadeOut(old, stream: oldStream) }
            self.ready(ready.item, token: token)
        } else {
            if let old { fadeOut(old, stream: oldStream) }
            launch(token)
        }
    }

    private func launch(_ token: UUID) {
        guard let source else { return }
        if source.track.live == true { time = 0; stale = false }
        let expensive = self.expensive, light = stalls >= 2 || attempts >= 2, copy = cached(source.track)
        setupTask = Task { [weak self] in
            do {
                let made = try await Self.make(source, expensive: expensive, light: light, copy: copy)
                guard let self, self.generation == token, !Task.isCancelled else { return }
                self.activeStream = made.stream
                self.attach(made.item, token: token)
            } catch {
                if self?.generation == token, !Task.isCancelled { self?.trouble(error) }
            }
        }
        if !source.track.local { guardStart(token) }
    }

    /// A stream that gives no sound for a long time is started again.
    private func guardStart(_ token: UUID) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, let self, self.generation == token, self.loading else { return }
            self.trouble(MediaIssue.failed)
        }
    }

    private static func make(_ source: Source, expensive: Bool, light: Bool, copy: URL?) async throws -> Made {
        let track = source.track
        func remote(_ url: URL, live: Bool = false) -> Made {
            let item = AVPlayerItem(url: url)
            // More music in reserve on Wi-Fi, less on paid traffic, and more again after a break.
            if !live { item.preferredForwardBufferDuration = light ? 120 : expensive ? 30 : 60 }
            return Made(item: item)
        }
        if let url = source.store.file(for: track) { return Made(item: AVPlayerItem(url: url)) }
        if let id = track.deviceSongID {
            guard let url = await PhoneMusic.url(for: id) else { throw MediaIssue.missing }
            let asset = AVURLAsset(url: url)
            guard try await asset.load(.hasProtectedContent) == false,
                  try await asset.load(.isPlayable) else { throw MediaIssue.unsupported }
            return Made(item: AVPlayerItem(asset: asset))
        }
        if let copy { return Made(item: AVPlayerItem(url: copy)) }
        if track.live == true {
            guard source.network, let url = track.directURL, RadioStation.accepts(url) else { throw MediaIssue.unsupported }
            return remote(url, live: true)
        }
        if let url = light ? track.lightURL ?? track.directURL : StreamQuality.url(for: track, expensive: expensive) {
            guard source.network, DirectAudio.accepts(url) else { throw MediaIssue.unsupported }
            return remote(url)
        }
        if track.isPublicStream {
            guard source.network else { throw MediaIssue.offline }
            var wanted = track
            wanted.ext = light ? "mp3" : StreamQuality.format(for: track, expensive: expensive)
            let url = try await MusicProviders.stream(wanted)
            guard OpenJamendo.owns(track) else { return remote(url) }
            // This address has no file name, so the player is told what it will get.
            let asset = AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: wanted.ext == "flac" ? "audio/flac" : "audio/mpeg"])
            let item = AVPlayerItem(asset: asset)
            item.preferredForwardBufferDuration = light ? 120 : expensive ? 30 : 60
            return Made(item: item)
        }
        guard let id = track.remoteID else { throw MediaIssue.missing }
        guard source.network else { throw MediaIssue.offline }
        let stream: JellyfinStream
        if track.isSubsonic { stream = try await NavidromeProvider().open(track) }
        else if track.isDrive { stream = try await DriveProvider().open(track) }
        else { stream = try await JellyfinClient.shared.stream(for: id, fileExtension: track.ext) }
        let item = AVPlayerItem(asset: stream.asset)
        // Only this much waits in memory. Nothing of an own collection is written to the iPhone.
        item.preferredForwardBufferDuration = light ? 120 : expensive ? 30 : 60
        return Made(item: item, stream: stream)
    }

    // MARK: The next song

    /// Opens the next song while this one plays. It starts from its own buffer, without a pause.
    func prepare(_ track: Track?, store: MediaStore, network: Bool) {
        guard let track, track.live != true else { dropStandby(); return }
        guard preparing != track.id else { return }
        dropStandby()
        preparing = track.id
        let source = Source(track: track, store: store, network: network), expensive = self.expensive, copy = cached(track)
        standbyTask = Task { [weak self] in
            guard let made = try? await Self.make(source, expensive: expensive, light: false, copy: copy),
                  let self, !Task.isCancelled, self.preparing == track.id else { return }
            let next = AVPlayer(playerItem: made.item)
            next.actionAtItemEnd = .pause
            self.pace(next, made.item)
            Task { await SoundShape.install(on: made.item) }
            self.standby = Standby(id: track.id, player: next, item: made.item, stream: made.stream)
            self.standbyStatus = made.item.observe(\.status, options: [.initial, .new]) { [weak next] item, _ in
                Task { @MainActor in
                    guard let next, item.status == .readyToPlay, next.status == .readyToPlay, next.rate == 0 else { return }
                    next.preroll(atRate: next.defaultRate)
                }
            }
        }
    }

    private func dropStandby() {
        standbyTask?.cancel()
        standbyStatus = nil
        standby?.player.cancelPendingPrerolls()
        standby = nil
        preparing = nil
    }

    private func fadeOut(_ old: AVPlayer, stream: JellyfinStream?) {
        let steps = max(4, Int(fade / 0.05))
        tail = old
        tailStream = stream
        player.volume = 0
        ramp = Task { [weak self] in
            for step in 1...steps {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self, self.tail === old else { return }
                let place = Double(step) / Double(steps) * .pi / 2
                old.volume = Float(cos(place))
                // A song that still loads must not swallow the fade.
                self.player.volume = Float(sin(place))
            }
            self?.endTail()
        }
    }

    private func endTail() {
        ramp?.cancel()
        ramp = nil
        tail?.pause()
        tail?.replaceCurrentItem(with: nil)
        tail = nil
        tailStream = nil
        player.volume = 1
    }

    // MARK: Interruptions of the network

    private static func temporary(_ error: Error) -> Bool {
        switch error {
        case MediaIssue.failed: return true
        case StreamCatalog.Failure.busy, StreamCatalog.Failure.connection: return true
        default: return error is URLError
        }
    }

    /// Streams get three more tries from the same second. Without a network they wait for it.
    private func trouble(_ error: Error) {
        guard let source, !source.track.local, Self.temporary(error) else { fail(error); return }
        if !online() { hold(); return }
        guard attempts < 3 else { fail(error); return }
        let pause = [0.4, 1.2, 3.0][attempts]
        attempts += 1
        restarted = time
        keepAlive(true)
        detach()
        loading = true
        publish()
        let token = generation
        setupTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.launch(token)
        }
    }

    private func hold() {
        keepAlive(true)
        detach()
        loading = true
        waiting = true
        lost = lost ?? Date()
        publish()
    }

    /// The music goes on by itself after a short break. Later the listener decides.
    func networkReturned(_ now: Date = Date()) {
        guard waiting, source != nil else { return }
        let short = now.timeIntervalSince(lost ?? now) < 600
        waiting = false
        lost = nil
        if !short { playing = false }
        launch(generation)
    }

    /// The buffer may outlive a short loss of the network, so nothing stops until it is empty.
    private func stateChanged() {
        publish()
        guard !loading, let source, !source.track.local else { return }
        watchdog?.cancel()
        guard playing, player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
        let token = generation
        watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, self.generation == token, self.playing,
                  self.player.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
            self.stalls += 1
            self.trouble(MediaIssue.failed)
        }
    }

    /// iOS stops a silent app in the background. This keeps it awake for the few seconds of a new try.
    func keepAlive(_ on: Bool) {
        guard systemControls else { return }
        if on, grace == .invalid {
            grace = UIApplication.shared.beginBackgroundTask(withName: "luno.stream") { [weak self] in
                Task { @MainActor in self?.keepAlive(false) }
            }
        } else if !on, grace != .invalid {
            UIApplication.shared.endBackgroundTask(grace)
            grace = .invalid
        }
    }

    func quality(for track: Track) -> AudioInfo {
        guard selected == track.id else { return track.audio }
        if let liveInfo { return liveInfo }
        if track.local { return track.audio }
        // A new stream may differ from the last probe, even for the same recording.
        return track.audio.verified ? AudioInfo() : track.audio
    }

    func updateCover(_ track: Track, store: MediaStore) {
        guard selected == track.id, systemControls, let url = track.hasArt ? store.art(track.id) : track.artworkURL else { return }
        let token = generation
        Task { [weak self] in
            guard let image = await CoverThumbnails.shared.image(url, pixels: track.hasArt ? 1080 : 640),
                  let self, self.generation == token else { return }
            self.info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            self.publish()
        }
    }

    private func attach(_ item: AVPlayerItem, token: UUID) {
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                              object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.playing = false
                self.onEnd?()
            }
        }
        failureObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                                  object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.trouble(MediaIssue.failed)
            }
        }
        status = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                switch item.status {
                case .failed: self.trouble(MediaIssue.failed)
                case .readyToPlay: self.ready(item, token: token)
                default: break
                }
            }
        }
        if source?.track.live == true {
            let text = RadioText { [weak self] value in
                guard let self, self.generation == token, self.heard != value else { return }
                self.heard = value
                self.info[MPMediaItemPropertyTitle] = value
                self.info[MPMediaItemPropertyArtist] = self.source?.track.title
                self.publish()
            }
            let output = AVPlayerItemMetadataOutput(identifiers: nil)
            output.setDelegate(text, queue: .main)
            item.add(output)
            radio = text
        }
        pace(player, item)
        if player.currentItem !== item { player.replaceCurrentItem(with: item) }
        shapeSound()
    }

    /// The pitch follows the speed, like a record that turns slower or faster. At the usual speed nothing is set.
    private func pace(_ player: AVPlayer, _ item: AVPlayerItem?) {
        let speed = source?.track.live == true ? 1 : Float(effects.speed)
        if speed != 1 { item?.audioTimePitchAlgorithm = .varispeed }
        player.defaultRate = speed
    }

    func setSpeed(_ value: Double) {
        guard value.isFinite else { return }
        effects.speed = min(2, max(0.5, value))
        pace(player, player.currentItem)
        if let standby { pace(standby.player, standby.item) }
        if playing, !loading, pendingSeek == nil, player.rate > 0 { player.rate = player.defaultRate }
        publish()
    }

    func setDistorted(_ on: Bool) {
        effects.distorted = on
        SoundShape.distorted = on
        shapeSound()
    }

    /// Mono sound and even loudness, if the listener switched them on. A station has no track to change.
    func shapeSound() {
        SoundShape.refresh()
        guard source?.track.live != true, let item = player.currentItem else { return }
        Task { await SoundShape.install(on: item) }
    }

    private func ready(_ item: AVPlayerItem, token: UUID) {
        guard loading, item === player.currentItem else { return }
        watchdog?.cancel()
        waiting = false
        lost = nil
        keepAlive(false)
        let length = item.duration.seconds
        if length.isFinite && length > 0 { duration = length }
        if let id = selected {
            probeTask = Task { [weak self] in
                guard let audio = try? await MediaStore.probe(item.asset),
                      let self, self.generation == token else { return }
                var actual = audio
                if audio.codec == self.liveInfo?.codec && audio.depth == nil { actual.depth = self.liveInfo?.depth }
                self.liveInfo = actual
                self.onFormat?(id, actual, self.duration)
            }
        }
        loading = false
        if time > 0 {
            seek(luno_position(time, duration))
            return
        }
        if playing { resume() }
        else { publish() }
    }

    func resume() {
        guard selected != nil else { return }
        interrupted = false
        playing = true
        if waiting {
            if online() { waiting = false; lost = nil; launch(generation) }
            return
        }
        guard !loading, pendingSeek == nil else { return }
        if stale {
            detach()
            loading = true
            launch(generation)
            return
        }
        do {
            NotificationCenter.default.post(name: Notification.Name("LunoLocalWillPlay"), object: nil)
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            player.play()
            publish()
        } catch { fail(error) }
    }

    func pause() {
        endTail()
        player.pause()
        if playing, !loading, pendingSeek == nil {
            let position = player.currentTime().seconds
            if position.isFinite, position >= 0 { time = position }
        }
        playing = false
        interrupted = false
        stale = source?.track.live == true && !loading
        publish()
        onCheckpoint?()
    }

    func seek(_ seconds: Double) {
        guard seconds.isFinite, abs(seconds) < 1e9, source?.track.live != true else { return }
        time = max(0, duration > 0 ? min(seconds, duration) : seconds)
        if !loading, let item = player.currentItem {
            let ticket = UUID()
            pendingSeek = ticket
            player.pause()
            item.cancelPendingSeeks()
            let margin = item.asset is AVURLAsset && (item.asset as? AVURLAsset)?.url.isFileURL == true
                ? CMTime.zero : CMTime(seconds: 0.12, preferredTimescale: 600)
            approached = false
            player.seek(to: CMTime(seconds: time, preferredTimescale: 600),
                        toleranceBefore: margin, toleranceAfter: margin) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.pendingSeek == ticket else { return }
                    self.pendingSeek = nil
                    let actual = self.player.currentTime().seconds
                    if actual.isFinite && actual >= 0 { self.time = actual }
                    self.lastSave = self.time
                    if self.playing { self.resume() } else { self.publish() }
                    self.onCheckpoint?()
                }
            }
        }
        publish()
        if pendingSeek == nil { onCheckpoint?() }
    }

    private func fail(_ error: Error) {
        reset(position: time, length: duration)
        onError?(error)
    }

    private func publish() {
        guard systemControls, selected != nil else { return }
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = time
        let advancing = playing && !loading && pendingSeek == nil && player.timeControlStatus == .playing
        info[MPNowPlayingInfoPropertyPlaybackRate] = advancing ? Double(player.defaultRate) : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = Double(player.defaultRate)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func installControls() {
        let center = MPRemoteCommandCenter.shared()
        let mappings: [(MPRemoteCommand, Command)] = [
            (center.playCommand, .play), (center.pauseCommand, .pause), (center.togglePlayPauseCommand, .toggle),
            (center.nextTrackCommand, .next), (center.previousTrackCommand, .previous)
        ]
        for (command, action) in mappings {
            command.isEnabled = true
            let token = command.addTarget { [weak self] _ in
                Task { @MainActor in self?.onCommand?(action) }
                return .success
            }
            commands.append((command, token))
        }
        let change = center.changePlaybackPositionCommand
        change.isEnabled = true
        let token = change.addTarget { [weak self] event in
            guard let seek = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = seek.positionTime
            Task { @MainActor in self?.onCommand?(.seek(position)) }
            return .success
        }
        commands.append((change, token))

        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) {
            [weak self] note in
            let kind = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor in
                guard let self else { return }
                if kind == AVAudioSession.InterruptionType.began.rawValue {
                    let active = self.playing || self.interrupted
                    self.pause()
                    self.interrupted = active
                } else if self.interrupted {
                    self.interrupted = false
                    if AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) {
                        self.resume()
                    }
                }
            }
        })
        observers.append(nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) {
            [weak self] note in
            let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                Task { @MainActor in self?.pause() }
            }
        })
    }
}

/// Reads the song name that many radio stations send along with the sound.
private final class RadioText: NSObject, AVPlayerItemMetadataOutputPushDelegate {
    private let show: @MainActor (String) -> Void
    init(show: @escaping @MainActor (String) -> Void) { self.show = show }

    func metadataOutput(_ output: AVPlayerItemMetadataOutput, didOutputTimedMetadataGroups groups: [AVTimedMetadataGroup],
                        from track: AVPlayerItemTrack?) {
        let items = groups.flatMap(\.items), show = self.show
        Task {
            for item in items {
                guard let text = try? await item.load(.stringValue) else { continue }
                let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
                // Stations also send advertising marks and addresses.
                guard name.contains(" - "), !name.contains("http"), name.count < 160 else { continue }
                await show(name)
                return
            }
        }
    }
}
