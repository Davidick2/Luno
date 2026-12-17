import Foundation

/// The place and the length of the catalogue song that plays. It mirrors Luno's own engine,
/// so the bar, the song page and the lyrics all read one clock.
final class SongClock: ObservableObject {
    @Published var seconds = 0.0
    @Published var length = 0.0
    @Published var playing = false
    /// Hands the listener's commands to the engine.
    var drive: ((PlaybackEngine.Command) -> Void)?
    func play() { drive?(.play) }
    func stop() { drive?(.pause) }
    func seek(_ value: Double) { if value.isFinite { drive?(.seek(value)) } }
}
