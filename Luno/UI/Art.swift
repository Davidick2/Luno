import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO

extension Color {
    init(hex: String) {
        let v = UInt64(hex, radix: 16) ?? 0xFF785F
        self.init(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}

enum Palette {
    static let colors = ["1ED760", "FF785F", "F2B753", "89D977", "50DCC6", "70B6FF", "B49AFF", "FF87C0"]
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let accents: NSCache<NSURL, NSString> = {
        let cache = NSCache<NSURL, NSString>()
        cache.countLimit = 96
        return cache
    }()
    static func accent(_ hex: String, dark: Bool) -> Color {
        let color = UIColor(Color(hex: hex))
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return Color(hue: Double(h), saturation: Double(dark ? s : max(0.78, s)),
                     brightness: Double(dark ? b : min(0.70, b * 0.73)))
    }

    static func extract(_ url: URL) -> String? {
        if let hit = accents.object(forKey: url as NSURL) {
            return hit.length == 0 ? nil : hit as String
        }
        // The root tint, player and lyrics all ask for the same album color.
        // A 64 px sample is sufficient, even when the file is a large JPEG.
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sample = CoverThumbnails.decode(source, pixels: 64) else { return nil }
        let value = average(CIImage(cgImage: sample))
        accents.setObject((value ?? "") as NSString, forKey: url as NSURL)
        return value
    }

    /// Hue, saturation and brightness of the whole picture.
    static func mean(_ input: CIImage) -> (hue: CGFloat, saturation: CGFloat, brightness: CGFloat)? {
        let filter = CIFilter.areaAverage()
        filter.inputImage = input
        filter.extent = input.extent
        guard let image = filter.outputImage else { return nil }
        var rgba = [UInt8](repeating: 0, count: 4)
        context.render(image, toBitmap: &rgba, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let source = UIColor(red: CGFloat(rgba[0]) / 255, green: CGFloat(rgba[1]) / 255,
                             blue: CGFloat(rgba[2]) / 255, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        return source.getHue(&h, saturation: &s, brightness: &b, alpha: &a) ? (h, s, b) : nil
    }

    private static func average(_ input: CIImage) -> String? {
        guard let color = mean(input), color.saturation > 0.08 else { return nil }
        let vivid = UIColor(hue: color.hue, saturation: min(0.75, max(0.45, color.saturation * 1.6)), brightness: 1, alpha: 1)
        var r: CGFloat = 0, g: CGFloat = 0, blue: CGFloat = 0, a: CGFloat = 0
        vivid.getRed(&r, green: &g, blue: &blue, alpha: &a)
        return String(format: "%02X%02X%02X", Int(r * 255), Int(g * 255), Int(blue * 255))
    }
}

/// One solid colour taken from a sleeve: for the mini player, the song page and its cards.
struct CoverShade: Equatable, Sendable {
    var hue = 0.0
    var saturation = 0.0
    static let neutral = CoverShade()
    /// Dark enough for white text.
    var deep: Color { Color(hue:hue,saturation:saturation,brightness:saturation == 0 ? 0.30 : 0.42) }
    /// Light enough for large black letters.
    var card: Color { Color(hue:hue,saturation:saturation * 0.85,brightness:0.68) }

    static func read(_ image: CGImage) -> CoverShade {
        guard let color = Palette.mean(CIImage(cgImage:image)), color.saturation > 0.06 else { return .neutral }
        return CoverShade(hue:Double(color.hue),saturation:Double(min(0.72,max(0.30,color.saturation * 1.45))))
    }

    static func load(_ url: URL?) async -> CoverShade {
        guard let url, let image = await CoverThumbnails.shared.image(url,pixels:180)?.cgImage else { return .neutral }
        return await Task.detached(priority:.utility) { read(image) }.value
    }
}

/// The player background: the sleeve's colour on top that fades to almost black.
struct ShadeBackdrop: View {
    let shade: CoverShade
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        ZStack {
            Color(hex:"121212")
            LinearGradient(stops:[.init(color:shade.deep,location:0),.init(color:shade.deep.opacity(0.62),location:0.45),
                                  .init(color:.clear,location:1)],startPoint:.top,endPoint:.bottom)
        }
        .animation(reduced ? nil : .easeInOut(duration:0.6),value:shade)
        .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
    }
}

// Only the foreground player moves. Gradients are composited by SwiftUI without
// reprocessing a full-resolution photograph on every playback clock tick.
struct AlbumAtmosphere: View {
    let item: Track
    let playing: Bool
    @EnvironmentObject private var model: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("luno.artMotion") private var animatedArt = true
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var flow = false
    @State private var hue: String?

    private var moving: Bool { playing && animatedArt && !lowPower && !reduced && phase == .active }
    private var dark: Bool { scheme == .dark }
    private var artID: String? { item.hasArt && model.library.adaptive ? item.id : nil }

    var body: some View {
        let tint = Color(hex: hue ?? model.library.accent)
        GeometryReader { frame in
            let radius = max(frame.size.width, frame.size.height * 0.6)
            ZStack {
                Color(hex: dark ? "080B18" : "F8F9FF")
                RadialGradient(colors: [tint.opacity(dark ? 0.64 : 0.48), .clear],
                               center: UnitPoint(x: flow ? 0.85 : 0.12, y: flow ? 0.12 : 0.28),
                               startRadius: 0, endRadius: radius * 1.08)
                RadialGradient(colors: [Color(hex: "296EDF").opacity(dark ? 0.46 : 0.25), .clear],
                               center: UnitPoint(x: flow ? -0.15 : 0.92, y: flow ? 0.21 : 0.02),
                               startRadius: 0, endRadius: radius)
                RadialGradient(colors: [Color(hex: "8250D5").opacity(dark ? 0.30 : 0.16), .clear],
                               center: UnitPoint(x: flow ? 0.78 : 0.09, y: flow ? 0.86 : 1.05),
                               startRadius: 0, endRadius: radius * 0.86)
                LinearGradient(colors: [Color.primary.opacity(0), Color(uiColor: .systemBackground).opacity(0.39)],
                               startPoint: .center, endPoint: .bottom)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .animation(reduced || !animatedArt || lowPower ? nil : .easeInOut(duration: 1.1), value: hue)
        .onChange(of: moving, initial: true) { _, enabled in
            let drift = Animation.easeInOut(duration: 9).repeatForever(autoreverses: true)
            withAnimation(enabled ? drift : nil) { flow = enabled }
        }
        .task(id: artID) {
            guard let id = artID else { hue = nil; return }
            let url = model.store.art(id)
            let next = await Task.detached(priority: .utility) { Palette.extract(url) }.value
            if !Task.isCancelled { hue = next }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

// NSCache is thread-safe. SwiftUI can use a decoded cache hit during its first
// layout pass, without waiting for a task or painting a placeholder first.
private final class ThumbnailMemory: @unchecked Sendable {
    private let images = NSCache<NSString, UIImage>()
    init() {
        images.totalCostLimit = 36 * 1024 * 1024
        images.countLimit = 320
    }

    func lookup(_ key: NSString) -> UIImage? { images.object(forKey: key) }

    func insert(_ image: UIImage, key: NSString, cost: Int) {
        images.setObject(image, forKey: key, cost: cost)
    }
}

actor CoverThumbnails {
    static let shared = CoverThumbnails()
    static let folder = URL.cachesDirectory.appendingPathComponent("LunoCovers")
    /// `CacheKeeper` changes its size together with the chosen limit.
    static let disk = URLCache(memoryCapacity: 4 * 1024 * 1024, diskCapacity: 48 * 1024 * 1024, directory: folder)
    private nonisolated let memory = ThumbnailMemory()
    private let session: URLSession

    // A row, playlist tile and mini-player often request one sleeve at once.
    // The last disappearing consumer cancels the shared network request.
    private struct Flight {
        let task: Task<UIImage?, Never>
        var readers: Set<UUID>
    }
    private var flights: [String: Flight] = [:]

    init(session: URLSession? = nil) {
        if let session { self.session = session; return }
        let config = URLSessionConfiguration.default
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForResource = 15
        // Only public artwork goes over this session. Keep server expiry
        // rules, bound the disk cache and never cache audio here.
        config.urlCache = Self.disk

        self.session = URLSession(configuration: config)
    }

    nonisolated func cached(_ url: URL, pixels: Int) -> UIImage? {
        memory.lookup("\(pixels)|\(url.absoluteString)" as NSString)
    }

    func image(_ url: URL, pixels: Int) async -> UIImage? {
        guard !Task.isCancelled, (1...1080).contains(pixels) else { return nil }
        let key = "\(pixels)|\(url.absoluteString)"
        if let hit = memory.lookup(key as NSString) { return hit }
        let reader = UUID()
        let task: Task<UIImage?, Never>
        if let active = flights[key] {
            task = active.task
            flights[key]?.readers.insert(reader)
        } else {
            task = Task { await self.load(url, pixels: pixels, key: key) }
            flights[key] = Flight(task: task, readers: [reader])
        }
        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { await self.release(reader, for: key) }
        }
        release(reader, for: key)
        return Task.isCancelled ? nil : result
    }

    private func release(_ reader: UUID, for key: String) {
        guard flights[key]?.readers.remove(reader) != nil,
              flights[key]?.readers.isEmpty == true else { return }
        flights.removeValue(forKey: key)?.task.cancel()
    }

    // Only Audius-style content paths expose these thumbnail variants.
    // Keep an original fallback for nodes that do not serve the smaller JPEG.
    static func candidates(_ url: URL, pixels: Int) -> [URL] {
        guard pixels <= 540, url.path.hasPrefix("/content/"),
              url.query == nil, url.fragment == nil, url.lastPathComponent == "1000x1000.jpg" else { return [url] }
        let name = pixels <= 180 ? "150x150.jpg" : "480x480.jpg"
        return [url.deletingLastPathComponent().appendingPathComponent(name), url]
    }

    private func load(_ url: URL, pixels: Int, key: String) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        var thumb: CGImage?
        if url.isFileURL {
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
                thumb = Self.decode(source, pixels: pixels)
            }
        } else {
            guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil else { return nil }
            for candidate in Self.candidates(url, pixels: pixels) {
                guard !Task.isCancelled else { return nil }
                let request = URLRequest(url: candidate, timeoutInterval: 10)
                guard let (data, reply) = try? await session.data(for: request),
                      !Task.isCancelled, let http = reply as? HTTPURLResponse else { return nil }
                if http.statusCode == 429 { return nil }
                guard http.statusCode == 200, (1...8 * 1024 * 1024).contains(data.count),
                      let source = CGImageSourceCreateWithData(data as CFData, nil) else { continue }
                if let decoded = Self.decode(source, pixels: pixels) { thumb = decoded; break }
            }
        }
        guard !Task.isCancelled, let thumb else { return nil }
        let result = UIImage(cgImage: thumb)
        memory.insert(result, key: key as NSString, cost: thumb.bytesPerRow * thumb.height)
        return result
    }

    fileprivate static func decode(_ source: CGImageSource, pixels: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// An honest neutral tile for a recording that was published without a picture.
struct PlainSleeve: View {
    var symbol = "music.note"
    var body: some View {
        Color(white: 0.17).overlay {
            Image(systemName: symbol).resizable().scaledToFit().foregroundStyle(Color(white: 0.6))
                .scaleEffect(0.34)
        }
    }
}

struct Cover: View {
    let item: Track
    var radius: CGFloat = 10
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            if !item.hasArt, item.isSubsonic, model.online, model.subsonic != nil { ServerCover(track: item) }
            else {
                CoverFace(id: item.id, localRoot: item.hasArt ? model.store.root : nil,
                          remote: model.online ? item.artworkURL : nil)
            }
        }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .accessibilityHidden(true)
    }
}

// This view has no global model subscription. Query edits, likes and unrelated
// library updates leave geometry, thumbnail selection and the task untouched.
private struct CoverFace: View {
    let id: String
    let localRoot: URL?
    let remote: URL?
    @Environment(\.displayScale) private var scale

    var body: some View {
        let url = localRoot.map { MediaStore(root: $0).art(id) } ?? remote
        Color.clear.aspectRatio(1, contentMode: .fit)
            .overlay {
                if let url, url.isFileURL || url.scheme?.lowercased() == "https" {
                    GeometryReader { geo in
                        let width = geo.size.width * scale
                        if width > 0 {
                            let bucket = width <= 180 ? 180 : (width <= 540 ? 540 : 1080)
                            LoadedCover(url: url, pixels: bucket)
                                .frame(width: geo.size.width, height: geo.size.height)
                                .clipped()
                        }
                    }
                } else {
                    PlainSleeve()
                }
            }
    }
}

/// The real album sleeve of a saved playlist song, fetched when its row is visible.
struct SongCover: View {
    let song: SongReference
    var large = false
    @EnvironmentObject private var model: AppModel
    var body: some View {
        Group {
            if model.online, let url = song.artwork(large: large) {
                LoadedCover(url: url, pixels: large ? 640 : 180)
            } else {
                PlainSleeve()
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: large ? 8 : 4, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct LoadedCover: View {
    let url: URL
    let pixels: Int
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var displayed: UIImage?
    @State private var shownURL: URL?

    var body: some View {
        let cache = CoverThumbnails.shared
        let hit = (shownURL == url ? displayed : nil) ?? cache.cached(url, pixels: pixels)
        Color.clear
            .overlay {
                if let hit {
                    Image(uiImage: hit).resizable().scaledToFill()
                } else {
                    PlainSleeve()
                }
            }
            .task(id: "\(pixels)|\(url.absoluteString)") {
                if let picture = cache.cached(url, pixels: pixels) {
                    displayed = picture
                    shownURL = url
                    return
                }
                let picture = await cache.image(url, pixels: pixels)
                guard !Task.isCancelled else { return }
                withAnimation(reduced || pixels <= 180 ? nil : .easeOut(duration: 0.18)) {
                    displayed = picture
                    shownURL = url
                }
            }
            // Lazy stacks retain state for offscreen rows. Leave decoded images
            // in the bounded cache, never one strong reference per scrolled row.
            .onDisappear { displayed = nil }
    }
}
