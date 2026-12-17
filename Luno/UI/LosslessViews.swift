import SwiftUI

extension Mix {
    /// How independent labels usually tag this genre.
    var openTerm: String {
        switch self {
        case .hiphop: return "hip hop"
        case .house: return "house"
        case .electronic: return "electronic"
        case .chill: return "downtempo"
        case .pop: return "pop"
        case .techno: return "techno"
        case .drum: return "dnb"
        case .alternative: return "indie"
        case .soul: return "soul"
        case .trap: return "trap"
        case .rock: return "rock"
        case .deep: return "deep house"
        }
    }
}

struct ReleaseSleeve: View {
    let release: OpenLossless.Release
    var picture: URL?
    var body: some View {
        Color.clear.aspectRatio(1,contentMode:.fit)
            .overlay {
                if let url = picture ?? release.cover { LoadedCover(url:url,pixels:640) }
                else { PlainSleeve(symbol:release.concert ? "music.mic" : "opticaldisc") }
            }
            .clipShape(RoundedRectangle(cornerRadius:8,style:.continuous))
            .accessibilityHidden(true)
    }
}

private struct ReleaseCard: View {
    let release: OpenLossless.Release
    var body: some View {
        NavigationLink { ReleaseView(release:release) } label: {
            VStack(alignment:.leading,spacing:6) {
                ReleaseSleeve(release:release)
                Text(release.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text((release.concert ? "Концерт · " : "Альбом · ") + release.artist)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.multilineTextAlignment(.leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// A row of free FLAC albums. It stays hidden when nothing fits the search.
struct LosslessShelf: View {
    @EnvironmentObject private var model: AppModel
    var title = "Lossless без підписки"
    var query = ""
    @State private var releases = [OpenLossless.Release]()
    @State private var loaded: String?
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if !releases.isEmpty && loaded == query {
                VStack(alignment:.leading,spacing:3) {
                    Text(title).font(.title2.bold())
                    Text("FLAC · грає у фоні · можна зберегти офлайн").font(.caption).foregroundStyle(.secondary)
                }
                ScrollView(.horizontal,showsIndicators:false) {
                    LazyHStack(alignment:.top,spacing:13) {
                        ForEach(releases) { ReleaseCard(release:$0).frame(width:145) }
                    }
                }
            }
        }
        .task(id:query + "|\(model.online)") {
            guard model.online, loaded != query else { return }
            do {
                try await Task.sleep(for:.milliseconds(450))
                let found = try await OpenLossless.search(query,limit:16)
                try Task.checkCancellation()
                releases = found
                loaded = query
            } catch { /* The rest of the page stays useful without this row. */ }
        }
    }
}

struct LosslessGrid: View {
    @EnvironmentObject private var model: AppModel
    let query: String
    @State private var releases = [OpenLossless.Release]()
    @State private var loading = true
    @State private var failed = false
    @State private var attempt = 0
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Альбоми незалежних лейблів і концерти, якими дозволили ділитися самі артисти. Справжній FLAC без підписки. Хітів великих лейблів тут немає.")
                .font(.footnote).foregroundStyle(.secondary)
            if loading { ProgressView().frame(maxWidth:.infinity,minHeight:120) }
            else if failed {
                Text("Internet Archive зараз не відповідає.").foregroundStyle(.secondary)
                Button("Спробувати ще раз") { attempt += 1 }.buttonStyle(.bordered)
            } else if releases.isEmpty {
                Text("За цим запитом Lossless немає. Спробуй жанр або виконавця.").foregroundStyle(.secondary)
            }
            LazyVGrid(columns:[GridItem(.flexible(),spacing:14),GridItem(.flexible())],alignment:.leading,spacing:18) {
                ForEach(releases) { ReleaseCard(release:$0) }
            }
        }
        .task(id:"\(query)|\(attempt)|\(model.online)") {
            guard model.online else { releases = []; loading = false; return }
            loading = true; failed = false; releases = []
            do {
                try await Task.sleep(for:.milliseconds(400))
                let found = try await OpenLossless.search(query,limit:40)
                try Task.checkCancellation()
                releases = found
            } catch { if !Task.isCancelled { failed = true } }
            if !Task.isCancelled { loading = false }
        }
    }
}

struct ReleaseView: View {
    @EnvironmentObject private var model: AppModel
    let release: OpenLossless.Release
    @State private var songs = [Track]()
    @State private var loading = true
    @State private var failed = false
    @State private var attempt = 0
    var body: some View {
        ScrollView {
            LazyVStack(alignment:.leading,spacing:16) {
                ReleaseSleeve(release:release,picture:songs.first?.artworkURL).frame(width:220).frame(maxWidth:.infinity)
                    .shadow(color:.black.opacity(0.4),radius:22,y:10)
                VStack(alignment:.leading,spacing:5) {
                    Text(release.title).font(.title2.bold())
                    Text(release.artist).font(.subheadline.weight(.semibold))
                    Text((release.concert ? "Концерт" : "Альбом") + " · FLAC · без підписки").font(.caption).foregroundStyle(.secondary)
                }
                if !songs.isEmpty { StartCollection(items:songs) }
                if !model.online { OfflineHint() }
                else if loading { ProgressView().frame(maxWidth:.infinity,minHeight:90) }
                else if failed {
                    Text("Не вдалося відкрити альбом.").foregroundStyle(.secondary)
                    Button("Спробувати ще раз") { attempt += 1 }.buttonStyle(.bordered)
                } else if songs.isEmpty { Text("У цьому релізі немає відкритих FLAC.").foregroundStyle(.secondary) }
                TrackList(items:songs)
                Link("Сторінка запису в Internet Archive ↗",destination:release.page).font(.footnote)
            }.padding(17)
        }
        .background { MusicBackdrop() }
        .navigationTitle(release.title).navigationBarTitleDisplayMode(.inline)
        .task(id:"\(attempt)|\(model.online)") {
            guard model.online, songs.isEmpty else { return }
            loading = true; failed = false
            do {
                let found = try await OpenLossless.tracks(release)
                try Task.checkCancellation()
                songs = found
            } catch { if !Task.isCancelled { failed = true } }
            if !Task.isCancelled { loading = false }
        }
    }
}
