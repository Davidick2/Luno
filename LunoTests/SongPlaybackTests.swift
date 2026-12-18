import XCTest
@testable import Luno

@MainActor final class SongPlaybackTests: XCTestCase {
    private func song(_ title: String,_ seconds: Double = 200) -> SongReference {
        SongReference(title:title,artist:"Luno Test Artist",link:"https://example.invalid/" + title,suffix:-1,durationMS:Int(seconds * 1000))
    }

    private func store() throws -> (UserDefaults,String) {
        let suite = "luno.tests." + UUID().uuidString
        return (try XCTUnwrap(UserDefaults(suiteName:suite)),suite)
    }

    private func wait(_ what: String,_ done: () -> Bool) async throws {
        for _ in 0..<150 where !done() { try await Task.sleep(for:.milliseconds(20)) }
        XCTAssertTrue(done(),what)
    }

    /// A player whose sources are plain names. The sound is only written down.
    private func player(_ defaults: UserDefaults? = nil,_ sources: [String:[String]]) -> (SongPlayback,() -> [String]) {
        final class Log { var started = [String]() }
        let player = SongPlayback(defaults:defaults), log = Log()
        player.spare = { song,used in
            sources[song.title]?.first { !used.contains($0) }.map { Track(id:$0,title:song.title,artist:song.artist) }
        }
        player.sound = { track,_ in log.started.append(track.id) }
        return (player,{ log.started })
    }

    func testTheListPassesOverSongsWithoutASource() async throws {
        let (player,started) = player(nil,["one":["a"],"four":["d"]])
        player.listen(SongSession(songs:["one","two","three","four"].map { song($0) },name:"List"))
        XCTAssertTrue(player.open)
        try await wait("first song") { started() == ["a"] }
        player.next()
        try await wait("the next song with a source") { started() == ["a","d"] }
        XCTAssertEqual(player.song?.title,"four")
        XCTAssertTrue(player.wanted)

        // A song the listener touches stays on screen, even without a source.
        player.go(1)
        try await wait("no source") { player.missing }
        XCTAssertEqual(player.song?.title,"two")
        XCTAssertFalse(player.wanted)
        XCTAssertEqual(player.songs.count,4,"Nothing leaves the list")
    }

    func testKnownGapsAreNotAskedAgainAndTheNextSongIsReadyEarly() async throws {
        let (player,started) = player(nil,["one":["a"],"last":["z"]])
        var asked = [String]()
        let spare = player.spare
        player.spare = { song,used in await MainActor.run { asked.append(song.title) }; return await spare(song,used) }
        player.state = { $0.title.hasPrefix("gap") ? .missing : .unknown }
        player.listen(SongSession(songs:([ "one"] + (0..<40).map { "gap\($0)" } + ["last"]).map { song($0) }))
        try await wait("next song prepared") { player.following?.id == "z" }
        player.fileEnded()
        XCTAssertEqual(started(),["a","z"],"It starts at once")
        XCTAssertEqual(player.song?.title,"last")
        XCTAssertFalse(asked.contains { $0.hasPrefix("gap") })
    }

    func testABundledSourceNeedsNoSearch() async throws {
        let (player,started) = player(nil,[:])
        var one = song("one")
        one.open = "jamendo:214"
        player.listen(SongSession(songs:[one]))
        try await wait("bundled source") { started() == ["jamendo-214"] }
        XCTAssertEqual(player.track?.source,"Jamendo")
    }

    func testGoingOfflineDropsPreparedStreamAndKeepsLocalOrder() async throws {
        let (player,started) = player(nil,[:])
        var remote = song("online")
        remote.open = "jamendo:214"
        player.copy = { item in
            guard ["first","last"].contains(item.title) else { return nil }
            var file = Track(id:item.title,title:item.title,artist:item.artist)
            file.fileName = item.title + ".flac"
            return file
        }
        player.spare = { _,_ in XCTFail("No network search for a cached list in airplane mode"); return nil }
        player.listen(SongSession(songs:[song("first"),remote,song("gap"),song("last")]))
        try await wait("stream prepared") { player.following?.id == "jamendo-214" }
        player.online = { false }
        player.disconnect()
        try await wait("next local file prepared") { player.following?.id == "last" }
        player.fileEnded()
        XCTAssertEqual(started(),["first","last"])
        XCTAssertEqual(player.songs.count,4)
        player.previous()
        try await wait("backwards over both gaps") { started().last == "first" }
        player.go(1)
        XCTAssertEqual(player.index,1)
        XCTAssertFalse(player.wanted)
        XCTAssertNil(player.track)
        player.spare = { _,_ in nil }
        player.online = { true }
        player.reconnect()
        player.play()
        try await wait("online again") { started().last == "jamendo-214" }
        player.close()
    }

