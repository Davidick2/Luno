import AVFoundation
import XCTest
@testable import Luno

/// Luno 3.0: the sound switches, the mixes of the home screen and the small texts of the new pages.
final class ListeningTests: XCTestCase {
    private func tone(_ height: Float,seconds: Int) -> [Float] { (0..<44_100 * seconds).map { height * sinf(Float($0) * 0.0627) } }
    private func loudness(_ part: ArraySlice<Float>) -> Float { sqrtf(part.reduce(0) { $0 + $1 * $1 } / Float(part.count)) }

    func testMonoGivesBothEarsTheSameSound() {
        var level = SoundLevel()
        let (a,b) = level.run([1,0.5,-1,0],[0,0.5,1,0.4],mono:true,even:false)
        XCTAssertEqual(a,b)
        XCTAssertEqual(a,[0.5,0.5,0,0.2])
    }

    func testNothingChangesWhileBothSwitchesAreOff() {
        var level = SoundLevel()
        let left = tone(0.9,seconds:1), right = tone(0.1,seconds:1)
        let (a,b) = level.run(left,right,mono:false,even:false)
        XCTAssertEqual(a,left)
        XCTAssertEqual(b,right)
    }

    func testQuietAndLoudSongsComeCloserWithoutDistortion() {
        var results = [Float]()
        for height in [Float(0.12),0.95] {
            var level = SoundLevel()
            let source = tone(height,seconds:15)
            let (a,_) = level.run(source,source,mono:false,even:true)
            XCTAssertLessThanOrEqual(a.map(abs).max() ?? 2,1)
            results.append(loudness(a.suffix(44_100)))
        }
        // They were eight times apart.
        XCTAssertLessThan(results[1] / results[0],1.6)
        XCTAssertGreaterThan(results[1] / results[0],0.6)
    }

    func testSilenceAndASuddenPeakStaySafe() {
        var level = SoundLevel()
        let quiet = [Float](repeating:0,count:44_100)
        let (still,_) = level.run(quiet,quiet,mono:true,even:true)
        XCTAssertEqual(still.map(abs).max(),0)
        XCTAssertEqual(level.gain,1,accuracy:0.001)
        let low = tone(0.05,seconds:8)
        _ = level.run(low,low,mono:false,even:true)
        XCTAssertGreaterThan(level.gain,1.5)
        let loud = tone(1,seconds:1)
        let (peak,_) = level.run(loud,loud,mono:false,even:true)
        XCTAssertLessThanOrEqual(peak.map(abs).max() ?? 2,1.0001)
    }

    @MainActor func testTheTapIsInsertedOnlyOnRequest() async throws {
        let defaults = UserDefaults.standard
        let file = try XCTUnwrap(Bundle(for:ListeningTests.self).url(forResource:"Coast",withExtension:"m4a"))
        defer {
            defaults.removeObject(forKey:SoundShape.monoKey)
            defaults.removeObject(forKey:SoundShape.evenKey)
            SoundShape.refresh()
        }
        defaults.removeObject(forKey:SoundShape.monoKey)
        defaults.removeObject(forKey:SoundShape.evenKey)
        let plain = AVPlayerItem(url:file)
        await SoundShape.install(on:plain)
        XCTAssertNil(plain.audioMix)
        defaults.set(true,forKey:SoundShape.monoKey)
        let item = AVPlayerItem(url:file)
        await SoundShape.install(on:item)
        XCTAssertNotNil(item.audioMix)
        let player = AVPlayer(playerItem:item)
        player.play()
        for _ in 0..<100 where player.currentTime().seconds < 0.5 { try await Task.sleep(for:.milliseconds(50)) }
        XCTAssertGreaterThanOrEqual(player.currentTime().seconds,0.5,"The song still plays through the tap")
        player.pause()
    }

    private func songs(_ artist: String,_ count: Int) -> [SongReference] {
        (0..<count).map { SongReference(title:"Song \($0)",artist:artist,link:"https://example.invalid/\(artist)/\($0)",suffix:-1) }
    }

    func testArtistMixesAndShelves() {
        let all = songs("Alpha",6) + songs("Beta",5) + songs("Gamma",2)
        let taste = Taste(artists:["beta","alpha","gamma"],heard:[])
        let mixes = taste.artistMixes(all,day:7)
        XCTAssertEqual(mixes.map(\.name),["Beta · Мікс","Alpha · Мікс"],"Two songs are too few for a mix")
        XCTAssertEqual(mixes[0].songs.first?.artist,"Beta")
        XCTAssertEqual(Set(mixes[0].songs.map(\.id)).count,mixes[0].songs.count)
        XCTAssertEqual(mixes[0].songs.map(\.id),taste.artistMixes(all,day:7)[0].songs.map(\.id),"The same mix all day")
        let shelves = taste.because(all)
        XCTAssertEqual(shelves.map(\.artist),["Beta","Alpha"])
        XCTAssertEqual(shelves[0].songs.count,5)
    }

    func testTheStageChoosesAndMixes() {
        let latin = songs("Alpha",1)[0]
        let cyrillic = SongReference(title:"Пісня",artist:"Гурт",link:"https://example.invalid/c",suffix:-1)
        XCTAssertTrue(StageMood.cyrillic.fits(cyrillic,liked:[],heard:[]))
        XCTAssertFalse(StageMood.latin.fits(cyrillic,liked:[],heard:[]))
        XCTAssertTrue(StageMood.latin.fits(latin,liked:[],heard:[]))
        XCTAssertFalse(StageMood.fresh.fits(latin,liked:[],heard:[latin.key]))
        XCTAssertTrue(StageMood.liked.fits(latin,liked:[latin.key],heard:[]))
    }

    @MainActor func testTheOrderKeepsFavouritesInFront() {
        let all = songs("Alpha",90)
        let mixed = HomeStage.order(all)
        XCTAssertEqual(Set(mixed.map(\.id)),Set(all.map(\.id)))
        XCTAssertEqual(Set(mixed.prefix(40).map(\.id)),Set(all.prefix(40).map(\.id)))
    }

    func testTextsOfThePages() {
        XCTAssertEqual(DayPart.greeting(8),"Доброго ранку")
        XCTAssertEqual(DayPart.greeting(18),"Добрий вечір")
        XCTAssertEqual(DayPart.greeting(2),"Доброї ночі")
        XCTAssertEqual(PageLength.text(count:1,seconds:0),"Пісень: 1")
        XCTAssertEqual(PageLength.text(count:12,seconds:2_520),"Пісень: 12 · 42 хв")
        XCTAssertEqual(PageLength.text(count:20,seconds:4_800),"Пісень: 20 · 1 год 20 хв")
    }
}
