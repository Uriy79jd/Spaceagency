import Foundation
import AVFoundation

/// Parameters pushed from the game every frame.
struct SynthParams {
    var vent: Float = 0          // cryogenic venting 0..1
    var rpm: Float = 0           // turbopump speed fraction
    var combustion: Float = 0    // 0..1
    var pc: Float = 0            // chamber pressure fraction (throttle)
    var air: Float = 1           // ambient pressure / sea level
    var ground: Float = 0        // ground-reflection factor
    var ignitionEvents: Int = 0
    var popEvents: Int = 0
    var distanceGain: Float = 1
    var deluge: Float = 0        // pad deluge water flow × proximity 0..1 (rumble + spray hiss)
}

/// Audio engine: real static-fire samples (startup one-shot → seamless mainstage loop) layered over a
/// procedural synth (vent hiss, turbopump whine, ignition crack, filtered-noise roar, crackle, rumble).
/// Throttle drives pitch/level/brightness, altitude thins and quiets everything, vacuum leaves only a faint
/// structure-borne rumble.
///
/// Threading: every public method here runs on the game / UI side. Nothing on this class is touched by the
/// render callback; all communication with `SynthDSP` goes through its `SynthControlBridge` (lock-free triple
/// buffer + trigger counters + SPSC UI ring, see SynthControlBridge.swift).
///
/// Merge note (controls-rcs round, app-background pause): pausing should go through `setEnabled`-style
/// producer calls or `engine.pause()` on this class; never touch SynthDSP state directly.
final class SynthAudio {
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let dsp: SynthDSP
    private var started = false
    private var lastIgnition = 0
    private var lastPop = 0
    private var enabled = true

    init() {
        // recorded UI clicks (Kenney "Interface Sounds", CC0; work/audio/MANIFEST.md), index = UISound.rawValue
        let ui = ["ui_tap", "ui_primary", "ui_toggle_on", "ui_toggle_off", "ui_back", "ui_detent", "ui_snap", "ui_select"]
            .map { SynthAudio.loadSample($0, ext: "caf") }
        let d = UserDefaults.standard
        var c = SynthControl()
        c.sfxVolume = Float(min(max(d.object(forKey: "sfxVolume") as? Double ?? 1.0, 0), 1))
        c.musicVolume = Float(min(max(d.object(forKey: "musicVolume") as? Double ?? 0.6, 0), 1))
        dsp = SynthDSP(startup: SynthAudio.loadSample("raptor_startup"),
                       loop: SynthAudio.loadSample("raptor_mainstage_loop"),
                       ui: ui, initial: c)
        music.volume = c.musicVolume
    }

    deinit {
        // the render callback holds an unretained reference to `dsp`: stop it before `dsp` goes away
        engine.stop()
        if let s = source { engine.detach(s) }
    }

    /// Settings sliders (0…1, persisted by the Settings screen). Smoothed on the render side (no zipper noise).
    func setSFXVolume(_ v: Double) {
        let f = Float(min(max(v, 0), 1))
        dsp.bridge.update { $0.sfxVolume = f }
    }
    func setMusicVolume(_ v: Double) {
        let f = Float(min(max(v, 0), 1))
        dsp.bridge.update { $0.musicVolume = f }
        music.volume = f
    }
    /// Ambient space music: one generative pad in this one shared player, started once at launch and left running
    /// through every scene (menu, builder, flight, test stand) so it never restarts; Settings music volume scales it.
    func setMusicPlaying(_ on: Bool) {
        if on && enabled { startIfNeeded() }
        // bundled tracks (Audio/Music/*.m4a) play as a shuffled crossfading playlist; the generative pad is only
        // the fallback when no track is bundled
        if music.hasTracks {
            dsp.bridge.update { $0.musicTarget = 0 }
            music.setPlaying(on && enabled)
        } else {
            let target: Float = on ? 1 : 0
            dsp.bridge.update { $0.musicTarget = target }
        }
    }
    private let music = MusicPlaylist()

