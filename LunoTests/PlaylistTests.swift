import XCTest
@testable import Luno

final class PlaylistTests:XCTestCase {
    func testWeeklyListeningIsLocalAndBounded() throws {
        var state = LibraryState()
        let now = Date(timeIntervalSince1970:1700000000)
        for week in 0..<15 { state.recordListen("song",at:now.addingTimeInterval(-604800 * Double(week))) }
        state.recordListen("song",at:now)
        let saved = try JSONDecoder().decode(LibraryState.self,from:JSONEncoder().encode(state))
        let stats = try XCTUnwrap(saved.weeklyPlays)
        XCTAssertEqual(stats.count,12)
        XCTAssertEqual(stats.values.compactMap { $0["song"] }.reduce(0,+),13)
    }
    func testTimedLineProgressAndSeek() {
        XCTAssertEqual(LyricSheet.progress(at:4,from:5,to:9),0)
        XCTAssertEqual(LyricSheet.progress(at:7,from:5,to:9),0.5)
        XCTAssertEqual(LyricSheet.progress(at:11,from:5,to:9),1)
        XCTAssertEqual(LyricSheet.progress(at:5,from:5,to:nil),1)
    }
    func testLosslessMatchesPreserveVersionsAndRepeatedPositions() {
        let song = SongReference(title:"Самолёт",artist:"A, B",link:"example",suffix:0)
        var local = Track(title:" самолет ",artist:"A; B")
        local.fileName = "song.mp3"
        local.audio = AudioInfo(codec:"MP3",verified:true)
        var server = Track(title:song.title,artist:song.artist)
        server.audio = AudioInfo(codec:"ALAC")
        let rows = [song,song]
        let found = SongIndex.localMatches([local],songs:rows,server:[server])
        XCTAssertEqual(rows.compactMap { found[$0.id]?.id },[server.id,server.id])
        XCTAssertEqual(found[song.id]?.audio.lossless,false)
        XCTAssertEqual(SongIndex.localMatches([local],songs:rows)[song.id]?.id,local.id)
        local.title += " (Live)"
        XCTAssertTrue(SongIndex.localMatches([local],songs:rows).isEmpty)
    }
    @MainActor func testExactMatchesAndLocalLinks() throws {
        let title = SpotifyShelf.matches("  LUCID   DREAMS  ")
        XCTAssertEqual(title.first?.artist,"Juice WRLD")
        XCTAssertEqual(title.first?.title,"Lucid Dreams")
        let hits = SpotifyShelf.matches("элджей вино")
        XCTAssertEqual(hits.first?.title,"Розовое вино")
        XCTAssertEqual(SpotifyShelf.matches("федук розовое").first?.title,"Розовое вино")
        XCTAssertTrue(SpotifyShelf.matches("   ").isEmpty)
        let id = try XCTUnwrap(title.first?.spotifyCode)
        XCTAssertEqual(PlaylistLink("https://open.spotify.com/intl-es/track/\(id)?si=private")?.canonical,
                       "https://open.spotify.com/track/" + id)
        XCTAssertEqual(PlaylistLink("spotify:track:" + id)?.code,id)
        XCTAssertEqual(PlaylistLink("https://open.spotify.com/playlist/6xDp4I0IeeoCOP8kNCyaPs?si=x")?.kind,"playlist")
        XCTAssertNil(PlaylistLink("https://other.invalid/track/" + id))
        XCTAssertNil(PlaylistLink("https://user@open.spotify.com/track/" + id))
        XCTAssertNil(PlaylistLink("spotify:track:" + id + ":x"))
        XCTAssertNil(PlaylistLink("https://open.spotify.com/track/1'bad"))
    }

    @MainActor func testEveryPersonalPlaylistRowHasAValidLink() {
        let lists = SpotifyShelf.index.lists
        XCTAssertEqual(lists.prefix(6).map { $0.tracks.count },[127,35,37,22,50,400])
        for song in lists.flatMap(\.tracks) + SpotifyShelf.requested {
            XCTAssertNotNil(song.spotifyCode)
            XCTAssertEqual(song.url?.host,"open.spotify.com")
            XCTAssertEqual(song.url?.lastPathComponent,song.spotifyCode)
            XCTAssertFalse(song.artist.isEmpty)
            XCTAssertFalse(song.title.isEmpty)
        }
        let invalid = SongReference(title:"X",artist:"Y",link:"https://open.spotify.com/track/1'bad",suffix:0)
        XCTAssertNil(invalid.spotifyCode)
    }
    func testRankingReflectsListeningAndList() {
        let x = Track(title:"A",artist:"Artist")
        let y = Track(title:"B",artist:"Other")
        let a = Track(title:"C",artist:x.artist)
        let b = Track(title:"D",artist:y.artist)
        let pool = [a,b,a,x,y]
        func rank(_ seed:[Track],_ history:[Track]) -> [Track] {
            LunoMix.rank(seed:seed,history:history,favorites:[],pool:pool,name:"Demo")
        }
        XCTAssertEqual(rank([x],[]).first?.id,a.id)
        XCTAssertEqual(rank([y],[]).first?.id,b.id)
        XCTAssertEqual(rank([],[x]).first?.id,a.id)
        XCTAssertEqual(rank([],[y]).first?.id,b.id)
        XCTAssertEqual(rank([x,y],[]).count,2)
    }
    @MainActor func testSearchSites() {
        let pages = LyricsLinks.sites(Track(title:"Тест / A & B",artist:"Artist"))
        XCTAssertEqual(pages.compactMap { $0.url.host },["genius.com","www.musixmatch.com","www.lyrics.com"])
        XCTAssertTrue(pages.allSatisfy { $0.url.absoluteString.contains("%26") })
    }
    func testQualityOrder() {
        var original = Track(title:"A",artist:"Artist")
        original.audio = AudioInfo(codec:"FLAC")
        var lossy = original
        lossy.audio = AudioInfo(codec:"MP3",verified:true)
        XCTAssertGreaterThan(LunoMix.priority(original),LunoMix.priority(lossy))
        XCTAssertFalse(original.audio.lossless)
    }
}
