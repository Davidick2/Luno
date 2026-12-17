import Foundation
import XCTest
@testable import Luno

final class CatalogTests: XCTestCase {
    func testLinksKeepEachTermInItsOwnField() throws {
        let term = "Океан / A+B & с? #live"
        let links = Dictionary(uniqueKeysWithValues: DiscoveryLinks.external(term: term, region: "UA").map { ($0.name, $0.url) })
        let spotify = try XCTUnwrap(links["Spotify"])
        let path = try XCTUnwrap(URLComponents(url: spotify, resolvingAgainstBaseURL: false)?.percentEncodedPath)
        let segments = path.split(separator: "/")
        XCTAssertEqual(segments.count, 2)
        let encodedTerm = String(try XCTUnwrap(segments.last))
        XCTAssertEqual(encodedTerm.removingPercentEncoding, term)
        for key in ["Apple Music", "SoundCloud", "Виконавці · SoundCloud", "Ремікси · SoundCloud"] {
            let url = try XCTUnwrap(links[key])
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(query.count, 1)
            XCTAssertEqual(query.first?.value, key.contains("Ремікси") ? term + " remix" : term)
        }
        let store = try XCTUnwrap(DiscoveryLinks.storeURL(term: term, region: "ES"))
        let fields = try XCTUnwrap(URLComponents(string: store.absoluteString.replacingOccurrences(of: "+", with: "%20"))?.queryItems)
        XCTAssertEqual(fields.first { $0.name == "term" }?.value, term)
        XCTAssertEqual(fields.first { $0.name == "country" }?.value, "ES")
    }

    func testPruneSearchQueuePreservesLibraryAndCurrentContext() {
        var state = LibraryState()
        let song = Track(title: "Pulse", artist: "Luno")
        let other = Track(title: "Coast", artist: "Luno")
        state.add(song)
        state.tracks[other.id] = other
        state.queue.replace([song.id, other.id], start: 0)
        state.pruneTransientTracks()
        XCTAssertEqual(state.order, [song.id])
        XCTAssertEqual(state.tracks.count, 2)
        state.queue.replace([song.id], start: 0)
        state.pruneTransientTracks()
        XCTAssertNil(state.tracks[other.id])
        XCTAssertEqual(state.tracks[song.id], song)
    }

    func testNeverPromoteUnverifiedMetadataToLossless() {
        for codec in ["FLAC", "ALAC", "PCM"] {
            XCTAssertFalse(AudioInfo(codec: codec).lossless)
            XCTAssertTrue(AudioInfo(codec: codec, verified: true).lossless)
        }
        for codec in ["AAC", "MP3", "M4A", ""] {
            XCTAssertFalse(AudioInfo(codec: codec, verified: true).lossless)
        }
    }
}
