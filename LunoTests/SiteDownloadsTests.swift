import Foundation
import XCTest
@testable import Luno

/// Files that the listener downloads with a site's own button.
final class SiteDownloadsTests: XCTestCase {
    @MainActor func testReleaseIndexPreservesRecordingAndRejectsOtherEdits() throws {
        let all = VideoIndex.originals
        let ids = VideoIndex.ids(all)
        XCTAssertGreaterThan(ids.count,100)
        XCTAssertEqual(Set(ids).count,ids.count)
        XCTAssertEqual(Set(VideoIndex.entries.keys).subtracting(Set(all.map(\.link))),[])
        for song in all where VideoIndex.entries[song.link] != nil {
            XCTAssertEqual(VideoIndex.video(song),VideoIndex.entries[song.link])
            var other = song
            other.durationMS = (song.durationMS ?? 0) + 60000
            XCTAssertNil(VideoIndex.video(other))
        }
    }

    @MainActor func testReleasePagesKeepTheExactVersion() throws {
        let tracks = SpotifyShelf.index.lists.prefix(6).flatMap(\.tracks)
        XCTAssertEqual(Set(tracks.compactMap { ArtistPage.bandcamp($0) }).count, 19)
        let widgets = Set(tracks.compactMap { ArtistPage.link($0) }.filter { $0.host == "audiomack.com" })
        XCTAssertEqual(widgets.count,6)
        XCTAssertTrue(widgets.allSatisfy { $0.scheme == "https" && $0.path.contains("/song/") })
        var melly = SongReference(title:"Murder on My Mind",artist:"YNW Melly",link:"",suffix:-1,durationMS:268000)
        XCTAssertEqual(ArtistPage.link(melly)?.lastPathComponent,"murder-on-my-mind")
        melly.durationMS = 157000
        XCTAssertNil(ArtistPage.link(melly))
        var song = try XCTUnwrap(tracks.first { $0.isrc == "CA5KR2678696" })
        for track in tracks {
            for youtube in [true,false] {
                let url = try XCTUnwrap(ArtistPage.search(track,youtube:youtube))
                let query = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems?.first?.value
                XCTAssertEqual(query, track.artist + " " + track.title + (youtube ? " official audio" : ""))
            }
        }
        XCTAssertEqual(ArtistPage.link(song)?.absoluteString,"https://audiomack.com/dvspair-1/song/easy-money-slowed")
        song.durationMS = 99000
        XCTAssertNil(ArtistPage.link(song))
        song.durationMS = 121618
        song.isrc = "CA5KR2646831"
        XCTAssertNil(ArtistPage.link(song))
        let other = try XCTUnwrap(tracks.first { $0.isrc == "CA5KR2646831" })
        XCTAssertEqual(ArtistPage.link(other)?.lastPathComponent,"electrosouls-slowed")
    }

