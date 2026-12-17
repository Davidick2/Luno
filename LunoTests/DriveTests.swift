import AVFoundation
import CryptoKit
import SwiftUI
import XCTest
@testable import Luno

/// Google Drive without a Google account: the answers have the form of the official documentation, the sound is real.
final class DriveTests: XCTestCase {
    private static let id = "1234567890-abcdef.apps.googleusercontent.com"

    private func makeClient(kept: Bool = false) -> DriveClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveFixture.self]
        return DriveClient(transport:config,kept:kept)
    }

    private func signIn(_ client: DriveClient,code: String = "code-1") async throws -> DriveAccount {
        let login = try DriveLogin(Self.id)
        DriveFixture.state.set { $0.challenge = login.challenge }
        let answer = try XCTUnwrap(URL(string:login.redirect + "?state=\(login.state)&code=\(code)"))
        return try await client.finish(login,answer:answer)
    }

    override func setUp() { DriveFixture.state.set { $0 = .init() } }

    func testTheSignInPageAndItsAnswer() throws {
        for bad in ["","abc","1234.apps.googleusercontent.com","https://evil.example/1-a.apps.googleusercontent.com","1-a.apps.googleusercontent.com.evil"] {
            XCTAssertThrowsError(try DriveLogin(bad)) { XCTAssertEqual($0 as? DriveIssue,.clientID) }
        }
        let login = try DriveLogin(" " + Self.id + "\n"), parts = try XCTUnwrap(URLComponents(url:login.address,resolvingAgainstBaseURL:false))
        let query = Dictionary(uniqueKeysWithValues:(parts.queryItems ?? []).map { ($0.name,$0.value ?? "") })
        XCTAssertEqual(parts.host,"accounts.google.com")
        XCTAssertEqual(query["scope"],"https://www.googleapis.com/auth/drive.readonly","Only reading is asked for")
        XCTAssertEqual(query["code_challenge_method"],"S256")
        XCTAssertEqual(query["code_challenge"],DriveLogin.web(Data(SHA256.hash(data:Data(login.verifier.utf8)))))
        XCTAssertFalse(login.address.absoluteString.contains(login.verifier))
        XCTAssertGreaterThanOrEqual(login.verifier.count,43)
        XCTAssertEqual(login.scheme,"com.googleusercontent.apps.1234567890-abcdef")
        func answer(_ text: String) throws -> String { try login.code(from:XCTUnwrap(URL(string:text))) }
        XCTAssertEqual(try answer(login.redirect + "?state=\(login.state)&code=4%2Fabc"),"4/abc")
        XCTAssertThrowsError(try answer(login.redirect + "?state=other&code=1"),"An answer to another question is refused")
        XCTAssertThrowsError(try answer(login.redirect + "?state=\(login.state)&error=access_denied")) { XCTAssertEqual($0 as? DriveIssue,.denied) }
    }

    func testPermissionsAndErrors() async throws {
        let client = makeClient()
        do { _ = try await signIn(client,code:"no-scope"); XCTFail("Access without the permission") } catch DriveIssue.scope {}
        let none = await client.account()
        XCTAssertNil(none)
        do { _ = try await client.look(in:"root"); XCTFail("Signed out") } catch DriveIssue.signedOut {}
        func body(_ reason: String) -> Data { Data(#"{"error":{"code":403,"errors":[{"reason":"\#(reason)"}]}}"#.utf8) }
        XCTAssertEqual(DriveClient.issue(403,body("accessNotConfigured")),.notEnabled)
        XCTAssertEqual(DriveClient.issue(403,body("userRateLimitExceeded")),.quota)
        XCTAssertEqual(DriveClient.issue(403,body("insufficientFilePermissions")),.denied)
        XCTAssertEqual(DriveClient.issue(429,Data()),.quota)
        XCTAssertEqual(DriveClient.issue(503,Data()),.unavailable)
        XCTAssertEqual(DriveClient.issue(404,Data()),.gone)
        XCTAssertTrue(DriveClient.fits(40_000_000,free:1_000_000_000))
        XCTAssertFalse(DriveClient.fits(900_000_000,free:1_000_000_000))
        XCTAssertTrue(DriveClient.fits(40_000_000,free:nil))
    }

    /// Folder, folders inside it, several pages, tags, a file that is added later, and the playlist that finds it.
    @MainActor func testTheFolderFillsThePlaylistByItself() async throws {
        let client = makeClient(), account = try await signIn(client)
        XCTAssertEqual(account.name,"listener@example.invalid")
        let folders = try await client.look(in:"root").folders
        XCTAssertEqual(folders.map(\.name),["Music"])
        let chosen = try await client.choose(folder:folders[0].id,name:folders[0].name)
        XCTAssertEqual(chosen.folderName,"Music")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at:file) }
        func make() -> ServerIndex {
            ServerIndex(file:file,life:3600,silence:"silence") { try await client.catalogue(scope:$0,known:$1,fresh:$2,progress:$3) }
        }
        let index = make()
        index.attach(account.scope)
        await index.load()
        XCTAssertNil(index.problem)
        XCTAssertEqual(Set(index.tracks.map(\.id)),["gd-file-pulse","gd-file-coast"],"Documents and videos are no music")
        let pulse = try XCTUnwrap(index.track("gd-file-pulse")), coast = try XCTUnwrap(index.track("gd-file-coast"))
        XCTAssertTrue(pulse.isDrive && pulse.audio.lossless && !pulse.local)
        XCTAssertTrue(pulse.canDownload,"The listener may save this song")
        XCTAssertEqual(pulse.duration,2,accuracy:0.1)
        XCTAssertEqual(coast.duration,2,accuracy:0.2)
        XCTAssertTrue(coast.audio.lossless,"ALAC in an M4A file")
        XCTAssertEqual(pulse.source,"Google Drive")

        func song(_ title: String,_ artist: String = "HARDX, NX!ZE") -> SongReference {
            SongReference(title:title,artist:artist,link:"https://example.invalid/" + title,suffix:-1,durationMS:Int(pulse.duration * 1000))
        }
        let list = ReferenceList(name:"Gym",url:URL(string:"https://example.invalid/gym")!,tracks:[song("Later Song - Slowed"),song("Nobody Has It")])
        let audit = PlaylistAudit(defaults:nil)
        audit.review([list]) { index.match($0) != nil }
        XCTAssertEqual(audit.counts[list.id.absoluteString],.init(total:2,ready:0))

        // The same mark is not read twice, the new file is.
        let before = DriveFixture.state.value.media
        DriveFixture.state.set { $0.later = true }
        await index.load()
        XCTAssertEqual(index.tracks.count,3)
        let media = DriveFixture.state.value.media
        XCTAssertEqual(media["file-pulse"],before["file-pulse"])
        XCTAssertNotNil(media["file-later"])
        audit.review([list]) { index.match($0) != nil }
        XCTAssertEqual(audit.counts[list.id.absoluteString],.init(total:2,ready:1))
        XCTAssertEqual(audit.freshTotal,1)
        XCTAssertNil(index.match(song("Later Song")),"The slowed version never stands for the original")
        XCTAssertNil(index.match(song("Later Song - Sped Up")))

        let saved = String(decoding:try Data(contentsOf:file),as:UTF8.self)
        for secret in ["access-","refresh-","listener@","code-1"] { XCTAssertFalse(saved.contains(secret),secret) }
        let again = make()
        again.attach(account.scope)
        XCTAssertEqual(again.tracks.count,3,"The list survives a restart")

        DriveFixture.state.set { $0.silent = true }
        await again.load()
        XCTAssertNotNil(again.problem)
        XCTAssertEqual(again.tracks.count,3,"Without a connection nothing is lost")
        await client.logout()
        let gone = await client.account()
        XCTAssertNil(gone)
    }

    /// The folder screen as the listener sees it, for a look with the other views.
    @MainActor private func shot(_ name: String,_ app: AppModel) async throws {
        let window = UIWindow(windowScene:try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = UIHostingController(rootView:NavigationStack { DriveFolders(id:"root",name:"Мій диск") }.lunoAccent().environmentObject(app))
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        try await Task.sleep(for:.milliseconds(1500))
        let image = UIGraphicsImageRenderer(bounds:window.bounds).image { _ in window.drawHierarchy(in:window.bounds,afterScreenUpdates:true) }
        try XCTUnwrap(image.pngData()).write(to:URL.documentsDirectory.appendingPathComponent("luno-\(name).png"))
    }

    /// The whole way of the listener: no folder yet, the folder is made, refreshed, chosen, kept after a restart, and its MP3 and FLAC sound.
    @MainActor func testANewFolderIsFoundChosenKeptAndPlayed() async throws {
        DriveFixture.state.set { $0.bare = true }
        let client = makeClient(kept:true), usual = DriveClient.shared, index = ServerIndex.drive
        DriveClient.shared = client
        addTeardownBlock { await client.logout() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), store = MediaStore(root:root)
        try store.prepare()
        let app = AppModel(store:store,monitorNetwork:false,systemControls:false)
        defer {
            app.catalog.close()
            app.engine.reset()
            index.attach(nil)
            DriveClient.shared = usual
            try? FileManager.default.removeItem(at:root)
        }
        func wait(_ what: String,_ done: () -> Bool) async throws {
            let limit = ContinuousClock.now.advanced(by:.seconds(15))
            while !done() && ContinuousClock.now < limit { try await Task.sleep(for:.milliseconds(25)) }
            XCTAssertTrue(done(),what + " " + (app.notice ?? "") + " " + (index.problem ?? ""))
        }

        let account = try await signIn(client)
        app.useDrive(account)
        var shelf = try await client.look(in:"root")
        XCTAssertEqual(shelf,DriveShelf())
        XCTAssertEqual(shelf.note,"Тут поки немає ні папок, ні музики.")
        XCTAssertTrue(DriveShelf.hint(account.name).contains(account.name),"The listener sees which account is asked")

        try await shot("folders-empty",app)
        DriveFixture.state.set { $0.made = true }
        try await shot("folders",app)
        shelf = try await client.look(in:"root")
        let folder = try XCTUnwrap(shelf.folders.first)
        XCTAssertEqual(shelf.folders.map(\.name),["Luno Music"],"A folder made a moment ago is there after a refresh")
        XCTAssertNil(shelf.note)
        shelf = try await client.look(in:folder.id)
        XCTAssertEqual(shelf,DriveShelf(songs:2))
        XCTAssertEqual(shelf.note,"Треків у цій папці: 2. Інших папок усередині немає.")

        try await app.chooseDrive(folder.id,folder.name)
        try await wait("the songs are listed") { !index.syncing && index.tracks.count == 2 }
        let mp3 = try XCTUnwrap(index.track("gd-file-control")), flac = try XCTUnwrap(index.track("gd-file-pulse"))
        XCTAssertEqual(mp3.ext,"mp3")
        XCTAssertFalse(mp3.audio.lossless)
        XCTAssertTrue(flac.audio.lossless)
        XCTAssertGreaterThan(mp3.duration,0.5)

        // A new start of the app reads the sign-in and the folder from the Keychain.
        let later = makeClient(kept:true), kept = await later.account()
        XCTAssertEqual(kept?.folder,folder.id)
        XCTAssertEqual(kept?.folderName,"Luno Music")
        XCTAssertEqual(kept?.scope,account.scope)
        DriveClient.shared = later
        app.useDrive(kept)
        for track in [flac,mp3] {
            app.engine.reset()
            app.play(track,among:index.tracks)
            try await wait("\(track.ext) sounds") { app.engine.selected == track.id && app.engine.time > 0.3 }
            XCTAssertNil(store.file(for:track),"Nothing is kept on the iPhone")
        }
        app.engine.pause()
        XCTAssertFalse(DriveFixture.state.value.whole,"The sound is only asked for in ranges")

        // Another folder: the old songs go at once. An empty folder is no error.
        try await app.chooseDrive("folder-sub","Slowed")
        XCTAssertFalse(index.tracks.contains { $0.id == flac.id })
        try await wait("the other folder") { !index.syncing && index.tracks.map(\.id) == ["gd-file-coast"] }
        try await app.chooseDrive("folder-none","Empty")
        try await wait("the empty folder") { !index.syncing && index.date != nil && index.tracks.isEmpty }
        XCTAssertNil(index.problem)
        await later.logout()
    }

    /// Airplane mode: only the song the listener saved is on the iPhone, it sounds without any answer from Google, also after a restart.
    @MainActor func testOneChosenSongIsSavedAndPlaysWithoutTheNetwork() async throws {
        DriveFixture.state.set { $0.bare = true; $0.made = true }
        let client = makeClient(), usual = DriveClient.shared, index = ServerIndex.drive
        DriveClient.shared = client
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), store = MediaStore(root:root)
        try store.prepare()
        var app = AppModel(store:store,monitorNetwork:false,systemControls:false)
        defer {
            app.catalog.close()
            app.engine.reset()
            index.attach(nil)
            DriveClient.shared = usual
            try? FileManager.default.removeItem(at:root)
        }
        func wait(_ what: String,_ done: () -> Bool) async throws {
            let limit = ContinuousClock.now.advanced(by:.seconds(15))
            while !done() && ContinuousClock.now < limit { try await Task.sleep(for:.milliseconds(25)) }
            XCTAssertTrue(done(),what + " " + (app.notice ?? "") + " " + (index.problem ?? ""))
        }
        func stored() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath:root.appendingPathComponent("Audio").path) }

        let account = try await signIn(client)
        app.useDrive(account)
        try await app.chooseDrive("folder-luno","Luno Music")
        try await wait("the songs are listed") { !index.syncing && index.tracks.count == 2 }
        let mp3 = try XCTUnwrap(index.track("gd-file-control")), flac = try XCTUnwrap(index.track("gd-file-pulse"))
        XCTAssertTrue(mp3.canDownload && flac.canDownload)
        XCTAssertEqual(try stored(),[],"Reading the folder saves nothing")

        // A file that arrived broken is not kept and is no offline song.
        DriveFixture.state.set { $0.damaged = true }
        app.download(flac)
        try await wait("the broken file is refused") { !app.downloading.contains(flac.id) }
        XCTAssertEqual(app.notice,DriveIssue.damaged.localizedDescription)
        XCTAssertFalse(app.resolved(flac).local)
        XCTAssertEqual(try stored(),[])

        // A file that was deleted from the Drive meanwhile.
        DriveFixture.state.set { $0.damaged = false; $0.deleted = true }
        app.download(flac)
        try await wait("the missing file is named") { !app.downloading.contains(flac.id) }
        XCTAssertEqual(app.notice,DriveIssue.gone.localizedDescription)
        XCTAssertEqual(try stored(),[])
        DriveFixture.state.set { $0.deleted = false }
        app.notice = nil

        // One song is chosen, only this one is saved, byte for byte.
        app.download(flac)
        XCTAssertTrue(app.downloading.contains(flac.id))
        try await wait("the song is saved") { !app.downloading.contains(flac.id) }
        XCTAssertNil(app.notice)
        let saved = app.resolved(flac), file = try XCTUnwrap(store.file(for:saved))
        XCTAssertEqual(try Data(contentsOf:file),try Data(contentsOf:XCTUnwrap(Bundle(for:DriveTests.self).url(forResource:"Pulse",withExtension:"flac"))))
        XCTAssertEqual(try stored().count,1,"The other song stays on the Drive")
        XCTAssertTrue(saved.local && saved.isDrive && saved.audio.lossless)
        XCTAssertFalse(app.resolved(mp3).local)
        XCTAssertEqual(try file.resourceValues(forKeys:[.isExcludedFromBackupKey]).isExcludedFromBackup,true)

        // No network from here on, and the app starts again.
        DriveFixture.state.set { $0.silent = true }
        app.setOffline(true)
        app.catalog.close()
        app.engine.reset()
        app = AppModel(store:store,monitorNetwork:false,systemControls:false)
        XCTAssertFalse(app.online)
        app.useDrive(await client.account())
        XCTAssertEqual(index.tracks.count,2,"The list of the folder is still there")
        XCTAssertEqual(app.visible.map(\.id),[flac.id],"The library shows what plays without the network")
        XCTAssertFalse(app.playable(mp3))
        let media = DriveFixture.state.value.media
        app.play(flac,among:index.tracks)
        try await wait("the saved song sounds offline") { app.engine.selected == flac.id && app.engine.time > 0.3 }
        app.engine.pause()
        XCTAssertEqual(DriveFixture.state.value.media,media,"Google is not asked")
        XCTAssertNotNil(app.ownTrack(for:SongReference(title:saved.title,artist:saved.artist,link:"https://example.invalid/p",suffix:-1,durationMS:Int(saved.duration * 1000))),
                        "A playlist finds the saved song too")

        // Back online the copy can go again. The song itself stays in the folder and streams.
        DriveFixture.state.set { $0.silent = false }
        app.setOffline(false)
        app.engine.reset()
        app.remove(app.resolved(flac),onlyCopy:true)
        XCTAssertEqual(try stored(),[])
        XCTAssertFalse(app.resolved(flac).local)
        XCTAssertTrue(app.playable(flac) && app.resolved(flac).canDownload)

        // A saved song outlives the sign-out.
        app.download(flac)
        try await wait("saved again") { app.resolved(flac).local }
        await app.disconnectDrive()
        let mine = try XCTUnwrap(app.library.tracks[flac.id])
        XCTAssertTrue(app.playable(mine))
        XCTAssertNotNil(store.file(for:mine))

        // A song that was played with 2.17 can be saved as well.
        var old = mp3
        old.canDownload = false
        var state = app.library
        state.add(old)
        try store.save(state)
        XCTAssertEqual(try store.load().tracks[mp3.id]?.canDownload,true)
    }

    @MainActor func testSoundInRangesSeekingAndRenewal() async throws {
        let client = makeClient()
        DriveFixture.state.set { $0.life = 60 }
        let account = try await signIn(client)
        var track = Track(id:"gd-file-pulse",title:"Pulse",artist:"A")
        track.ext = "flac"
        track.remoteID = account.scope + "file-pulse"
        // A token that ends soon is renewed before the sound starts.
        let stream = try await client.stream(track)
        XCTAssertGreaterThan(DriveFixture.state.value.renewals,0)
        XCTAssertFalse(stream.asset.url.absoluteString.contains("access-"))
        let player = AVPlayer(playerItem:AVPlayerItem(asset:stream.asset))
        player.play()
        func wait(_ what: String,_ done: () -> Bool) async throws {
            let limit = ContinuousClock.now.advanced(by:.seconds(12))
            while !done() && ContinuousClock.now < limit { try await Task.sleep(for:.milliseconds(30)) }
            XCTAssertTrue(done(),what + " " + (player.currentItem?.error?.localizedDescription ?? ""))
        }
        try await wait("plays") { player.currentTime().seconds > 0.3 }
        await player.seek(to:CMTime(seconds:1.4,preferredTimescale:600),toleranceBefore:.zero,toleranceAfter:.zero)
        try await wait("plays on after a jump") { player.currentTime().seconds > 1.6 }
        player.pause()
        XCTAssertFalse(DriveFixture.state.value.whole,"The sound is only asked for in ranges")
        // Another account never reads this file.
        track.remoteID = "gd:0000000000000000:file-pulse"
        do { _ = try await client.stream(track); XCTFail("Foreign song") } catch DriveIssue.signedOut {}
        DriveFixture.state.set { $0.revoked = true }
        track.remoteID = account.scope + "file-pulse"
        do { _ = try await client.stream(track); XCTFail("The sign-in has ended") } catch DriveIssue.signedOut {}
        withExtendedLifetime(stream) {}
    }

    // MARK: Matching

    private func track(_ title: String,_ artist: String,_ seconds: Double,_ isrc: String? = nil) -> Track {
        var track = Track(title:title,artist:artist)
        track.duration = seconds
        track.isrc = isrc
        track.fileName = UUID().uuidString + ".mp3"
        return track
    }

    private func song(_ title: String,_ artist: String,_ seconds: Double,_ isrc: String? = nil) -> SongReference {
        var song = SongReference(title:title,artist:artist,link:"https://example.invalid/" + title,suffix:-1,durationMS:Int(seconds * 1000))
        song.isrc = isrc
        return song
    }

    func testVersionsCodesAndNamesWithoutTags() {
        let book = OwnBook([track("Montagem","A",120),track("Montagem - Super Slowed","A",150),track("01 something","x",165,"CA-5KR-26-46831"),
                            track("Жить в кайф","Макс Корж",215),track("Track 5",FileTags.nobody,99),track("Macan Asphalt 8",FileTags.nobody,180)])
        XCTAssertEqual(book.matches(song("Montagem","A",120)).map(\.title),["Montagem"])
        XCTAssertEqual(book.matches(song("Montagem - Super Slowed","A",150)).map(\.title),["Montagem - Super Slowed"])
        XCTAssertTrue(book.matches(song("Montagem - Slowed","A",150)).isEmpty,"Slowed and Super Slowed are two versions")
        XCTAssertTrue(book.matches(song("Montagem - Hardstyle","A",120)).isEmpty)
        XCTAssertEqual(book.matches(song("ELECTROSOULS - Slowed","HARDX",166,"CA5KR2646831")).count,1)
        XCTAssertTrue(book.matches(song("ELECTROSOULS - Slowed","HARDX",240,"CA5KR2646831")).isEmpty)
        XCTAssertEqual(book.matches(song("Zhit v kayf","Max Korzh",215)).count,1)
        XCTAssertEqual(book.matches(song("Asphalt 8","Macan",181)).count,1)
        XCTAssertTrue(book.matches(song("Asphalt 8","Macan",230)).isEmpty)
        XCTAssertNil(OwnBook.code("not a code"))
    }

    func testTheListOfMissingSongs() throws {
        var first = song("Say \"Hi\" - Slowed","A, B",61,"CA5KR2646831")
        first.album = "Album"
        let list = MissingSongs(name:"Gym / 1",songs:[first,song("=cmd","C",200)])
        XCTAssertTrue(list.csv.hasPrefix("\u{FEFF}\"Назва\""))
        XCTAssertTrue(list.csv.contains("\"Say \"\"Hi\"\" - Slowed\",\"A, B\",\"Album\",\"1:01\",\"CA5KR2646831\",\"Slowed\""),list.csv)
        XCTAssertTrue(list.csv.contains("\"'=cmd\""),"A title is never a formula")
        XCTAssertTrue(list.text.contains("A, B - Say \"Hi\" - Slowed (1:01)"))
        for ending in ["csv","txt"] {
            let url = try list.file(ending)
            XCTAssertGreaterThan(try Data(contentsOf:url).count,60)
            XCTAssertEqual(url.pathExtension,ending)
        }
    }

    /// The whole library against files named like its songs: every song is found, and each one finds its own version.
    func testEverySongOfThePlaylistsFindsItsOwnFile() {
        let songs = SpotifyShelf.own
        XCTAssertGreaterThan(songs.count,600)
        let files = songs.map { track($0.title,$0.artist,$0.seconds) }, book = OwnBook(files)
        let untagged = OwnBook(songs.map { track($0.artist + " " + $0.title,FileTags.nobody,$0.seconds) })
        var wrong = [String](), nameless = 0
        let start = ContinuousClock.now
        for item in songs {
            let best = book.matches(item).first
            if best == nil || SongIndex.recordingKey(best!.artist,best!.title) != SongIndex.recordingKey(item.artist,item.title) { wrong.append(item.title) }
            if !untagged.matches(item).isEmpty { nameless += 1 }
        }
        print("LUNO_CHECK matching \(songs.count) songs, wrong \(wrong.count) \(wrong.prefix(5)), by file name \(nameless), \(start.duration(to:.now))")
        XCTAssertLessThan(wrong.count,4,wrong.joined(separator:" | "))
        XCTAssertGreaterThan(nameless,songs.count * 95 / 100)
        XCTAssertGreaterThan(songs.filter { OwnBook.code($0.isrc) != nil }.count,600)
    }

    // MARK: Unavailable songs

    @MainActor func testAnUnavailableSongShowsItsCardAndPlaysOnceTheFileIsThere() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), store = MediaStore(root:root)
        defer { try? FileManager.default.removeItem(at:root) }
        try store.prepare()
        let app = AppModel(store:store,monitorNetwork:false,systemControls:false)
        defer { app.catalog.close(); app.engine.reset() }
        let gym = try XCTUnwrap(SpotifyShelf.index.lists.first)
        XCTAssertEqual(gym.tracks.count,127)
        let wanted = gym.tracks[0]
        XCTAssertEqual(app.sourceState(of:wanted),.missing)
        app.listen(SongSession(songs:gym.tracks,index:0,name:gym.name))
        XCTAssertEqual(app.absent?.song.key,wanted.key)
        XCTAssertNil(app.catalog.song)
        XCTAssertFalse(app.catalog.open)
        app.dropAbsent()
        XCTAssertNil(app.absent)

        // The listener adds the file. The playlist itself stays untouched and plays it.
        var file = try await store.importFile(try XCTUnwrap(Bundle(for:DriveTests.self).url(forResource:"Pulse",withExtension:"flac")))
        file.title = wanted.title
        file.artist = wanted.artist
        file.duration = wanted.seconds
        app.library.add(file)
        app.save()
        XCTAssertEqual(app.sourceState(of:wanted),.ready)
        app.reviewPlaylists()
        XCTAssertEqual(PlaylistAudit.shared.counts[gym.id.absoluteString]?.total,127)
        XCTAssertEqual(PlaylistAudit.shared.counts[gym.id.absoluteString]?.ready,gym.tracks.filter { $0.key == wanted.key }.count)
        app.listen(SongSession(songs:gym.tracks,index:0,name:gym.name))
        XCTAssertNil(app.absent)
        for _ in 0..<200 where app.engine.time < 0.4 { try await Task.sleep(for:.milliseconds(30)) }
        XCTAssertEqual(app.catalog.track?.id,file.id)
        XCTAssertGreaterThan(app.engine.time,0.3)

        // A file with other names can be chosen by hand, and forgotten again.
        let other = gym.tracks[5]
        XCTAssertEqual(app.sourceState(of:other),.missing)
        app.choose(file,for:other)
        XCTAssertEqual(app.ownTrack(for:other)?.id,file.id)
        app.choose(nil,for:other)
        XCTAssertNil(app.ownTrack(for:other))
    }
}

