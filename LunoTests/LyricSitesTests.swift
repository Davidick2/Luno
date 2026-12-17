import Foundation
import XCTest
@testable import Luno

final class LyricSitesTests: XCTestCase {
    private let item = Track(title: "Night & Day", artist: "Luno Band, Guest")

    func testTenDifferentSources() {
        XCTAssertEqual(LyricSites.total, 10)
        XCTAssertEqual(Set(LyricSites.pages.map(\.host)).count, LyricSites.pages.count)
        for site in LyricSites.pages {
            XCTAssertNotNil(try? NSRegularExpression(pattern: site.pattern), site.host)
            let url = site.url(artist: "Luno Band", title: "Don’t Stop")
            XCTAssertEqual(url?.scheme, "https")
            XCTAssertEqual(url?.host, site.host)
            // Only two of these sites know Cyrillic songs, under transcribed addresses.
            XCTAssertEqual(site.url(artist: "Max Korzh", title: "Жить в кайф") != nil, site.cyrillic)
        }
        XCTAssertEqual(LyricSites.pages[1].url(artist: "Max Korzh", title: "Малиновый закат")?.absoluteString,
                       "https://www.songlyrics.com/max-korzh/malinovyy-zakat-lyrics/")
        XCTAssertEqual(LyricSites.artistPage("Макс Корж")?.absoluteString,
                       "https://text-you.net/songs/%D0%BC%D0%B0%D0%BA%D1%81+%D0%BA%D0%BE%D1%80%D0%B6.html")
        XCTAssertEqual(LyricSites.pages[0].url(artist: "YNW Melly", title: "Murder on My Mind")?.absoluteString,
                       "https://www.azlyrics.com/lyrics/ynwmelly/murderonmymind.html")
        XCTAssertEqual(LyricSites.slug("Beyoncé", "-"), "beyonce")
    }

    func testPageMustNameTheSongAndArtist() throws {
        let site = LyricSites.pages[1]
        let verses = (1...5).map { "<p class=\"lyrics-verse\">Line \($0) it&#039;s a quiet street<br>and number \($0) &amp; more</p>" }.joined()
        let good = "<html><title>Luno Band - Night &amp; Day Lyrics</title><script>bad()</script>\(verses)</html>"
        let sheet = try LyricSites.read(good, site: site, item: item)
        XCTAssertEqual(sheet.lines.count, 10)
        XCTAssertFalse(sheet.timed)
        XCTAssertEqual(sheet.lines[0].text, "Line 1 it's a quiet street")
        XCTAssertEqual(sheet.lines[1].text, "and number 1 & more")
        for title in ["Other Band - Night & Day Lyrics", "Luno Band - Night Lyrics", "Page not found"] {
            XCTAssertThrowsError(try LyricSites.read("<title>\(title)</title>" + verses, site: site, item: item))
        }
        XCTAssertThrowsError(try LyricSites.read("<title>Luno Band - Night & Day</title>", site: site, item: item))
    }

    func testOneArtistInTwoAlphabets() throws {
        for (a, b) in [("Max Korzh", "Макс Корж"), ("Skryptonite", "Скриптонит"), ("Poshlaya Molly", "Пошлая Молли"), ("Endspiel", "Эндшпиль"),
                       ("Miyagi & Andy Panda", "Мияги, Эндшпиль"), ("Rema, Selena Gomez", "Selena Gomez & Rema"), ("Егор Крид", "Egor Kreed"),
                       ("Beyoncé", "Beyonce"), ("Kendrick Lamar feat. SZA", "Kendrick Lamar")] {
            XCTAssertTrue(LyricMatch.artist(a, b), a)
        }
        for (a, b) in [("Luna", "Luno"), ("Баста", "Бастион"), ("Drake", "Дора"), ("FACE", "Faceless"), ("", "Luno")] {
            XCTAssertFalse(LyricMatch.artist(a, b), a)
        }
        for (a, b) in [("Мотылек", "Мотылёк"), ("Sunflower - Spider-Man: Into the Spider-Verse Soundtrack", "Sunflower"), ("Rozovoye Vino", "Розовое вино"),
                       ("ICE (feat. Guest)", "Ice"), ("Dreams - 2004 Remaster", "Dreams"), ("Wa Wa Wa (with DJ)", "wa wa wa")] {
            XCTAssertTrue(LyricMatch.title(a, b), a)
        }
        for (a, b) in [("Night (Live)", "Night"), ("Night - Remix", "Night"), ("Тает дым 2", "Тает дым"), ("Nights", "Night"), ("?", "!")] {
            XCTAssertFalse(LyricMatch.title(a, b), a)
        }
        XCTAssertEqual(LyricMatch.spellings("Max Korzh"), ["max korzh", "макс корж"])
        XCTAssertEqual(LyricMatch.spellings("Violetta Sokolova").last, "виолетта соколова")
        let list = #"<a href="/rus_text_pesni/1-a-b.html">Тает дым 2</a><a class="x" href="/rus_text_pesni/22434-maks-korzh-taet-dym.html"><b>Тает дым</b></a>"#
        XCTAssertEqual(LyricSites.songPath(list, title: "Тает дым"), "/rus_text_pesni/22434-maks-korzh-taet-dym.html")
        XCTAssertNil(LyricSites.songPath(list, title: "Тает"))
        XCTAssertEqual(LyricSites.artistPage("баста", 2)?.absoluteString.hasSuffix("-2.html"), true)
        XCTAssertEqual(LyricSites.plain("а<br>б</br>в<br />г"), "а\nб\nв\nг")
        let verse = (1...6).map { "Рядок номер \($0) про тиху вечірню ріку" }.joined(separator: "<br />")
        let page = "<title>Текст песни Макс Корж - Тает дым</title><pre id=\"song-text\" class=\"a\">\(verse)</pre>"
        XCTAssertEqual(try LyricSites.read(page, site: LyricSites.textYou, item: Track(title: "Тает дым", artist: "макс корж")).lines.count, 6)
        XCTAssertThrowsError(try LyricSites.read(page, site: LyricSites.textYou, item: Track(title: "Тает дым", artist: "Баста")))
    }

