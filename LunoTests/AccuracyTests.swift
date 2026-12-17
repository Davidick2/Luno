import AVFoundation
import XCTest
@testable import Luno

final class AccuracyTests: XCTestCase {
    private let verse = "Місто вкрилось тихим снігом і на ранок відступила ніч"

    func testRealPlaylistCoverageAndVersions() throws {
        let lists = SpotifyShelf.index.lists
        XCTAssertEqual(lists.filter { $0.artwork != nil }.count,lists.count)
        XCTAssertEqual(Set(lists.compactMap(\.artwork)).count,lists.count)
        XCTAssertGreaterThan(lists.prefix(6).flatMap(\.tracks).filter { $0.artwork(large:false) != nil }.count,650)
        let songs = try XCTUnwrap(lists.first).tracks.prefix(50)
        XCTAssertEqual(songs.count,50)
        for song in songs {
            XCTAssertGreaterThan(song.seconds,30)
            XCTAssertNotNil(song.spotifyCode)
            let query = song.artist + " " + song.title
            XCTAssertEqual(SpotifyShelf.matches(query).first?.spotifyCode,song.spotifyCode,query)
            XCTAssertTrue(SpotifyShelf.targets(song.title).contains { $0.spotifyCode == song.spotifyCode },song.title)
            var other = song.lyricItem
            other.artist = "Random uploader"
            XCTAssertFalse(Recording.exact(other,for:song))
            other = song.lyricItem
            other.title += " (Remix)"
            XCTAssertFalse(Recording.exact(other,for:song))
            other = song.lyricItem
            other.duration += 8
            XCTAssertFalse(Recording.exact(other,for:song))
            other.duration = 0
            XCTAssertFalse(Recording.exact(other,for:song))
            XCTAssertTrue(Recording.exact(song.lyricItem,for:song))
        }
        // Every saved song knows its length.
        let saved = lists.flatMap(\.tracks)
        XCTAssertTrue(saved.allSatisfy { $0.seconds > 30 })
        XCTAssertEqual(saved.count,1091,"All songs of the saved playlists are still here")
        let slowed = try XCTUnwrap(SpotifyShelf.targets("discipline - slowed").first)
        let album = try XCTUnwrap(SpotifyShelf.targets("discipline").first)
        XCTAssertNotEqual(slowed.spotifyCode,album.spotifyCode)
        XCTAssertFalse(Recording.exact(slowed.lyricItem,for:album))
        XCTAssertFalse(Recording.compatible(10,.nan))
        XCTAssertFalse(Recording.compatible(.infinity,10))
        print("LUNO_CHECK playlist metadata 50, wrong artist/version/duration/unknown duration negatives 200")
    }

    func testRejectsWrongUploadsEvenWhenLyricsCanBeRecovered() async throws {
        let song = try XCTUnwrap(SpotifyShelf.targets("Murder On My Mind").first)
        XCTAssertEqual(song.spotifyCode,"7eBqSVxrzQZtK2mmgRG6lC")
        XCTAssertEqual(song.seconds,268.434,accuracy:0.001)
        var wrong = Track(title:"murder on my mind",artist:"NOSLEEPGANG")
        wrong.duration = 158
        var upload = Track(title:"10convert.com_YNW-Melly-Murder-On-My-Mind-Official-Video_hqDinxaPUK4",artist:"FREEMELLY")
        upload.duration = 296
        let clean = LRCLib.cleaned(upload)
        XCTAssertEqual(clean.title,song.title)
        XCTAssertEqual(clean.artist,song.artist)
        XCTAssertEqual(clean.duration,296)
        var requests = [String]()
        let result = try await StreamCatalog.find(song) { query in
            requests.append(query)
            return [upload,wrong]
        }
        XCTAssertEqual(requests,[song.artist + " " + song.title,song.title])
        XCTAssertTrue(result.isEmpty)
        wrong.duration = song.seconds
        upload.duration = song.seconds
        XCTAssertTrue(Recording.results([wrong,upload],targets:[song]).isEmpty)
        XCTAssertFalse(upload.matchesRecording(song.lyricItem))
        let retry = try await StreamCatalog.find(song) { query in
            query == song.title ? [wrong,song.lyricItem] : [upload]
        }
        XCTAssertEqual(retry.map(\.artist),[song.artist])
    }

    func testVerifiedLosslessOnlyAndCorrectLength() throws {
        let song = try XCTUnwrap(SpotifyShelf.index.lists.first?.tracks.first)
        var compressed = song.lyricItem
        compressed.fileName = "a.mp3"
        compressed.audio = AudioInfo(codec:"MP3",bitrate:320000,verified:true)
        var good = song.lyricItem
        good.audio = AudioInfo(codec:"FLAC",rate:96000,depth:24,verified:true)
        good.fileName = "a.flac"
        var fake = song.lyricItem
        fake.audio = AudioInfo(codec:"ALAC",verified:false)
        fake.fileName = "b.m4a"
        XCTAssertFalse(compressed.audio.lossless)
        XCTAssertFalse(fake.audio.lossless)
        let sorted = Recording.candidates([compressed,fake,good],for:song)
        XCTAssertEqual(sorted.first?.id,good.id)
        good.duration += 20
        let hits = SongIndex.localMatches([good,compressed],songs:[song])
        XCTAssertEqual(hits[song.id]?.id,compressed.id)
        XCTAssertFalse(hits[song.id]?.audio.lossless ?? true)
    }