    func testSwitchToSavedCopyAtCurrentSecond() async throws {
        let (player,started) = player(nil,[:])
        var row = song("saved")
        row.open = "audius:GY4Bl"
        player.listen(SongSession(songs:[row]))
        try await wait("stream started") { started() == ["audius-GY4Bl"] }
        player.clock.seconds = 53.75
        player.copy = { item in
            var file = Track(id:"saved",title:item.title,artist:item.artist)
            file.fileName = "saved.m4a"
            return file
        }
        player.online = { false }
        player.disconnect()
        player.dropStream()
        try await wait("local continuation") { started() == ["audius-GY4Bl","saved"] }
        XCTAssertEqual(player.clock.seconds,53.75)
        XCTAssertTrue(player.note.isEmpty)
        player.close()
    }

    func testPauseWhilePendingDoesNotRestartAfterReconnection() {
        let (player,started) = player(nil,["first":["one"]])
        player.listen(SongSession(songs:[song("first")]))
        player.online = { false }
        player.disconnect()
        player.pause()
        player.online = { true }
        player.reconnect()
        XCTAssertFalse(player.wanted)
        XCTAssertTrue(started().isEmpty)
        player.close()
    }

    func testOpenReferenceIsNotAvailableOfflineWithoutAFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let app = AppModel(store:MediaStore(root:root),monitorNetwork:false,systemControls:false)
        var row = song("remote")
        row.open = "jamendo:214"
        XCTAssertEqual(app.sourceState(of:row),.ready)
        app.connected = false
        XCTAssertEqual(app.sourceState(of:row),.missing)
        app.connected = true
        XCTAssertEqual(app.sourceState(of:row),.ready)
        app.setOffline(true)
        XCTAssertEqual(app.sourceState(of:row),.missing)
    }

    func testTheSongSurvivesARestartAndALostConnection() async throws {
        let (defaults,suite) = try store()
        defer { defaults.removePersistentDomain(forName:suite) }
        var all = [String:[String]]()
        for number in 0..<300 { all["s\(number)"] = ["id\(number)"] }
        let (player,_) = player(defaults,all)
        player.listen(SongSession(songs:(0..<300).map { song("s\($0)") },index:250,name:"Long"))
        try await wait("song") { player.track != nil }
        player.clock.seconds = 73
        player.leave()
        XCTAssertTrue(player.wanted,"Music goes on when the app is left")
        XCTAssertNotNil(player.track)

        let restored = SongPlayback(defaults:defaults)
        XCTAssertEqual(restored.song?.title,"s250")
        XCTAssertEqual(restored.name,"Long")
        XCTAssertEqual(restored.clock.seconds,73)
        XCTAssertFalse(restored.open)
        XCTAssertFalse(restored.wanted,"Nothing may start by itself after a launch")
        XCTAssertLessThanOrEqual(restored.songs.count,200)

        player.open = false
        player.returned()
        XCTAssertTrue(player.open,"Music that sounds opens its page")
        player.clock.seconds = 81
        player.disconnect()
        XCTAssertNotNil(player.track,"The engine plays on from its buffer")
        player.dropStream()
        XCTAssertNil(player.track)
        XCTAssertEqual(player.clock.seconds,81)
        player.play()
        try await wait("continues") { player.track != nil }
        XCTAssertEqual(player.resume,81)
        player.close()
        XCTAssertNil(player.song)
        XCTAssertNil(defaults.data(forKey:SongPlayback.storeKey))
    }

    func testOnlyOneSongIsShownAndCommandsReachIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let app = AppModel(store:MediaStore(root:root),monitorNetwork:false,systemControls:false)
        app.listen(SongSession(songs:[song("a"),song("b")]))
        XCTAssertEqual(app.catalog.song?.title,"a")
        app.command(.next)
        XCTAssertEqual(app.catalog.song?.title,"b")
        app.command(.previous)
        XCTAssertEqual(app.catalog.song?.title,"a")
        app.command(.pause)
        XCTAssertFalse(app.catalog.wanted)
        app.catalog.close()
        XCTAssertFalse(app.catalog.open)
    }

    func testFollowedArtists() throws {
        let (defaults,suite) = try store()
        defer { defaults.removePersistentDomain(forName:suite) }
        let followed = FollowedArtists(defaults:defaults)
        followed.toggle("YNW Melly")
        XCTAssertTrue(followed.contains("ynw melly"))
        XCTAssertEqual(FollowedArtists(defaults:defaults).names,["YNW Melly"])
        followed.toggle("YNW MELLY")
        XCTAssertTrue(followed.names.isEmpty)
    }

    #if LUNO_ONLINE_CHECKS
    func testArtistStory() async throws {
        let found = await ArtistNotes.shared.find("Макс Корж")
        let note = try XCTUnwrap(found)
        XCTAssertFalse(note.top.isEmpty)
        let (text,page) = await ArtistNotes.shared.story(note)
        print("LUNO_CHECK artist \(note.name) fans \(note.fans ?? 0) songs \(note.top.count) text \(text?.prefix(70) ?? "none") \(page?.host ?? "")")
        XCTAssertNotNil(text)
    }
    #endif
}
