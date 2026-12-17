import AVFoundation
import CryptoKit
import XCTest
@testable import Luno

final class SubsonicTests: XCTestCase {
    private func makeClient() -> SubsonicClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SubsonicFixture.self]
        return SubsonicClient(transport:config)
    }

    private func signedIn(_ user: String = "user+demo") async throws -> SubsonicClient {
        let client = makeClient()
        _ = try await client.login(server:"https://test.invalid/base/",username:user,password:"sample-pass",remember:false)
        return client
    }

    func testLoginGuardsAndPermissions() async throws {
        let client = makeClient()
        do {
            _ = try await client.login(server:"http://test.invalid",username:"u",password:"x",remember:false)
            XCTFail("HTTP accepted")
        } catch JellyfinError.address {}
        do {
            _ = try await signedIn("blocked")
            XCTFail("Streaming denied")
        } catch SubsonicIssue.noStream {}
        let restricted = try await signedIn("limited")
        let rows = try await restricted.search("")
        XCTAssertEqual(rows.count,2)
        XCTAssertTrue(rows.allSatisfy { !$0.canDownload })
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let id = try XCTUnwrap(rows.first?.remoteID)
        do {
            try await restricted.download(id:id,to:url)
            XCTFail("Should not download")
        } catch SubsonicIssue.permissions {}
        XCTAssertFalse(FileManager.default.fileExists(atPath:url.path))
    }

    func testSearchIDIsolationAndPaging() async throws {
        let client = try await signedIn()
        let rows = try await client.search("A+B & C")
        XCTAssertEqual(rows.map(\.title),["Pulse","Coast"])
        let a = try XCTUnwrap(rows.first)
        XCTAssertTrue(a.isSubsonic && a.canDownload)
        XCTAssertFalse(a.isPublicStream || a.local || a.audio.lossless)
        XCTAssertEqual(a.source,"Мій сервер")
        XCTAssertEqual(rows.last?.audio.codec,"")
        XCTAssertEqual(rows.last?.trackNumber,2)
        let data = String(decoding:try JSONEncoder().encode(rows),as:UTF8.self)
        for value in ["sample-pass","user+demo","test.invalid","?t=","/rest/"] {
            XCTAssertFalse(data.contains(value))
        }
        let profile = await client.account()
        let keys = [SongIndex.recordingKey("Artist","Coast")]
        let matches = try await client.scanRecordings(scope:try XCTUnwrap(profile?.scope),keys:Set(keys))
        XCTAssertEqual(matches.map(\.title),["Coast"])
        let id = try XCTUnwrap(a.remoteID)
        _ = try await client.login(server:"https://test.invalid/base",username:"other",password:"sample-pass",remember:false)
        do {
            _ = try await client.stream(for:id,fileExtension:"flac")
            XCTFail("Different user accepted")
        } catch SubsonicIssue.account {}
        try await client.logout()
        do {
            _ = try await client.search("")
            XCTFail("Still signed in")
        } catch SubsonicIssue.account {}
    }

    /// The whole list of the server is read once, kept without any login data and survives a restart.
    @MainActor func testTheServerCatalogueIsSynchronized() async throws {
        let client = try await signedIn(), profile = await client.account(), scope = try XCTUnwrap(profile?.scope)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at:file) }
        let index = ServerIndex(file:file,client:client)
        index.attach(scope)
        XCTAssertTrue(index.old)
        await index.load()
        XCTAssertNil(index.problem)
        XCTAssertEqual(index.tracks.map(\.title),["Pulse","Coast"])
        XCTAssertFalse(index.old)
        func song(_ title: String,_ seconds: Double) -> SongReference {
            SongReference(title:title,artist:"Artist",link:"https://example.invalid",suffix:-1,durationMS:Int(seconds * 1000))
        }
        XCTAssertEqual(index.match(song("Pulse",2))?.ext,"flac")
        XCTAssertNil(index.match(song("Pulse",200)),"Another length is another recording")
        XCTAssertNil(index.match(song("Pulse (Remix)",2)))
        let saved = String(decoding:try Data(contentsOf:file),as:UTF8.self)
        for secret in ["sample-pass","user+demo","test.invalid"] { XCTAssertFalse(saved.contains(secret)) }
        let again = ServerIndex(file:file,client:client)
        again.attach(scope)
        XCTAssertEqual(again.tracks.count,2)
        // The computer is asleep: the list stays and the reason is shown.
        try await client.logout()
        await again.load()
        XCTAssertNotNil(again.problem)
        XCTAssertEqual(again.tracks.count,2)
        again.rest()
        XCTAssertNil(again.match(song("Pulse",2)))
        again.attach("sub:other:")
        XCTAssertTrue(again.tracks.isEmpty,"Another account never sees this list")
        index.attach(nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
        let provider = NavidromeProvider(client)
        var foreign = Track(title:"A",artist:"B")
        XCTAssertFalse(provider.owns(foreign))
        foreign.remoteID = "sub:x:1"
        XCTAssertTrue(provider.owns(foreign))
        do { _ = try await provider.stream(foreign); XCTFail("An address with a login must not leave the loader") } catch MediaIssue.unsupported {}
    }

    func testServerLyricsAndByteRanges() async throws {
        let client = try await signedIn()
        let rows = try await client.search("")
        let id = try XCTUnwrap(rows.first?.remoteID)
        let sheet = try await client.lyrics(for:id)
        XCTAssertTrue(sheet.timed)
        XCTAssertEqual(sheet.source,.subsonic)
        XCTAssertEqual(sheet.lines.first?.text,"Місто")
        XCTAssertEqual(try XCTUnwrap(sheet.lines.last?.time),1.25,accuracy:0.001)
        let stream = try await client.stream(for:id,fileExtension:"flac")
        XCTAssertNil(stream.asset.url.query)
        XCTAssertFalse(stream.asset.url.absoluteString.contains("test.invalid"))
        let playable = try await stream.asset.load(.isPlayable)
        XCTAssertTrue(playable)
        let info = try await MediaStore.probe(stream.asset)
        XCTAssertEqual(info?.codec,"FLAC")
        XCTAssertEqual(info?.lossless,true)
        withExtendedLifetime(stream) {}
    }

    @MainActor
    func testOriginalDownloadThenOfflineReopen() async throws {
        let client = try await signedIn()
        let songs = try await client.search("")
        let song = try XCTUnwrap(songs.first)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = MediaStore(root:root)
        try store.prepare()
        defer { try? FileManager.default.removeItem(at:root) }
        let destination = try store.destination(ext:song.ext)
        try await client.download(id:try XCTUnwrap(song.remoteID),to:destination)
        let verified = try await store.inspect(destination,base:song)
        XCTAssertTrue(verified.audio.lossless)
        let source = try XCTUnwrap(Bundle(for:SubsonicTests.self).url(forResource:"Pulse",withExtension:"flac"))
        XCTAssertEqual(try Data(contentsOf:source),try Data(contentsOf:destination))
        try await client.logout()
        var state = LibraryState()
        state.offline = true
        state.add(verified)
        state.queue.replace([verified.id],start:0)
        try store.save(state)
        let model = AppModel(store:store,monitorNetwork:false,systemControls:false)
        defer { model.engine.reset() }
        XCTAssertFalse(model.online)
        XCTAssertTrue(model.playable(verified))
        XCTAssertFalse(model.playable(song))
        model.command(.play)
        for _ in 0..<160 {
            if model.engine.time > 0.1 { break }
            try await Task.sleep(for:.milliseconds(25))
        }
        XCTAssertGreaterThan(model.engine.time,0.1)
        XCTAssertNil(model.notice)
    }
}

