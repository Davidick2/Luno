import XCTest
@testable import Luno

final class OpenLosslessTests: XCTestCase {
    private let release = OpenLossless.Release(id:"DWK217",title:"Nightwalker",artist:"Boogie Belgique")

    func testSearchKeepsCuratedOpenCollectionsAndEscapesText() throws {
        let url = try XCTUnwrap(OpenLossless.address("AC/DC \") OR collection:(x"))
        let query = try XCTUnwrap(URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first { $0.name == "q" }?.value)
        XCTAssertTrue(query.contains("collection:(netlabels OR etree)"))
        XCTAssertTrue(query.contains("-collection:stream_only"))
        XCTAssertTrue(query.contains("title:\"collection\""))
        XCTAssertFalse(query.contains("collection:(x"))
        let json = #"{"response":{"docs":[{"identifier":"bare","title":"Bare","collection":["etree"],"format":["Flac","PNG"]},{"identifier":"DWK217","title":"Boogie Belgique - Nightwalker","creator":"Boogie Belgique","collection":["netlabels"],"format":["Flac","JPEG"]},{"identifier":"../x","title":"Bad"},{"identifier":"jj2008","title":["Live at Bonnaroo"],"creator":["Jack Johnson","Guest"],"collection":["etree"]}]}}"#
        let found = try OpenLossless.releases(Data(json.utf8))
        XCTAssertEqual(found.map(\.title),["Nightwalker","Bare","Live at Bonnaroo"])
        XCTAssertEqual(found.map(\.concert),[false,true,true])
        XCTAssertEqual(found.map { $0.cover != nil },[true,false,false])
        XCTAssertEqual(found[2].artist,"Jack Johnson, Guest")
    }

    func testTracksUseOpenFlacOnlyWithTitlesFromSiblings() throws {
        let json = #"{"files":[{"name":"d1/b 02#.flac","format":"Flac","length":"61.5","title":"Second"},{"name":"d1/a_01.flac","format":"Flac","length":"350.09"},{"name":"d1/a_01.mp3","format":"VBR MP3","title":"Forever & Ever","artist":"Band","track":"01/12"},{"name":"closed.flac","format":"Flac","private":"true","title":"No"},{"name":"back.jpg","format":"JPEG","size":"50000"},{"name":"art/Front 1.jpg","format":"JPEG","size":"761780"},{"name":"a-ffp.txt","format":"Flac FingerPrint"}]}"#
        let songs = try OpenLossless.tracks(Data(json.utf8),of:release)
        XCTAssertEqual(songs.map(\.title),["Forever & Ever","Second"])
        XCTAssertEqual(songs.map(\.artist),["Band","Boogie Belgique"])
        XCTAssertEqual(songs[0].trackNumber,1)
        XCTAssertEqual(songs[0].duration,350.09,accuracy:0.01)
        XCTAssertEqual(songs[1].directURL?.absoluteString,"https://archive.org/download/DWK217/d1/b%2002%23.flac")
        XCTAssertTrue(songs.allSatisfy { $0.networkSource && $0.canDownload && !$0.audio.lossless && OpenLossless.owns($0) })
        XCTAssertEqual(songs[0].artworkURL?.absoluteString,"https://archive.org/download/DWK217/art/Front%201.jpg")
        XCTAssertEqual(OpenLossless.seconds("05:50"),350)
        XCTAssertEqual(OpenLossless.seconds("x"),0)
    }

    func testLeadArtist() {
        XCTAssertEqual(Recording.lead("Travis Scott, Drake"),"Travis Scott")
        XCTAssertEqual(Recording.lead("Баста feat. Скриптонит"),"Баста")
        XCTAssertEqual(Recording.lead("Tyler, The Creator"),"Tyler")
    }

    #if LUNO_ONLINE_CHECKS
    /// A real FLAC over the network in the same player that handles the lock screen and background.
    @MainActor func testOpenFlacStreamsSeeksAndMovesOn() async throws {
        // Since 2.21 the listener gets MP3 until Lossless is chosen.
        UserDefaults.standard.set(StreamQuality.lossless.rawValue,forKey:StreamQuality.wifiKey)
        defer { UserDefaults.standard.removeObject(forKey:StreamQuality.wifiKey) }
        let root = URL.temporaryDirectory.appendingPathComponent("LunoOpen-\(UUID().uuidString)",isDirectory:true)
        let store = MediaStore(root:root)
        try store.prepare()
        defer { try? FileManager.default.removeItem(at:root) }
        let app = AppModel(store:store,monitorNetwork:false,systemControls:false)
        defer { app.engine.reset() }
        let found = try await OpenLossless.search("hip hop",limit:10)
        XCTAssertGreaterThan(found.count,3)
        let songs = try await OpenLossless.tracks(release)
        XCTAssertGreaterThan(songs.count,3)
        func wait(_ seconds: Double,_ done: () -> Bool) async throws {
            let limit = ContinuousClock.now.advanced(by:.seconds(seconds))
            while !done() && app.notice == nil && ContinuousClock.now < limit { try await Task.sleep(for:.milliseconds(100)) }
        }
        app.play(songs[0],among:songs)
        try await wait(40) { app.engine.time > 1.5 && app.engine.liveInfo != nil }
        XCTAssertNil(app.notice)
        XCTAssertGreaterThan(app.engine.time,1.5)
        XCTAssertEqual(app.engine.liveInfo?.lossless,true)
        print("LUNO_CHECK open FLAC \(songs[0].title) \(app.engine.liveInfo?.description ?? "none") \(app.engine.time)s of \(app.engine.duration)")
        app.command(.seek(60))
        try await wait(25) { app.engine.time > 61 }
        XCTAssertGreaterThan(app.engine.time,61)
        app.command(.next)
        try await wait(40) { app.current?.id == songs[1].id && app.engine.time > 1 }
        XCTAssertEqual(app.current?.id,songs[1].id)
        XCTAssertGreaterThan(app.engine.time,1)
        print("LUNO_CHECK open FLAC seek and next \(app.current?.title ?? "") \(app.engine.time)s, cover \(app.library.tracks[songs[0].id]?.hasArt == true)")
    }

    #endif
}