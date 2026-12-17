import Foundation
import XCTest
@testable import Luno

final class LyricsTests: XCTestCase {
    func testSearchTriesOtherSpellingsAndKeepsTheRightVersion() async throws {
        var song = Track(title:"Самолёт",artist:"First, Second")
        song.duration = 180
        var requests = [[String]]()
        let sheet = try await LRCLib.search(song) { req in
            let query = URLComponents(url:try XCTUnwrap(req.url),resolvingAgainstBaseURL:false)?.queryItems ?? []
            requests.append(query.map { $0.name + "=" + ($0.value ?? "") })
            if requests.count < 3 { return Data("[]".utf8) }
            return Data("""
            [{"trackName":"Самолет","artistName":"Somebody","duration":180,"instrumental":false,"syncedLyrics":"[00:02.30] Wrong"},
             {"trackName":"Самолет (Live)","artistName":"Second & First","duration":180,"instrumental":false,"syncedLyrics":"[00:02.30] Live"},
             {"trackName":"Самолет","artistName":"Second","duration":180,"instrumental":false,"plainLyrics":"Plain"},
             {"trackName":"Самолет","artistName":"Second feat. First","duration":180,"instrumental":false,"syncedLyrics":"[00:02.30] Both"}]
            """.utf8)
        }
        XCTAssertEqual(requests,[["track_name=Самолёт","artist_name=First"],["q=First Самолёт"],["track_name=Самолёт"]])
        XCTAssertTrue(sheet.timed)
        XCTAssertEqual(sheet.lines.first?.text,"Both")
    }

    func testPhoneAccessExcludesProtectedAndCloudAssets() {
        let url = URL(string:"ipod-library://item/item.m4a?id=42")
        XCTAssertTrue(PhoneMusic.allowed(url,cloud:false,protected:false))
        XCTAssertFalse(PhoneMusic.allowed(url,cloud:true,protected:false))
        XCTAssertFalse(PhoneMusic.allowed(url,cloud:false,protected:true))
        XCTAssertFalse(PhoneMusic.allowed(nil,cloud:false,protected:false))
        XCTAssertFalse(PhoneMusic.allowed(URL(string:"https://example.org/song"),cloud:false,protected:false))
    }

