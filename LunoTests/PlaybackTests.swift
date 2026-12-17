import AVFoundation
import CryptoKit
import MediaPlayer
import Foundation
import XCTest
@testable import Luno

final class PlaybackTests: XCTestCase {
    private func fixture(_ name: String, _ ext: String) throws -> URL {
        try XCTUnwrap(Bundle(for: PlaybackTests.self).url(forResource: name, withExtension: ext))
    }

    private func temporaryStore() throws -> MediaStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LunoTests-\(UUID().uuidString)", isDirectory: true)
        let store = MediaStore(root: root)
        try store.prepare()
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return store
    }

    // Hash every decoded frame in the same L/R signed little-endian order as check_audio.py.
    private func checkPCM(_ url: URL, hash: String) throws {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        XCTAssertEqual(format.sampleRate, 44_100)
        XCTAssertEqual(format.channelCount, 2)
        guard format.channelCount == 2, !format.isInterleaved else {
            return XCTFail("Expected AVAudioFile's default planar processing format")
        }
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
        var samples = [Int16]()
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            let channels = try XCTUnwrap(buffer.floatChannelData)
            for frame in 0..<Int(buffer.frameLength) {
                for channel in 0..<2 {
                    let value = (channels[channel][frame] * 32_768).rounded()
                    samples.append(Int16(clamping: Int(value)).littleEndian)
                }
            }
        }
        XCTAssertEqual(samples.count, 88_200 * 2)
        let digest = samples.withUnsafeBytes { SHA256.hash(data: Data($0)) }
        XCTAssertEqual(digest.map { String(format: "%02x", $0) }.joined(), hash)
    }

    @MainActor
    func testUpgrade() throws {
        let lists = SpotifyShelf.index.lists
        XCTAssertEqual(lists.count,20)
        XCTAssertEqual(lists.prefix(6).flatMap { $0.tracks }.count,671)
        XCTAssertEqual(SpotifyShelf.searchable.count,1069)
        XCTAssertTrue(lists.flatMap { $0.tracks }.allSatisfy { $0.url?.host == "open.spotify.com" })
        let t = Track(title:"Lucian - Cross the Bridge ft. Annamarie Rosanio",artist:"Lucian")
        XCTAssertEqual(LRCLib.cleaned(t).title,"Cross the Bridge")
        XCTAssertTrue(t.matchesRecording(Track(title:"Cross the Bridge",artist:"Lucian")))
        XCTAssertFalse(AudioInfo(codec:"MP3",rate:48000,bitrate:320000,verified:true).lossless)
        XCTAssertEqual(SeekBar.target(90,width:180,duration:190),95)
        XCTAssertEqual(SeekBar.target(-1,width:180,duration:190),0)
        XCTAssertEqual(SeekBar.target(195,width:180,duration:190),190)
    }

    @MainActor
    func testRapidOfflineSeeking() async throws {
        let model = AppModel(store: try temporaryStore(), monitorNetwork:false,systemControls:false)
        defer { model.engine.reset() }
        await model.importFiles([try fixture("Pulse","flac")])
        model.setOffline(true)
        let song = try XCTUnwrap(model.all.first)
        model.play(song,among:[song])
        try await waitFor("Start",model:model) { model.engine.playing && model.engine.time > 0.1 }
        model.engine.pause()
        for value in [1.5,0.2,1.3,0.7] { model.engine.seek(value) }
        try await Task.sleep(for:.milliseconds(500))
        XCTAssertEqual(model.engine.time,0.7,accuracy:0.06)
        #if DEBUG
        XCTAssertEqual(model.engine.decodedPosition,0.7,accuracy:0.06)
        #endif
        XCTAssertFalse(model.engine.playing)
        model.command(.play)
        try await waitFor("Resume after scrub",model:model) { model.engine.time > 0.85 }
        XCTAssertTrue(model.engine.playing)
    }

    @MainActor
    func testPlaylistOfflineAndLosslessPreference() throws {
        let song = try XCTUnwrap(SpotifyShelf.index.lists.first?.tracks.first)
        var a = Track(title:song.title,artist:song.artist)
        a.audio = AudioInfo(codec:"MP3",verified:true)
        a.duration = song.seconds
        a.fileName = "copy.mp3"
        var b = Track(title:song.title,artist:song.artist)
        b.audio = AudioInfo(codec:"FLAC",verified:true)
        b.duration = song.seconds
        b.fileName = "original.flac"
        XCTAssertEqual(SongIndex.localMatches([b,a],songs:[song])[song.id]?.id,b.id)
        b.fileName = nil
        XCTAssertEqual(SongIndex.localMatches([b,a],songs:[song])[song.id]?.id,a.id)
        a.artist = "Somebody else"
        XCTAssertTrue(SongIndex.localMatches([b,a],songs:[song]).isEmpty)
    }

    @MainActor
    func testCopyRemovalRetainsFavoritesAndPlaylist() async throws {
        let store = try temporaryStore()
        let app = AppModel(store:store,monitorNetwork:false,systemControls:false)
        var item = try await store.importFile(fixture("Pulse","flac"))
        item.directURL = URL(string:"https://example.invalid/test.flac")
        app.like(item)
        app.addPlaylist("Offline",with:item)
        app.remove(item,onlyCopy:true)
        let state = try store.load()
        XCTAssertNil(store.file(for:item))
        XCTAssertTrue(state.likes.contains(item.id))
        XCTAssertEqual(state.playlists.first?.tracks,[item.id])
        XCTAssertEqual(state.tracks[item.id]?.audio.lossless,false)
        XCTAssertEqual(state.tracks[item.id]?.local,false)
    }

    func testReaderFallbackRequiresDecodedSamples() async throws {
        for (name,ext) in [("Pulse","flac"),("Coast","m4a"),("Lossy","m4a")] {
            let length = try await MediaStore.checkAssetReader(AVURLAsset(url:try fixture(name,ext)))
            XCTAssertGreaterThan(length,1)
        }
        let store = try temporaryStore()
        let invalid = try store.destination(ext:"mp3")
        try Data("broken".utf8).write(to:invalid)
        do {
            _ = try await MediaStore.checkAssetReader(AVURLAsset(url:invalid))
            XCTFail("Accepted invalid MP3")
        } catch {}
    }

    func testImportCopiesAndVerifiesLosslessAudio() async throws {
        let store = try temporaryStore()
        let flac = try fixture("Pulse", "flac")
        let alac = try fixture("Coast", "m4a")
        for (url, codec, hash) in [
            (flac, "FLAC", "ffbf4a981dced709b323b430fca6cff67244f4243fb35cd9800fbd6db08737e7"),
            (alac, "ALAC", "b8c7bd4cdd8572f5adf4dee01d59f368576060e427f1d80acee7bea0eaab1773")
        ] {
            let item = try await store.importFile(url)
            XCTAssertTrue(item.local)
            XCTAssertEqual(item.audio.codec, codec)
            XCTAssertTrue(item.audio.lossless)
            XCTAssertEqual(item.audio.rate, 44_100)
            XCTAssertEqual(item.audio.depth, 16)
            XCTAssertEqual(item.duration, 2, accuracy: 0.02)
            let copy = try XCTUnwrap(store.file(for: item))
            XCTAssertNotEqual(copy, url)
            XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: url))
            try checkPCM(copy, hash: hash)
        }
    }

    func testHighResolutionFLACAndALACPreserveAll24Bits() async throws {
        let store = try temporaryStore()
        for (name,ext,codec) in [("Tide","flac","FLAC"),("Orbit","m4a","ALAC")] {
            let item = try await store.importFile(fixture(name,ext))
            XCTAssertEqual(item.audio.codec,codec)
            XCTAssertTrue(item.audio.lossless)
            XCTAssertEqual(item.audio.rate,96000)
            XCTAssertEqual(item.audio.depth,24)
            let file = try AVAudioFile(forReading:XCTUnwrap(store.file(for:item)))
            let format = file.processingFormat
            guard format.sampleRate == 96000, format.channelCount == 2, !format.isInterleaved else {
                return XCTFail("Unexpected PCM layout")
            }
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:2048))
            var frame = 0
            while file.framePosition < file.length {
                try file.read(into:buffer)
                guard buffer.frameLength > 0 else { return XCTFail("No decoded frames") }
                let channels = try XCTUnwrap(buffer.floatChannelData)
                for j in 0..<Int(buffer.frameLength) {
                    let left = (abs((frame + 80) % 320 - 160) - 80) * 973
                    let right = (abs((frame + 60) % 240 - 120) - 60) * 617
                    guard channels[0][j] * 8_388_608 == Float(left),
                          channels[1][j] * 8_388_608 == Float(right) else {
                        return XCTFail("Unexpected 24-bit sample \(codec) frame \(frame)")
                    }
                    frame += 1
                }
            }
            XCTAssertEqual(frame,12000)
            print("LUNO_CHECK \(codec) exact 24-bit / 96 kHz PCM \(frame) frames")
        }
    }

    @MainActor
    func testOfflineMP3ThenAACInAVPlayer() async throws {
        let app = AppModel(store:try temporaryStore(),monitorNetwork:false,systemControls:false)
        defer { app.engine.reset() }
        app.setOffline(true)
        let mp3 = try await app.store.importFile(fixture("Control","mp3"))
        let aac = try await app.store.importFile(fixture("Lossy","m4a"))
        XCTAssertEqual(mp3.audio.codec,"MP3")
        XCTAssertEqual(aac.audio.codec,"AAC")
        app.play(mp3,among:[mp3,aac])
        for track in [mp3,aac] {
            try await waitFor(track.title,model:app) {
                app.engine.selected == track.id && app.engine.playing && app.engine.time > 0.2
            }
            XCTAssertEqual(app.engine.liveInfo?.codec,track.audio.codec)
            XCTAssertEqual(app.engine.liveInfo?.lossless,false)
        }
        try await waitFor("MP3 and AAC end",model:app) { app.engine.selected == nil }
        XCTAssertNil(app.notice)
        XCTAssertEqual(app.library.recent,[aac.id,mp3.id])
    }

    func testAACIsNotALACDespiteFileExtensionAndServerClaim() async throws {
        let store = try temporaryStore()
        let url = try store.destination(ext: "m4a")
        try FileManager.default.copyItem(at: fixture("Lossy", "m4a"), to: url)
        var remote = Track(title: "Lossy", artist: "Luno")
        remote.remoteID = "fixture"
        remote.audio = AudioInfo(codec: "ALAC", depth: 24)
        XCTAssertFalse(remote.audio.lossless)
        let copy = try await store.inspect(url, base: remote)
        XCTAssertEqual(copy.audio.codec, "AAC")
        XCTAssertTrue(copy.audio.verified)
        XCTAssertFalse(copy.audio.lossless)
        XCTAssertFalse(copy.audio.description.contains("Lossless"))
    }

    @MainActor
    private func waitFor(_ description: String, model: AppModel, until ready: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        while !ready() {
            if let error = model.notice {
                throw NSError(domain: "PlaybackTests", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "\(description): \(error)"])
            }
            guard clock.now < deadline else {
                throw NSError(domain: "PlaybackTests", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Timeout: \(description), t=\(model.engine.time)"])
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    @MainActor
    func testAVPlayerAdvancesOfflineAndStopsAtEnd() async throws {
        let model = AppModel(store: try temporaryStore(), monitorNetwork: false, systemControls: false)
        defer { model.engine.reset() }
        let urls = try [fixture("Pulse", "flac"), fixture("Coast", "m4a")]
        await model.importFiles(urls)
        XCTAssertNil(model.notice)
        let flac = try XCTUnwrap(model.all.first { $0.audio.codec == "FLAC" })
        let alac = try XCTUnwrap(model.all.first { $0.audio.codec == "ALAC" })
        var remote = Track(title: "Server only", artist: "Luno")
        remote.remoteID = "fixture-track"
        model.account = JellyfinAccount(server: "https://media.invalid", username: "test",
                                        canDownload: false, scope: "fixture-")
        XCTAssertTrue(model.playable(remote))
        model.setOffline(true)
        XCTAssertFalse(model.playable(remote))
        model.play(flac, among: [flac, alac])
        model.enqueue(remote, next: true)
        XCTAssertEqual(model.library.queue.entries.map(\.track), [flac.id, remote.id, alac.id])
        XCTAssertEqual(Set(model.visible.map(\.id)), [flac.id, alac.id])
        // Waiting for AVPlayer's periodic clock avoids passing on a mere "play" request.
        for track in [flac, alac] {
            try await waitFor("Playing \(track.title)", model: model) {
                model.engine.selected == track.id && !model.engine.loading &&
                    model.engine.playing && model.engine.time > 0.2
            }
            XCTAssertEqual(model.engine.liveInfo?.codec, track.audio.codec)
            XCTAssertEqual(model.engine.liveInfo?.lossless, true)
        }
        try await waitFor("End of queue", model: model) { model.engine.selected == nil }
        XCTAssertNil(model.notice)
        XCTAssertFalse(model.engine.playing)
        XCTAssertEqual(model.library.queue.cursor, 2)
        XCTAssertEqual(model.library.recent, [alac.id, flac.id])
    }

    @MainActor
    func testRecreatedModelResumesSavedOccurrenceAndPosition() async throws {
        let store = try temporaryStore()
        let saved: PlayQueue
        do {
            let model = AppModel(store: store, monitorNetwork: false, systemControls: false)
            defer { model.engine.reset() }
            let item = try await store.importFile(fixture("Coast", "m4a"))
            model.setOffline(true)
            model.addPlaylist("   Soundcheck  ", with: item)
            model.like(item)
            model.library.appearance = .light
            model.library.accent = "6666CC"
            model.enqueue(item, next: false)
            model.enqueue(item, next: false)
            model.select(1)
            model.command(.pause)
            model.command(.seek(0.75))
            model.cycleLoop()
            saved = model.library.queue
            XCTAssertEqual(saved.seconds, 0.75, accuracy: 0.001)
            XCTAssertNotEqual(saved.entries.first?.id, saved.current?.id)
            XCTAssertNil(model.notice)
        }
        let restored = AppModel(store: MediaStore(root: store.root), monitorNetwork: false, systemControls: false)
        defer { restored.engine.reset() }
        XCTAssertFalse(restored.locked)
        XCTAssertEqual(restored.library.queue, saved)
        XCTAssertEqual(restored.library.queue.mode, .all)
        XCTAssertEqual(restored.library.playlists.first?.name, "Soundcheck")
        let currentID = try XCTUnwrap(restored.current?.id)
        XCTAssertEqual(restored.library.playlists.first?.tracks, [currentID])
        XCTAssertTrue(restored.library.likes.contains(currentID))
        XCTAssertEqual(restored.library.appearance, .light)
        XCTAssertEqual(restored.library.accent, "6666CC")
        XCTAssertTrue(restored.library.offline)
        XCTAssertFalse(restored.engine.playing)
        XCTAssertEqual(restored.engine.time, 0.75, accuracy: 0.001)
        restored.command(.play)
        try await waitFor("Resume after restoring JSON", model: restored) {
            restored.engine.playing && restored.engine.time > 0.95
        }
        XCTAssertEqual(restored.library.queue.current?.id, saved.current?.id)
    }

    @MainActor
    func testAudioSessionPauseResumeAndHeadphones() async throws {
        let model = AppModel(store:try temporaryStore(),monitorNetwork:false,systemControls:true)
        let session = AVAudioSession.sharedInstance()
        defer { model.engine.reset() }
        func interrupt(_ type: AVAudioSession.InterruptionType, resume: Bool) {
            NotificationCenter.default.post(name:AVAudioSession.interruptionNotification,object:session,userInfo:[
                AVAudioSessionInterruptionTypeKey:type.rawValue,
                AVAudioSessionInterruptionOptionKey:resume ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : UInt(0)
            ])
        }
        let song = try await model.store.importFile(fixture("Coast","m4a"))
        model.play(song,among:[song])
        try await waitFor("Start native ALAC",model:model) { model.engine.time > 0.1 }
        XCTAssertEqual(session.category,.playback)
        let center = MPRemoteCommandCenter.shared()
        XCTAssertTrue(center.changePlaybackPositionCommand.isEnabled)
        XCTAssertTrue(center.playCommand.isEnabled && center.pauseCommand.isEnabled)
        XCTAssertTrue(center.nextTrackCommand.isEnabled && center.previousTrackCommand.isEnabled)
        #if DEBUG
        XCTAssertEqual(model.engine.commandMetadata[MPMediaItemPropertyTitle] as? String,song.title)
        XCTAssertEqual(model.engine.commandMetadata[MPMediaItemPropertyArtist] as? String,song.artist)
        #endif
        interrupt(.began,resume:false)
        try await waitFor("Pause on interruption",model:model) { !model.engine.playing }
        #if DEBUG
        XCTAssertEqual(model.engine.commandMetadata[MPNowPlayingInfoPropertyPlaybackRate] as? Double,0)
        #endif
        let position = model.engine.time
        interrupt(.ended,resume:true)
        try await waitFor("Resume after interruption",model:model) { model.engine.playing && model.engine.time > position }
        NotificationCenter.default.post(name:AVAudioSession.routeChangeNotification,object:session,userInfo:[
            AVAudioSessionRouteChangeReasonKey:AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        ])
        try await waitFor("Stop on headphone removal",model:model) { !model.engine.playing }
        interrupt(.began,resume:false)
        interrupt(.ended,resume:true)
        try await Task.sleep(for:.milliseconds(200))
        XCTAssertFalse(model.engine.playing)
        XCTAssertGreaterThan(model.engine.time,0)
    }

    func testStartingShuffledRetainsOrderOfEveryOtherOccurrence() throws {
        var queue = PlayQueue()
        queue.mode = .all
        queue.replace(["A","B","A","C","D"],start:2,shuffled:true)
        XCTAssertEqual(queue.cursor,0)
        XCTAssertEqual(queue.current?.track,"A")
        let first = queue.current?.id
        XCTAssertTrue(queue.shuffled)
        queue.enqueue("New",next:true)
        queue.toggleShuffle()
        XCTAssertEqual(queue.entries.map(\.track),["A","New","A","B","C","D"])
        XCTAssertEqual(queue.current?.id,first)
        XCTAssertEqual(queue.mode,.all)
    }

    @MainActor
    func testFailedCatalogWriteKeepsAudioAndQueue() async throws {
        let store = try temporaryStore()
        let app = AppModel(store:store,monitorNetwork:false,systemControls:false)
        let song = try await store.importFile(fixture("Pulse","flac"))
        app.library.add(song)
        app.library.queue.replace([song.id],start:0)
        // Force an atomic write failure without touching any existing user catalog.
        try FileManager.default.createDirectory(at:store.root.appendingPathComponent("library-v1.json"),
                                                withIntermediateDirectories:false)
        app.remove(song,onlyCopy:false)
        XCTAssertNotNil(app.notice)
        XCTAssertNotNil(store.file(for:song))
        XCTAssertEqual(app.current?.id,song.id)
        XCTAssertEqual(app.all.map(\.id),[song.id])
    }

    func testLoadValidatesCatalogWithoutRewritingIt() throws {
        let store = try temporaryStore()
        var state = LibraryState()
        let song = Track(id:"a",title:"A",artist:"B")
        state.add(song)
        state.order += ["a","missing"]
        state.likes = ["a","missing"]
        let list = Playlist(name:"A",tracks:["a","missing"])
        state.playlists = [list,list]
        let entry = QueueEntry(track:"a")
        state.queue.entries = [entry,entry]
        try store.save(state)
        let file = store.root.appendingPathComponent("library-v1.json")
        let original = try Data(contentsOf:file)
        let loaded = try store.load()
        XCTAssertEqual(loaded.order,["a"])
        XCTAssertEqual(loaded.likes,["a"])
        XCTAssertEqual(loaded.playlists.first?.tracks,["a"])
        XCTAssertEqual(Set(loaded.playlists.map(\.id)).count,2)
        XCTAssertEqual(Set(loaded.queue.entries.map(\.id)).count,2)
        XCTAssertEqual(try Data(contentsOf:file),original)
        state.tracks["bad"] = song
        try store.save(state)
        XCTAssertThrowsError(try store.load())
    }

    func testBatchDeleteAndReversibleShuffle() throws {
        var queue = PlayQueue()
        queue.replace(["A", "B", "A", "C", "D", "E", "C"], start: 2)
        queue.seconds = 8.5
        let first = queue.current
        let original = queue.entries
        queue.toggleShuffle()
        XCTAssertTrue(queue.shuffled)
        XCTAssertNotEqual(queue.entries, original)
        XCTAssertEqual(first, queue.current)
        XCTAssertEqual(queue.seconds, 8.5)
        queue.enqueue("X", next: true)
        queue.enqueue("Z", next: false)
        var restored = try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(queue))
        restored.toggleShuffle()
        XCTAssertEqual(restored.entries.map(\.track), ["A","B","A","X","C","D","E","C","Z"])
        restored.edit { $0.removeAll { ["A","X"].contains($0.track) } }
        XCTAssertEqual(restored.current?.id, original[3].id)
        XCTAssertEqual(restored.seconds, 0)
        restored.toggleShuffle()
        restored.edit { $0.swapAt(1,2) }
        XCTAssertFalse(restored.shuffled)
    }

    @MainActor
    func testTappingDuplicateWithOfflineGapKeepsTheOccurrence() async throws {
        let model = AppModel(store: try temporaryStore(), monitorNetwork:false, systemControls:false)
        defer { model.engine.reset() }
        model.setOffline(true)
        let song = try await model.store.importFile(fixture("Lossy","m4a"))
        var remote = Track(title:"Remote",artist:"Test")
        remote.streamID = "missing"
        model.play(song, among:[song,remote,song], at:2)
        XCTAssertEqual(model.library.queue.cursor,1)
        XCTAssertEqual(model.library.queue.entries.count,2)
        try await waitFor("AAC playback",model:model) { model.engine.time > 0.1 }
        XCTAssertEqual(model.engine.liveInfo?.codec,"AAC")
        XCTAssertFalse(model.engine.liveInfo?.lossless ?? true)
        model.command(.seek(1.0))
        model.command(.pause)
        try await Task.sleep(for:.milliseconds(350))
        XCTAssertFalse(model.engine.playing)
        XCTAssertEqual(model.engine.time,1,accuracy:0.06)
        let persisted = try model.store.load()
        XCTAssertEqual(persisted.queue.cursor,1)
        XCTAssertEqual(persisted.queue.seconds,1,accuracy:0.06)
    }

    func testSmallCheckpointsAreBoundToOneSavedQueueOccurrence() async throws {
        let store = try temporaryStore()
        let song = try await store.importFile(fixture("Coast","m4a"))
        var state = LibraryState()
        state.add(song)
        state.queue.replace([song.id,song.id], start:1)
        let id = UUID()
        state.checkpointID = id
        try store.save(state)
        try store.checkpoint(id:id,entry:state.queue.entries[0].id,seconds:0.8)
        XCTAssertEqual(try store.load().queue.seconds,0)
        try store.checkpoint(id:id,entry:state.queue.entries[1].id,seconds:0.9)
        XCTAssertEqual(try store.load().queue.seconds,0.9)
        state.checkpointID = UUID()
        try store.save(state)
        XCTAssertEqual(try store.load().queue.seconds,0)
        try Data([0,1,2]).write(to:store.root.appendingPathComponent("position-v1.json"))
        XCTAssertEqual(try store.load().queue.seconds,0)
    }

    func testQueueReorderingPreservesDuplicateIdentityAndRepeatModes() throws {
        var queue = PlayQueue()
        queue.replace(["A", "B", "A"], start: 2)
        let active = try XCTUnwrap(queue.current)
        queue.seconds = 8.5
        queue.edit { $0.swapAt(0, 2) }
        XCTAssertEqual(queue.current, active)
        XCTAssertEqual(queue.cursor, 0)
        XCTAssertEqual(queue.seconds, 8.5)
        queue.mode = .one
        XCTAssertEqual(queue.destination(forward: true, ended: true) { _ in true }, 0)
        XCTAssertEqual(queue.destination(forward: true, ended: false) { $0 == "A" }, 2)
        queue.mode = .all
        XCTAssertEqual(queue.destination(forward: false, ended: false) { _ in true }, 2)
        XCTAssertNil(queue.destination(forward: true, ended: true) { _ in false })
        queue.edit { $0.removeAll { $0.id == active.id } }
        XCTAssertEqual(queue.current?.track, "B")
        XCTAssertEqual(queue.seconds, 0)
    }

    func testUnavailableFileAfterRestartFallsThroughToNextLocalCopy() async throws {
        let store = try temporaryStore()
        let lost = try await store.importFile(fixture("Pulse", "flac"))
        let kept = try await store.importFile(fixture("Coast", "m4a"))
        var library = LibraryState()
        library.add(lost)
        library.add(kept)
        library.offline = true
        library.queue.replace([lost.id, kept.id], start: 0)
        library.queue.seconds = 1.25
        try store.save(library)
        try FileManager.default.removeItem(at: XCTUnwrap(store.file(for: lost)))
        let restored = try store.load()
        XCTAssertEqual(restored.tracks[lost.id]?.local, false)
        XCTAssertEqual(restored.queue.current?.track, kept.id)
        XCTAssertEqual(restored.queue.seconds, 0)
    }

    @MainActor
    func testBadImportAndCorruptCatalogAreHandledWithoutOverwriting() async throws {
        let store = try temporaryStore()
        let bad = store.root.appendingPathComponent("Bad.flac")
        let bytes = Data("invalid".utf8)
        try bytes.write(to: bad)
        let model = AppModel(store: store, monitorNetwork: false, systemControls: false)
        await model.importFiles([bad])
        XCTAssertNotNil(model.notice)
        XCTAssertTrue(model.all.isEmpty)
        XCTAssertEqual(try Data(contentsOf: bad), bytes)
        let catalog = store.root.appendingPathComponent("library-v1.json")
        try bytes.write(to: catalog)
        let recovered = AppModel(store: store, monitorNetwork: false, systemControls: false)
        XCTAssertTrue(recovered.locked)
        recovered.save()
        XCTAssertEqual(try Data(contentsOf: catalog), bytes)
    }
}