    func testLineTimesFollowTheLengthOfTheRecording() throws {
        let sheet = try LyricSheet("[00:10.00]Перший\n[00:20.00]<00:20.000>Дру<00:21.000>гий", source: .lrclib)
        XCTAssertFalse(try LyricMatch.fit(sheet, from: 200, to: 203).approximate)
        // A video with a longer opening keeps its times, the listener can shift them.
        let video = try LyricMatch.fit(sheet, from: 200, to: 215)
        XCTAssertTrue(video.timed && video.approximate)
        XCTAssertEqual(video.lines[0].time, 10)
        let slowed = try LyricMatch.fit(sheet, from: 200, to: 250, variant: true)
        XCTAssertTrue(slowed.approximate)
        XCTAssertEqual(slowed.lines.compactMap(\.time), [12.5, 25])
        XCTAssertEqual(slowed.lines[1].words.map(\.time), [25, 26.25])
        XCTAssertFalse(try LyricMatch.fit(sheet, from: 200, to: 600).timed)
        XCTAssertFalse(try LyricMatch.fit(sheet, from: 200, to: 0, variant: true).timed)
        XCTAssertTrue(try LyricMatch.fit(sheet, from: 200, to: 0).timed)
    }

    func testCatalogueMatchesNeedTitleArtistAndClosestLength() throws {
        var song = item
        song.duration = 180
        func row(_ id: Int, _ name: String, _ artist: String, _ ms: Int) -> [String: Any] {
            ["id": id, "name": name, "artists": [["name": artist]], "duration": ms]
        }
        let reply: [String: Any] = ["result": ["songs": [
            row(1, "Night & Day", "Somebody", 180_000), row(2, "Night & Day (Live)", "Luno Band", 180_000),
            row(3, "Night & Day", "Luno Band", 240_000), row(4, "Night & Day", "Luno Band", 181_000)]]]
        XCTAssertEqual(LyricSites.neteaseMatch(reply, item: song)?.id, "4")
        XCTAssertNil(LyricSites.neteaseMatch([:], item: song))
        let kugou: [String: Any] = ["candidates": [
            ["id": "7", "accesskey": "K", "song": "Night & Day", "singer": "Luno Band、Guest", "duration": 180_500]]]
        XCTAssertEqual(LyricSites.kugouMatch(kugou, item: song)?.key, "K")
    }

    func testCreditsAreRemovedAndOtherEditsLoseTiming() throws {
        var song = item
        song.duration = 180
        let raw = "[ti:Night & Day]\n[00:00.00]Night & Day - Luno Band\n[00:00.50]Lyrics by：Someone\n[00:01.00]作词 : Someone\n" +
            "[00:09.00]First\n[00:12.00]Second: part\n[00:15.00]Third\n[00:18.00]Fourth"
        let text = try LyricSites.body(raw, title: song.title)
        let same = try LyricSites.aligned(text, source: .netease, seconds: 181, item: song)
        XCTAssertEqual(same.lines.map(\.text), ["First", "Second: part", "Third", "Fourth"])
        XCTAssertEqual(same.lines.first?.time, 9)
        XCTAssertFalse(same.approximate)
        XCTAssertFalse(try LyricSites.aligned(text, source: .kugou, seconds: 120, item: song).timed)
        let video = try LyricSites.aligned(text, source: .kugou, seconds: 160, item: song)
        XCTAssertTrue(video.timed && video.approximate)
        XCTAssertThrowsError(try LyricSites.body("[00:01.00]纯音乐，请欣赏", title: "x"))
    }