    func testDeviceRescanDoesNotDuplicateOrClaimMissingLossless() throws {
        var state = LibraryState()
        var track = Track(id:"phone-42",title:"A",artist:"B")
        track.deviceSongID = 42
        PhoneMusic.merge([track,track],into:&state)
        state.likes.insert(track.id)
        state.tracks[track.id]?.audio = AudioInfo(codec:"ALAC",verified:true)
        state = try JSONDecoder().decode(LibraryState.self,from:JSONEncoder().encode(state))
        PhoneMusic.merge([track],into:&state)
        XCTAssertEqual(state.order,["phone-42"])
        XCTAssertTrue(state.tracks[track.id]?.audio.lossless == true)
        XCTAssertEqual(state.tracks[track.id]?.deviceSongID,42)
        PhoneMusic.merge([],into:&state)
        XCTAssertFalse(state.tracks[track.id]?.local == true)
        XCTAssertFalse(state.tracks[track.id]?.audio.lossless == true)
        XCTAssertTrue(state.likes.contains(track.id))
    }
    func testAlternateProviderUsesOnlyArtistAndTitle() async throws {
        var song = Track(title:"Ніч & День",artist:"Artist / Duo")
        song.album = "hiddenAlbum"
        let sheet = try await LRCLib.alternateLyrics(song) { req in
            let url = try XCTUnwrap(req.url)
            XCTAssertEqual(url.host,"api.lyrics.ovh")
            XCTAssertNil(url.query)
            XCTAssertFalse(url.absoluteString.contains("hiddenAlbum"))
            XCTAssertTrue(url.absoluteString.contains("%2F"))
            let response = try XCTUnwrap(HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:nil))
            return (Data(#"{"lyrics":"Тестовий рядок"}"#.utf8),response)
        }
        XCTAssertEqual(sheet.source,.ovh)
        XCTAssertFalse(sheet.timed)
        XCTAssertEqual(sheet.lines.first?.text,"Тестовий рядок")
        do {
            _ = try await LRCLib.alternateLyrics(song) { req in
                let url = try XCTUnwrap(req.url)
                return (Data(),try XCTUnwrap(HTTPURLResponse(url:url,statusCode:404,httpVersion:nil,headerFields:nil)))
            }
            XCTFail("No lyrics returned")
        } catch { XCTAssertEqual(error as? LyricsIssue,.notFound) }
    }

    func testWordTimingsAndSafeLineFallback() throws {
        let sheet = try LyricSheet("""
            [offset:+125]
            [00:01.00]<00:01.000>Тиха <00:01.500>вода<00:03.050>
            [00:03.10]<00:03.500>Крок <00:03.250>назад
            [00:05]Звичайний рядок
            """,source:.imported)
        XCTAssertEqual(sheet.lines[0].text,"Тиха вода")
        XCTAssertEqual(sheet.lines[0].words.map(\.time),[0.875,1.375])
        XCTAssertEqual(sheet.lines[0].words.map(\.text),["Тиха ","вода"])
        XCTAssertEqual(sheet.lines[1].text,"Крок назад")
        XCTAssertTrue(sheet.lines[1].words.isEmpty)
        XCTAssertTrue(sheet.lines[2].words.isEmpty)
    }

    func testOffsetRepeatedLinesBreaksAndScrubbing() throws {
        let lrc = """
        [ti:Orbit]
        [00:01.50][0:05.5] Лінія
        [00:02.701] <00:02.701>Пульс
        [00:02.701] Відлуння
        [00:04]
        [offset:+250]
        """
        let sheet = try LyricSheet(lrc, source: .imported)
        XCTAssertEqual(sheet.lines.map(\.text), ["Лінія", "Пульс\nВідлуння", "", "Лінія"])
        XCTAssertEqual(sheet.lines.compactMap(\.time), [1.25, 2.451, 3.75, 5.25])
        XCTAssertNil(sheet.active(at: 1.24))
        XCTAssertEqual(sheet.active(at: 1.25), 0)
        XCTAssertEqual(sheet.active(at: 9.0), 3)
        XCTAssertEqual(sheet.active(at: 3.75), 2)
        XCTAssertEqual(sheet.active(at: 2.451), 1)
        XCTAssertNil(sheet.active(at: .nan))
        let delayed = try LyricSheet("[offset:-500]\n[01:23:70] Пульс", source: .embedded)
        XCTAssertEqual(delayed.lines[0].time, 84.2)
    }

    func testPlainTextHasNoFakeTiming() throws {
        let plain = try LyricSheet("\u{FEFF} [Куплет]\r\nРядок\r\n\r\nЩе рядок", source: .embedded)
        XCTAssertFalse(plain.timed)
        XCTAssertEqual(plain.lines.map(\.text), ["[Куплет]", "Рядок", "Ще рядок"])
        XCTAssertNil(plain.active(at: 42))
        XCTAssertThrowsError(try LyricSheet("\n[ar:Artist]\n[00:02]", source: .imported))
        XCTAssertThrowsError(try LyricSheet(String(repeating: "a", count: LyricSheet.maxBytes + 1), source: .imported))
    }

    func testRequestSendsOnlyPublicMetadataAndRejectsBadMatches() throws {
        var item = Track(id: "private-id", title: "ніч + день & дощ", artist: "A/B")
        item.fileName = "private-path.flac"
        item.remoteID = "private-scope"
        item.duration = 165.1
        item.album = "Місто #1"
        let request = try LRCLib.request(for: item)
        let url = try XCTUnwrap(request.url)
        XCTAssertEqual(url.host, "lrclib.net")
        XCTAssertEqual(url.path, "/api/get")
        XCTAssertFalse(url.absoluteString.contains("private"))
        XCTAssertFalse(url.absoluteString.contains("+"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let fields = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(Set(fields.map(\.name)), Set(["artist_name", "track_name", "duration", "album_name"]))
        XCTAssertEqual(fields.first(where: { $0.name == "track_name" })?.value, item.title)
        XCTAssertEqual(fields.first(where: { $0.name == "duration" })?.value, "165")
        let response = Data("""
        {"trackName":"Ніч + день & дощ","artistName":"A/B","duration":165,
         "instrumental":false,"plainLyrics":"Plain","syncedLyrics":"[00:01.00] Synced"}
        """.utf8)
        let match = try LRCLib.decode(response, for: item)
        XCTAssertTrue(match.timed)
        XCTAssertEqual(match.lines.first?.text, "Synced")
        item.duration = 178
        XCTAssertTrue(try LRCLib.decode(response, for: item).approximate)
        item.duration = 165
        item.artist = "C/D"
        XCTAssertThrowsError(try LRCLib.decode(response, for: item))
    }

    func testPlainResponseAndInstrumentalRecord() throws {
        let item = Track(title: "Orbit", artist: "Luno")
        let data = Data("""
        {"trackName":"Orbit","artistName":"Luno","duration":120,"instrumental":false,
         "plainLyrics":"Plain","syncedLyrics":null}
        """.utf8)
        XCTAssertFalse(try LRCLib.decode(data, for: item).timed)
        let instrumental = Data("""
        {"trackName":"Orbit","artistName":"Luno","duration":120,"instrumental":true}
        """.utf8)
        XCTAssertThrowsError(try LRCLib.decode(instrumental, for: item)) { error in
            XCTAssertEqual(error as? LyricsIssue, .instrumental)
        }
    }

    func testSearchPrefersMatchingTimedLyrics() async throws {
        var item = Track(title: "Orbit", artist: "Luno")
        item.duration = 145
        let records = Data("""
        [
          {"trackName":"Orbit (live)","artistName":"Luno","duration":145,"instrumental":false,"syncedLyrics":"[00:02.00] Live"},
          {"trackName":"Orbit","artistName":"Luna","duration":145,"instrumental":false,"syncedLyrics":"[00:02.00] Another artist"},
          {"trackName":"Orbit","artistName":"Luno","duration":151,"instrumental":false,"syncedLyrics":"[00:02.00] Longer"},
          {"trackName":"Orbit","artistName":"Luno","duration":145,"instrumental":false,"plainLyrics":"Plain"},
          {"trackName":"ORBIT","artistName":"Luno","duration":147,"instrumental":false,"syncedLyrics":"[00:02.00] Match"}
        ]
        """.utf8)
        var paths: [String] = []
        let match = try await LRCLib.search(item) { request in
            paths.append(try XCTUnwrap(request.url).path)
            return records
        }
        XCTAssertEqual(paths, ["/api/search"])
        XCTAssertTrue(match.timed)
        XCTAssertFalse(match.approximate)
        XCTAssertEqual(match.lines.first?.text, "Match")
        item.duration = 158
        XCTAssertTrue(try LRCLib.decode(records, for: item, search: true).approximate)
    }

    func testSmallRecordIsAskedAgainWithoutLengthAndNetworkFailuresDoNotRetry() async throws {
        var item = Track(title: "Orbit", artist: "Luno, Guest")
        item.album = "Night"
        item.duration = 145
        let record = Data(#"{"trackName":"Orbit","artistName":"Luno","duration":150,"instrumental":false,"syncedLyrics":"[00:02.00] Match"}"#.utf8)
        var asked: [[String]] = []
        let match = try await LRCLib.direct(item) { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/api/get")
            asked.append(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map { $0.name + "=" + ($0.value ?? "") } ?? [])
            if asked.count == 1 { throw LyricsIssue.notFound }
            return record
        }
        XCTAssertEqual(asked, [["track_name=Orbit", "artist_name=Luno", "duration=145"], ["track_name=Orbit", "artist_name=Luno"]])
        XCTAssertTrue(match.timed && match.approximate)
        var count = 0
        do {
            _ = try await LRCLib.direct(item) { _ in count += 1; throw URLError(.timedOut) }
            XCTFail("Network errors should be reported")
        } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
        XCTAssertEqual(count, 1)
    }

    func testLocalImportSurvivesReloadAndInvalidReplacement() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = MediaStore(root: base)
        try store.prepare()
        defer { try? FileManager.default.removeItem(at: base) }
        let item = Track(id: "../test/id", title: "Local", artist: "Luno")
        let file = base.appendingPathComponent("track.lrc")
        try Data("[00:02.00] Світанок".utf8).write(to: file)
        let imported = try await store.importLyrics(from: file, for: item.id)
        XCTAssertEqual(imported.source, .imported)
        XCTAssertEqual(store.importedLyricsURL(for: item.id).deletingLastPathComponent().path, base.path)
        try Data().write(to: file)
        do {
            _ = try await store.importLyrics(from: file, for: item.id)
            XCTFail("An empty replacement must not overwrite a valid file")
        } catch {}
        let reloaded = await MediaStore(root: base).localLyrics(for: item)
        XCTAssertEqual(reloaded?.lines.first?.text, "Світанок")
        let other = await store.localLyrics(for: Track(title: item.title, artist: item.artist))
        XCTAssertNil(other)
    }
}
