import AVFoundation

/// The sound of unlocking. Waking the speakers can take more than a second, so that happens while Nod is still
/// looking, and never on the main thread, where it would hold up the animation.
final class Chime: @unchecked Sendable {
    private let queue = DispatchQueue(label: "chime", qos: .userInteractive)
    private var player: AVAudioPlayer?
    private let file: URL?
    init(_ file: URL? = Bundle.main.url(forResource: "unlock", withExtension: "wav")) { self.file = file }

    func prepare() { queue.async { [self] in _ = ready()?.prepareToPlay() } }
    /// From the start, even if it's still playing.
    func play() {
        queue.async { [self] in
            guard let player = ready() else { return }
            player.currentTime = 0
            player.play()
        }
    }
    /// Lets the speakers rest again when nothing came of it.
    func rest() { queue.async { [self] in if player?.isPlaying == false { player?.stop() } } }
    private func ready() -> AVAudioPlayer? {
        if player == nil, let file { player = try? AVAudioPlayer(contentsOf: file) }
        return player
    }
}