/// Answers in the form of Google's documentation.
private final class DriveFixture: URLProtocol, @unchecked Sendable {
    struct State {
        var challenge = "", life = 3600, renewals = 0, later = false, silent = false, revoked = false, whole = false, bare = false, made = false, damaged = false, deleted = false
        var media = [String:Int]()
    }
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var state = State()
        var value: State { lock.withLock { state } }
        func set(_ change: (inout State) -> Void) { lock.withLock { change(&state) } }
    }
    static let state = Box()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func fail() { client?.urlProtocol(self,didFailWithError:URLError(.badServerResponse)) }
    private func json(_ body: [String:Any],_ status: Int = 200) {
        guard let url = request.url, let data = try? JSONSerialization.data(withJSONObject:body) else { return fail() }
        send(url,status,data,["Content-Type":"application/json"])
    }
    private func send(_ url: URL,_ status: Int,_ data: Data,_ headers: [String:String]) {
        guard let reply = HTTPURLResponse(url:url,statusCode:status,httpVersion:"HTTP/1.1",headerFields:headers.merging(["Content-Length":String(data.count)]) { a,_ in a }) else { return fail() }
        client?.urlProtocol(self,didReceive:reply,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:data)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func form() -> [String:String] {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating:0,count:4096)
            while case let count = stream.read(&buffer,maxLength:buffer.count), count > 0 { data.append(contentsOf:buffer.prefix(count)) }
        }
        var parts = URLComponents()
        parts.percentEncodedQuery = String(decoding:data,as:UTF8.self)
        return Dictionary((parts.queryItems ?? []).map { ($0.name,$0.value ?? "") },uniquingKeysWith:{ a,_ in a })
    }

    private static func file(_ id: String,_ name: String,_ type: String,_ mark: String) -> [String:Any] {
        ["id":id,"name":name,"mimeType":type,"size":"1000","md5Checksum":mark]
    }

    override func startLoading() {
        let state = Self.state.value
        guard !state.silent, let url = request.url, url.scheme == "https", let parts = URLComponents(url:url,resolvingAgainstBaseURL:false) else { return fail() }
        if url.host == "oauth2.googleapis.com" {
            guard request.httpMethod == "POST" else { return fail() }
            let form = form()
            if url.path == "/revoke" { return json([:]) }
            if form["grant_type"] == "refresh_token" {
                guard form["refresh_token"] == "refresh-1", !state.revoked else { return json(["error":"invalid_grant"],400) }
                Self.state.set { $0.renewals += 1 }
                return json(["access_token":"access-\(state.renewals + 2)","expires_in":state.life])
            }
            guard form["grant_type"] == "authorization_code", form["client_secret"] == nil,
                  DriveLogin.web(Data(SHA256.hash(data:Data((form["code_verifier"] ?? "").utf8)))) == state.challenge else { return json(["error":"invalid_grant"],400) }
            return json(["access_token":"access-1","expires_in":state.life,"refresh_token":"refresh-1",
                         "scope":form["code"] == "no-scope" ? "openid" : DriveLogin.permission])
        }
        guard url.host == "www.googleapis.com", url.path.hasPrefix("/drive/v3/"), request.value(forHTTPHeaderField:"Authorization")?.hasPrefix("Bearer access-") == true
        else { return json(["error":["code":401]],401) }
        func query(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        if url.lastPathComponent == "about" { return json(["user":["displayName":"Listener","emailAddress":"listener@example.invalid","permissionId":"0042"]]) }
        if url.lastPathComponent == "files" {
            let q = query("q") ?? ""
            guard q.contains("trashed = false") else { return fail() }
            let sub = Self.file("folder-sub","Slowed",DriveFile.folderType,""), later = Self.file("file-later","HARDX, NX!ZE - Later Song - Slowed.flac","audio/flac","m3")
            if q.contains("'root'") {
                let notes = Self.file("file-notes","notes.pdf","application/pdf","m4")
                if !state.bare { return json(["files":[Self.file("folder-main","Music",DriveFile.folderType,""),notes]]) }
                return json(["files":state.made ? [Self.file("folder-luno","Luno Music",DriveFile.folderType,""),notes] : [notes]])
            }
            if q.contains("'folder-luno'") {
                return json(["files":[Self.file("file-control","Artist - Control.mp3","audio/mpeg","m6"),Self.file("file-pulse","Luno-Test-Pulse.flac","audio/flac","m1")]])
            }
            if q.contains("'folder-none'") { return json(["files":[Any]()]) }
            if q.contains("'folder-main'") {
                if query("pageToken") == nil { return json(["files":[sub,Self.file("file-pulse","Artist - Pulse.flac","audio/flac","m1")],"nextPageToken":"two"]) }
                return json(["files":[Self.file("file-notes","notes.pdf","application/pdf","m4"),Self.file("file-video","clip.mp4","video/mp4","m5")]])
            }
            return json(["files":[Self.file("file-coast","Artist - Coast.m4a","audio/mp4","m2")] + (state.later ? [later] : [])])
        }
        let id = url.lastPathComponent
        let (name,ending,type) = id == "file-coast" ? ("Coast","m4a","audio/mp4") : id == "file-control" ? ("Control","mp3","audio/mpeg") : ("Pulse","flac","audio/flac")
        guard ["file-pulse","file-coast","file-later","file-control"].contains(id),
              let source = Bundle(for:DriveTests.self).url(forResource:name,withExtension:ending),
              var bytes = try? Data(contentsOf:source) else { return fail() }
        if state.deleted { return json(["error":["code":404,"errors":[["reason":"notFound"]]]],404) }
        if query("fields") == "size,md5Checksum" {
            return json(["size":String(bytes.count),"md5Checksum":Insecure.MD5.hash(data:bytes).map { String(format:"%02x",$0) }.joined()])
        }
        guard query("alt") == "media" else { return fail() }
        // The same sound without names inside: only the name of the file tells what it is.
        if id == "file-later" {
            for (name,other) in [("title=Pulse","xitle=Pulse"),("artist=Luno","xrtist=Luno")] {
                if let place = bytes.range(of:Data(name.utf8)) { bytes.replaceSubrange(place,with:Data(other.utf8)) }
            }
        }
        Self.state.set { $0.media[id,default:0] += 1 }
        if state.damaged, request.value(forHTTPHeaderField:"Range") == nil { bytes[bytes.count / 2] ^= 0xff }
        guard let range = request.value(forHTTPHeaderField:"Range"), range.hasPrefix("bytes=") else {
            Self.state.set { $0.whole = true }
            return send(url,200,bytes,["Content-Type":type])
        }
        let limits = range.dropFirst(6).split(separator:"-",omittingEmptySubsequences:false)
        guard limits.count == 2, let start = Int(limits[0]), bytes.indices.contains(start) else { return fail() }
        let end = min(Int(limits[1]) ?? .max,bytes.count - 1)
        send(url,206,bytes.subdata(in:start..<(end + 1)),["Content-Type":type,"Accept-Ranges":"bytes","Content-Range":"bytes \(start)-\(end)/\(bytes.count)"])
    }
}