    func testParallelConsensusDoesNotWaitForStraggler() async throws {
        let first = try LyricSheet(verse,source:.ovh)
        let second = try LyricSheet("[00:06.18]" + verse.uppercased() + "!",source:.lrclib)
        let start = ContinuousClock.now
        let sheet = try await LyricsRace.run([
            { first },
            { try await Task.sleep(for:.milliseconds(20)); return second },
            { try await Task.sleep(for:.seconds(20)); return nil }
        ],deadline:start.advanced(by:.seconds(3)))
        XCTAssertLessThan(start.duration(to:.now),.seconds(2))
        XCTAssertEqual(sheet.source,.lrclib)
        XCTAssertEqual(sheet.corroboratedBy,.ovh)
        XCTAssertEqual(try XCTUnwrap(sheet.lines.first?.time),6.18,accuracy:0.001)
        XCTAssertFalse(second.agrees(with:second))
    }

    func testConflictingLyricsStayUnconfirmedAndRespectTimeout() async throws {
        let a = try LyricSheet(verse,source:.ovh)
        let b = try LyricSheet("Засвітились ліхтарі у дворах біля тихої нічної ріки",source:.unison)
        let conflict = try await LyricsRace.run([{ a },{ b }],deadline:.now.advanced(by:.seconds(1)))
        XCTAssertEqual(conflict.source,.unison)
        XCTAssertNil(conflict.corroboratedBy)
        let start = ContinuousClock.now
        do {
            _ = try await LyricsRace.run([{ try await Task.sleep(for:.seconds(15)); return nil }],
                                          deadline:start.advanced(by:.milliseconds(95)))
            XCTFail("Expected timeout")
        } catch LyricsIssue.timeout {}
        XCTAssertLessThan(start.duration(to:.now),.seconds(1))
        let single = try await LyricsRace.run([{ a },{ throw LyricsIssue.notFound }],deadline:.now.advanced(by:.seconds(1)))
        XCTAssertNil(single.corroboratedBy)
        let fallback = try await LyricsRace.run([{ nil },{ a }],deadline:.now.advanced(by:.seconds(1)))
        XCTAssertEqual(fallback.source,.ovh)
    }

    func testTTMLTimelineCreditAndSafety() throws {
        let xml = #"<tt><body dur="3:59.836"><div><p begin="0:02.30"><span begin="2.30s">Сині </span><span begin="3200ms">вікна</span></p><p begin="00:00:05.001">Тиха ніч</p></div></body></tt>"#
        let timed = try TimedText.parse(xml,expected:240)
        XCTAssertEqual(timed.lines.count,2)
        XCTAssertEqual(timed.lines.first?.words.count,2)
        XCTAssertEqual(try XCTUnwrap(timed.lines.last?.time),5.001,accuracy:0.001)
        XCTAssertFalse(try TimedText.parse(xml,expected:276).timed)
        let missing = xml.replacingOccurrences(of:" begin=\"00:00:05.001\"",with:"")
        let plain = try TimedText.parse(missing,expected:240)
        XCTAssertFalse(plain.timed)
        XCTAssertEqual(plain.lines.map(\.text),["Сині вікна","Тиха ніч"])
        XCTAssertThrowsError(try TimedText.parse("<!DOCTYPE tt>" + xml,expected:240))
        XCTAssertNil(TimedText.milliseconds("1e300"))
        let item = Track(title:"Місто",artist:"Luno")
        let reply = try JSONSerialization.data(withJSONObject:["data":["song":"Місто","artist":"Luno","format":"TTML","lyrics":xml,
            "videoId":"123456789ab","submitter":["keyId":"author","displayName":"Alex"]]])
        let result = try Unison.decode(reply,for:item)
        XCTAssertEqual(result.credit?.author,"Alex")
        XCTAssertEqual(result.credit?.profile.host,"unison.betterlyrics.org")
        XCTAssertThrowsError(try Unison.decode(reply,for:Track(title:"Місто",artist:"Інший")))
    }

    func testIntroComparisonReadsExactlyThirtySeconds() throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        func generate(_ change:Int,seconds:Int = 31,silent:Bool = false) throws -> URL {
            let path = folder.appendingPathComponent(UUID().uuidString + ".caf")
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate:16000,channels:1))
            let file = try AVAudioFile(forWriting:path,settings:format.settings)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat:format,frameCapacity:16000))
            buffer.frameLength = 16000
            let channel = try XCTUnwrap(buffer.floatChannelData)[0]
            for i in 0..<16000 { channel[i] = silent ? 0 : Float(i % 64) / 128 }
            for t in 0..<seconds {
                channel[15999] = t == change ? -0.5 : 0
                try file.write(from:buffer)
            }
            return path
        }
        let a = try IntroCheck.signature(generate(-1))
        XCTAssertEqual(a,try IntroCheck.signature(generate(30)))
        XCTAssertNotEqual(a,try IntroCheck.signature(generate(29)))
        XCTAssertThrowsError(try IntroCheck.signature(generate(-1,seconds:29)))
        XCTAssertThrowsError(try IntroCheck.signature(generate(-1,silent:true)))
        XCTAssertThrowsError(try IntroCheck.signature(XCTUnwrap(URL(string:"https://example.invalid/audio"))))
        print("LUNO_CHECK PCM 30s boundary, short, silent, remote, changed last sample")
    }
}
