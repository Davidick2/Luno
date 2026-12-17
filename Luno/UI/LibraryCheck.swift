import SwiftUI

/// A short, repeatable check on the owner's device. Never edits the queue or uploads audio.
struct LibraryCheck: View {
    @EnvironmentObject private var model:AppModel
    @State private var running = false
    @State private var results = [String]()
    @State private var testedOnline = false

    var body: some View {
        List {
            Section {
                Button { running = true } label: {
                    HStack {
                        Text(running ? "Перевіряю…" : "Запустити перевірку")
                        Spacer()
                        if running { ProgressView() }
                        else { Image(systemName:"play.circle.fill") }
                    }
                }.disabled(running)
            } footer: {
                Text(model.online
                     ? "Перевіряє пошук для перших 50 позицій AGGRESSIVE GYM MOTIVATION та наявність копій. Для тесту тексту надсилається тільки запит YNW Melly — Murder on My Mind на 10 сайтів із текстами."
                     : "Без мережі перевіряються каталог і копії на iPhone.")
            }
            if !results.isEmpty {
                Section("Результати на цьому iPhone") {
                    ForEach(results,id:\.self) { Text($0).font(.subheadline) }
                }
                Section {
                    Text("Збіг у каталозі означає правильне посилання. Щоб звірити сам звук, відкрий «Якість джерела» у плеєрі локального треку та вибери еталонний файл.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Перевірка Luno")
        .navigationBarTitleDisplayMode(.inline)
        .task(id:running) {
            guard running else { return }
            results.removeAll()
            testedOnline = model.online
            let items = model.all
            let store = model.store
            let report = await Self.local(items,store:store)
            guard !Task.isCancelled else { return }
            results = report
            if testedOnline, model.online, let reference = SpotifyShelf.requested.first {
                let start = ContinuousClock.now
                do {
                    let sheet = try await LyricsRace.lookup(reference.lyricItem)
                    guard !Task.isCancelled else { return }
                    let duration = start.duration(to:.now).components
                    let seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
                    let sources = sheet.source.rawValue + (sheet.corroboratedBy.map { " + " + $0.rawValue } ?? "")
                    let timed = sheet.timed ? "з часовими мітками" : "без часових міток"
                    results.append("Текст · \(sources) · \(seconds.formatted(.number.precision(.fractionLength(2)))) с, \(timed)")
                    if sheet.corroboratedBy == nil { results.append("Немає незалежного підтвердження тексту.") }
                } catch {
                    if !Task.isCancelled { results.append("Текст · " + error.localizedDescription) }
                }
            } else { results.append("Тест онлайн-тексту пропущено.") }
            if !Task.isCancelled { running = false }
        }
        .onChange(of:model.online) { _,online in
            if running && testedOnline && !online { running = false; results.append("Онлайн-перевірку зупинено.") }
        }
        .onDisappear { running = false }
    }

    nonisolated static func local(_ tracks:[Track],store:MediaStore) async -> [String] {
        let first = Array((SpotifyShelf.index.lists.first?.tracks ?? []).prefix(50))
        guard first.count == 50 else { return ["Каталог пошкоджено або неповний."] }
        var missed = [String]()
        for song in first {
            if Task.isCancelled { return [] }
            guard let code = song.spotifyCode, SpotifyShelf.matches(song.title).first?.spotifyCode == code else {
                missed.append(song.title)
                continue
            }
        }
        let copies = SongIndex.localMatches(tracks.filter { store.file(for:$0) != nil },songs:first)
        return ["Пошук за назвою · \(50 - missed.count) з 50 правильних ID Spotify",
                "Файли на iPhone · \(copies.count) з 50 за виконавцем, назвою й тривалістю",
                "Файли з перевіреним кодеком Lossless · \(copies.values.filter { $0.audio.lossless }.count)"] +
            missed.map { "Інший перший результат · " + $0 }
    }
}
