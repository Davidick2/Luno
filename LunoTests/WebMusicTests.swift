import XCTest
@testable import Luno

final class WebMusicTests:XCTestCase {
    @MainActor func testSourceQuality() throws {
        for value in ["https://x.example/a.flac?key=private","http://x.example/b.flac","https://name:pw@x.example/a.wav"] {
            XCTAssertFalse(DirectAudio.accepts(try XCTUnwrap(URL(string:value))))
        }
        let url = try XCTUnwrap(URL(string:"https://x.example/a.flac"))
        XCTAssertTrue(DirectAudio.accepts(url))
        var song = Track(title:"Demo",artist:"Example")
        song.directURL = url
        let recovered = try JSONDecoder().decode(Track.self,from:JSONEncoder().encode(song))
        XCTAssertEqual(recovered.directURL,url)
        XCTAssertFalse(recovered.audio.lossless)
    }

    func testLyricsCleanup() {
        let song = LRCLib.cleaned(Track(title:"Juice WRLD - Lucid Dreams (Official Audio)",artist:"Juice WRLD - Topic"))
        XCTAssertEqual(song.title,"Lucid Dreams")
        XCTAssertEqual(song.artist,"Juice WRLD")
        XCTAssertEqual(LRCLib.cleaned(Track(title:"Song (Remix)",artist:"Music")).title,"Song (Remix)")
        // A note about a series or a film does not change the words.
        XCTAssertEqual(LyricMatch.core("Enemy (with JID) - from the series Arcane League of Legends"),"Enemy")
        XCTAssertEqual(LyricMatch.core("Song - From the Motion Picture Example"),"Song")
        XCTAssertEqual(LyricMatch.core("Gradient"),"Gradient")
        XCTAssertEqual(LyricMatch.core("Game Over"),"Game Over","A word alone is no note")
    }

    #if LUNO_ONLINE_CHECKS
    func testLiveLyricsInBothAlphabets() async throws {
        for (title,artist,seconds) in [("Розовое вино","Элджей",247.0),("Lucid Dreams","Juice WRLD",240.0)] {
            var item = Track(title:title,artist:artist)
            item.duration = seconds
            let sheet = try await LRCLib.lookup(item)
            XCTAssertFalse(sheet.lines.isEmpty)
            print("LUNO_CHECK lyrics \(title) \(sheet.source.rawValue) timed=\(sheet.timed)")
        }
    }
    #endif
}
