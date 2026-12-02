import Foundation
import AVFoundation

/// Game music (Ren 2026-12-02 13:13, "almost like Interstellar"): the bundled tracks in Audio/Music (*.m4a,
/// normalised to −18 LUFS, sources + licences in work/audio/MANIFEST.md and Settings → Credits) play as a shuffled
/// playlist with long crossfades, one player for the whole game (menu, builder, flight, stand never restart it).
/// Swapping the music = replacing the files in Audio/Music; nothing else names a track.
final class MusicPlaylist {
    static let crossfade: TimeInterval = 8
    private(set) var tracks: [URL] = []
    private var order: [Int] = []
    private var nextIndex = 0
    private var current: AVAudioPlayer? = nil
    private var fadingOut: AVAudioPlayer? = nil
    private var timer: Timer? = nil
    private var playing = false
    var volume: Float = 0.6 {
        didSet { current?.setVolume(volume, fadeDuration: 0.25) }
    }
    var hasTracks: Bool { !tracks.isEmpty }

    init() {
        // every music_*.m4a in the app bundle (xcodegen flattens Audio/Music into the bundle root)
        guard let dir = Bundle.main.resourceURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        tracks = names.filter { $0.hasPrefix("music_") && $0.hasSuffix(".m4a") }.sorted().map { dir.appendingPathComponent($0) }
    }

    func setPlaying(_ on: Bool) {
        guard hasTracks, on != playing else { return }
        playing = on
        if on {
            if current == nil { startNext(fadeIn: 4) } else { current?.play(); current?.setVolume(volume, fadeDuration: 1.5) }
            scheduleTimer()
        } else {
            timer?.invalidate()
            timer = nil
            current?.setVolume(0, fadeDuration: 1.0)
            let c = current
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.05) { [weak self] in
                if self?.playing == false { c?.pause() }
            }
        }
    }

    /// After an audio-session interruption: carry on where it was.
    func resume() {
        guard playing else { return }
        current?.play()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Start the next crossfade when the current track has `crossfade` seconds left.
    private func tick() {
        guard playing, let c = current else { return }
        if c.duration - c.currentTime <= MusicPlaylist.crossfade || !c.isPlaying && c.currentTime == 0 {
            startNext(fadeIn: MusicPlaylist.crossfade)
        }
    }

    private func startNext(fadeIn: TimeInterval) {
        if order.isEmpty || nextIndex >= order.count {
            // reshuffle, never repeating the track that just played
            var o = Array(tracks.indices).shuffled()
            if let last = order.last, o.count > 1, o.first == last { o.swapAt(0, o.count - 1) }
            order = o
            nextIndex = 0
        }
        let url = tracks[order[nextIndex]]
        nextIndex += 1
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return }
        p.volume = 0
        p.prepareToPlay()
        p.play()
        p.setVolume(volume, fadeDuration: fadeIn)
        if let old = current {
            old.setVolume(0, fadeDuration: fadeIn)
            fadingOut = old
            DispatchQueue.main.asyncAfter(deadline: .now() + fadeIn + 0.2) { [weak self, weak old] in
                old?.stop()
                if self?.fadingOut === old { self?.fadingOut = nil }
            }
        }
        current = p
    }
}