    static func loadSample(_ name: String, ext: String = "wav") -> [Float] {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext),
              let file = try? AVAudioFile(forReading: url),
              let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
        do { try file.read(into: buf) } catch { return [] }
        guard let ch = buf.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: ch[0], count: Int(buf.frameLength)))
    }

    private func startIfNeeded() {
        guard !started else { return }
        started = true
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        let sr = engine.outputNode.outputFormat(forBus: 0).sampleRate
        let rate = sr > 0 ? sr : 48_000
        // published before the node exists, so the very first render buffer already sees it
        dsp.bridge.update { $0.sampleRate = Float(rate) }
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { started = false; return }
        // Unretained handle: the render block must not retain / release a class object. `self` owns `dsp` and
        // stops the engine in deinit before releasing it, so the reference stays valid for the block's lifetime.
        let dspRef = Unmanaged.passUnretained(dsp)
        let node = AVAudioSourceNode(format: fmt) { _, _, frameCount, audioBufferList -> OSStatus in
            dspRef._withUnsafeGuaranteedRef {
                $0.render(frames: Int(frameCount), buffers: UnsafeMutableAudioBufferListPointer(audioBufferList))
            }
            return noErr
        }
        source = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: fmt)
        engine.mainMixerNode.outputVolume = enabled ? 1 : 0
        do { try engine.start() } catch { started = false }
        // a phone call / Siri interrupts the session: resume the same engine (the music carries on where it was)
        let nc = NotificationCenter.default
        let box = WeakSynthAudio(self)
        let resume: @Sendable (Notification) -> Void = { _ in
            DispatchQueue.main.async { box.audio?.resumeAfterInterruption() }
        }
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil, using: resume)
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: nil, using: resume)
    }

    fileprivate func resumeAfterInterruption() {
        guard started, enabled else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        if !engine.isRunning { try? engine.start() }
        music.resume()
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: "soundEnabled")
        if on { startIfNeeded() }
        engine.mainMixerNode.outputVolume = on ? 1 : 0
        let m: Float = on ? 1 : 0
        dsp.bridge.update { $0.master = m }
        if music.hasTracks { music.setPlaying(on) }
    }

    /// Builder attach: short metallic click + clunk (one-shot, SFX volume).
    func click() {
        if enabled { startIfNeeded() }
        dsp.bridge.fire(.click)
    }

    /// UI one-shot (UIFeedback.play): queued to the render thread, mixed at the SFX volume.
    func uiSound(_ s: UISound, pitch: Double = 1) {
        if enabled { startIfNeeded() }
        dsp.bridge.pushUI(SynthDSP.uiCode(s, pitch: Float(min(max(pitch, 0.5), 2))))
    }

    /// Crash explosion reaching the listener (GameEngine+Crash fires it after the sound's travel time): a sharp
    /// crack, a low body and sub thump, a long rumble and debris crackle; the distance darkens it.
    func boom(gain: Float, size: Float, distance: Double) {
        if enabled { startIfNeeded() }
        let d = Float(distance)
        dsp.bridge.update { c in
            c.boomGain = min(max(gain, 0), 1.5)
            c.boomSize = min(max(size, 0), 1)
            c.boomDistance = d
        }
        dsp.bridge.fire(.boom)
    }

    /// Burning fire roar + crackle level (0 = silent), every frame.
    func setFire(_ level: Float) {
        let l = min(max(level, 0), 1)
        if l > 0.001 && enabled { startIfNeeded() }
        dsp.bridge.update { $0.fire = l }
    }

    func update(_ p: SynthParams) {
        if enabled { startIfNeeded() }
        if p.ignitionEvents != lastIgnition {
            if p.ignitionEvents > lastIgnition { dsp.bridge.fire(.ignition) }
            lastIgnition = p.ignitionEvents
        }
        if p.popEvents != lastPop {
            if p.popEvents > lastPop { dsp.bridge.fire(.pop) }
            lastPop = p.popEvents
        }
        dsp.bridge.update { c in
            c.vent = p.vent
            c.rpm = p.rpm
            c.combustion = p.combustion
            c.pc = p.pc
            c.air = p.air
            c.ground = p.ground
            c.distanceGain = p.distanceGain
            c.deluge = p.deluge
        }
    }
}

/// Weak handle for notification callbacks (Sendable box; the callback hops to the main queue).
private final class WeakSynthAudio: @unchecked Sendable {
    weak var audio: SynthAudio?
    init(_ a: SynthAudio) { audio = a }
}

/// Render-thread scalar state. Copied into a local at the start of each buffer and written back at the end, so
/// the per-sample loop works on locals (no class-property access, no exclusivity bookkeeping).
private struct SynthDSPState {
    // smoothed controls
    var vent: Float = 0, rpm: Float = 0, comb: Float = 0, pc: Float = 0, air: Float = 1, ground: Float = 0, dist: Float = 1
    // pad deluge: smoothed level, deep rumble (brown noise, 2-pole LP) + spray hiss (band-passed white noise)
    var deluge: Float = 0, delBrown: Float = 0, delLP1: Float = 0, delLP2: Float = 0, delHP: Float = 0, delHPin: Float = 0, delBP: Float = 0
    var masterS: Float = 0
    var sfxS: Float = 1, musicVolS: Float = 0.6
    var primed = false
    // noise / filters
    var seed: UInt32 = 22222
    var hpPrev: Float = 0, hpOut: Float = 0
    var brown: Float = 0
    var lpRoar: Float = 0, lpRoar2: Float = 0
    var lpSample: Float = 0, lpSample2: Float = 0
    var phase1: Float = 0, phase2: Float = 0, phase3: Float = 0, rumbleP1: Float = 0, rumbleP2: Float = 0
    var crackle: Float = 0
    // one-shots
    var ignT: Float = 10, popT: Float = 10, clickT: Float = 10
    // crash boom voice + fire bed
    var boomT: Float = 100, boomG: Float = 0, boomS: Float = 0, boomFc: Float = 8000
    var boomBody: Float = 0, boomBody2: Float = 0, boomTail: Float = 0, boomLP1: Float = 0, boomLP2: Float = 0
    var boomCrk: Float = 0, boomPh: Float = 0
    var fireS: Float = 0, fireLP: Float = 0, fireLP2: Float = 0, fireCrk: Float = 0
    // ambient music
    var musicGain: Float = 0
    var musicTime: Double = 0
    var echoIdx = 0
    var windLP: Float = 0
    // samples
    var startupPos: Double = -1
    var loopPos: Double = 0
    var loopGain: Float = 0
    var startupGain: Float = 0
    // slapback delay
    var delayIdx = 0
    // UI voices
    var uiNext = 0
}

