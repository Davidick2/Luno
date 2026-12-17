import SwiftUI
import CryptoKit

struct DirectAudio: View {
    let url: URL
    @EnvironmentObject private var model: AppModel
    @State private var artist = ""
    @State private var title = ""
    nonisolated static func accepts(_ url: URL) -> Bool {
        url.scheme == "https" && !(url.host ?? "").isEmpty &&
        url.user == nil && url.password == nil && url.query == nil && url.fragment == nil &&
        ["flac","m4a","wav","aiff","aif","mp3","aac"].contains(url.pathExtension.lowercased())
    }
    private var item: Track {
        let hash = SHA256.hash(data:Data(url.absoluteString.utf8)).map { String(format:"%02x",$0) }.joined()
        let name = url.deletingPathExtension().lastPathComponent
        var item = Track(id:"https-"+hash,title:title.isEmpty ? name : title,
                         artist:artist.isEmpty ? "Невідомий виконавець" : artist)
        item.directURL = url
        item.canDownload = true
        item.streamSource = "HTTPS"
        return item
    }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Label("Прямий потік",systemImage:"waveform").font(.headline)
            Text(url.host ?? "").font(.caption)
            TextField("Назва",text:$title)
            TextField("Виконавець",text:$artist)
            Text("Для дозволеного файлу. Посилання збережеться в бібліотеці. Якість визначиться після запуску.").font(.caption)
            Button("Слухати в Luno") { model.play(item,among:[item]) }.buttonStyle(.borderedProminent)
        }.padding().background(.thinMaterial,in:RoundedRectangle(cornerRadius:16))
        .onAppear { title = url.deletingPathExtension().lastPathComponent }
    }
}