    func testUSBInboxSkipsLinksHiddenEmptyAndNestedItems() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        let file = root.appendingPathComponent("song.FLAC")
        try Data([1]).write(to:file)
        try Data().write(to:root.appendingPathComponent("empty.mp3"))
        try Data([1]).write(to:root.appendingPathComponent(".hidden.aac"))
        try Data([1]).write(to:root.appendingPathComponent("song.mp3.exe"))
        try fm.createDirectory(at:root.appendingPathComponent("folder.wav"),withIntermediateDirectories:true)
        try fm.createSymbolicLink(at:root.appendingPathComponent("link.mp3"),withDestinationURL:file)
        let first = USBInbox.snapshot(root)
        XCTAssertEqual(first.keys.map(\.lastPathComponent),["song.FLAC"])
        try Data([1,2]).write(to:file)
        XCTAssertNotEqual(first,USBInbox.snapshot(root))
    }

    private func little(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * min($0, 7))) }) }

    /// A ZIP like the ones shops send: stored music and compressed text.
    private func zip(_ files: [(name: String, data: Data, compressed: Bool)], size wrong: Int? = nil) throws -> Data {
        var body = Data(), list = Data()
        for file in files {
            let squeezed = try (file.data as NSData).compressed(using: .zlib) as Data
            let packed = file.compressed ? squeezed : file.data
            let name = Data(file.name.utf8)
            let common = joined([little(20, 2), little(0x0800, 2), little(file.compressed ? 8 : 0, 2), little(0, 8),
                                 little(packed.count, 4), little(wrong ?? file.data.count, 4), little(name.count, 2), little(0, 2)])
            list.append(joined([little(0x02014b50, 4), little(20, 2), common, little(0, 10), little(body.count, 4), name]))
            body.append(joined([little(0x04034b50, 4), common, name, packed]))
        }
        return joined([body, list, little(0x06054b50, 4), little(0, 4), little(files.count, 2), little(files.count, 2),
                       little(list.count, 4), little(body.count, 4), little(0, 2)])
    }

    private func joined(_ parts: [Data]) -> Data { parts.reduce(into: Data()) { $0.append($1) } }

    private func folder() throws -> URL {
        let url = URL.temporaryDirectory.appendingPathComponent("sites-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func fixture(_ name: String, _ ext: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle(for: SiteDownloadsTests.self).url(forResource: name, withExtension: ext)))
    }

    func testOnlyMusicFromKnownSitesIsAccepted() throws {
        for text in ["https://bandcamp.com/download?id=1", "https://popplers5.bandcamp.com/a", "https://ia800.us.archive.org/1/a.flac", "https://www.qobuz.com/x"] {
            XCTAssertTrue(MusicSite.trusted(URL(string: text)), text)
        }
        for text in ["http://bandcamp.com/a", "https://bandcamp.com.example.org/a", "https://notbandcamp.com/a", "https://example.org/a.flac"] {
            XCTAssertFalse(MusicSite.trusted(URL(string: text)), text)
        }
        XCTAssertFalse(MusicSite.trusted(nil))
        XCTAssertEqual(MusicSite.fileName("Макс Корж - Стилево.flac", mime: nil), "Макс Корж - Стилево.flac")
        XCTAssertEqual(MusicSite.fileName("../../a.mp3", mime: nil), "a.mp3")
        XCTAssertEqual(MusicSite.fileName("album.zip", mime: "application/zip"), "album.zip")
        let long = try XCTUnwrap(MusicSite.fileName(String(repeating: "ж", count: 240) + ".flac", mime: nil))
        XCTAssertTrue(long.hasSuffix(".flac") && long.utf8.count < 200)
        for name in ["setup.exe", "song.mp3.exe", "page.html", ".flac", "song.ogg", "a.mobileconfig", ""] {
            XCTAssertNil(MusicSite.fileName(name, mime: nil), name)
        }
        for site in MusicSite.allCases {
            XCTAssertTrue(MusicSite.trusted(site.page("AC/DC & C++")), site.rawValue)
            XCTAssertTrue(MusicSite.trusted(site.page("")), site.rawValue)
        }
        XCTAssertEqual(SiteList.query("Стилево", "Max Korzh", for: .bandcamp), "макс корж Стилево")
        XCTAssertEqual(SiteList.query("Lose Yourself", "Eminem, Guest", for: .qobuz), "Eminem Lose Yourself")
    }

    @MainActor func testBoughtAlbumReplacesTheVideoInPlaylists() async throws {
        let place = try folder(), flac = try fixture("Pulse", "flac")
        let words = Data(String(repeating: "[00:00.50]Тихий вечір над рікою\n", count: 40).utf8)
        let album = place.appendingPathComponent("album.zip")
        try zip([("Album/", Data(), false), ("Album/01 Song.flac", flac, false), ("Album/01 Song.lrc", words, true), ("Album/cover.jpg", Data([1, 2]), false),
                 ("__MACOSX/Album/01 Song.flac", flac, false), ("../../02 Song.mp3", try fixture("Control", "mp3"), true), ("run.exe", words, false)]).write(to: album)
        let out = place.appendingPathComponent("out")
        let songs = try AlbumArchive.unpack(album, to: out)
        XCTAssertEqual(songs.map(\.lastPathComponent), ["01 Song.flac", "01 Song.lrc", "02 Song.mp3"])
        XCTAssertTrue(songs.allSatisfy { $0.deletingLastPathComponent().standardizedFileURL.path == out.standardizedFileURL.path })
        XCTAssertEqual(try Data(contentsOf: songs[0]), flac)
        XCTAssertEqual(try Data(contentsOf: songs[1]), words)
        XCTAssertEqual(try Data(contentsOf: songs[2]), try fixture("Control", "mp3"))

        let store = MediaStore(root: place.appendingPathComponent("store"))
        try store.prepare()
        let model = AppModel(store: store, monitorNetwork: false, systemControls: false)
        defer { model.engine.reset() }
        await model.importFiles(songs)
        XCTAssertEqual(model.all.count, 2)
        var file = try XCTUnwrap(model.all.first { $0.audio.codec == "FLAC" })
        XCTAssertTrue(file.audio.lossless)
        XCTAssertNotNil(store.file(for: file))

        // A shop writes the artist in Cyrillic, the playlist in Latin letters.
        func song(_ title: String, _ artist: String) -> SongReference {
            SongReference(title: title, artist: artist, link: "https://example.org/" + title + artist, suffix: -1, durationMS: Int(file.duration * 1000))
        }
        file.title = "Стилёво"
        file.artist = "Макс Корж"
        let same = song("Стилево", "Max Korzh, Guest"), other = song("Стилево", "Guest"), live = song("Стилево (Live)", "Max Korzh")
        let found = SongIndex.localMatches([file], songs: [same, other, live])
        XCTAssertEqual(found[same.id]?.id, file.id)
        XCTAssertNil(found[other.id])
        XCTAssertNil(found[live.id])
        file.duration += 9
        XCTAssertTrue(SongIndex.localMatches([file], songs: [same]).isEmpty)
    }

    func testDamagedArchivesAreRefused() throws {
        let place = try folder(), url = place.appendingPathComponent("a.zip")
        let song = Data(repeating: 7, count: 5000)
        for data in [Data(), Data("not a zip".utf8), try zip([("a.mp3", song, true)], size: 10), try zip([("a.mp3", song, false)], size: 9000),
                     try zip([("a.mp3", song, false)]).dropFirst(40)] {
            try Data(data).write(to: url)
            XCTAssertThrowsError(try AlbumArchive.unpack(url, to: place.appendingPathComponent(UUID().uuidString)), "\(data.count)")
        }
    }

    #if LUNO_ONLINE_CHECKS
    /// The whole way on a live page: the site's link, the download and the finished file.
    @MainActor func testLiveDownloadFromArchive() async throws {
        let session = SiteSession()
        var received = [String](), size = 0
        session.deliver = { urls in
            received = urls.map(\.lastPathComponent)
            size = (try? Data(contentsOf: urls[0]).count) ?? 0
            return urls.count
        }
        session.open(try XCTUnwrap(URL(string: "https://archive.org/download/DWK217/Boogie_Belgique_-_07_-_Travelling.mp3")))
        let start = ContinuousClock.now
        while received.isEmpty, start.duration(to: .now) < .seconds(60) { try await Task.sleep(for: .milliseconds(250)) }
        print("LUNO_CHECK site download \(received) \(size) bytes, \(start.duration(to: .now)), note \(session.note)")
        XCTAssertEqual(received, ["Boogie_Belgique_-_07_-_Travelling.mp3"])
        XCTAssertGreaterThan(size, 5_000_000)
    }
    #endif
}
