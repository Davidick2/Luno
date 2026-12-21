import AVFoundation
import XCTest
@testable import Luno

/// The music sources of 2.16: what is ready to play, what is remembered, and that nothing of 2.15 gets lost.
final class SourcesTests: XCTestCase {
    private func folder() throws -> URL {
        let url = URL.temporaryDirectory.appendingPathComponent("LunoSources-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
        addTeardownBlock { try? FileManager.default.removeItem(at:url) }
        return url
    }

    private func song(_ title: String,_ artist: String = "Band",_ seconds: Double = 200,open: String? = nil,unavailable: Bool? = nil) -> SongReference {
        SongReference(title:title,artist:artist,link:"https://example.invalid/" + title,suffix:-1,durationMS:Int(seconds * 1000),unavailable:unavailable,open:open)
    }

    private func defaults() throws -> UserDefaults {
        let suite = "luno.tests." + UUID().uuidString
        let made = try XCTUnwrap(UserDefaults(suiteName:suite))
        addTeardownBlock { made.removePersistentDomain(forName:suite) }
        return made
    }

    // MARK: Separate the visible web player from native audio

    func testTheAppHasNothingOfTheOldVideoPlayer() throws {
        let files = try XCTUnwrap(FileManager.default.enumerator(at:Bundle.main.bundleURL,includingPropertiesForKeys:[.isRegularFileKey]))
        // The visible YouTube embed and search are intentional. No stream extraction or legacy bridge.
        let marks = ["googlevideo.com","youtubei/v1","youtu.be","youtube-nocookie","iframe_api","w.soundcloud.com"].map { Data($0.utf8) }
        for id in VideoIndex.entries.values {
            XCTAssertNil(SongSource("youtube:" + id))
            XCTAssertNil(SongSource("https://www.youtube.com/embed/" + id))
        }
        var checked = 0
        for case let url as URL in files {
            // The tests themselves are packed into the app and name these addresses.
            guard !url.path.contains(".xctest"), (try? url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf:url,options:.mappedIfSafe) else { continue }
            checked += 1
            for mark in marks { XCTAssertNil(data.range(of:mark),"\(url.lastPathComponent) names \(String(decoding:mark,as:UTF8.self))") }
        }
        XCTAssertGreaterThan(checked,3)
        XCTAssertNil(Bundle.main.url(forResource:"Recordings",withExtension:"tsv"))
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey:"UIBackgroundModes") as? [String],["audio"])
        print("LUNO_CHECK legacy video bridge absent in \(checked) files of the app")
    }

    // MARK: Sources

    func testSourceNames() throws {
        XCTAssertEqual(SongSource("audius:G0wyE")?.text,"audius:G0wyE")
        XCTAssertEqual(SongSource("jamendo:214")?.number,-214)
        for text in ["","svcboYY81wU","audius:","audius:a/b","jamendo:12x","other:1","audius:a:b"] { XCTAssertNil(SongSource(text),text) }
        let numbers = ["G0wyE","G0wye","0G","G0","5Q7p1","2dybP7Z"].compactMap { SongSource("audius:" + $0)?.number }
        XCTAssertEqual(Set(numbers).count,6)
        XCTAssertTrue(numbers.allSatisfy { $0 < 0 })
        let track = try XCTUnwrap(SongSource("jamendo:214")).track(for:song("A"))
        XCTAssertEqual(track.source,"Jamendo")
        XCTAssertTrue(track.isPublicStream)
        XCTAssertFalse(track.audio.lossless,"Only a checked stream may be called lossless")
        XCTAssertEqual(try OpenJamendo.stream(track).absoluteString,"https://prod-1.storage.jamendo.com/?trackid=214&format=flac")
    }

    func testJamendoQualityFollowsTheChoice() throws {
        let store = try defaults()
        let track = try XCTUnwrap(SongSource("jamendo:214")).track(for:song("A"))
        XCTAssertEqual(StreamQuality.format(for:track,expensive:false,in:store),"mp3")
        store.set(StreamQuality.lossless.rawValue,forKey:StreamQuality.wifiKey)
        XCTAssertEqual(StreamQuality.format(for:track,expensive:false,in:store),"flac")
        XCTAssertEqual(StreamQuality.format(for:track,expensive:true,in:store),"mp3","Mobile data gets the light copy by default")
        store.set(StreamQuality.high.rawValue,forKey:StreamQuality.wifiKey)
        XCTAssertEqual(StreamQuality.format(for:track,expensive:false,in:store),"mp3")
        let audius = try XCTUnwrap(SongSource("audius:G0wyE")).track(for:song("A"))
        XCTAssertEqual(StreamQuality.format(for:audius,expensive:false,in:store),"mp3")
    }

    @MainActor func testTheBookRemembersFoundAndMissingSongs() async throws {
        let file = try folder().appendingPathComponent("book.json")
        let book = SourceBook(file:file), now = Date()
        let unknown = song("One"), gap = song("Two",unavailable:true), direct = song("Three",open:"jamendo:214")
        XCTAssertEqual(book.state(unknown),.unknown)
        XCTAssertEqual(book.state(gap),.missing)
        XCTAssertEqual(book.state(direct),.ready)
        var track = Track(id:"audius-abc",title:"One",artist:"Band")
        track.duration = 201
        track.streamID = "abc"
        track.streamSource = "Audius"
        book.remember(track,for:unknown,now:now)
        book.remember(nil,for:gap,now:now)
        XCTAssertEqual(book.state(unknown),.ready)

        XCTAssertNil(book.track(song("One","Band",260)),"Another length is another recording")
        XCTAssertEqual(book.state(gap,now:now.addingTimeInterval(15 * 86_400)),.unknown,"After two weeks Luno asks again")
        for _ in 0..<60 where !FileManager.default.fileExists(atPath:file.path) { try await Task.sleep(for:.milliseconds(100)) }
        let again = SourceBook(file:file)
        XCTAssertEqual(again.track(unknown)?.id,"audius-abc")
        XCTAssertEqual(again.state(gap,now:now),.missing)
        again.forget(gap)
        XCTAssertNil(again.entries[gap.key])
    }

    func testOnlyCheckedAccountsMayStandInForAKnownSong() {
        let wanted = song("Blinding Lights","The Weeknd",200)
        func copy(_ id: String,_ official: Bool?,_ title: String = "Blinding Lights",_ seconds: Double = 200) -> Track {
            var item = Track(id:id,title:title,artist:"The Weeknd")
            item.duration = seconds
            item.official = official
            return item
        }
        XCTAssertNil(MusicProviders.best([copy("fake",false),copy("slow",true,"Blinding Lights (Slowed)"),copy("long",true,"Blinding Lights",240)],for:wanted))
        XCTAssertEqual(MusicProviders.best([copy("fake",false),copy("real",true)],for:wanted)?.id,"real")
    }

    func testMusicBrainzConfirmsOnlyTheSameRecording() {
        let json = #"{"recordings":[{"id":"6a2c1f0e-1111-4222-8333-444455556666","title":"Song (Live)","length":200000,"artist-credit":[{"name":"Band"}]},{"id":"7a2c1f0e-1111-4222-8333-444455556666","title":"Song","length":290000,"artist-credit":[{"name":"Band"}]},{"id":"8a2c1f0e-1111-4222-8333-444455556666","title":"Song","length":201000,"first-release-date":"2021-03-04","isrcs":["USUG11904206"],"artist-credit":[{"name":"Band"}],"releases":[{"title":"Album","date":"2021"}]}]}"#
        let match = MusicBrainz.match(Data(json.utf8),for:song("Song"))
        XCTAssertEqual(match?.id,"8a2c1f0e-1111-4222-8333-444455556666")
        XCTAssertEqual(match?.album,"Album")
        XCTAssertEqual(match?.codes,["USUG11904206"])
        XCTAssertNil(MusicBrainz.match(Data(json.utf8),for:song("Song","Other")))
        XCTAssertNil(MusicBrainz.match(Data("x".utf8),for:song("Song")))
    }

    func testASwitchedOffSourceIsNotUsed() throws {
        let store = try defaults()
        XCTAssertTrue(OpenSources.enabled("Audius",in:store))
        OpenSources.set("Audius",false,in:store)
        XCTAssertFalse(OpenSources.enabled("Audius",in:store))
        XCTAssertTrue(OpenSources.enabled("Jamendo",in:store))
        OpenSources.set("Audius",true,in:store)
        XCTAssertTrue(OpenSources.off(store).isEmpty)
    }

    // MARK: Cache

    func testStreamedSongsDoNotStay() throws {
        let root = try folder(), cache = AudioCache(folder:root.appendingPathComponent("Cache"))
        var tracks = [Track]()
        for id in ["old","now","next"] {
            let file = root.appendingPathComponent(id), track = Track(id:id,title:id,artist:"A")
            try Data(count:1000).write(to:file)
            try cache.keep(file,for:track,ext:"mp3")
            tracks.append(track)
        }
        cache.prune(keeping:[tracks[1],tracks[2]])
        XCTAssertEqual(cache.size,2000)
        XCTAssertNil(cache.file(tracks[0],ext:"mp3"))
        cache.prune(keeping:[])
        XCTAssertEqual(cache.size,0)
        let store = try defaults()
        XCTAssertEqual(CacheLimit.chosen(store),.normal)
        XCTAssertEqual(CacheLimit.normal.rawValue,100)
        for (saved,chosen) in [(750,CacheLimit.large),(500,.large),(250,.medium),(100,.normal),(0,.none),(33,.normal)] {
            store.set(saved,forKey:CacheLimit.key)
            XCTAssertEqual(CacheLimit.chosen(store),chosen,String(saved))
        }
    }

    // MARK: Update from 2.15

    /// The files and settings exactly as 2.15 wrote them, read by this version and written back.
    @MainActor func testEverythingOf215Survives() async throws {
        let root = try folder(), store = MediaStore(root:root)
        try store.prepare()
        let audio = try XCTUnwrap(Bundle(for:SourcesTests.self).url(forResource:"Pulse",withExtension:"flac"))
        try FileManager.default.copyItem(at:audio,to:root.appendingPathComponent("Audio/11112222-3333-4444-5555-666677778888.flac"))
        let library = #"""
        {"checkpointID":"0F8FAD5B-D9CB-469F-A165-70867728950E","weeklyPlays":{"2026-W50":{"audius-abc":4,"own":2},"2026-W51":{"own":1}},
        "tracks":{"audius-abc":{"id":"audius-abc","title":"Night","artist":"Luno","album":"","duration":141,"audio":{"codec":"MP3","bitrate":320000,"verified":true},"ext":"mp3","canDownload":false,"hasArt":false,"streamID":"abc","streamSource":"Audius","webURL":"https://audius.co/example/night"},
        "own":{"id":"own","title":"Мій файл","artist":"Гурт","album":"Альбом","duration":2,"audio":{"codec":"FLAC","rate":44100,"depth":16,"verified":true},"fileName":"11112222-3333-4444-5555-666677778888.flac","ext":"flac","canDownload":false,"hasArt":false}},
        "order":["own","audius-abc"],"recent":["audius-abc","own"],"played":["own","audius-abc"],"likes":["own","audius-abc"],
        "playlists":[{"id":"1F8FAD5B-D9CB-469F-A165-70867728950E","name":"Ранок","tracks":["own","audius-abc"]},{"id":"2F8FAD5B-D9CB-469F-A165-70867728950E","name":"Порожній","tracks":[]}],
        "queue":{"entries":[{"id":"3F8FAD5B-D9CB-469F-A165-70867728950E","track":"own"},{"id":"4F8FAD5B-D9CB-469F-A165-70867728950E","track":"audius-abc"}],"cursor":1,"mode":1,"seconds":42.5},
        "offline":false,"appearance":"Темна","accent":"FF7A59","adaptive":true}
        """#
        try Data(library.utf8).write(to:root.appendingPathComponent("library-v1.json"))
        let oldSong = #"{"title":"Lucid Dreams","artist":"Juice WRLD","link":"https://www.deezer.com/track/1","suffix":-1,"durationMS":239000,"videoID":"hHtv2XMZlKs","publisher":"Juice WRLD - Topic","image":"https://cdn-images.dzcdn.net/images/cover/ab/500x500-000000-80-0-0.jpg","deezer":1}"#
        let settings = try defaults()
        settings.set(Data("[\(oldSong)]".utf8),forKey:"luno.likedSongs")
        settings.set(Data(#"{"songs":[\#(oldSong)],"index":0,"name":"Чарт","seconds":73}"#.utf8),forKey:"luno.songSession")
        settings.set(["Max Korzh"],forKey:"luno.followedArtists")
        settings.set(750,forKey:"luno.cacheLimit")
        settings.set(6.0,forKey:"luno.crossfade")
        settings.set("https://youtu.be/hHtv2XMZlKs",forKey:"luno.savedWebLinks")
        let diaryFile = root.appendingPathComponent("diary-v1.json")
        let key = "juice wrld lucid dreams"
        try Data(#"{"\#(key)":{"song":\#(oldSong),"count":5,"last":787000000,"weeks":{"2026-W50":3,"2026-W51":2}}}"#.utf8).write(to:diaryFile)
        let extra = root.appendingPathComponent("catalog-extra.tsv")
        try Data("77\tНовинка\tГурт\t9\tАльбом\t2026-12-01\t200\trap\tru\t5\t\tsvcboYY81wU".utf8).write(to:extra)

        // Twice: the second start reads what this version wrote.
        for round in 1...2 {
            let app = AppModel(store:store,monitorNetwork:false,systemControls:false)
            XCTAssertFalse(app.locked)
            XCTAssertEqual(app.library.playlists.map(\.name),["Ранок","Порожній"])
            XCTAssertEqual(app.library.playlists[0].tracks,["own","audius-abc"])
            XCTAssertEqual(app.library.likes,["own","audius-abc"])
            XCTAssertEqual(app.history.map(\.id),["audius-abc","own"])
            XCTAssertEqual(app.library.weeklyPlays?["2026-W50"]?["audius-abc"],4)
            XCTAssertEqual(app.library.weeklyPlays?["2026-W51"]?["own"],1)
            XCTAssertEqual(app.library.queue.entries.map(\.track),["own","audius-abc"])
            XCTAssertEqual(app.library.queue.cursor,1)
            XCTAssertEqual(app.library.queue.mode,.all)
            XCTAssertEqual(app.library.queue.seconds,42.5,accuracy:0.01)
            XCTAssertEqual(app.library.accent,"FF7A59")
            XCTAssertTrue(app.library.adaptive)
            let own = try XCTUnwrap(app.library.tracks["own"])
            XCTAssertTrue(own.local)
            XCTAssertNotNil(store.file(for:own),"round \(round)")
            app.save()

            let liked = LikedSongs(defaults:settings)
            XCTAssertEqual(liked.songs.map(\.title),["Lucid Dreams"])
            liked.toggle(song("Додана"))
            liked.toggle(song("Додана"))
            let player = SongPlayback(defaults:settings)
            XCTAssertEqual(player.song?.title,"Lucid Dreams")
            XCTAssertEqual(player.clock.seconds,73)
            XCTAssertEqual(player.name,"Чарт")
            XCTAssertNil(player.song?.open,"An old video is not a source")
            player.save()
            let diary = ListeningDiary(file:diaryFile)
            XCTAssertEqual(diary.entries[key]?.weeks["2026-W50"],3)
            XCTAssertGreaterThanOrEqual(diary.plays,5)
            diary.add(try XCTUnwrap(liked.songs.first))
        }
        XCTAssertEqual(ListeningDiary(file:diaryFile).plays,7)
        XCTAssertEqual(CacheLimit.chosen(settings),.large)
        XCTAssertEqual(settings.stringArray(forKey:"luno.followedArtists"),["Max Korzh"])
        XCTAssertEqual(settings.double(forKey:"luno.crossfade"),6)
        XCTAssertEqual(settings.string(forKey:"luno.savedWebLinks"),"https://youtu.be/hHtv2XMZlKs","Nothing old is thrown away")
        let vault = SongVault(file:extra) { "" }
        let all = await vault.counts(), playable = await vault.list()
        XCTAssertEqual(all.songs,1)
        XCTAssertTrue(playable.isEmpty,"A song that only had a video is kept, but not counted as playable")
        print("LUNO_CHECK update from 2.15: playlists 2, likes 2 + 1, history 2, weeks 2, queue 2, diary and settings kept")
    }

    // MARK: Real sound

    #if LUNO_ONLINE_CHECKS
    private static func memory() -> Double {
        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to:&info) {
            $0.withMemoryRebound(to:integer_t.self,capacity:Int(count)) { task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_000_000 : 0
    }

    /// Plays songs of the bundled list from every source: start, seek far ahead, go on. Names from a list are no proof.
    @MainActor func testBundledSongsReallyPlay() async throws {
        // Since 2.21 the listener gets MP3 until Lossless is chosen.
        UserDefaults.standard.set(StreamQuality.lossless.rawValue,forKey:StreamQuality.wifiKey)
        defer { UserDefaults.standard.removeObject(forKey:StreamQuality.wifiKey) }
        let store = MediaStore(root:try folder())
        try store.prepare()
        let app = AppModel(store:store,monitorNetwork:false,systemControls:false)
        defer { app.catalog.close(); app.engine.reset() }
        let ready = await SongVault.shared.list()
        var picks = [SongReference]()
        for service in ["audius","jamendo"] {
            let part = ready.filter { $0.open?.hasPrefix(service) == true }
            let cyrillic = part.filter { SongCatalog.cyrillic($0.title) }, latin = part.filter { !SongCatalog.cyrillic($0.title) }
            picks += [cyrillic,latin].flatMap { list in [0.0,0.35,0.8].compactMap { list.isEmpty ? nil : list[Int(Double(list.count - 1) * $0)] } }
        }
        XCTAssertGreaterThan(picks.count,9)
        var played = 0, lossless = 0
        for song in picks {
            app.listen(SongSession(songs:[song],index:0,name:"Перевірка"))
            let start = ContinuousClock.now, limit = start.advanced(by:.seconds(20))
            while !app.catalog.missing && (app.engine.time < 0.8 || app.engine.liveInfo == nil) && ContinuousClock.now < limit { try await Task.sleep(for:.milliseconds(50)) }
            let first = start.duration(to:.now), audio = app.engine.liveInfo?.description ?? "none"
            let target = max(20,song.seconds * 0.7)
            app.command(.seek(target))
            let second = ContinuousClock.now.advanced(by:.seconds(15))
            while app.engine.time < target + 0.8 && ContinuousClock.now < second { try await Task.sleep(for:.milliseconds(50)) }
            let good = app.engine.time >= target + 0.8 && abs(app.engine.duration - song.seconds) < 4
            if good { played += 1 }
            if app.engine.liveInfo?.lossless == true { lossless += 1 }
            print("LUNO_CHECK song \(song.open ?? "") \(song.artist) - \(song.title): \(good ? "plays" : "FAILS") after \(first), \(audio), length \(Int(app.engine.duration)) of \(Int(song.seconds)), memory \(Int(Self.memory())) MB")
        }
        print("LUNO_CHECK bundled songs played \(played) of \(picks.count), lossless \(lossless)")
        XCTAssertGreaterThanOrEqual(played,picks.count - 1)
        XCTAssertGreaterThan(lossless,3)
        XCTAssertLessThan(Self.memory(),600)
        XCTAssertEqual(AVAudioSession.sharedInstance().category,.playback,"This category goes on with the screen locked")
    }

    /// A public Navidrome demo: login, whole catalogue, search, sleeve, original stream, seek, next song.
    @MainActor func testARealNavidromeServer() async throws {
        let client = SubsonicClient.shared
        let account: SubsonicAccount
        do { account = try await client.login(server:"https://demo.navidrome.org",username:"demo",password:"demo",remember:false) }
        catch { throw XCTSkip("The public demo server did not answer: \(error.localizedDescription)") }
        let store = MediaStore(root:try folder())
        try store.prepare()
        let app = AppModel(store:store,monitorNetwork:false,systemControls:false)
        app.subsonic = account
        let index = ServerIndex(file:try folder().appendingPathComponent("server.json"))
        index.attach(account.scope)
        await index.load()
        print("LUNO_CHECK Navidrome songs \(index.tracks.count) \(index.problem ?? "")")
        XCTAssertGreaterThan(index.tracks.count,100)
        let song = try XCTUnwrap(index.tracks.first { $0.duration > 90 }), next = try XCTUnwrap(index.tracks.last { $0.duration > 60 && $0.id != song.id })
        XCTAssertEqual(index.match(SongReference(title:song.title,artist:song.artist,link:"x",suffix:-1,durationMS:Int(song.duration * 1000)))?.title,song.title)
        let picture = try await NavidromeProvider().picture(song,size:300)
        XCTAssertNotNil(UIImage(data:picture))
        app.play(song,among:[song,next])
        func wait(_ seconds: Double,_ done: () -> Bool) async throws {
            let limit = ContinuousClock.now.advanced(by:.seconds(seconds))
            while !done() && app.notice == nil && ContinuousClock.now < limit { try await Task.sleep(for:.milliseconds(50)) }
        }
        try await wait(40) { app.engine.time > 1 && app.engine.liveInfo != nil }
        XCTAssertGreaterThan(app.engine.time,1,app.notice ?? "")
        print("LUNO_CHECK Navidrome plays \(song.title) \(app.engine.liveInfo?.description ?? "none")")
        app.command(.seek(60))
        try await wait(25) { app.engine.time > 61 }
        XCTAssertGreaterThan(app.engine.time,61)
        app.command(.next)
        try await wait(40) { app.current?.id == next.id && app.engine.time > 0.6 }
        XCTAssertEqual(app.current?.id,next.id)
        XCTAssertGreaterThan(app.engine.time,0.6)
        app.engine.reset()
        index.rest()
        XCTAssertNil(index.match(SongReference(title:song.title,artist:song.artist,link:"x",suffix:-1)),"A silent server is left alone for a while")
        index.attach(nil)
        try await client.logout()
    }
    #endif
}
