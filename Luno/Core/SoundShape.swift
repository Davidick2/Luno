import AVFoundation

/// The two switches of the page "Відтворення" that change the sound itself.
enum SoundShape {
    static let monoKey = "luno.mono"
    static let evenKey = "luno.evenLoudness"
    /// Forgotten when Luno closes, so nobody wonders later why the music sounds broken.
    static var distorted = false

    static func active(in defaults: UserDefaults = .standard) -> Bool {
        distorted || defaults.bool(forKey:monoKey) || defaults.bool(forKey:evenKey)
    }

    /// Songs that already have a tap hear the change at once.
    static func refresh(from defaults: UserDefaults = .standard) {
        luno_sound_options(defaults.bool(forKey:monoKey) ? 1 : 0,defaults.bool(forKey:evenKey) ? 1 : 0)
        luno_sound_drive(distorted ? 1 : 0)
    }

    /// With both switches off nothing is inserted, so the original samples reach the output untouched.
    @MainActor static func install(on item: AVPlayerItem) async {
        guard active() else { return }
        refresh()
        guard item.audioMix == nil, let track = try? await item.asset.loadTracks(withMediaType:.audio).first,
              item.audioMix == nil else { return }
        item.audioMix = luno_sound_mix(track)
    }
}

extension SoundShape {
    /// Distorted for one channel, as the tap does it.
    static func driven(_ samples: [Float]) -> [Float] {
        var copy = samples
        copy.withUnsafeMutableBufferPointer { place in
            guard let base = place.baseAddress else { return }
            var channels: [UnsafeMutablePointer<Float>?] = [base]
            luno_drive_run(&channels,1,1,Int32(place.count))
        }
        return copy
    }
}

/// The same arithmetic as in the tap, for whole arrays. Lets the tests hear what the switches do.
struct SoundLevel {
    private var level = LunoLevel()
    init() { luno_level_reset(&level) }
    var gain: Double { level.gain }

    mutating func run(_ left: [Float],_ right: [Float],mono: Bool,even: Bool,rate: Double = 44_100) -> ([Float],[Float]) {
        let block = 1024
        var first = [Float](), second = [Float]()
        for start in Swift.stride(from:0,to:left.count,by:block) {
            let size = min(block,left.count - start)
            // Both channels in one piece of memory, one after the other.
            var both = Array(left[start..<start + size]) + Array(right[start..<start + size])
            both.withUnsafeMutableBufferPointer { samples in
                guard let base = samples.baseAddress else { return }
                var channels: [UnsafeMutablePointer<Float>?] = [base,base + size]
                luno_level_run(&level,&channels,2,1,Int32(size),rate,mono ? 1 : 0,even ? 1 : 0)
            }
            first += both[0..<size]
            second += both[size..<size * 2]
        }
        return (first,second)
    }
}
