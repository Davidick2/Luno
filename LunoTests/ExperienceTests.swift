import XCTest
import SwiftUI
import UIKit
@testable import Luno

final class ExperienceTests: XCTestCase {
    @MainActor private func model() throws -> AppModel {
        let root = URL.temporaryDirectory.appendingPathComponent("LunoQA-\(UUID().uuidString)",isDirectory:true)
        let store = MediaStore(root:root)
        try store.prepare()
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return AppModel(store:store,monitorNetwork:false,systemControls:false)
    }

    @MainActor func testBatchSkipsDuplicatesLocalAndUnauthorizedTracks() throws {
        let app = try model()
        var audio = Track(id:"a",title:"A",artist:"Luno")
        audio.streamID = "abc"
        audio.canDownload = true
        var denied = Track(id:"b",title:"B",artist:"Luno")
        denied.streamID = "def"
        denied.canDownload = false
        var local = Track(id:"c",title:"C",artist:"Luno")
        local.streamID = "ghi"
        local.canDownload = true
        local.fileName = "copy.flac"
        var remote = Track(id:"d",title:"D",artist:"Luno")
        remote.remoteID = "disconnected:1234"
        remote.canDownload = true
        var own = Track(id:"e",title:"E",artist:"Luno")
        own.directURL = URL(string:"https://example.org/song.aac")
        own.canDownload = true
        let group = [audio,denied,local,audio,remote,own]
        XCTAssertEqual(app.downloadCandidates(group).map(\.id),["a","e"])
        app.setOffline(true)
        XCTAssertTrue(app.downloadCandidates(group).isEmpty)
        app.startBatch(group)
        XCTAssertNil(app.batch)
    }

    @MainActor func testSavedStreamSurvivesRestartAndOfflineToggle() throws {
        let player = try model()
        var track = Track(id:"audius-test",title:"Night",artist:"Luno")
        track.streamID = "test"
        track.streamSource = "Audius"
        track.duration = 141
        track.webURL = URL(string:"https://audius.co/example/night")
        player.like(track)
        player.addPlaylist("Night drive",with:track)
        let id = try XCTUnwrap(player.library.playlists.first?.id)
        player.add(track,to:id)
        player.enqueue(track,next:false)
        let restored = AppModel(store:player.store,monitorNetwork:false,systemControls:false)
        XCTAssertEqual(restored.current,track)
        XCTAssertTrue(restored.playable(track))
        XCTAssertEqual(restored.favorites,[track])
        XCTAssertEqual(restored.library.playlists.first?.tracks,[track.id])
        restored.setOffline(true)
        XCTAssertFalse(restored.playable(track))
        XCTAssertTrue(restored.visible.isEmpty)
        XCTAssertEqual(restored.favorites,[track])
        restored.setOffline(false)
        XCTAssertTrue(restored.playable(track))
        restored.remove(track,onlyCopy:false)
        XCTAssertTrue(restored.favorites.isEmpty)
        XCTAssertTrue(restored.library.queue.entries.isEmpty)
        XCTAssertEqual(restored.library.playlists.first?.tracks,[])
    }

    func testLibrarySeparatesAlbumsAndMatchesAcrossFields() {
        var one = Track(title:"Тихе місто",artist:"Luno")
        one.album = "Сни"
        one.trackNumber = 1
        var two = Track(title:"Північ",artist:"Гість")
        two.album = "Сни"
        two.albumArtist = "Luno"
        two.trackNumber = 2
        var another = Track(title:"Місто",artist:"Nora")
        another.album = "Сни"
        let list = [two,another,one]
        let groups = LibraryGroup.sections(list,albums:true)
        XCTAssertEqual(groups.count,2)
        XCTAssertEqual(groups.first(where: { $0.owner == "Luno" })?.songs.map(\.title),["Тихе місто","Північ"])
        XCTAssertEqual(LibraryGroup.sections(list,albums:false).count,3)
        XCTAssertEqual(LibraryGroup.matching(list,query:"сни  місто LUNO"),[one])
        XCTAssertEqual(LibraryGroup.matching(list,query:"гість luno"),[two])
    }

