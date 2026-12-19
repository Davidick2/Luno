import XCTest
@testable import Luno

final class SongCatalogTests: XCTestCase {
    private func hit(_ id: Int,_ title: String,_ artist: String,_ seconds: Int,_ rank: Double) -> SongCatalog.Song {
        SongCatalog.Song(id:id,title:title,duration:seconds,rank:rank,artist:SongCatalog.Artist(name:artist))
    }
    private func store(_ id: Int,_ title: String,_ artist: String,_ seconds: Int) -> StoreSong {
        StoreSong(trackId:id,trackName:title,artistName:artist,trackViewUrl:nil,trackTimeMillis:seconds * 1000)
    }
    private func song(_ title: String,_ artist: String,_ seconds: Double = 0) -> SongReference {
        SongReference(title:title,artist:artist,link:"https://example.invalid/" + title,suffix:-1,durationMS:Int(seconds * 1000))
    }

    func testExactTitleBeatsMorePopularPartialMatch() {
        let found = SongCatalog.merge("Closer",[hit(1,"Closer to You","A",200,990_000),hit(2,"Closer (feat. Halsey)","The Chainsmokers",245,900_000),
                                                hit(3,"Closer (Remix)","B",240,950_000)],[])
        XCTAssertEqual(found.first?.artist,"The Chainsmokers")
        XCTAssertEqual(found.count,3)
        XCTAssertEqual(found.first?.deezer,2)
    }

    func testBothCataloguesAgreeOnOneRow() {
        let found = SongCatalog.merge("Медина",[hit(1,"Медина","Інший",200,300_000),hit(2,"Медина","Jah Khalib",222,280_000)],
                                      [store(9,"Медина","Jah Khalib",223),store(10,"Медина","Третій",180)])
        XCTAssertEqual(found.map(\.artist),["Третій","Jah Khalib","Інший"])
    }

    func testArtistInTheQueryAndBrackets() {
        XCTAssertEqual(SongCatalog.tier(SongCatalog.split("drake one dance"),title:"One Dance (feat. Wizkid & Kyla)",artist:"Drake"),0)
        XCTAssertEqual(SongCatalog.tier(SongCatalog.split("one dan"),title:"One Dance",artist:"Drake"),1)
        XCTAssertEqual(SongCatalog.tier(SongCatalog.split("one dance"),title:"Other",artist:"Drake"),2)
        XCTAssertEqual(SongCatalog.base("Closer (feat. Halsey)"),"Closer")
        XCTAssertEqual(SongCatalog.base("Closer (Slowed)"),"Closer (Slowed)")
        XCTAssertEqual(SongCatalog.base("ACIDCORE [Super Slowed]"),"ACIDCORE [Super Slowed]")
    }

    func testDeezerCoverSizesAndStorage() throws {
        let json = #"{"id":7,"title":"Song","duration":200,"rank":5,"artist":{"name":"A"},"album":{"title":"B","cover_big":"https://cdn-images.dzcdn.net/images/cover/ab/500x500-000000-80-0-0.jpg"}}"#
        let reference = try JSONDecoder().decode(SongCatalog.Song.self,from:Data(json.utf8)).reference()
        XCTAssertEqual(reference.artwork(large:true)?.lastPathComponent,"1000x1000-000000-80-0-0.jpg")
        XCTAssertEqual(reference.artwork(large:false)?.lastPathComponent,"250x250-000000-80-0-0.jpg")
        let copy = try JSONDecoder().decode(SongReference.self,from:JSONEncoder().encode(reference))
        XCTAssertEqual(copy.key,reference.key)
        XCTAssertEqual(copy.deezer,7)
    }

    func testStreamQualityOnlyChangesSourcesWithTwoCopies() throws {
        let suite = "luno.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        var track = Track(title:"A",artist:"B")
        track.directURL = URL(string:"https://archive.org/download/x/a.flac")
        defaults.set(StreamQuality.high.rawValue,forKey:StreamQuality.mobileKey)
        XCTAssertEqual(StreamQuality.url(for:track,expensive:true,in:defaults)?.pathExtension,"flac")
        track.lightURL = URL(string:"https://archive.org/download/x/a.mp3")
        XCTAssertEqual(StreamQuality.url(for:track,expensive:true,in:defaults)?.pathExtension,"mp3")
        XCTAssertEqual(StreamQuality.url(for:track,expensive:false,in:defaults)?.pathExtension,"mp3")
        defaults.set(StreamQuality.lossless.rawValue,forKey:StreamQuality.wifiKey)
        XCTAssertEqual(StreamQuality.url(for:track,expensive:false,in:defaults)?.pathExtension,"flac")
    }

