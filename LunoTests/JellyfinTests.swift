import AVFoundation
import Foundation
import XCTest
@testable import Luno

final class JellyfinTests: XCTestCase {
    func testAddressAndRanges() throws {
        let url = try JellyfinClient.normalizedServer("  https://media.invalid:8920/base/ ")
        XCTAssertEqual(url.absoluteString, "https://media.invalid:8920/base")
        for invalid in ["http://media.invalid", "https://name:pw@media.invalid",
                        "https://media.invalid?key=x", "https://media.invalid/#somewhere"] {
            XCTAssertThrowsError(try JellyfinClient.normalizedServer(invalid))
        }
        let parsed = try XCTUnwrap(JellyfinContentRange("bytes 123-456/900"))
        XCTAssertEqual(parsed.start, 123)
        XCTAssertEqual(parsed.end, 456)
        XCTAssertEqual(parsed.total, 900)
        for invalid in ["bytes 1-5/5", "bytes 7-2/9", "bytes 0-3/*", "bytes -2-3/7", "bytes */0"] {
            XCTAssertNil(JellyfinContentRange(invalid))
        }
    }

    private func signedIn() async throws -> JellyfinClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TestJellyfinServer.self]
        let client = JellyfinClient(transport: config)
        let profile = try await client.login(server: "https://media.invalid/base/", username: "test", password: "example")
        XCTAssertEqual(profile.username, "test")
        XCTAssertTrue(profile.canDownload)
        return client
    }

    func testPrivateScanPagesAndScope() async throws {
        let client = try await signedIn()
        let account = await client.account()
        let scope = try XCTUnwrap(account?.scope)
        let keys:Set<String> = [SongIndex.recordingKey("Artist","Track")]
        let matches = try await client.scanRecordings(scope:scope,keys:keys)
        XCTAssertEqual(matches.count,1)
        XCTAssertEqual(matches.first?.audio.codec,"FLAC")
        XCTAssertEqual(matches.first?.audio.lossless,false)
        do {
            _ = try await client.scanRecordings(scope:"unrelated",keys:keys)
            XCTFail("Foreign scope")
        } catch JellyfinError.differentAccount {}
    }

    func testSearchAndAccountIsolation() async throws {
        let client = try await signedIn()
        let songs = try await client.search("A+B & C")
        XCTAssertEqual(songs.map(\.codec), ["flac", "alac", "alac"])
        XCTAssertTrue(songs.allSatisfy { !Track($0).audio.lossless })
        XCTAssertEqual(songs.map(\.fileExtension), ["flac", "m4a", "m4a"])
        XCTAssertEqual(songs.map(\.canDownload), [true, false, false])
        let first = try XCTUnwrap(songs.first)
        let account = await client.account()
        let scope = try XCTUnwrap(account?.scope)
        XCTAssertFalse(scope.isEmpty)
        XCTAssertTrue(first.id.hasPrefix(scope))
        XCTAssertEqual(first.duration, 2)
        XCTAssertEqual(first.sampleRate, 44_100)
        XCTAssertEqual(first.bitDepth, 16)
        do {
            _ = try await client.stream(for: String(repeating: "f", count: 64), fileExtension: "flac")
            XCTFail("An item from another account must not resolve.")
        } catch let error as JellyfinError {
            XCTAssertEqual(error, .differentAccount)
        }
        await client.logout()
        let current = await client.account()
        XCTAssertNil(current)
        do {
            _ = try await client.stream(for: first.id, fileExtension: first.fileExtension)
            XCTFail("Logged-out playback must not contact the server.")
        } catch let error as JellyfinError {
            XCTAssertEqual(error, .signedOut)
        }
    }

    func testRevokedDownloadPermission() async throws {
        let client = try await signedIn()
        let songs = try await client.search("")
        let first = try XCTUnwrap(songs.first)
        XCTAssertTrue(first.canDownload)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".flac")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            try await client.download(id: first.id, to: file)
            XCTFail("A fresh server policy must override cached permission.")
        } catch let error as JellyfinError {
            XCTAssertEqual(error, .downloadDenied)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testStaticAudioRangesInAVFoundation() async throws {
        let client = try await signedIn()
        let songs = try await client.search("")
        XCTAssertEqual(songs.count, 3)
        // The third M4A is deliberately mislabeled as ALAC by the server.
        for (song, expected) in zip(songs, ["FLAC", "ALAC", "AAC"]) {
            let stream = try await client.stream(for: song.id, fileExtension: song.fileExtension)
            XCTAssertNil(stream.asset.url.query)
            XCTAssertEqual(stream.asset.url.scheme, "luno-jellyfin")
            let playable = try await stream.asset.load(.isPlayable)
            let audio = try await MediaStore.probe(stream.asset)
            XCTAssertTrue(playable)
            XCTAssertEqual(audio?.codec, expected)
            XCTAssertEqual(audio?.lossless, expected != "AAC")
            XCTAssertEqual(audio?.rate, 44_100)
            withExtendedLifetime(stream) {}
        }
    }
}