/// Runs on the audio render thread. Real-time contract for `render`: no locks, no allocation, no ARC traffic on
/// class objects, no Swift Array / Dictionary access, no logging. All buffers are raw memory allocated in `init`
/// and freed in `deinit`; controls arrive through `bridge` (see SynthControlBridge.swift).
final class SynthDSP {
    /// Producer-side handle (game / UI threads). Owned here so its lifetime matches the DSP.
    let bridge: SynthControlBridge
    private let bridgeRef: Unmanaged<SynthControlBridge>

    let sampleSR: Float = 44_100
    static let uiGain: Float = 0.42
    static let uiVoices = 4
    static let uiKinds = 8                      // UISound cases (index = rawValue)

    private let state: UnsafeMutablePointer<SynthDSPState>
    // recorded samples (immutable after init)
    private let startupSample: UnsafeMutableBufferPointer<Float>
    private let loopSample: UnsafeMutableBufferPointer<Float>
    /// Recorded UI one-shots (44.1 kHz mono), index = UISound.rawValue; empty = the synthesized voice.
    private let uiSamples: UnsafeMutablePointer<UnsafeMutableBufferPointer<Float>>
    // UI voices
    private let uiKind: UnsafeMutablePointer<Int32>
    private let uiT: UnsafeMutablePointer<Float>
    private let uiPitch: UnsafeMutablePointer<Float>
    // generative pad
    private static let padVoices = 30
    private let padPhase: UnsafeMutablePointer<Float>
    private static let echoCapacity = 96_000      // ≥ 0.43 s up to 192 kHz
    private let echo: UnsafeMutablePointer<Float>
    private static let sineSize = 4096
    private let sineTable: UnsafeMutablePointer<Float>
    /// Chord progression (Hz): Dm9, Bbmaj7, Fmaj7(add9), C6/9 — open voicings, low register; 14 s each.
    /// Stored flat: 4 chords × 5 notes.
    private let chords: UnsafeMutablePointer<Float>
    private static let chordCount = 4
    private static let chordNotes = 5
    private static let chordLength: Double = 14
    // slapback delay (ground reflection)
    private static let delayCapacity = 16_384      // ≥ 26 ms up to 192 kHz with room to spare
    private let delay: UnsafeMutablePointer<Float>

    private static func copyOut(_ a: [Float]) -> UnsafeMutableBufferPointer<Float> {
        let b = UnsafeMutableBufferPointer<Float>.allocate(capacity: max(a.count, 1))
        _ = b.initialize(from: a)
        if a.isEmpty { b[0] = 0 }
        // count the real samples only (an empty sample keeps a 1-element allocation so deallocate stays uniform)
        return UnsafeMutableBufferPointer(start: b.baseAddress, count: a.count)
    }

    init(startup: [Float], loop: [Float], ui: [[Float]], initial: SynthControl) {
        bridge = SynthControlBridge(initial: initial)
        bridgeRef = Unmanaged.passUnretained(bridge)
        state = .allocate(capacity: 1)
        var st = SynthDSPState()
        st.sfxS = initial.sfxVolume
        st.musicVolS = initial.musicVolume
        state.initialize(to: st)
        startupSample = SynthDSP.copyOut(startup)
        loopSample = SynthDSP.copyOut(loop)
        uiSamples = .allocate(capacity: SynthDSP.uiKinds)
        for k in 0..<SynthDSP.uiKinds {
            (uiSamples + k).initialize(to: SynthDSP.copyOut(k < ui.count ? ui[k] : []))
        }
        uiKind = .allocate(capacity: SynthDSP.uiVoices); uiKind.initialize(repeating: -1, count: SynthDSP.uiVoices)
        uiT = .allocate(capacity: SynthDSP.uiVoices); uiT.initialize(repeating: 0, count: SynthDSP.uiVoices)
        uiPitch = .allocate(capacity: SynthDSP.uiVoices); uiPitch.initialize(repeating: 1, count: SynthDSP.uiVoices)
        padPhase = .allocate(capacity: SynthDSP.padVoices); padPhase.initialize(repeating: 0, count: SynthDSP.padVoices)
        echo = .allocate(capacity: SynthDSP.echoCapacity); echo.initialize(repeating: 0, count: SynthDSP.echoCapacity)
        sineTable = .allocate(capacity: SynthDSP.sineSize)
        for i in 0..<SynthDSP.sineSize {
            let x: Float = Float(i) / Float(SynthDSP.sineSize) * 2 * .pi
            (sineTable + i).initialize(to: sinf(x))
        }
        let chordHz: [Float] = [
            73.42, 110.00, 174.61, 261.63, 329.63,
            58.27, 87.31, 146.83, 220.00, 293.66,
            87.31, 130.81, 164.81, 220.00, 392.00,
            65.41, 98.00, 146.83, 220.00, 293.66,
        ]
        chords = .allocate(capacity: chordHz.count)
        chords.initialize(from: chordHz, count: chordHz.count)
        delay = .allocate(capacity: SynthDSP.delayCapacity); delay.initialize(repeating: 0, count: SynthDSP.delayCapacity)
    }