    @MainActor func testSavedCatalogueSongsSurviveRestart() throws {
        let suite = "luno.tests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let store = LikedSongs(defaults:defaults)
        store.toggle(song("A","B",100))
        store.toggle(song("C","D",100))
        store.toggle(song("A","B",100))
        let restored = LikedSongs(defaults:defaults)
        XCTAssertEqual(restored.songs.map(\.title),["C"])
        XCTAssertTrue(restored.contains(song("C","D")))
    }

    func testLyricCardWindowFollowsTheLine() {
        XCTAssertEqual(LyricCard.window(40,current:nil),0..<7)
        XCTAssertEqual(LyricCard.window(40,current:10),9..<16)
        XCTAssertEqual(LyricCard.window(40,current:39),33..<40)
        XCTAssertEqual(LyricCard.window(3,current:2),0..<3)
    }

    func testCatalogueSongsPutTheExactRecordingFirst() throws {
        let json = #"{"trackId":1,"trackName":"Murder on My Mind","artistName":"YNW Melly","trackViewUrl":"https://music.apple.com/us/album/a/1?i=1","trackTimeMillis":268434,"artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music/a.jpg/100x100bb.jpg"}"#
        let exact = try JSONDecoder().decode(StoreSong.self,from:Data(json.utf8)).reference
        XCTAssertEqual(exact.artwork(large:true)?.lastPathComponent,"600x600bb.jpg")
        XCTAssertEqual(exact.artwork(large:false)?.lastPathComponent,"200x200bb.jpg")
        var foreign = exact
        foreign.image = "https://mzstatic.com.example.org/a/100x100bb.jpg"
        XCTAssertNil(foreign.artwork(large:true))
        let other = song("Murder on My Mind","Someone Else",200)
        let sorted = CatalogSongs.ordered([other,exact,exact],targets:SpotifyShelf.targets("Murder on My Mind"))
        XCTAssertEqual(sorted.map(\.artist),["YNW Melly","Someone Else"])
    }

    #if LUNO_ONLINE_CHECKS
    func testPublicCatalogueFindsPlaylistSongs() async throws {
        for (artist,title) in [("YNW Melly","Murder on My Mind"),("Juice WRLD","Lucid Dreams")] {
            let hits = try await StoreCatalog.shared.search(term:artist + " " + title,region:"US").map(\.reference)
            XCTAssertTrue(hits.contains { Recording.words($0.title).hasPrefix(Recording.words(title)) && $0.artwork(large:false) != nil },title)
            print("LUNO_CHECK catalogue \(title) \(hits.count)")
        }
    }
    /// The titles the user's check used, typed without an artist, against both live catalogues.
    func testLiveTitlesFindTheKnownSong() async throws {
        let songs = [("Calm Down","Rema"),("Lucid Dreams","Juice WRLD"),("God's Plan","Drake"),("Believer","Imagine Dragons"),
                     ("Shape of You","Ed Sheeran"),("bad guy","Billie Eilish"),("Blinding Lights","The Weeknd"),("Flowers","Miley Cyrus"),
                     ("Dance Monkey","Tones and I"),("Espresso","Sabrina Carpenter"),("Медина","Jah Khalib"),("Тает лёд","Грибы"),
                     ("Розовое вино","Элджей"),("Девочка танцуй","ARTIK & ASTI"),("Птичка","HammAli & Navai"),("Плачу на техно","Cream Soda")]
        var first = 0
        for (title,artist) in songs {
            async let quick = SongCatalog.search(title)
            async let more = try? await StoreCatalog.shared.search(term:title,region:"US")
            let found = SongCatalog.merge(title,try await quick,await more ?? [])
            let top = try XCTUnwrap(found.first)
            let same = !Set(SongCatalog.split(top.artist)).isDisjoint(with:SongCatalog.split(artist))
            if same { first += 1 } else { print("LUNO_CHECK title \(title) gave \(top.artist) - \(top.title)") }

        }
        print("LUNO_CHECK live search first \(first) of \(songs.count)")
        XCTAssertGreaterThanOrEqual(first,12)
    }
    #endif
}
