import Combine
import XCTest
@testable import Luno

/// The streaming part of 2.15: catalogue, search, sources, cache, and catalogue songs in the own engine.
final class StreamingTests: XCTestCase {
    private func folder() throws -> URL {
        let url = URL.temporaryDirectory.appendingPathComponent("LunoStream-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
        addTeardownBlock { try? FileManager.default.removeItem(at:url) }
        return url
    }

    private func fixture(_ name: String,_ ext: String) throws -> URL {
        try XCTUnwrap(Bundle(for:StreamingTests.self).url(forResource:name,withExtension:ext))
    }

    private func row(_ id: Int,_ title: String,_ artist: String,album: String = "",date: String = "2021-05-01",genre: String = "rap",language: String = "ru",
                     rank: Int = 100,open: String? = nil) -> String {
        [String(id),title,artist,"7",album,date,"200",genre,language,String(rank),"",open ?? "jamendo:\(id)"].joined(separator:"\t")
    }

    // MARK: Catalogue

    func testBundledCatalogueIsLargeRecentAndWithoutRepeats() async throws {
        let counts = await SongVault.shared.counts()
        print("LUNO_CHECK catalogue \(counts.songs) songs, playable \(counts.playable), russian \(counts.russian), english \(counts.english), newest \(counts.newest)")
        let entries = await SongVault.shared.entries()
        XCTAssertGreaterThan(counts.playable,5000)
        XCTAssertGreaterThan(counts.russian,500)
        XCTAssertGreaterThan(counts.songs - counts.playable,6000,"Known songs without a source stay in the catalogue")
        XCTAssertTrue(entries.allSatisfy { $0.date >= "2000" && $0.seconds > 30 })
        XCTAssertEqual(Set(entries.map(\.id)).count,entries.count)
        XCTAssertTrue(entries.filter(\.ready).allSatisfy { SongSource($0.open)?.track(for:$0.reference).isPublicStream == true && $0.reference.unavailable == nil })
        XCTAssertTrue(entries.filter(\.ready).allSatisfy { $0.reference.artwork(large:true) != nil })
        XCTAssertTrue(entries.filter { !$0.ready }.allSatisfy { $0.reference.unavailable == true })
        XCTAssertNotNil(entries.first { !$0.cover.isEmpty }?.reference.artwork(large:true))
    }

    func testSearchForgivesAlphabetMistakesAndKnowsGenreAndYear() async throws {
        let text = [row(1,"Стилево","Макс Корж",rank:500),row(2,"Малый повзрослел","Макс Корж",album:"Психи попадают в топ",date:"2021-12-24",rank:300),
                    row(3,"Blinding Lights","The Weeknd",album:"After Hours",date:"2020-03-20",genre:"rnb",language:"en",rank:999),
                    row(4,"Скриптонит","Скриптонит",rank:50),row(5,"Rock Song","Some Band",date:"2023-02-01",genre:"rock",language:"en",rank:10),
                    row(6,"No Recording","Some Band",date:"2023-03-01",genre:"rock",language:"en",rank:20,open:"")].joined(separator:"\n")
        let file = try folder().appendingPathComponent("extra.tsv")
        let vault = SongVault(file:file) { text }
        func first(_ query: String) async -> Int? { await vault.search(query).first?.deezer }
        for (query,id) in [("стилево",1),("max korzh stilevo",1),("макс корж",1),("blindin lights",3),("блайндинг лайтс",3),("weeknd",3),("психи попадают",2),
                           ("after hours",3),("skryptonite",4),("rock 2023",6),("рок",6),("2021",1),("корж малий",2)] {
            let found = await first(query)
            XCTAssertEqual(found,id,query)
        }
        for (query,artist,same) in [("skryptonite","Скриптонит",true),("weeknd","The Weeknd",true),("miyagi","Miyagi & Andy Panda",true),("макс корж","Max Korzh",true),
                                    ("корж","Макс Корж",false),("drake","Nick Drake",false),("skryptonite","Casey Beats",false),("!","Баста",false)] {
            XCTAssertEqual(SongFinder.names(query,artist),same,query + " / " + artist)
        }
        let nothing = await vault.search("zzzzqqq")
        XCTAssertTrue(nothing.isEmpty)
        let open = await vault.list(genre:.rock)
        XCTAssertEqual(open.map(\.deezer),[5],"Songs without a recording are not offered as playable")
        let counts = await vault.counts()
        XCTAssertEqual(counts,SongVault.Counts(songs:6,playable:5,russian:3,english:2,newest:"2023-03-01"))

        // An addition from the network replaces the old line and joins the list without a new version.
        try [row(1,"Стилево","Макс Корж",rank:9000),row(7,"Новинка","Баста",date:"2026-12-01",rank:1)].joined(separator:"\n").write(to:file,atomically:true,encoding:.utf8)
        let newer = SongVault(file:file) { text }
        let fresh = await newer.list(order:.fresh,limit:1), popular = await newer.list(limit:1), all = await newer.counts()
        XCTAssertEqual(fresh.first?.deezer,7)
        XCTAssertEqual(popular.first?.deezer,1)
        XCTAssertEqual(all.songs,7)
    }

    func testDistanceAndSpelling() {
        func distance(_ a: String,_ b: String) -> Int { Latin.distance(Array(a.utf8),Array(b.utf8),limit:2) }
        XCTAssertEqual(distance("weeknd","weekend"),1)
        XCTAssertEqual(distance("drkae","drake"),1)
        XCTAssertGreaterThan(distance("eminem","drake"),2)
        XCTAssertEqual(Latin.fold("Джони"),Latin.fold("JONY"))
        XCTAssertEqual(Latin.fold("Мияги"),Latin.fold("Miyagi"))
        XCTAssertEqual(Latin.fold("Макс"),Latin.fold("Max"))
    }

    @MainActor func testDiaryTasteAndMixes() throws {
        let file = try folder().appendingPathComponent("diary.json")
        let diary = ListeningDiary(file:file)
        let song = SongReference(title:"Стилево",artist:"Макс Корж",link:"https://example.invalid/1",suffix:-1)
        let other = SongReference(title:"Lean",artist:"Guest",link:"https://example.invalid/2",suffix:-1)
        diary.add(other)
        diary.add(song)
        diary.add(song)
        let again = ListeningDiary(file:file)
        XCTAssertEqual(again.plays,3)
        XCTAssertEqual(again.top.first?.song.title,"Стилево")
        XCTAssertEqual(again.recent.first?.title,"Стилево")
        XCTAssertEqual(again.weeks.first?.songs.first?.count,2)
        let taste = Taste.read(diary:Array(again.entries.values),liked:[],followed:[],plays:[],lists:[])
        XCTAssertEqual(taste.artists.first,"макс корж")
        let entries = SongVault.parse((1...80).map { row($0,"Song \($0)",$0 < 10 ? "Макс Корж" : "Artist \($0)",rank:$0) }.joined(separator:"\n"))
        let mixes = taste.mixes(entries,day:5)
        XCTAssertEqual(mixes.count,1)
        XCTAssertEqual(mixes[0].songs.count,40)
        XCTAssertEqual(mixes[0].songs.map(\.link),taste.mixes(entries,day:5)[0].songs.map(\.link))
        XCTAssertNotEqual(mixes[0].songs.map(\.link),taste.mixes(entries,day:6)[0].songs.map(\.link))
        XCTAssertTrue(mixes[0].songs.contains { $0.artist == "Макс Корж" })
    }

    // MARK: Sources

    func testJamendoAndRadioAnswers() throws {
        let json = #"{"results":[{"title":"Lights","creator":"Band","foreign_landing_url":"https://www.jamendo.com/track/1609115","license":"by-sa","duration":201000,"audio_set":{"title":"Album","foreign_landing_url":"https://www.jamendo.com/album/181862/x"}},{"title":"Other","creator":"Band","foreign_landing_url":"https://evil.example/track/1"},{"title":"Adult","creator":"Band","foreign_landing_url":"https://www.jamendo.com/track/5","mature":true}]}"#
        let songs = try OpenJamendo.tracks(Data(json.utf8))
        XCTAssertEqual(songs.map(\.id),["jamendo-1609115"])
        XCTAssertEqual(songs[0].duration,201)
        XCTAssertEqual(songs[0].audio.description,"Якість невідома")
        XCTAssertEqual(try OpenJamendo.stream(songs[0]).absoluteString,"https://prod-1.storage.jamendo.com/?trackid=1609115&format=mp32")
        XCTAssertEqual(MusicProviders.owner(songs[0])?.name,"Jamendo")
        XCTAssertFalse(songs[0].canDownload)
        let air = #"[{"stationuuid":"960a5d9c-0601-11e8-ae97-52543be04c81","name":" - Test FM - ","url_resolved":"https://radio.example/stream","codec":"AAC+","bitrate":96,"lastcheckok":1},{"stationuuid":"960a5d9c-0601-11e8-ae97-52543be04c82","name":"Plain","url_resolved":"http://radio.example/stream","codec":"MP3","bitrate":128},{"stationuuid":"960a5d9c-0601-11e8-ae97-52543be04c83","name":"Ogg","url_resolved":"https://radio.example/ogg","codec":"OGG","bitrate":128},{"stationuuid":"960a5d9c-0601-11e8-ae97-52543be04c84","name":"Info","url_resolved":"https://radio.example/info","codec":"MP3","bitrate":128,"tags":"news,talk"}]"#
        let stations = try RadioBrowser.tracks(Data(air.utf8))
        XCTAssertEqual(stations.map(\.title),["Test FM"])
        XCTAssertEqual(stations[0].live,true)
        XCTAssertEqual(stations[0].audio.bitrate,96_000)
    }

    func testTheBestConfirmedCopyWins() throws {
        let song = SongReference(title:"Night",artist:"Band",link:"https://example.invalid",suffix:-1,durationMS:200_000)
        func copy(_ id: String,_ audio: AudioInfo,_ artist: String = "Band",_ seconds: Double = 200) -> Track {
            var item = Track(id:id,title:"Night",artist:artist)
            item.audio = audio
            item.duration = seconds
            return item
        }
        let mp3 = copy("mp3",AudioInfo(codec:"MP3",bitrate:320_000,verified:true)), low = copy("low",AudioInfo(codec:"MP3",bitrate:128_000,verified:true))
        let cd = copy("cd",AudioInfo(codec:"FLAC",rate:44_100,depth:16,verified:true)), studio = copy("studio",AudioInfo(codec:"FLAC",rate:96_000,depth:24,verified:true))
        let claim = copy("claim",AudioInfo(codec:"FLAC",rate:96_000,depth:24)), wrong = copy("wrong",AudioInfo(codec:"FLAC",rate:96_000,depth:24,verified:true),"Other Band")
        let longer = copy("longer",AudioInfo(codec:"FLAC",rate:96_000,depth:24,verified:true),"Band",230)
        XCTAssertEqual(Recording.candidates([low,mp3,cd,claim,studio,wrong,longer],for:song).map(\.id),["studio","cd","claim","mp3","low"])
        XCTAssertEqual(MusicProviders.best([studio,cd],for:song,excluding:["studio"])?.id,"cd")
        XCTAssertEqual(studio.audio.short,"Hi-Res Lossless")
        XCTAssertFalse(claim.audio.hires)
    }

    // MARK: Cache

    func testTheCacheKeepsItsLimitAndDropsTheOldestFirst() throws {
        let root = try folder()
        let cache = AudioCache(folder:root.appendingPathComponent("Cache"))
        func add(_ id: String,_ age: Double) throws -> Track {
            let file = root.appendingPathComponent(id)
            try Data(count:1000).write(to:file)
            let track = Track(id:id,title:id,artist:"A")
            try cache.keep(file,for:track,ext:"mp3",now:Date(timeIntervalSinceNow:-age))
            return track
        }
        let old = try add("old",300), middle = try add("middle",200), new = try add("new",100)
        XCTAssertEqual(cache.size,3000)
        XCTAssertNotNil(cache.file(old,ext:"mp3"),"Playing it makes it the newest")
        cache.trim(to:2000)
        XCTAssertNil(cache.file(middle,ext:"mp3"))
        XCTAssertNotNil(cache.file(old,ext:"mp3"))
        XCTAssertNotNil(cache.file(new,ext:"mp3"))
        XCTAssertNil(cache.file(new,ext:"flac"),"Another quality is another file")
        cache.trim(to:0)
        XCTAssertEqual(cache.size,0)
    }

    func testStorageBudgetIncludesSavedMusic() {
        XCTAssertEqual(CacheLimit.normal.allowed(app:20_000_000,data:30_000_000),100_000_000)
        XCTAssertEqual(CacheLimit.large.allowed(app:200_000_000,data:200_000_000),70_000_000)
        XCTAssertEqual(CacheLimit.large.allowed(app:200_000_000,data:700_000_000),0)
        XCTAssertEqual(CacheLimit.large.allowed(app:200_000_000,data:900_000_000),0)
        XCTAssertEqual(CacheLimit.none.allowed(app:0,data:0),0)
        XCTAssertEqual(CacheLimit.allCases.map(\.rawValue),[0,100,250,500])
        var example = StorageReport()
        example.app = 110_000_000
        example.music = 300_000_000
        example.data = 20_000_000
        example.sound = 10_000_000
        XCTAssertEqual(example.counted,440_000_000)
        XCTAssertEqual(example.spaceForFiles,30_000_000)
        example.music += 60_000_000
        XCTAssertEqual(example.spaceForFiles,0)
        let report = StorageReport.measure(MediaStore(root:URL.temporaryDirectory.appendingPathComponent("none")))
        XCTAssertGreaterThan(report.app,1_000_000)
        print("LUNO_CHECK storage app \(report.app) data \(report.data) cache \(report.cache)")
    }

    // MARK: Catalogue songs in the own engine

    @MainActor private func wait(_ what: String,_ seconds: Double = 12,_ done: () -> Bool) async throws {
        let limit = ContinuousClock.now.advanced(by:.seconds(seconds))
        while !done() && ContinuousClock.now < limit { try await Task.sleep(for:.milliseconds(25)) }
        XCTAssertTrue(done(),what)
    }

    @MainActor func testOwnFilesPlayInsideACatalogueListAndKeepTheLibraryPlace() async throws {
        let store = MediaStore(root:try folder())
        try store.prepare()
        let app = AppModel(store:store,monitorNetwork:false,systemControls:false)
        defer { app.catalog.close(); app.engine.reset() }
        var first = try await store.importFile(fixture("Pulse","flac")), second = try await store.importFile(fixture("Coast","m4a"))
        first.title = "One"; first.artist = "Band"; second.title = "Two"; second.artist = "Band"
        app.library.add(first)
        app.library.add(second)
        app.library.queue.replace([second.id],start:0)
        app.library.queue.seconds = 1.5
        let songs = ["One","Two"].map { SongReference(title:$0,artist:"Band",link:"https://example.invalid/" + $0,suffix:-1,durationMS:2000) }
        app.engine.reset(position:1.5,length:2)
        app.listen(SongSession(songs:songs,name:"List"))
        try await wait("The own FLAC plays") { app.catalog.track?.id == first.id && app.catalog.clock.seconds > 0.2 && app.catalog.clock.playing }

        XCTAssertEqual(app.engine.quality(for:first).lossless,true)
        app.command(.pause)
        XCTAssertFalse(app.engine.playing)
        try await wait("The page shows the pause") { !app.catalog.wanted }
        app.command(.play)
        try await wait("The next file follows by itself") { app.catalog.track?.id == second.id && app.catalog.clock.seconds > 0.2 }
        XCTAssertEqual(app.catalog.song?.title,"Two")
        app.save()
        XCTAssertEqual(app.library.queue.seconds,1.5,accuracy:0.01,"The library keeps its own place")
        try await wait("The list ends") { !app.engine.playing && app.catalog.track == nil }
        app.catalog.close()
        XCTAssertEqual(app.engine.time,1.5,accuracy:0.01)
    }

    @MainActor func testAnotherSourceTakesOver() async throws {
        let engine = PlaybackEngine(systemControls:false)
        let player = SongPlayback()
        var asked = [Set<String>](), started = [(String,Double)]()
        player.engine = engine
        player.spare = { _,used in
            await MainActor.run { asked.append(used) }
            if used.contains("a") && used.contains("b") { return nil }
            return Track(id:used.contains("a") ? "b" : "a",title:"Song",artist:"Band")
        }
        player.sound = { track,place in started.append((track.id,place)) }
        player.listen(SongSession(songs:[SongReference(title:"Song",artist:"Band",link:"https://example.invalid",suffix:-1,durationMS:100_000)]))
        try await wait("first source") { started.map(\.0) == ["a"] }
        player.clock.seconds = 42
        player.fileFailed("Немає відповіді")
        try await wait("second source") { started.map(\.0) == ["a","b"] }
        XCTAssertEqual(started.last?.1,42,"The song goes on from the same second")
        player.fileFailed("Немає відповіді")
        try await wait("nothing is left") { player.missing }
        XCTAssertEqual(asked.last,["a","b"])
        player.close()
    }

    @MainActor func testSongsFollowWithoutAPauseAndFade() async throws {
        let store = MediaStore(root:try folder())
        try store.prepare()
        let first = try await store.importFile(fixture("Pulse","flac")), second = try await store.importFile(fixture("Coast","m4a"))
        for fade in [0.0,0.5] {
            let engine = PlaybackEngine(systemControls:false)
            engine.fade = fade
            var ended: ContinuousClock.Instant?, before = 0.0
            engine.onApproach = { engine.prepare(second,store:store,network:false) }
            engine.onEnd = {
                guard engine.selected == first.id else { return }
                before = engine.time
                ended = .now
                engine.start(second,store:store,position:0,network:false)
            }
            engine.start(first,store:store,position:0,network:false)
            try await wait("second song") { engine.selected == second.id && engine.time > 0 && !engine.loading }
            let gap = try XCTUnwrap(ended).duration(to:.now)
            print("LUNO_CHECK next song after \(gap), fade \(fade), first left at \(before)")
            XCTAssertLessThan(gap,.seconds(1.5))
            if fade > 0 { XCTAssertLessThan(before,1.95) }
            try await wait("second song ends") { !engine.playing }
            engine.reset()
        }
    }

    @MainActor func testALostConnectionWaitsAndContinues() async throws {
        let store = MediaStore(root:try folder())
        try store.prepare()
        let engine = PlaybackEngine(systemControls:false)
        defer { engine.reset() }
        var online = false, failed = false
        let copy = try fixture("Coast","m4a")
        engine.online = { online }
        engine.onError = { _ in failed = true }
        var remote = Track(title:"Remote",artist:"Test")
        remote.directURL = URL(string:"https://luno.invalid/song.mp3")
        engine.start(remote,store:store,position:0.5,network:true)
        try await wait("waits for the network",30) { engine.waiting }
        XCTAssertTrue(engine.playing)
        XCTAssertFalse(failed)
        XCTAssertEqual(engine.time,0.5,accuracy:0.01)
        online = true
        engine.cached = { _ in copy }
        engine.networkReturned()
        try await wait("goes on") { engine.time > 0.8 && !engine.waiting }
        XCTAssertFalse(failed)
    }

    #if LUNO_ONLINE_CHECKS
    @MainActor func testRealStreamsOfTheNewSources() async throws {
        let store = MediaStore(root:try folder())
        try store.prepare()
        let app = AppModel(store:store,monitorNetwork:false,systemControls:false)
        defer { app.engine.reset() }
        let songs = try await OpenJamendo.search("summer rock")
        XCTAssertFalse(songs.isEmpty)
        let song = try XCTUnwrap(songs.first { $0.duration > 60 })
        app.play(song,among:[song])
        try await wait("Jamendo plays",30) { app.engine.time > 1.5 && app.engine.liveInfo != nil }
        print("LUNO_CHECK Jamendo \(song.title) \(app.engine.liveInfo?.description ?? app.notice ?? "none")")
        app.command(.seek(40))
        try await wait("Jamendo seeks",20) { app.engine.time > 41 }
        let data = try await MusicProviders.artwork(song)
        XCTAssertGreaterThan(data.count,1000)
        var playing = 0
        for group in [RadioGroup.russian,.world] {
            let stations = try await RadioBrowser.shared.stations(group)
            print("LUNO_CHECK radio \(group.rawValue) \(stations.count): \(stations.prefix(8).map(\.title).joined(separator:", "))")
            XCTAssertGreaterThan(stations.count,5)
            for station in stations.prefix(3) {
                app.notice = nil
                app.play(station,among:[station])
                let limit = ContinuousClock.now.advanced(by:.seconds(12))
                while app.engine.time < 1 && app.notice == nil && ContinuousClock.now < limit { try await Task.sleep(for:.milliseconds(100)) }
                print("LUNO_CHECK radio \(station.title) \(app.engine.time)s \(app.engine.liveInfo?.description ?? app.notice ?? "none") \(app.engine.heard)")
                if app.engine.time >= 1 { playing += 1; break }
            }
        }
        XCTAssertGreaterThan(playing,0)
        XCTAssertFalse(app.all.contains { $0.live == true },"A station joins the library only if the listener saves it")
    }

    func testDailyAdditionsFromTheNetwork() async throws {
        let file = try folder().appendingPathComponent("extra.tsv")
        let vault = SongVault(file:file) { "" }
        let added = await vault.refresh(groups:0)
        let counts = await vault.counts()
        print("LUNO_CHECK additions \(added), songs \(counts.songs), playable \(counts.playable)")
        try XCTSkipIf(added == 0,"The chart did not answer this build machine.")
        XCTAssertEqual(counts.songs,added)
        XCTAssertEqual(counts.playable,0,"A name from a chart is not a playable song")
        let again = await vault.refresh(groups:0)
        XCTAssertLessThan(again,added + 1)
    }
    #endif
}