    /// Only after the render callback can no longer run (SynthAudio.deinit stops the engine first).
    deinit {
        state.deinitialize(count: 1); state.deallocate()
        startupSample.baseAddress?.deallocate()
        loopSample.baseAddress?.deallocate()
        for k in 0..<SynthDSP.uiKinds { uiSamples[k].baseAddress?.deallocate() }
        uiSamples.deinitialize(count: SynthDSP.uiKinds); uiSamples.deallocate()
        uiKind.deallocate(); uiT.deallocate(); uiPitch.deallocate()
        padPhase.deallocate(); echo.deallocate(); sineTable.deallocate(); chords.deallocate(); delay.deallocate()
    }

    /// UI ring entry = kind | (pitch × 1000) << 8.
    static func uiCode(_ s: UISound, pitch: Float) -> Int32 {
        let p = Int32(min(max(pitch, 0.5), 2) * 1000)
        return s.rawValue | (p << 8)
    }

    /// Seconds a UI voice lasts.
    private static func uiDuration(_ k: Int32) -> Float {
        switch k {
        case 1: return 0.75          // primary chime
        case 2, 3: return 0.16
        case 5: return 0.03
        case 6: return 0.12
        default: return 0.09
        }
    }

    /// One sample of a UI voice at time t (s). Short, punchy, game-like: tonal pops, two-note toggles, a chime.
    private static func uiSample(_ k: Int32, _ t: Float, _ pitch: Float, _ wn: Float) -> Float {
        let tau: Float = 2 * .pi
        switch k {
        case 0:   // tap: soft pop, pitch dropping 900 → 520 Hz, tiny transient
            let f: Float = (520 + 380 * expf(-t / 0.012)) * pitch
            let ph: Float = tau * f * t
            return (sinf(ph) + 0.25 * sinf(2 * ph)) * expf(-t / 0.028) * 0.55 + wn * expf(-t / 0.0015) * 0.15
        case 1:   // primary: bright chime, G major arpeggio with a shimmer
            // (no array literal here: that would allocate on the render thread every sample)
            var out: Float = 0
            for i in 0..<4 {
                let f0: Float = i == 0 ? 783.99 : (i == 1 ? 987.77 : (i == 2 ? 1174.66 : 1567.98))
                let t0: Float = t - Float(i) * 0.045
                if t0 <= 0 { continue }
                let f: Float = f0 * pitch
                let env: Float = expf(-t0 / 0.22) * min(t0 / 0.004, 1)
                out += (sinf(tau * f * t0) + 0.35 * sinf(tau * f * 2.003 * t0) + 0.12 * sinf(tau * f * 3.01 * t0)) * env
            }
            return out * 0.32 + wn * expf(-t / 0.002) * 0.12
        case 2, 3: // toggle on (rising) / off (falling): two quick notes
            let up = k == 2
            let first: Float = up ? 660 : 880
            let second: Float = up ? 990 : 587
            let t2: Float = t - 0.05
            var out: Float = sinf(tau * first * pitch * t) * expf(-t / 0.03)
            if t2 > 0 { out += sinf(tau * second * pitch * t2) * expf(-t2 / 0.045) * min(t2 / 0.003, 1) }
            return out * 0.42
        case 4:   // back / close: rounder, lower pop
            let f: Float = (300 + 260 * expf(-t / 0.015)) * pitch
            return sinf(tau * f * t) * expf(-t / 0.035) * 0.6 + wn * expf(-t / 0.002) * 0.1
        case 5:   // detent: tiny tick
            let f: Float = 2300 * pitch
            return sinf(tau * f * t) * expf(-t / 0.006) * 0.35 + wn * expf(-t / 0.0008) * 0.25
        case 6:   // snap: stronger tick with tone
            let f: Float = 1320 * pitch
            return (sinf(tau * f * t) + 0.6 * sinf(tau * f * 1.335 * t)) * expf(-t / 0.03) * 0.42 + wn * expf(-t / 0.0015) * 0.3
        default:  // select: bubbly upward blip 700 → 1050 Hz
            let f: Float = (1050 - 350 * expf(-t / 0.02)) * pitch
            return sinf(tau * f * t) * expf(-t / 0.035) * min(t / 0.003, 1) * 0.5
        }
    }

    @inline(__always) private static func noise(_ seed: inout UInt32) -> Float {
        seed = seed &* 1664525 &+ 1013904223
        return Float(Int32(bitPattern: seed)) / Float(Int32.max)
    }

    @inline(__always) private static func sampleAt(_ s: UnsafeMutableBufferPointer<Float>, _ pos: Double) -> Float {
        let n = s.count
        if n < 2 { return 0 }
        guard let p = s.baseAddress else { return 0 }
        let i = Int(pos)
        let f = Float(pos - Double(i))
        let a: Float = p[i % n]
        let b: Float = p[(i + 1) % n]
        return a + (b - a) * f
    }

