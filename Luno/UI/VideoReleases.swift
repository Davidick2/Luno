import SwiftUI
import WebKit
import UIKit

/// IDs from artist and distributor pages, never extracted media URLs.
enum VideoIndex {
    static let entries: [String:String] = {
        guard let file = Bundle.main.url(forResource:"VideoReleases",withExtension:"json"),
              let data = try? Data(contentsOf:file),
              let map = try? JSONDecoder().decode([String:String].self,from:data) else { return [:] }
        return map.filter { $0.value.range(of:"^[A-Za-z0-9_-]{11}$",options:.regularExpression) != nil }
    }()

    static let originals = SpotifyShelf.index.lists.prefix(6).flatMap(\.tracks)
    static let homeIDs = ids(originals)
    static let captions = Dictionary(originals.compactMap { song -> (String,String)? in
        guard let id = entries[song.link] else { return nil }
        return (id, song.artist + " — " + song.title)
    },uniquingKeysWith:{ first,_ in first })
    static let matches = Dictionary(grouping:originals.filter { entries[$0.link] != nil },by:\.key)

    static func video(_ song: SongReference) -> String? {
        guard let candidates = matches[song.key] else { return nil }
        let valid = candidates.filter { source in
            if let a = OwnBook.code(song.isrc), let b = OwnBook.code(source.isrc), a != b { return false }
            return (song.link == source.link && song.durationMS == source.durationMS) ||
                (song.seconds > 0 && abs(song.seconds - source.seconds) <= 2)
        }
        let ids = Set(valid.compactMap { entries[$0.link] })
        return ids.count == 1 ? ids.first : nil
    }

    static func ids(_ songs: [SongReference]) -> [String] {
        var seen = Set<String>()
        return songs.compactMap { entries[$0.link] }.filter { seen.insert($0).inserted }
    }
}

struct YouTubePlayer: UIViewRepresentable {
    let ids: [String]
    /// Only for a player that is already on screen.
    var autoplay = false
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.websiteDataStore = .nonPersistent()
        if autoplay { config.mediaTypesRequiringUserActionForPlayback = [] }
        let view = WKWebView(frame:.zero,configuration:config)
        guard let first = ids.first, let bundle = Bundle.main.bundleIdentifier else { return view }
        var c = URLComponents(string:"https://www.youtube.com/embed/" + first)
        var items = [URLQueryItem(name:"playsinline",value:"1")]
        if autoplay { items.append(URLQueryItem(name:"autoplay",value:"1")) }
        if ids.count > 1 { items.append(URLQueryItem(name:"playlist",value:ids.dropFirst().joined(separator:","))) }
        c?.queryItems = items
        if let url = c?.url {
            var request = URLRequest(url:url)
            request.setValue("https://" + bundle.lowercased(),forHTTPHeaderField:"Referer")
            view.load(request)
        }
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: ()) {
        view.pauseAllMediaPlayback(completionHandler:nil)
        view.stopLoading()
    }
}

struct VideoReleases: View {
    let ids: [String]
    @EnvironmentObject private var model: AppModel
    @State private var visible = false
    @State private var start = 0
    private var batch: [String] { Array(ids.dropFirst(start).prefix(40)) }
    var body: some View {
        if model.online, !ids.isEmpty {
            Button {
                model.command(.pause)
                start = 0
                visible = true
            } label: {
                Label(ids.count == 1 ? "Слухати в Luno · YouTube" : "Слухати · YouTube · \(ids.count)",systemImage:"play.rectangle.fill")
                    .font(.subheadline.bold()).frame(minHeight:44)
            }.buttonStyle(.bordered)
            .sheet(isPresented:$visible) {
                VStack(spacing:12) {
                    HStack {
                        Text("YouTube").font(.headline)
                        Spacer()
                        Button("Закрити") { visible = false }
                    }
                    YouTubePlayer(ids:batch).id(start).frame(minWidth:200,minHeight:200)
                    if ids.count > 1 {
                        Menu("Почати з пісні…") {
                            ForEach(ids.indices,id:\.self) { i in
                                Button(VideoIndex.captions[ids[i]] ?? ids[i]) { start = i }
                            }
                        }
                    }
                    if ids.count > 40 {
                        HStack {
                            Button("Назад") { start = max(start-40,0) }.disabled(start == 0)
                            Spacer()
                            Text("\(start+1)–\(start+batch.count) із \(ids.count)").monospacedDigit()
                            Spacer()
                            Button("Далі") { start += 40 }.disabled(start+40 >= ids.count)
                        }
                    }
                    Text("Натисни ▶ у плеєрі. Якщо відео недоступне, обери іншу пісню. Якість визначає YouTube. Тримай плеєр відкритим.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding().presentationDetents([.large])
            }
        }
    }
}
