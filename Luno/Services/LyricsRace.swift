import Foundation

extension LyricSheet {
    func untimed() throws -> LyricSheet {
        try LyricSheet(untimed:self)
    }

    private init(untimed sheet:LyricSheet) throws {
        lines = sheet.lines.filter { !$0.text.isEmpty }.map { Line(time:nil,text:$0.text) }
        guard !lines.isEmpty else { throw LyricsIssue.invalid }
        source = sheet.source
        credit = sheet.credit
        corroboratedBy = sheet.corroboratedBy
    }

    /// The same lines, evenly slower or faster.
    func stretched(_ factor: Double) -> LyricSheet { LyricSheet(stretching:self,by:factor) }

    private init(stretching sheet:LyricSheet,by factor:Double) {
        lines = sheet.lines.map { line in
            Line(time:line.time.map { $0 * factor },text:line.text,words:line.words.map { Word(time:$0.time * factor,text:$0.text) })
        }
        source = sheet.source
        credit = sheet.credit
        corroboratedBy = sheet.corroboratedBy
        approximate = sheet.approximate
    }

    /// Compare short sequences, not line breaks. Blank, repeated or very short
    /// strings cannot become independent evidence by matching a common word.
    func agrees(with other: LyricSheet) -> Bool {
        source != other.source && Self.similar(shingles,other.shingles)
    }

    var shingles:Set<String> {
        let tokens = Recording.words(String(lines.lazy.map(\.text).prefix(400).joined(separator:" ").prefix(16000)))
            .split(separator:" ").prefix(2000)
        let words = Array(tokens)
        guard words.count >= 8 else { return [] }
        return Set((0..<(words.count - 2)).map { words[$0...($0+2)].joined(separator:" ") })
    }

    static func similar(_ a:Set<String>,_ b:Set<String>) -> Bool {
        guard min(a.count,b.count) >= 5 else { return false }
        return 2 * a.intersection(b).count * 100 >= 72 * (a.count + b.count)
    }
}

enum LyricsRace {
    typealias Job = @Sendable () async throws -> LyricSheet?
    typealias Preview = @MainActor @Sendable (LyricSheet) -> Void
    private enum Event: Sendable {
        case result(LyricSheet?)
        case failure(LyricsIssue)
        case settled
        case deadline
    }
    private struct Reading {
        var sheet:LyricSheet
        let shingles:Set<String>
    }

    // Some server libraries ignore cancellation. An AsyncStream lets the UI
    // finish at the absolute deadline even if a transport is still unwinding.
    // A timed text that a second site confirms ends the search at once. Otherwise the first text is compared
    // with everything that arrives during `grace`. `preview` then shows it while slower sites still answer.
    static func run(_ jobs:[Job], deadline:ContinuousClock.Instant,grace:Duration = .milliseconds(900),
                    preview:Preview? = nil) async throws -> LyricSheet {
        try Task.checkCancellation()
        guard deadline > .now else { throw LyricsIssue.timeout }
        guard !jobs.isEmpty else { throw LyricsIssue.notFound }
        let (events,sink) = AsyncStream<Event>.makeStream()
        var tasks:[Task<Void,Never>] = jobs.map { job in
            Task<Void,Never> {
                do { sink.yield(.result(try await job())) }
                catch let error as LyricsIssue { sink.yield(.failure(error)) }
                catch { sink.yield(.failure(.unavailable)) }
            }
        }
        tasks.append(Task {
            do {
                try await Task.sleep(until:deadline,clock:.continuous)
                sink.yield(.deadline)
            } catch {}
        })
        defer {
            sink.finish()
            for task in tasks { task.cancel() }
        }
        var remaining = jobs.count
        var readings = [Reading]()
        var failures = [LyricsIssue]()
        var expired = false, waiting = false, settled = false, shown = -1
        for await event in events {
            try Task.checkCancellation()
            switch event {
            case .deadline: expired = true
            case .settled: settled = true
            case let .failure(issue):
                remaining -= 1
                failures.append(issue)
            case let .result(result):
                remaining -= 1
                if let result {
                    switch result.source {
                    case .imported,.embedded,.device,.server,.subsonic: return result
                    default: add(result,to:&readings)
                    }
                }
            }
            if let found = best(readings) {
                if found.corroboratedBy != nil, found.timed, !found.approximate { return found }
                if settled {
                    if let preview {
                        if shown != rank(found) { shown = rank(found); await preview(found) }
                    } else if found.timed || found.corroboratedBy != nil { return found }
                }
                if !waiting {
                    waiting = true
                    tasks.append(Task {
                        do {
                            try await Task.sleep(for:grace)
                            sink.yield(.settled)
                        } catch {}
                    })
                }
            }
            if remaining == 0 || expired { break }
        }
        try Task.checkCancellation()
        // Every source already matched title and artist. Without a second opinion the
        // screen says so, instead of hiding the only words that were found.
        if let found = best(readings) { return found }
        if failures.contains(.instrumental) { throw LyricsIssue.instrumental }
        if expired { throw LyricsIssue.timeout }
        if failures.contains(.missingArtist) { throw LyricsIssue.missingArtist }
        if failures.contains(.notFound) { throw LyricsIssue.notFound }
        throw LyricsIssue.unavailable
    }

