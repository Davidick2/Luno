import SwiftUI
import SafariServices

struct LyricsLinks:View {
    let item:Track
    @State private var page:Page?
    struct Page:Identifiable {
        let id:String
        let url:URL
    }
    static func sites(_ item:Track) -> [Page] {
        let cleaned = LRCLib.cleaned(item)
        let term = DiscoveryLinks.encoded(cleaned.artist + " " + cleaned.title)
        return [("Genius","https://genius.com/search?q="),
                ("Musixmatch","https://www.musixmatch.com/search/"),
                ("Lyrics.com","https://www.lyrics.com/lyrics/")].compactMap { name,path in
            guard let url = URL(string:path+term) else { return nil }
            return Page(id:name,url:url)
        }
    }
    var body: some View {
        Menu {
            ForEach(Self.sites(item)) { site in
                Button(site.id) { page = site }
            }
        } label: { Label("Шукати текст на сайтах",systemImage:"globe") }
        .font(.subheadline.bold()).buttonStyle(.bordered)
        .sheet(item:$page) { LyricsBrowser(url:$0.url) }
    }
}

private struct LyricsBrowser:UIViewControllerRepresentable {
    let url:URL
    func makeUIViewController(context:Context) -> SFSafariViewController { SFSafariViewController(url:url) }
    func updateUIViewController(_ controller:SFSafariViewController,context:Context) {}
}