private final class SubsonicFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    private func fail() { client?.urlProtocol(self,didFailWithError:URLError(.badServerResponse)) }

    override func startLoading() {
        guard let url = request.url, url.host == "test.invalid", url.scheme == "https",
              url.path.hasPrefix("/base/rest/"), !url.absoluteString.contains("sample-pass"),
              let params = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems else { return fail() }
        func p(_ key:String) -> String? { params.first { $0.name == key }?.value }
        guard let user = p("u"), let salt = p("s"), salt.count >= 6, p("p") == nil, p("v") == "1.13.0",
              p("t") == Insecure.MD5.hash(data:Data(("sample-pass"+salt).utf8)).map({String(format:"%02x",$0)}).joined()
        else { return fail() }
        var body: [String:Any] = ["status":"ok"]
        switch url.lastPathComponent {
        case "ping.view": break
        case "getUser.view":
            guard p("username") == user else { return fail() }
            body["user"] = ["username":user,"downloadRole":user == "limited" ? "false" : "true","streamRole":user != "blocked"] as [String:Any]
        case "search3.view":
            guard p("query") == "" || p("query") == "A+B & C", p("albumCount") == "0",
                  p("artistCount") == "0", let offset = p("songOffset"), ["0","4"].contains(offset) else { return fail() }
            let rows: [[String:Any]] = [
                ["id":"private+id/7","title":"Pulse","artist":"Artist","suffix":"flac","duration":2,"coverArt":"cover"],
                ["id":"private+id/7","title":"Duplicate","suffix":"flac"],
                ["id":9,"title":"Video","suffix":"mp4","isVideo":true],
                ["id":12,"title":"Coast","artist":"Artist","suffix":"m4a","bitRate":128,"track":2]
            ]
            body["searchResult3"] = ["song":offset == "0" ? rows : []]
        case "getLyricsBySongId.view":
            let line: [[String:Any]] = [["start":250,"value":"Місто"],["start":1500,"value":"Море"]]
            let synced: [String:Any] = ["synced":true,"offset":250,"line":line]
            body["lyricsList"] = ["structuredLyrics":[synced]]
        case "stream.view","download.view":
            guard p("id") == "private+id/7", let source = Bundle(for:SubsonicTests.self).url(forResource:"Pulse",withExtension:"flac"),
                  let bytes = try? Data(contentsOf:source) else { return fail() }
            if url.lastPathComponent == "download.view" {
                guard user == "user+demo", p("format") == nil else { return fail() }
                return send(url,data:bytes,headers:["Content-Type":"audio/flac"])
            }
            guard p("format") == "raw", let range = request.value(forHTTPHeaderField:"Range"), range.hasPrefix("bytes=")
            else { return fail() }
            let limits = range.dropFirst(6).split(separator:"-",omittingEmptySubsequences:false)
            guard limits.count == 2, let start = Int(limits[0]), bytes.indices.contains(start) else { return fail() }
            let end = min(Int(limits[1]) ?? Int.max,bytes.count-1)
            guard end >= start else { return fail() }
            return send(url,status:206,data:bytes.subdata(in:start..<(end+1)),
                        headers:["Content-Type":"audio/flac","Accept-Ranges":"bytes","Content-Range":"bytes \(start)-\(end)/\(bytes.count)"])
        default: return fail()
        }
        guard let data = try? JSONSerialization.data(withJSONObject:["subsonic-response":body]) else { return fail() }
        send(url,data:data,headers:["Content-Type":"application/json"])
    }
    private func send(_ url:URL,status:Int = 200,data:Data,headers:[String:String]) {
        var fields = headers
        fields["Content-Length"] = String(data.count)
        guard let response = HTTPURLResponse(url:url,statusCode:status,httpVersion:"HTTP/1.1",headerFields:fields) else { return fail() }
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:data)
        client?.urlProtocolDidFinishLoading(self)
    }
}