    private static func rank(_ sheet:LyricSheet) -> Int {
        let order:[LyricSheet.Source] = [.lrclib,.unison,.netease,.kugou,.azlyrics]
        return (sheet.timed ? (sheet.approximate ? 50 : 0) : 100) + (order.firstIndex(of:sheet.source) ?? order.count)
    }

    // Each arrival is compared once with the earlier ones. Two requests to one site count once, the better one stays.
    private static func add(_ sheet:LyricSheet,to readings:inout [Reading]) {
        if let same = readings.firstIndex(where:{ $0.sheet.source == sheet.source }) {
            guard rank(sheet) < rank(readings[same].sheet) else { return }
            readings.remove(at:same)
        }
        var next = Reading(sheet:sheet,shingles:sheet.shingles)
        for i in readings.indices where LyricSheet.similar(readings[i].shingles,next.shingles) {
            if next.sheet.corroboratedBy == nil { next.sheet.corroboratedBy = readings[i].sheet.source }
            if readings[i].sheet.corroboratedBy == nil { readings[i].sheet.corroboratedBy = sheet.source }
        }
        readings.append(next)
    }

    private static func best(_ readings:[Reading]) -> LyricSheet? {
        let sheets = readings.map(\.sheet), agreed = sheets.filter { $0.corroboratedBy != nil }
        return (agreed.isEmpty ? sheets : agreed).min { rank($0) < rank($1) }
    }

    static func lookup(_ raw:Track,store:MediaStore? = nil,online:Bool = true,
                       publicSearch:Bool = true,cached:LyricSheet? = nil,
                       deadline:ContinuousClock.Instant = .now.advanced(by:.milliseconds(4650)),
                       preview:Preview? = nil) async throws -> LyricSheet {
        let item = LRCLib.cleaned(raw)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 4.35
        config.timeoutIntervalForRequest = 4
        let session = URLSession(configuration:config)
        defer { session.invalidateAndCancel() }
        var jobs:[Job] = []
        if let store {
            do {
                return try await run([{ await store.localLyrics(for:raw) ?? cached }],deadline:deadline)
            } catch LyricsIssue.notFound {} catch LyricsIssue.unavailable {}
        }
        if online, let id = raw.remoteID, !raw.isDrive {
            jobs.append { try await MusicServers.lyrics(id:id) }
        }
        if online, publicSearch, cached == nil {
            if (try? LRCLib.request(for:item,search:true)) != nil {
                // Slowed and sped-up versions share the words of the original, and its lines at another speed.
                let title = LyricSites.original(item.title)
                var song = item
                song.title = LyricMatch.core(title ?? item.title)
                let words = song, variant = title != nil
                let ask:@Sendable (URLRequest) async throws -> Data = { try await LRCLib.fetch($0,session:session) }
                jobs.append {
                    if variant, let own = try? await LRCLib.direct(item,fetch:ask) { return own }
                    return try await LRCLib.direct(words,variant:variant,fetch:ask)
                }
                jobs.append { try await LRCLib.search(words,variant:variant,fetch:ask) }
                jobs.append { try await LRCLib.other(words,session:session) }
                jobs.append {
                    let request = try Unison.request(for:words)
                    let data = try await LRCLib.fetch(request,session:session,host:"unison.betterlyrics.org",limit:750_000)
                    let sheet = try Unison.decode(data,for:words)
                    if variant { return try sheet.untimed() }
                    if let end = sheet.lines.last?.time, item.duration > 0, end > item.duration + 1 {
                        return try sheet.untimed()
                    }
                    return sheet
                }
                jobs += LyricSites.jobs(words,variant:variant,session:session)
            } else { jobs.append { throw LyricsIssue.missingArtist } }
        }
        return try await run(jobs,deadline:deadline,preview:preview)
    }
}
