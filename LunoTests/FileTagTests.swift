import Foundation
import XCTest
@testable import Luno

final class FileTagTests: XCTestCase {
    private func makeStore() throws -> MediaStore {
        let folder = URL.temporaryDirectory.appendingPathComponent("Tags-\(UUID().uuidString)",isDirectory:true)
        let store = MediaStore(root:folder)
        try store.prepare()
        addTeardownBlock { try? FileManager.default.removeItem(at:folder) }
        return store
    }

    private func fixture(_ name: String,_ ext:String) throws -> URL {
        try XCTUnwrap(Bundle(for:FileTagTests.self).url(forResource:name,withExtension:ext))
    }

    private func bytes(_ number:Int, little:Bool = false) -> Data {
        var value = little ? UInt32(number).littleEndian : UInt32(number).bigEndian
        return withUnsafeBytes(of:&value) { Data($0) }
    }

    func testEmbeddedFLACAlbumAndLyrics() async throws {
        let store = try makeStore()
        let input = try Data(contentsOf:fixture("Pulse","flac"))
        let fields = ["TITLE=Місяць","ARTIST=Лютий","ALBUM=Ніч","ALBUM ARTIST=Лютий і Весна",
                      "TRACKNUMBER=03/12","DISCNUMBER=02","SYNCEDLYRICS=[00:00.1]Схід\n[00:01.2]Захід"]
        var comments = bytes(4,little:true) + Data("Luno".utf8) + bytes(fields.count,little:true)
        for field in fields {
            comments.append(bytes(field.utf8.count,little:true))
            comments.append(Data(field.utf8))
        }
        // Keep the entire original STREAMINFO and audio frames, replacing only the metadata.
        var start = 4
        while start+4 <= input.count {
            let isLast = input[start] & 0x80 != 0
            let length = input[(start+1)...(start+3)].reduce(0) { $0 * 256 + Int($1) }
            start += 4 + length
            if isLast { break }
        }
        XCTAssertLessThan(start,input.count)
        var tagged = Data(input.prefix(42))
        tagged.append(0x84)
        tagged.append(contentsOf:bytes(comments.count).suffix(3))
        tagged.append(comments)
        tagged.append(input.dropFirst(start))
        let file = store.root.appendingPathComponent("Test.flac")
        try tagged.write(to:file)
        let value = try await store.importFile(file)
        XCTAssertEqual(value.title,"Місяць")
        XCTAssertEqual(value.artist,"Лютий")
        XCTAssertEqual(value.albumArtist,"Лютий і Весна")
        XCTAssertEqual(value.trackNumber,3)
        XCTAssertEqual(value.discNumber,2)
        XCTAssertTrue(value.audio.lossless)
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(store.file(for:value))),tagged)
        let lyrics = await store.localLyrics(for:value)
        XCTAssertEqual(lyrics?.source,.embedded)
        XCTAssertEqual(lyrics?.active(at:1.6),1)
        XCTAssertEqual(lyrics?.lines.last?.text,"Захід")
    }

    func testM4ADiscTrackAndArtist() async throws {
        let store = try makeStore()
        func field(_ key:String, value:Data, type:Int = 0) -> Data {
            var data = bytes(24 + value.count)
            data.append(Data(key.utf8))
            data.append(bytes(16 + value.count))
            data.append(Data("data".utf8))
            data.append(bytes(type))
            data.append(bytes(0))
            data.append(value)
            return data
        }
        var tags = field("trkn",value:Data([0,0,0,4,0,14,0,0]))
        tags.append(field("disk",value:Data([0,0,0,2,0,3])))
        tags.append(field("aART",value:Data("Сузір’я".utf8),type:1))
        for name in ["Coast","Lossy"] {
            var buffer = try Data(contentsOf:fixture(name,"m4a"))
            // The test files have their entire metadata tree at EOF, after the mdat.
            for atom in ["moov","udta","meta","ilst"] {
                let start = try XCTUnwrap(buffer.range(of:Data(atom.utf8))).lowerBound - 4
                let size = buffer[start..<(start+4)].reduce(0) { $0 * 256 + Int($1) }
                guard start + size == buffer.count else { return XCTFail("Unexpected test container") }
                buffer.replaceSubrange(start..<(start+4),with:bytes(size + tags.count))
            }
            buffer.append(tags)
            let file = store.root.appendingPathComponent(name + ".m4a")
            try buffer.write(to:file)
            let track = try await store.importFile(file)
            XCTAssertEqual(track.audio.lossless,name == "Coast")
            XCTAssertEqual(track.albumArtist,"Сузір’я")
            XCTAssertEqual(track.discNumber,2)
            XCTAssertEqual(track.trackNumber,4)
        }
    }

    @MainActor func testSidecarImportAndOfflineReload() async throws {
        let store = try makeStore()
        let model = AppModel(store:store,monitorNetwork:false,systemControls:false)
        model.setOffline(true)
        let source = store.root.appendingPathComponent("April.flac")
        try FileManager.default.copyItem(at:fixture("Pulse","flac"),to:source)
        let lrc = store.root.appendingPathComponent("April.LRC")
        try Data("[00:00]Дощ\n[00:01]Сонце".utf8).write(to:lrc)
        await model.importFiles([lrc,source])
        XCTAssertNil(model.notice)
        let reload = try store.load()
        XCTAssertTrue(reload.offline)
        let item = try XCTUnwrap(reload.tracks.values.first)
        let lyrics = await store.localLyrics(for:item)
        XCTAssertEqual(lyrics?.source,.imported)
        XCTAssertEqual(lyrics?.lines.count,2)
        let other = store.root.appendingPathComponent("April.m4a")
        try FileManager.default.copyItem(at:fixture("Coast","m4a"),to:other)
        await model.importFiles([lrc,source,other])
        XCTAssertNotNil(model.notice)
        XCTAssertEqual(model.all.count,3)
        for track in model.all where track.id != item.id {
            XCTAssertFalse(FileManager.default.fileExists(atPath:store.importedLyricsURL(for:track.id).path))
        }
    }

    func testTagsAreBoundedAndDiscsSortBeforeTrackNumbers() {
        for data in [Data(),Data([1,0,0]),Data(repeating:255,count:12),
                     Data([0,0,0,0,1,0,0,0,255,255,255,255])] {
            XCTAssertTrue(FileTags.comments(data).isEmpty)
        }
        XCTAssertNil(FileTags.position("0/8"))
        XCTAssertNil(FileTags.position("-1"))
        XCTAssertEqual(FileTags.position("05/10"),5)
        var first = Track(title:"A",artist:"Luno")
        first.discNumber = 1
        first.trackNumber = 8
        var second = Track(title:"B",artist:"Luno")
        second.discNumber = 2
        second.trackNumber = 1
        XCTAssertEqual(LibraryGroup.sections([second,first],albums:true).first?.songs.map(\.title),["A","B"])
    }
}