    /// One sample of the crash voices (boom one-shot + fire bed), already at the SFX / master level.
    @inline(__always) private func crashVoice(_ s: inout SynthDSPState, _ t: SynthControl, _ wn: Float, _ dt: Float, _ level: Float) -> Float {
        let twoPi: Float = 2 * .pi
        var o: Float = 0
        let size: Float = s.boomS
        if s.boomT < 1.5 + 5 * size {
            let bt: Float = s.boomT
            let attack: Float = 1 - expf(-bt / 0.004)
            // sharp crack (the shock front), soft for a huge, far blast
            let crack: Float = wn * expf(-bt / 0.010) * (1.1 - 0.5 * size)
            // body: low-passed noise, decaying with the size of the blast
            let aB: Float = min(1, twoPi * (140 + 220 * (1 - size)) * dt)
            s.boomBody += (wn - s.boomBody) * aB
            s.boomBody2 += (s.boomBody - s.boomBody2) * aB
            let body: Float = s.boomBody2 * 5.5 * attack * expf(-bt / (0.3 + 1.1 * size))
            // sub thump sweeping down 48 → 24 Hz
            let fSub: Float = 48 - 24 * min(bt / 0.8, 1)
            s.boomPh += fSub * dt
            s.boomPh -= floorf(s.boomPh)
            let sub: Float = sinf(s.boomPh * twoPi) * attack * expf(-bt / (0.35 + 0.7 * size)) * 0.9
            // rumble tail (rolling echoes off the ground / sky)
            let aT: Float = min(1, twoPi * 90 * dt)
            s.boomTail += (wn - s.boomTail) * aT
            let tail: Float = s.boomTail * 4.0 * smoothstepf(0.05, 0.4, bt) * expf(-bt / (1.0 + 2.6 * size))
            // debris crackle: sparse clicks thinning out over ~2 s
            let u: Float = SynthDSP.noise(&s.seed) * 0.5 + 0.5
            if bt > 0.12 && u < 70 * expf(-bt / 1.1) * dt {
                s.boomCrk = (SynthDSP.noise(&s.seed) > 0 ? 1 : -1) * (0.25 + 0.5 * (SynthDSP.noise(&s.seed) * 0.5 + 0.5))
            }
            let crk: Float = s.boomCrk
            s.boomCrk *= 0.8
            var b: Float = crack + body + sub + tail + crk * 0.3
            // the air eats the top end with distance (two poles)
            let aD: Float = min(1, twoPi * s.boomFc * dt)
            s.boomLP1 += (b - s.boomLP1) * aD
            s.boomLP2 += (s.boomLP1 - s.boomLP2) * aD
            b = s.boomLP2 * s.boomG
            o += tanhf(b * 1.3) * 0.9
            s.boomT += dt
        }
        // fire: low roar + crackle, level smoothed (~0.3 s)
        s.fireS += (t.fire - s.fireS) * min(1, dt / 0.3)
        if s.fireS > 0.0005 {
            let aF: Float = min(1, twoPi * 380 * dt)
            s.fireLP += (wn - s.fireLP) * aF
            s.fireLP2 += (s.fireLP - s.fireLP2) * aF
            let u: Float = SynthDSP.noise(&s.seed) * 0.5 + 0.5
            if u < 40 * s.fireS * dt {
                s.fireCrk = (SynthDSP.noise(&s.seed) > 0 ? 1 : -1) * (0.2 + 0.6 * (SynthDSP.noise(&s.seed) * 0.5 + 0.5))
            }
            let roar: Float = s.fireLP2 * 3.0 + s.fireCrk * 0.4
            s.fireCrk *= 0.75
            o += tanhf(roar * s.fireS) * 0.5
        }
        return o * level
    }

    @inline(__always) private func smoothstepf(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let k: Float = min(max((x - a) / (b - a), 0), 1)
        return k * k * (3 - 2 * k)
    }

    /// One-pole smoothing coefficient for a time constant at this sample interval.
    @inline(__always) private static func pole(_ dt: Float, _ tau: Float) -> Float { 1 - expf(-dt / tau) }