    func testSlowedVersionsUseOriginalWords() {
        XCTAssertEqual(LyricSites.original("discipline - Slowed"), "discipline")
        XCTAssertEqual(LyricSites.original("Woops - Slowed + Reverb"), "Woops")
        XCTAssertEqual(LyricSites.original("Cool - Hardtekk - Ultra Slowed"), "Cool - Hardtekk")
        XCTAssertEqual(LyricSites.original("Bounce Back (Sped Up)"), "Bounce Back")
        XCTAssertEqual(LyricSites.original("cachalot (bass boosted slowed)"), "cachalot")
        XCTAssertNil(LyricSites.original("Slowed"))
        XCTAssertNil(LyricSites.original("Gangsta - VIP Mix"))
    }

    /// 2.8 stopped here with "service unavailable" before asking any site.
    func testMissingLocalWordsDoNotEndTheSearch() async throws {
        let store = MediaStore(root: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try store.prepare()
        defer { try? FileManager.default.removeItem(at: store.root) }
        do {
            _ = try await LyricsRace.lookup(item, store: store, online: false)
            XCTFail("There is no text")
        } catch LyricsIssue.notFound {}
    }

    func testPlainConsensusWaitsBrieflyForTimedWords() async throws {
        let verse = "Місто вкрилось тихим снігом і на ранок відступила ніч"
        let a = try LyricSheet(verse, source: .azlyrics), b = try LyricSheet(verse, source: .vagalume)
        let timed = try LyricSheet("[00:04.00]" + verse, source: .netease)
        let start = ContinuousClock.now
        let late = try await LyricsRace.run([{ a }, { b }, { try await Task.sleep(for: .milliseconds(150)); return timed }],
                                            deadline: start.advanced(by: .seconds(4)), grace: .milliseconds(900))
        XCTAssertEqual(late.source, .netease)
        let plain = try await LyricsRace.run([{ a }, { b }, { try await Task.sleep(for: .seconds(20)); return timed }],
                                             deadline: .now.advanced(by: .seconds(4)), grace: .milliseconds(100))
        XCTAssertFalse(plain.timed)
        XCTAssertNotNil(plain.corroboratedBy)
        XCTAssertLessThan(start.duration(to: .now), .seconds(3))
    }

    /// The first words appear after the short comparison, not when the slowest site gives up.
    @MainActor func testFirstWordsAreShownBeforeSlowSitesAnswer() async throws {
        let plain = try LyricSheet("Місто вкрилось тихим снігом і на ранок відступила ніч", source: .songlyrics)
        let timed = try LyricSheet("[00:04.00]Місто вкрилось тихим снігом і на ранок відступила ніч", source: .lrclib)
        var seen = [LyricSheet.Source]()
        let start = ContinuousClock.now
        let last = try await LyricsRace.run([{ plain }, { try await Task.sleep(for: .milliseconds(700)); return timed },
                                             { try await Task.sleep(for: .seconds(20)); return nil }],
                                            deadline: start.advanced(by: .seconds(4)), grace: .milliseconds(100)) { seen.append($0.source) }
        XCTAssertEqual(seen, [.songlyrics])
        XCTAssertEqual(last.source, .lrclib)
        XCTAssertEqual(last.corroboratedBy, .songlyrics)
        XCTAssertLessThan(start.duration(to: .now), .seconds(3))
        // A better answer of the same site replaces its first one.
        let copy = try LyricSheet("Місто вкрилось тихим снігом і на ранок відступила ніч", source: .lrclib)
        let better = try await LyricsRace.run([{ copy }, { try await Task.sleep(for: .milliseconds(50)); return timed }],
                                              deadline: .now.advanced(by: .seconds(2)))
        XCTAssertTrue(better.timed)
    }

    #if LUNO_ONLINE_CHECKS
    /// Live sites on a simulator: every lookup must end within five seconds.
    func testLiveSongsFromThePlaylists() async throws {
        let songs = [("YNW Melly", "Murder on My Mind", 268.4), ("Juice WRLD", "Lucid Dreams", 239.8),
                     ("The Weeknd", "Blinding Lights", 200.0), ("Billie Eilish", "bad guy", 194.0),
                     ("Макс Корж", "Жить в кайф", 0)]
        var found = 0, confirmed = 0, timed = 0
        for (artist, title, seconds) in songs {
            var song = Track(title: title, artist: artist)
            song.duration = seconds
            let start = ContinuousClock.now
            let sheet = try? await LyricsRace.lookup(song)
            let elapsed = start.duration(to: .now)
            XCTAssertLessThan(elapsed, .seconds(5), title)
            if let sheet {
                found += 1
                if sheet.corroboratedBy != nil { confirmed += 1 }
                if sheet.timed { timed += 1 }
            }
            print("LUNO_CHECK lyrics \(title): \(sheet?.source.rawValue ?? "none") = \(sheet?.corroboratedBy?.rawValue ?? "unconfirmed"), timed \(sheet?.timed == true), \(elapsed)")
        }
        print("LUNO_CHECK lyrics total \(songs.count), found \(found), confirmed \(confirmed), timed \(timed)")
        XCTAssertGreaterThanOrEqual(found, 4)
        XCTAssertGreaterThanOrEqual(timed, 3)
    }
    #endif
}