    @MainActor func testUpgradeExistingLibrary() throws {
        let app = try model()
        var song = Track(id:"old", title:"Old track",artist:"Local")
        song.fileName = "example.flac"
        app.like(song)
        app.addPlaylist("Before",with:song)
        app.setOffline(true)
        var dict = try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(app.library)) as? [String:Any])
        var tracks = try XCTUnwrap(dict["tracks"] as? [String:[String:Any]])
        for key in ["streamID","streamSource","webURL","artworkURL"] { tracks["old"]?[key] = nil }
        dict["tracks"] = tracks
        let oldData = try JSONSerialization.data(withJSONObject:dict)
        try oldData.write(to:app.store.root.appendingPathComponent("library-v1.json"))
        let restored = AppModel(store:app.store,monitorNetwork:false,systemControls:false)
        XCTAssertFalse(restored.locked)
        XCTAssertFalse(restored.online)
        XCTAssertEqual(restored.library.playlists.first?.name,"Before")
        XCTAssertEqual(restored.favorites.first?.source,"Файли")
        restored.setOffline(false)
        XCTAssertTrue(restored.online)
    }

    @MainActor func testLyricTapStartsAndResumesAtLine() async throws {
        let app = try model()
        let url = try XCTUnwrap(Bundle(for:ExperienceTests.self).url(forResource:"Pulse",withExtension:"flac"))
        let track = try await app.store.importFile(url)
        app.setOffline(true)
        app.enqueue(track,next:false)
        defer { app.engine.reset() }
        app.playLyricLine(at:Double.nan)
        app.playLyricLine(at:3.0)
        XCTAssertNil(app.engine.selected)
        for position in [0.62,0.22] {
            app.playLyricLine(at:position)
            for _ in 0..<90 {
                try await Task.sleep(for:.milliseconds(25))
                #if DEBUG
                if app.engine.playing,app.engine.decodedPosition >= position,app.engine.decodedPosition < position + 0.6 { break }
                #endif
            }
            XCTAssertEqual(app.engine.selected,track.id)
            XCTAssertTrue(app.engine.playing)
            #if DEBUG
            XCTAssertEqual(app.engine.decodedPosition,position,accuracy:0.6)
            #endif
            app.command(.pause)
        }
    }

    #if LUNO_ONLINE_CHECKS
    @MainActor func testFiftyQueriesInSearchField() async throws {
        let app = try model()
        app.setOffline(true)
        app.selectedTab = 2
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let key = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene:scene)
        defer { window.isHidden = true; window.rootViewController = nil; key?.makeKeyAndVisible() }
        let root = NavigationStack { SearchView() }.environmentObject(app).environmentObject(app.engine).environmentObject(app.catalog)
        window.rootViewController = UIHostingController(rootView:root)
        window.makeKeyAndVisible()
        try await Task.sleep(for:.milliseconds(350))
        func field(_ view:UIView) -> UITextField? {
            if let input = view as? UITextField { return input }
            for child in view.subviews { if let found = field(child) { return found } }
            return nil
        }
        let songs = try XCTUnwrap(SpotifyShelf.index.lists.first).tracks.prefix(50)
        let input = try XCTUnwrap(field(window))
        _ = input.becomeFirstResponder()
        var hits = 0
        for song in songs {
            input.text = song.title
            input.sendActions(for:.editingChanged)
            try await Task.sleep(for:.milliseconds(90))
            XCTAssertEqual(app.searchQuery,song.title)
            let first = SpotifyShelf.matches(app.searchQuery).first
            XCTAssertEqual(first?.spotifyCode,song.spotifyCode,song.title)
            if first?.spotifyCode == song.spotifyCode { hits += 1 }
        }
        _ = input.resignFirstResponder()
        print("LUNO_CHECK SwiftUI SearchView entered \(songs.count) titles, first exact Spotify ID \(hits), local index only")
        XCTAssertEqual(hits,50)
    }

    func testLiveMellyLyricsWithinBudget() async throws {
        let song = try XCTUnwrap(SpotifyShelf.targets("Murder On My Mind").first)
        let start = ContinuousClock.now
        let result = try await LyricsRace.lookup(song.lyricItem)
        let elapsed = start.duration(to:.now)
        print("LUNO_CHECK YNW Melly lyrics \(result.source.rawValue) + \(result.corroboratedBy?.rawValue ?? "single") timed \(result.timed) \(elapsed)")
        XCTAssertLessThan(elapsed,.seconds(5))
        XCTAssertFalse(result.lines.isEmpty)
    }

    @MainActor func testAllowedDownloadThenRestartOffline() async throws {
        let app = try model()
        let tracks = try await StreamCatalog.search("free download")
        let choices = tracks.filter { $0.canDownload && $0.duration > 15 && $0.duration < 360 }
        XCTAssertFalse(choices.isEmpty)
        for item in choices.prefix(3) {
            app.notice = nil
            app.startBatch([item,item])
            XCTAssertEqual(app.batch?.total,1)
            let deadline = ContinuousClock.now.advanced(by:.seconds(24))
            while app.batch != nil && ContinuousClock.now < deadline {
                try await Task.sleep(for:.milliseconds(100))
            }
            if app.batch != nil {
                app.cancelBatch()
                let grace = ContinuousClock.now.advanced(by:.seconds(3))
                while app.batch != nil && ContinuousClock.now < grace {
                    try await Task.sleep(for:.milliseconds(50))
                }
            }
            XCTAssertNil(app.batch)
            guard let copy = app.library.tracks[item.id], copy.local else {
                print("LUNO_CHECK download retry \(app.notice ?? "timeout")")
                continue
            }
            XCTAssertTrue(copy.audio.verified)
            app.setOffline(true)
            let restored = AppModel(store:app.store,monitorNetwork:false,systemControls:false)
            defer { restored.engine.reset() }
            XCTAssertFalse(restored.online)
            let song = try XCTUnwrap(restored.visible.first { $0.id == item.id })
            XCTAssertNotNil(restored.store.file(for:song))
            restored.play(song,among:[song])
            let limit = ContinuousClock.now.advanced(by:.seconds(10))
            while restored.engine.time < 0.6 && ContinuousClock.now < limit && restored.notice == nil {
                try await Task.sleep(for:.milliseconds(100))
            }
            XCTAssertTrue(restored.engine.playing)
            XCTAssertGreaterThanOrEqual(restored.engine.time,0.6)
            print("LUNO_CHECK authorized download, offline restart, playback \(restored.engine.time)s \(song.audio.codec)")
            return
        }
        XCTFail("No authorized original saved")
    }

    @MainActor func testAudiusLivePlayback() async throws {
        let app = try model()
        defer { app.engine.reset() }
        let matches = try await StreamCatalog.search("lofi")
        XCTAssertFalse(matches.isEmpty)
        let hits = try await StreamCatalog.trending(genre:"Electronic")
        XCTAssertFalse(hits.isEmpty)
        print("LUNO_CHECK search \(matches.count) trending \(hits.count)")
        let choices = (Array(matches.prefix(2)) + Array(hits.prefix(1))).filter { $0.duration > 15 }
        for item in choices {
            app.notice = nil
            app.play(item,among:[item])
            let limit = ContinuousClock.now.advanced(by:.seconds(32))
            while ContinuousClock.now < limit && app.notice == nil && (app.engine.time < 1.2 || app.engine.liveInfo == nil) {
                try await Task.sleep(for:.milliseconds(100))
            }
            if app.engine.time >= 1.2 && app.engine.playing && !app.engine.loading {
                print("LUNO_CHECK AVPlayer \(app.engine.time) seconds, \(app.engine.liveInfo?.codec ?? "unknown"), artwork \(app.current?.hasArt == true)")
                XCTAssertFalse(app.engine.liveInfo?.lossless == true)
                app.command(.seek(3))
                app.command(.seek(9))
                let seekDeadline = ContinuousClock.now.advanced(by:.seconds(10))
                while app.engine.time < 9.35 && ContinuousClock.now < seekDeadline {
                    try await Task.sleep(for:.milliseconds(100))
                }
                XCTAssertGreaterThan(app.engine.time,9.3)
                #if DEBUG
                XCTAssertGreaterThan(app.engine.decodedPosition,9)
                #endif
                print("LUNO_CHECK network scrub, resumed \(app.engine.time)s")
                app.setOffline(true)
                XCTAssertFalse(app.engine.playing)
                return
            }
            print("LUNO_CHECK retry \(app.notice ?? "timeout")")
        }
        XCTFail("No live Audius stream advanced in AVPlayer")
    }

    @MainActor func testIPhoneScreens() async throws {
        let app = try model()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene:scene)
        window.overrideUserInterfaceStyle = .dark
        let key = scene.windows.first { $0.isKeyWindow }
        defer {
            window.isHidden = true
            window.rootViewController = nil
            key?.makeKeyAndVisible()
            app.engine.reset()
        }
        let host = UIHostingController(rootView:RootView().environmentObject(app).environmentObject(app.engine).environmentObject(app.catalog))
        window.rootViewController = host
        window.makeKeyAndVisible()
        func shot(_ name:String,_ ms:Int) async throws {
            try await Task.sleep(for:.milliseconds(ms))
            window.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 2
            format.preferredRange = .standard
            format.opaque = true
            let image = UIGraphicsImageRenderer(bounds:window.bounds,format:format).image { _ in
                window.drawHierarchy(in:window.bounds,afterScreenUpdates:true)
            }
            let bytes = try XCTUnwrap(image.pngData())
            try bytes.write(to:URL.documentsDirectory.appendingPathComponent("luno-\(name).png"))
            print("LUNO_CHECK rendered \(name) \(bytes.count)")
        }
        try await shot("home",6500)
        app.showDrawer = true
        try await shot("menu",700)
        app.showDrawer = false
        app.selectedTab = 2
        try await shot("discover",5000)
        app.searchQuery = "lofi"
        try await shot("search",3000)
        app.searchQuery = "Розовое вино"
        try await shot("recording",5500)
        app.searchQuery = "skryptonite"
        try await shot("translit",5000)
        app.searchQuery = "Murder on My Mind"
        try await shot("melly",6500)
        func audio(_ name:String,_ ext:String) async throws -> Track {
            let url = try XCTUnwrap(Bundle(for:ExperienceTests.self).url(forResource:name,withExtension:ext))
            return try await app.store.importFile(url)
        }
        var sample = try await audio("Pulse","flac")
        sample.title = "Вечірнє місто"
        let second = try await audio("Coast","m4a")
        let third = try await audio("Lossy","m4a")
        app.addPlaylist("На вечір",with:sample)
        app.enqueue(sample,next:false)
        app.like(sample)
        app.enqueue(second,next:false)
        app.enqueue(third,next:false)
        app.command(.seek(1.25))
        app.selectedTab = 1
        try await shot("library",1800)
        window.overrideUserInterfaceStyle = .light
        try await shot("light",550)
        window.overrideUserInterfaceStyle = .dark
        app.showPlayer = true
        try await shot("player",2500)
        app.showPlayer = false
        try await Task.sleep(for:.milliseconds(550))
        let words = "[00:00.00]Сині вікна, тихий двір\n[00:00.90]<00:00.90>Десь <00:01.10>у місті <00:01.40>грає дощ\n[00:01.50]І в трамваї до зірок\n[00:01.70]Їде музика зі мною\n[00:01.90]Поруч ніч і теплий вітер"
        try Data(words.utf8).write(to:app.store.importedLyricsURL(for:sample.id))
        app.engine.reset(position:1.25,length:sample.duration)
        window.rootViewController = UIHostingController(rootView:LyricsView().environmentObject(app).environmentObject(app.engine).environmentObject(app.catalog))
        try await shot("lyrics",800)
        app.shuffleUpcoming()
        window.rootViewController = UIHostingController(rootView:QueueView().environmentObject(app).environmentObject(app.engine).environmentObject(app.catalog))
        try await shot("queue",650)
        window.rootViewController = UIHostingController(rootView:SettingsView().environmentObject(app).environmentObject(app.engine).environmentObject(app.catalog))
        try await shot("settings",650)
        let list = try XCTUnwrap(SpotifyShelf.index.lists.first)
        let gym = NavigationStack { ReferenceSongs(songs:list.tracks,name:list.name,source:list.url) }
        window.rootViewController = UIHostingController(rootView:gym.environmentObject(app).environmentObject(app.engine).environmentObject(app.catalog))
        try await shot("gym",1500)
        // A song without a source says so, a song of the checked list really plays.
        app.catalog.spare = { song,used in await MusicProviders.look(song,excluding:used) }
        let melly = try XCTUnwrap(SpotifyShelf.requested.first)
        window.rootViewController = UIHostingController(rootView:RootView().environmentObject(app).environmentObject(app.engine).environmentObject(app.catalog))
        app.selectedTab = 2
        try await Task.sleep(for:.milliseconds(1500))
        app.listen(SongSession(songs:[melly] + list.tracks.prefix(6),index:0,name:"Пошук «Murder on My Mind»"))
        XCTAssertEqual(app.absent?.song.key,melly.key)
        XCTAssertFalse(app.catalog.open,"An unavailable song never opens as if it were ready")
        try await shot("song",9000)
        print("LUNO_CHECK commercial song card \(app.absent != nil) searching \(app.absent?.searching ?? false)")
        let ready = await SongVault.shared.list(limit:30)
        app.listen(SongSession(songs:ready,index:0,name:"Можна слухати"))
        for _ in 0..<200 where app.engine.time < 2 || app.engine.liveInfo == nil { try await Task.sleep(for:.milliseconds(100)) }
        try await shot("song-later",1500)
        app.catalog.open = false
        try await shot("tile",700)
        XCTAssertNotNil(app.catalog.track)
        app.play(sample,among:[sample])
        XCTAssertNil(app.catalog.song)
        XCTAssertTrue(app.showPlayer)
        app.showPlayer = false
        let story = ScrollView { VStack(spacing:18) { PlayerStory(song:melly,close:{}) }.padding(20) }.background(Color.black).environment(\.colorScheme,.dark)
        window.rootViewController = UIHostingController(rootView:story.environmentObject(app).environmentObject(app.engine).environmentObject(app.catalog))
        try await shot("story",7000)
        let grid = NavigationStack { ScrollView { LosslessGrid(query:"hip hop").padding(17) } }
        window.rootViewController = UIHostingController(rootView:grid.environmentObject(app).environmentObject(app.engine).environmentObject(app.catalog))
        try await shot("lossless",7000)
        let release = OpenLossless.Release(id:"DWK217",title:"Nightwalker (Vol. 1) (LP)",artist:"Boogie Belgique")
        let album = NavigationStack { ReleaseView(release:release) }
        window.rootViewController = UIHostingController(rootView:album.environmentObject(app).environmentObject(app.engine).environmentObject(app.catalog))
        try await shot("album",6000)
        let sites = ScrollView { SiteList(title:"Стилево",artist:"Max Korzh").padding(20) }.background { MusicBackdrop() }
        window.rootViewController = UIHostingController(rootView:sites.environmentObject(app).environmentObject(app.engine).environmentObject(app.catalog))
        try await shot("sites",900)
        window.rootViewController = UIHostingController(rootView:SiteBrowser(site:.bandcamp,query:"макс корж Стилево").environmentObject(app))
        try await shot("bandcamp",8000)
        func page(_ name: String,_ ms: Int,_ view: some View) async throws {
            window.rootViewController = UIHostingController(rootView:NavigationStack { view }.lunoAccent()
                .environmentObject(app).environmentObject(app.engine).environmentObject(app.catalog))
            try await shot(name,ms)
        }
        try await page("shelves",5000,ScrollView { HomeShelves().padding(17) }.background { MusicBackdrop() })
        try await page("catalog",3500,CatalogBrowser())
        try await page("radio",5000,RadioView())
        try await page("storage",1800,StorageView())
        try await page("playback",900,PlaybackView())
        try await page("import",900,ImportMusicView())
        try await page("free-search",9000,FreePlayer(songs:[melly],start:0))
        let released = VideoIndex.originals.filter { VideoIndex.video($0) != nil }
        try await page("free",9000,FreePlayer(songs:Array(released.prefix(5)),start:0))
        try await page("artist",6000,ArtistView(name:"ODESZA"))
        if let newest = await SongCatalog.latest(of:"ODESZA") { try await page("release",5000,ReleaseSongs(release:newest)) }
        try await page("sources",1500,SourcesView())
        try await page("server",900,ServerLibrary())
        let station = try await RadioBrowser.shared.stations(.russian).first
        if let station {
            window.rootViewController = UIHostingController(rootView:RootView().environmentObject(app).environmentObject(app.engine).environmentObject(app.catalog))
            app.play(station,among:[station])
            try await shot("onair",6000)
        }
    }
    #endif
}