    func render(frames: Int, buffers: UnsafeMutableAudioBufferListPointer) {
        guard buffers.count > 0, let l = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let r: UnsafeMutablePointer<Float>? = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil

        // ---- pull controls, triggers and UI codes from the bridge (lock-free; unretained reference) ----
        var t = SynthControl()
        var fireIgnition = false, firePop = false, fireClick = false, fireBoom = false
        var s = state.pointee
        let kind = uiKind, uT = uiT, uP = uiPitch
        bridgeRef._withUnsafeGuaranteedRef { b in
            t = b.acquireControls()
            fireIgnition = b.consumeTrigger(.ignition)
            firePop = b.consumeTrigger(.pop)
            fireClick = b.consumeTrigger(.click)
            fireBoom = b.consumeTrigger(.boom)
            while let e = b.popUI() {
                let v = s.uiNext & (SynthDSP.uiVoices - 1)
                s.uiNext &+= 1
                kind[v] = e & 0xff
                uT[v] = 0
                uP[v] = Float(e >> 8) / 1000
            }
        }

        let sr: Float = t.sampleRate > 1000 ? t.sampleRate : 48_000
        let dt: Float = 1 / sr
        if !s.primed {
            // first buffer: start the volume smoothers at their targets (masterS still fades in from 0)
            s.sfxS = t.sfxVolume
            s.musicVolS = t.musicVolume
            s.primed = true
        }
        if fireIgnition {
            s.ignT = 0
            // start the recorded start-up just before its ignition transient
            s.startupPos = Double(0.30 * sampleSR)
            s.startupGain = 1
        }
        if firePop { s.popT = 0 }
        if fireClick { s.clickT = 0 }
        if fireBoom {
            // a new boom restarts the voice (two at once coalesce into the louder one)
            let g: Float = s.boomT < 0.3 ? max(s.boomG, t.boomGain) : t.boomGain
            s.boomT = 0
            s.boomG = g
            s.boomS = t.boomSize
            s.boomFc = max(9_000 / (1 + t.boomDistance / 220), 260)
        }
        var uiActive = false
        for v in 0..<SynthDSP.uiVoices where kind[v] >= 0 { uiActive = true }
        let table = sineTable
        let tableMax: Float = Float(SynthDSP.sineSize - 1)
        let chordTab = chords
        let echoBuf = echo, echoLen = min(SynthDSP.echoCapacity, max(1, Int(0.43 * sr)))
        let delayBuf = delay, delayCount = SynthDSP.delayCapacity
        let pads = padPhase
        let startup = startupSample, loop = loopSample
        let musicOn = s.musicGain > 0.0005 || t.musicTarget > 0
        let kSlow = SynthDSP.pole(dt, 0.06)
        let kFast = SynthDSP.pole(dt, 0.015)
        let kVol = SynthDSP.pole(dt, 0.03)         // volume sliders: ~30 ms ramp, no zipper steps
        let kMusic = SynthDSP.pole(dt, 1.2)
        let sampleStep = Double(sampleSR / sr)
        let delaySamples = min(Int(0.026 * sr), delayCount - 1)
        let twoPi: Float = 2 * .pi

        for i in 0..<frames {
            s.vent += (t.vent - s.vent) * kSlow
            s.rpm += (t.rpm - s.rpm) * kSlow
            // roar: fast attack, very fast release (abrupt shutdown cut-off)
            let kc: Float = t.combustion > s.comb ? kSlow : kFast * 1.5
            s.comb += (t.combustion - s.comb) * min(kc, 1)
            s.pc += (t.pc - s.pc) * kSlow
            s.air += (t.air - s.air) * kSlow
            s.ground += (t.ground - s.ground) * kSlow
            s.dist += (t.distanceGain - s.dist) * kSlow
            s.masterS += (t.master - s.masterS) * kSlow
            s.sfxS += (t.sfxVolume - s.sfxS) * kVol
            s.musicVolS += (t.musicVolume - s.musicVolS) * kVol
            let comb = s.comb, pc = s.pc, air = s.air, sfx = s.sfxS, masterS = s.masterS

            let airLevel: Float = 0.04 + 0.96 * powf(air, 0.6)
            let wn = SynthDSP.noise(&s.seed)

            // 1. cryogenic vent hiss (high-passed white noise)
            s.hpOut = 0.93 * (s.hpOut + wn - s.hpPrev)
            s.hpPrev = wn
            var out: Float = s.hpOut * s.vent * 0.16 * powf(air, 0.5)

            // 2. turbopump whine, rising with RPM, masked once the chamber roars
            if s.rpm > 0.01 {
                let f1: Float = s.rpm * 540, f2: Float = s.rpm * 1320, f3: Float = s.rpm * 3300
                s.phase1 += f1 * dt; s.phase2 += f2 * dt; s.phase3 += f3 * dt
                s.phase1 -= floorf(s.phase1); s.phase2 -= floorf(s.phase2); s.phase3 -= floorf(s.phase3)
                let w1: Float = sinf(s.phase1 * twoPi) * 0.5
                let w2: Float = sinf(s.phase2 * twoPi) * 0.35
                let w3: Float = sinf(s.phase3 * twoPi) * 0.22
                let mask: Float = min(s.rpm * 3, 1) * (1 - 0.55 * comb)
                out += (w1 + w2 + w3) * 0.05 * mask * airLevel
            }

            // 3. ignition crack + thump, 4. pops (preburner light / shutdown)
            if s.ignT < 1.2 {
                let ignT = s.ignT
                let crack: Float = wn * expf(-ignT / 0.025) * 0.9
                let thumpF: Float = 48 - 20 * ignT
                let thump: Float = sinf(twoPi * thumpF * ignT) * expf(-ignT / 0.22) * 0.7
                out += (crack + thump) * airLevel
                s.ignT += dt
            }
            if s.popT < 0.6 {
                let popT = s.popT
                let pn: Float = wn * expf(-popT / 0.012) * 0.5
                let pt: Float = sinf(twoPi * 70 * popT) * expf(-popT / 0.08) * 0.35
                out += (pn + pt) * airLevel
                s.popT += dt
            }

            // 5. recorded static-fire: start-up one-shot crossfading into the seamless mainstage loop
            var smp: Float = 0
            let pitch = Double(0.88 + 0.12 * pc)
            if s.startupPos >= 0 && startup.count > 1 {
                let sv = SynthDSP.sampleAt(startup, s.startupPos)
                let tS: Float = Float(s.startupPos) / sampleSR
                // crossfade window 2.3–2.8 s of the recording (already into its mainstage section)
                let x: Float = min(max((tS - 2.3) / 0.5, 0), 1)
                let gS: Float = cosf(x * .pi / 2)
                smp += sv * gS * s.startupGain
                s.loopGain = max(s.loopGain, sinf(x * .pi / 2))
                s.startupPos += sampleStep * pitch
                if Int(s.startupPos) >= startup.count - 2 || x >= 1 { s.startupPos = -1 }
            }
            if comb > 0.02 && loop.count > 1 {
                if s.startupPos < 0 && s.loopGain < 1 { s.loopGain = min(1, s.loopGain + dt * 2) }
                smp += SynthDSP.sampleAt(loop, s.loopPos) * s.loopGain
                s.loopPos += sampleStep * pitch
                if s.loopPos >= Double(loop.count) { s.loopPos -= Double(loop.count) }
            } else if comb <= 0.02 {
                s.loopGain = 0
            }
            // altitude / throttle tone: low-pass the recording as the air thins and at low throttle
            let fc: Float = (900 + 15_000 * powf(air, 0.7)) * (0.6 + 0.4 * pc)
            let a: Float = min(1, twoPi * fc * dt)
            s.lpSample += (smp - s.lpSample) * a
            s.lpSample2 += (s.lpSample - s.lpSample2) * a
            let sampleLevel: Float = comb * (0.55 + 0.45 * pc) * powf(air, 0.65)
            out += s.lpSample2 * sampleLevel * 0.9

            // 6. procedural roar layer: filtered brown noise + crackle + low rumble
            s.brown = (s.brown + wn * 0.02) * 0.998
            let fcR: Float = 160 + 700 * pc * (0.3 + 0.7 * air)
            let aR: Float = min(1, twoPi * fcR * dt)
            s.lpRoar += (s.brown * 6 - s.lpRoar) * aR
            s.lpRoar2 += (s.lpRoar - s.lpRoar2) * aR
            var roar: Float = s.lpRoar2 * 0.55
            // Poisson crackle (shock-associated N-waves), rate ∝ throttle, needs air
            let u0: Float = SynthDSP.noise(&s.seed) * 0.5 + 0.5
            if u0 < 45 * pc * air * dt {
                let sign: Float = SynthDSP.noise(&s.seed) > 0 ? 1 : -1
                let mag: Float = 0.3 + 0.5 * (SynthDSP.noise(&s.seed) * 0.5 + 0.5)
                s.crackle = sign * mag
            }
            roar += s.crackle * 0.35
            s.crackle *= 0.86
            s.rumbleP1 += 31 * dt; s.rumbleP2 += 46 * dt
            s.rumbleP1 -= floorf(s.rumbleP1); s.rumbleP2 -= floorf(s.rumbleP2)
            let rumbleTone: Float = sinf(s.rumbleP1 * twoPi) + 0.6 * sinf(s.rumbleP2 * twoPi)
            let rumble: Float = rumbleTone * (0.6 + 0.4 * s.lpRoar2 * 4)
            let synthLevel: Float = comb * (0.4 + 0.6 * pc)
            out += roar * synthLevel * airLevel * 0.55
            // vacuum: only a faint structure-borne rumble remains
            out += rumble * synthLevel * (0.04 + 0.12 * air) * 0.5

            // 6b. pad deluge (water-cooled deflector): deep turbulent rumble + broadband spray hiss, slow swell
            s.deluge += (t.deluge - s.deluge) * kSlow * 0.25
            if s.deluge > 0.001 {
                let dn: Float = SynthDSP.noise(&s.seed)
                s.delBrown = (s.delBrown + dn * 0.03) * 0.997
                let aL: Float = min(1, twoPi * 95 * dt)
                s.delLP1 += (s.delBrown * 5 - s.delLP1) * aL
                s.delLP2 += (s.delLP1 - s.delLP2) * aL
                s.delHP = 0.9 * (s.delHP + dn - s.delHPin)
                s.delHPin = dn
                let aB: Float = min(1, twoPi * 5200 * dt)
                s.delBP += (s.delHP - s.delBP) * aB
                let surge: Float = 0.85 + 0.15 * s.lpRoar2 * 4
                out += (s.delLP2 * 0.9 * surge + s.delBP * 0.11) * s.deluge * airLevel
            }

            // 7. ground reflection: slapback + low-end boost
            let delayed: Float = delayBuf[(s.delayIdx - delaySamples + delayCount) % delayCount]
            delayBuf[s.delayIdx] = out
            s.delayIdx = (s.delayIdx + 1) % delayCount
            out += delayed * 0.32 * s.ground + s.lpRoar2 * 0.25 * s.ground * comb

            // master, distance, soft clip (rocket / site sounds scale with the SFX slider)
            out = tanhf(out * s.dist * masterS * 1.1) * sfx

            // crash: explosion boom (crack, body, sub thump, rumble tail, debris crackle) + burning fire bed
            let boomOn: Bool = s.boomT < 1.5 + 5 * s.boomS
            if boomOn || s.fireS > 0.0005 || t.fire > 0 {
                out += crashVoice(&s, t, wn, dt, sfx * masterS)
            }

            // builder attach: metallic click (bright pings + noise tick) and a soft low clunk, second "clack" at 55 ms
            if s.clickT < 0.35 {
                let clickT = s.clickT
                let c1: Float = wn * expf(-clickT / 0.0025) * 0.6
                let ping: Float = (sinf(twoPi * 2450 * clickT) * 0.5 + sinf(twoPi * 3720 * clickT) * 0.3) * expf(-clickT / 0.03)
                let clunkF: Float = 120 - 60 * clickT
                let clunk: Float = sinf(twoPi * clunkF * clickT) * expf(-clickT / 0.07) * 0.55
                let t2: Float = clickT - 0.055
                let c2: Float = t2 > 0 ? (wn * expf(-t2 / 0.002) * 0.3 + sinf(twoPi * 1900 * t2) * expf(-t2 / 0.02) * 0.25) : 0
                out += (c1 + ping * 0.35 + clunk + c2) * 0.5 * sfx * masterS
                s.clickT += dt
            }

            // UI one-shots (buttons, toggles, detents, part taps) at the SFX volume
            if uiActive {
                var ui: Float = 0
                for v in 0..<SynthDSP.uiVoices where kind[v] >= 0 {
                    let k = Int(kind[v])
                    let rec = k < SynthDSP.uiKinds ? uiSamples[k] : UnsafeMutableBufferPointer<Float>(start: nil, count: 0)
                    if rec.count > 1, let rp = rec.baseAddress {
                        // recorded sample, resampled by the pitch (detent ticks rise with the value)
                        let pos: Float = uT[v] * sampleSR * uP[v]
                        let i0 = Int(pos)
                        if i0 + 1 < rec.count {
                            let f: Float = pos - Float(i0)
                            let a0: Float = rp[i0], a1: Float = rp[i0 + 1]
                            ui += (a0 + (a1 - a0) * f) / SynthDSP.uiGain
                            uT[v] += dt
                        } else {
                            kind[v] = -1
                        }
                        continue
                    }
                    ui += SynthDSP.uiSample(kind[v], uT[v], uP[v], wn)
                    uT[v] += dt
                    if uT[v] > SynthDSP.uiDuration(kind[v]) { kind[v] = -1 }
                }
                out += ui * SynthDSP.uiGain * sfx * masterS
            }

            // ambient space pad (one continuous player: menu, builder, flight, stand)
            if musicOn {
                s.musicGain += (t.musicTarget - s.musicGain) * kMusic
                s.musicTime += Double(dt)
                let mt = s.musicTime
                let pos: Double = mt / SynthDSP.chordLength
                let ci = Int(pos) % SynthDSP.chordCount
                let ni = (ci + 1) % SynthDSP.chordCount
                let frac = Float(pos - floor(pos))
                // hold, then a 4 s cosine crossfade into the next chord
                let xf: Float = frac < 0.72 ? 0 : (1 - cosf((frac - 0.72) / 0.28 * .pi)) * 0.5
                var pad: Float = 0
                for layer in 0..<2 {
                    let chordBase = (layer == 0 ? ci : ni) * SynthDSP.chordNotes
                    let lg: Float = layer == 0 ? 1 - xf : xf
                    if lg < 0.001 { continue }
                    for v in 0..<SynthDSP.chordNotes {
                        let f0: Float = chordTab[chordBase + v]
                        // three slightly detuned voices per note, slow breathing amplitude
                        let rate: Float = 0.11 + 0.03 * Float(v)
                        let breath: Float = 0.75 + 0.25 * sinf(Float(mt) * rate + Float(v))
                        let vg: Float = (v == 0 ? 0.9 : 0.55 / Float(v)) * breath
                        for d in 0..<3 {
                            let idx = layer * 15 + v * 3 + d
                            let det: Float = 1 + (Float(d) - 1) * 0.0018
                            pads[idx] += f0 * det * dt
                            pads[idx] -= floorf(pads[idx])
                            let ti = min(max(Int(pads[idx] * tableMax), 0), SynthDSP.sineSize - 1)
                            pad += table[ti] * vg * lg
                        }
                    }
                }
                pad *= 0.06
                // faint solar-wind noise bed
                s.windLP += (wn - s.windLP) * 0.004
                pad += s.windLP * 0.6 * (0.6 + 0.4 * sinf(Float(mt) * 0.07))
                // long feedback echo for space
                if s.echoIdx >= echoLen { s.echoIdx = 0 }
                let e: Float = echoBuf[s.echoIdx]
                echoBuf[s.echoIdx] = pad + e * 0.48
                s.echoIdx = (s.echoIdx + 1) % echoLen
                pad += e * 0.35
                out += tanhf(pad * 1.4) * 0.5 * s.musicGain * s.musicVolS * masterS
            }
            l[i] = out
            r?[i] = out
        }
        state.pointee = s
    }
}