// Synchronous protocol fixture. No network, Keychain reads or real user account.
private final class TestJellyfinServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host == "media.invalid",
              !url.absoluteString.contains("fixture-session"),
              let auth = request.value(forHTTPHeaderField: "Authorization"),
              auth.hasPrefix("MediaBrowser Client=\"Luno\"") else { return fail() }
        if url.path == "/base/Users/AuthenticateByName", request.httpMethod == "POST" {
            return send(url, json: """
            {"AccessToken":"fixture-session","User":{"Name":"test","Id":"12345678901234567890123456789012",
            "Policy":{"EnableContentDownloading":true}}}
            """)
        }
        guard auth.contains("Token=\"fixture-session\"") else { return fail() }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ key: String) -> String? { query.first { $0.name == key }?.value }
        switch url.path {
        case "/base/Items":
            if value("sortBy") == "SortName" {
                guard value("searchTerm") == nil, let offset = value("startIndex"),
                      ["0","1"].contains(offset) else { return fail() }
                let id = String(repeating:offset == "0" ? "a" : "b",count:32)
                let codec = offset == "0" ? "mp3" : "flac"
                send(url,json:"""
                {"TotalRecordCount":2,"Items":[{"Name":"Track","Id":"\(id)","Artists":["Artist"],
                "MediaStreams":[{"Type":"Audio","Codec":"\(codec)"}]}]}
                """)
                return
            }
            guard value("includeItemTypes") == "Audio",
                  value("searchTerm") == "A+B & C" || value("sortBy") == "DateCreated" else { return fail() }
            send(url, json: """
            {"Items":[
            {"Name":"Pulse","Id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","RunTimeTicks":20000000,
            "Container":"flac","CanDownload":true,"MediaStreams":[{"Type":"Audio","Codec":"flac","BitDepth":16,"SampleRate":44100}]},
            {"Name":"Coast","Id":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","CanDownload":false,
            "MediaSources":[{"Container":"m4a","MediaStreams":[{"Type":"Audio","Codec":"alac"}]}]},
            {"Name":"Lossy","Id":"cccccccccccccccccccccccccccccccc","Container":"m4a","MediaStreams":[{"Type":"Audio","Codec":"alac"}]}
            ]}
            """)
        case "/base/Users/Me":
            send(url, json: """
            {"Id":"12345678901234567890123456789012","Policy":{"EnableContentDownloading":false}}
            """)
        case "/base/Sessions/Logout":
            send(url, json: "{}")
        case "/base/Audio/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/stream",
             "/base/Audio/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/stream",
             "/base/Audio/cccccccccccccccccccccccccccccccc/stream":
            guard value("static") == "true", query.count == 1 else { return fail() }
            sendAudio(url, flac: url.path.contains("/Audio/aaa"))
        default:
            fail()
        }
    }

    private func sendAudio(_ url: URL, flac: Bool) {
        let bundle = Bundle(for: JellyfinTests.self)
        let file = flac ? "Pulse" : (url.path.contains("/Audio/bbb") ? "Coast" : "Lossy")
        guard let fixture = bundle.url(forResource: file, withExtension: flac ? "flac" : "m4a"),
              let bytes = try? Data(contentsOf: fixture),
              let range = request.value(forHTTPHeaderField: "Range"), range.hasPrefix("bytes=") else { return fail() }
        let limits = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard limits.count == 2, let first = Int(limits[0]), bytes.indices.contains(first) else { return fail() }
        let last = min(Int(limits[1]) ?? Int.max, bytes.count - 1)
        guard last >= first else { return fail() }
        let data = bytes.subdata(in: first..<(last + 1))
        send(url, status: 206, data: data, headers: [
            "Content-Type": flac ? "audio/flac" : "audio/mp4",
            "Accept-Ranges": "bytes", "Content-Length": String(data.count),
            "Content-Range": "bytes \(first)-\(last)/\(bytes.count)"
        ])
    }

    private func send(_ url: URL, json: String) {
        send(url, status: 200, data: Data(json.utf8), headers: ["Content-Type": "application/json"])
    }

    private func send(_ url: URL, status: Int, data: Data, headers: [String: String]) {
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                             headerFields: headers) else { return fail() }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func fail() {
        client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
    }
}
