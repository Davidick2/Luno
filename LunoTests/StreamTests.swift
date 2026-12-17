import Foundation
import XCTest
@testable import Luno

final class StreamTests: XCTestCase {
    private var song: [String: Any] {
        [
            "id": "Tz4Ab", "title": " Sunset ", "user": ["name": "Luno Trio"],
            "duration": 151, "album_backlink": ["playlist_name": "Evening"],
            "permalink": "/luno-trio/sunset",
            "access": ["stream": true, "download": true],
            "is_streamable": true, "is_stream_gated": false, "is_delete": false,
            "is_unlisted": false, "is_available": true, "stream_conditions": NSNull(),
            "allowed_api_keys": NSNull(),
            "artwork": [
                "480x480": "https://audius-01.staked.cloud/content/art/480x480.jpg",
                "1000x1000": "https://audius-01.staked.cloud/content/art/1000x1000.jpg",
                "mirrors": ["https://v.monophonic.digital"]
            ] as [String: Any],
            "stream": [
                "url": "https://val003.open-audio-validator.com/tracks/cidstream/demo?signature=temp%2Bfixture",
                "mirrors": ["https://audius-03.staked.cloud", "https://staked.cloud.invalid", "http://localhost"]
            ] as [String: Any]
        ]
    }

    private func response(_ payload: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["data": payload])
    }

    @MainActor func testIncompleteAndUnexpectedDownloads() throws {
        let url = try XCTUnwrap(URL(string:"https://music.invalid/file.aac"))
        XCTAssertTrue(DirectAudio.accepts(url))
        XCTAssertFalse(DirectAudio.accepts(try XCTUnwrap(URL(string:"https://secret@music.invalid/file.aac"))))
        func reply(_ code:Int, _ type:String) throws -> HTTPURLResponse {
            try XCTUnwrap(HTTPURLResponse(url:url,statusCode:code,httpVersion:"HTTP/1.1",
                                         headerFields:["Content-Length":"2048","Content-Type":type]))
        }
        XCTAssertFalse(StreamCatalog.completeAudio(try reply(206,"audio/flac"),bytes:2048))
        XCTAssertFalse(StreamCatalog.completeAudio(try reply(200,"audio/aac"),bytes:1024))
        XCTAssertFalse(StreamCatalog.completeAudio(try reply(200,"text/html"),bytes:2048))
        XCTAssertFalse(StreamCatalog.completeAudio(try reply(200,"application/json"),bytes:2048))
        XCTAssertTrue(StreamCatalog.completeAudio(try reply(200,"audio/aac"),bytes:2048))
    }

    func testPermissionRequiredForOffline() throws {
        var entry = song
        entry["is_downloadable"] = true
        entry["is_download_gated"] = false
        XCTAssertEqual(try StreamCatalog.decodePage(response([entry])).first?.canDownload,true)
        entry["is_download_gated"] = true
        XCTAssertEqual(try StreamCatalog.decodePage(response([entry])).first?.canDownload,false)
        entry["is_download_gated"] = false
        entry["access"] = ["stream":true,"download":false]
        XCTAssertEqual(try StreamCatalog.decodePage(response([entry])).first?.canDownload,false)
    }

    func testSearchEscapesQueryAndGenres() throws {
        let query = "Танці & A+B / remix?#"
        let url = try StreamCatalog.pageURL(query: query, genre: nil)
        XCTAssertEqual(url.host, "api.audius.co")
        XCTAssertEqual(url.path, "/v1/tracks/search")
        let fields = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(fields.first { $0.name == "query" }?.value, query)
        XCTAssertTrue(url.absoluteString.contains("%2B"))
        let weekly = try StreamCatalog.pageURL(query: nil, genre: "R&B/Soul")
        XCTAssertEqual(weekly.path, "/v1/tracks/trending")
        let items = URLComponents(url: weekly, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(items?.first { $0.name == "genre" }?.value, "R&B/Soul")
        XCTAssertEqual(items?.first { $0.name == "time" }?.value, "week")
    }

    func testResultsAreStableAndContainNoPlaybackGrants() throws {
        let tracks = try StreamCatalog.decodePage(response([song, ["malformed": true], song]))
        XCTAssertEqual(tracks.count, 1)
        let track = try XCTUnwrap(tracks.first)
        XCTAssertEqual(track.id, "audius-Tz4Ab")
        XCTAssertEqual(track.source, "Audius")
        XCTAssertEqual(track.title, "Sunset")
        XCTAssertEqual(track.artist, "Luno Trio")
        XCTAssertEqual(track.album, "Evening")
        XCTAssertEqual(track.duration, 151)
        XCTAssertEqual(track.artworkURL?.lastPathComponent, "1000x1000.jpg")
        XCTAssertEqual(track.webURL?.absoluteString, "https://audius.co/luno-trio/sunset")
        XCTAssertTrue(track.isPublicStream)
        XCTAssertFalse(track.local || track.canDownload || track.audio.lossless)
        let saved = try JSONEncoder().encode(track)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("signature"))
        XCTAssertEqual(try JSONDecoder().decode(Track.self, from: saved), track)
    }

    func testSearchAndPlaybackRecheckPublicAccess() throws {
        let restrictions: [(String, Any)] = [
            ("is_stream_gated", true), ("is_available", false), ("is_unlisted", true),
            ("is_delete", true), ("access", ["stream": false]), ("access", NSNull()),
            ("is_streamable", false), ("allowed_api_keys", ["private"]),
            ("stream_conditions", ["follow": true]), ("duration", 0), ("id", "../stream")
        ]
        for (key, value) in restrictions {
            var changed = song
            changed[key] = value
            XCTAssertTrue(try StreamCatalog.decodePage(response([changed])).isEmpty, key)
            XCTAssertThrowsError(try StreamCatalog.playbackCandidates(response(changed), expectedID: "Tz4Ab"), key)
        }
        XCTAssertThrowsError(try StreamCatalog.playbackCandidates(response(song), expectedID: "other"))
    }

    func testUsesAdvertisedHTTPSMirrorsAndOnlyPublicMetadata() throws {
        let urls = try StreamCatalog.playbackCandidates(response(song), expectedID: "Tz4Ab")
        XCTAssertEqual(urls.compactMap(\.host), ["val003.open-audio-validator.com", "audius-03.staked.cloud"])
        XCTAssertTrue(urls.allSatisfy { $0.path == "/tracks/cidstream/demo" && $0.query == "signature=temp%2Bfixture" })
        var changed = song
        changed["stream"] = ["url": "https://unrelated.invalid/tracks/cidstream/new"]
        changed["artwork"] = ["1000x1000": "https://audius.co@localhost/content/art/1000x1000.jpg"]
        changed["permalink"] = "//unrelated.invalid"
        let fallback = try StreamCatalog.playbackCandidates(response(changed), expectedID: "Tz4Ab")
        XCTAssertEqual(fallback.first?.host, "api.audius.co")
        XCTAssertEqual(fallback.first?.path, "/v1/tracks/Tz4Ab/stream")
        let track = try XCTUnwrap(StreamCatalog.decodePage(response([changed])).first)
        XCTAssertNil(track.artworkURL)
        XCTAssertNil(track.webURL)
    }
}
