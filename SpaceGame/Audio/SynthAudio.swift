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
}

/// Audio engine: real static-fire samples (startup one-shot → seamless mainstage loop) layered over a
/// procedural synth (vent hiss, turbopump whine, ignition crack, filtered-noise roar, crackle, rumble).
/// Throttle drives pitch/level/brightness, altitude thins and quiets everything, vacuum leaves only a faint
/// structure-borne rumble.
final class SynthAudio {
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let dsp = SynthDSP()
    private var started = false
    private var lastIgnition = 0
    private var lastPop = 0
    private var enabled = true

    init() {
        dsp.startupSample = SynthAudio.loadSample("raptor_startup")
        dsp.loopSample = SynthAudio.loadSample("raptor_mainstage_loop")
        // recorded UI clicks (Kenney "Interface Sounds", CC0; work/audio/MANIFEST.md), index = UISound.rawValue
        dsp.uiSamples = ["ui_tap", "ui_primary", "ui_toggle_on", "ui_toggle_off", "ui_back", "ui_detent", "ui_snap", "ui_select"]
            .map { SynthAudio.loadSample($0, ext: "caf") }
        let d = UserDefaults.standard
        dsp.sfxVolume = Float(d.object(forKey: "sfxVolume") as? Double ?? 1.0)
        dsp.musicVolume = Float(d.object(forKey: "musicVolume") as? Double ?? 0.6)
        music.volume = dsp.musicVolume
    }

    /// Settings sliders (0…1, persisted by the Settings screen).
    func setSFXVolume(_ v: Double) { dsp.sfxVolume = Float(min(max(v, 0), 1)) }
    func setMusicVolume(_ v: Double) {
        dsp.musicVolume = Float(min(max(v, 0), 1))
        music.volume = Float(min(max(v, 0), 1))
    }
    /// Ambient space music: one generative pad in this one shared player, started once at launch and left running
    /// through every scene (menu, builder, flight, test stand) so it never restarts; Settings music volume scales it.
    func setMusicPlaying(_ on: Bool) {
        if on && enabled { startIfNeeded() }
        // bundled tracks (Audio/Music/*.m4a) play as a shuffled crossfading playlist; the generative pad is only
        // the fallback when no track is bundled
        if music.hasTracks {
            dsp.musicTarget = 0
            music.setPlaying(on && enabled)
        } else {
            dsp.musicTarget = on ? 1 : 0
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
        dsp.sampleRate = Float(rate)
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { return }
        let d = dsp
        let node = AVAudioSourceNode(format: fmt) { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            d.render(frames: Int(frameCount), buffers: abl)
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
        dsp.master = on ? 1 : 0
        if music.hasTracks { music.setPlaying(on) }
    }

    /// Builder attach: short metallic click + clunk (one-shot, SFX volume).
    func click() {
        if enabled { startIfNeeded() }
        dsp.triggerClick = true
    }

    /// UI one-shot (UIFeedback.play): queued to the render thread, mixed at the SFX volume.
    func uiSound(_ s: UISound, pitch: Double = 1) {
        if enabled { startIfNeeded() }
        dsp.queueUI(s, pitch: Float(min(max(pitch, 0.5), 2)))
    }

    func update(_ p: SynthParams) {
        if enabled { startIfNeeded() }
        if p.ignitionEvents != lastIgnition {
            if p.ignitionEvents > lastIgnition { dsp.triggerIgnition = true }
            lastIgnition = p.ignitionEvents
        }
        if p.popEvents != lastPop {
            if p.popEvents > lastPop { dsp.triggerPop = true }
            lastPop = p.popEvents
        }
        dsp.target = p
    }
}

/// Weak handle for notification callbacks (Sendable box; the callback hops to the main queue).
private final class WeakSynthAudio: @unchecked Sendable {
    weak var audio: SynthAudio?
    init(_ a: SynthAudio) { audio = a }
}

/// Runs on the audio render thread. Parameter fields are written from the main thread; single-word
/// reads/writes of Float/Bool are benign races here (values are smoothed per sample).
final class SynthDSP {
    var target = SynthParams()
    var triggerIgnition = false
    var triggerPop = false
    var triggerClick = false
    var master: Float = 1
    var sfxVolume: Float = 1
    var musicVolume: Float = 0.6
    var musicTarget: Float = 0
    var sampleRate: Float = 48_000
    var startupSample: [Float] = []
    var loopSample: [Float] = []
    /// Recorded UI one-shots (44.1 kHz mono), index = UISound.rawValue; empty = the synthesized voice.
    var uiSamples: [[Float]] = []
    let sampleSR: Float = 44_100

    // smoothed params
    private var vent: Float = 0, rpm: Float = 0, comb: Float = 0, pc: Float = 0, air: Float = 1, ground: Float = 0, dist: Float = 1
    private var masterS: Float = 0
    // noise / filters
    private var seed: UInt32 = 22222
    private var hpPrev: Float = 0, hpOut: Float = 0
    private var brown: Float = 0
    private var lpRoar: Float = 0, lpRoar2: Float = 0
    private var lpSample: Float = 0, lpSample2: Float = 0
    private var phase1: Float = 0, phase2: Float = 0, phase3: Float = 0, rumbleP1: Float = 0, rumbleP2: Float = 0
    private var crackle: Float = 0
    // one-shots
    private var ignT: Float = 10, popT: Float = 10, clickT: Float = 10
    // ambient music (generative pad: two chord layers crossfading, sine-table oscillators, feedback echo)
    private var musicGain: Float = 0
    private var musicTime: Double = 0
    private var padPhase = [Float](repeating: 0, count: 30)
    private var echo = [Float](repeating: 0, count: 48_000)
    private var echoIdx = 0
    private var windLP: Float = 0
    private static let sineTable: [Float] = (0..<4096).map { sinf(Float($0) / 4096 * 2 * .pi) }
    /// Chord progression (Hz): Dm9, Bbmaj7, Fmaj7(add9), C6/9 — open voicings, low register; 14 s each.
    private static let chords: [[Float]] = [
        [73.42, 110.00, 174.61, 261.63, 329.63],
        [58.27, 87.31, 146.83, 220.00, 293.66],
        [87.31, 130.81, 164.81, 220.00, 392.00],
        [65.41, 98.00, 146.83, 220.00, 293.66],
    ]
    private static let chordLength: Double = 14
    // samples
    private var startupPos: Double = -1
    private var loopPos: Double = 0
    private var loopGain: Float = 0
    private var startupGain: Float = 0
    // slapback delay (ground reflection)
    private var delay = [Float](repeating: 0, count: 4096)
    private var delayIdx = 0
    // UI one-shots: a small lock-free queue (main thread writes, render thread reads; single-word races are benign)
    // feeding four voices. Entry = kind | pitch × 1000 << 8.
    private let uiQueue = UnsafeMutablePointer<Int32>.allocate(capacity: 16)
    private var uiWrite = 0
    private var uiRead = 0
    private var uiKind = [Int32](repeating: -1, count: 4)
    private var uiT = [Float](repeating: 0, count: 4)
    private var uiPitch = [Float](repeating: 1, count: 4)
    private var uiNext = 0
    static let uiGain: Float = 0.42

    func queueUI(_ s: UISound, pitch: Float) {
        let p = Int32(min(max(pitch, 0.5), 2) * 1000)
        uiQueue[uiWrite & 15] = s.rawValue | (p << 8)
        uiWrite &+= 1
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
    private func uiSample(_ k: Int32, _ t: Float, _ pitch: Float, _ wn: Float) -> Float {
        let tau: Float = 2 * .pi
        switch k {
        case 0:   // tap: soft pop, pitch dropping 900 → 520 Hz, tiny transient
            let f: Float = (520 + 380 * expf(-t / 0.012)) * pitch
            let ph: Float = tau * f * t
            return (sinf(ph) + 0.25 * sinf(2 * ph)) * expf(-t / 0.028) * 0.55 + wn * expf(-t / 0.0015) * 0.15
        case 1:   // primary: bright chime, G major arpeggio with a shimmer
            let notes: [Float] = [783.99, 987.77, 1174.66, 1567.98]
            var out: Float = 0
            for (i, f0) in notes.enumerated() {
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

    @inline(__always) private func noise() -> Float {
        seed = seed &* 1664525 &+ 1013904223
        return Float(Int32(bitPattern: seed)) / Float(Int32.max)
    }

    @inline(__always) private func sampleAt(_ s: [Float], _ pos: Double) -> Float {
        let n = s.count
        if n < 2 { return 0 }
        let i = Int(pos)
        let f = Float(pos - Double(i))
        let a = s[i % n], b = s[(i + 1) % n]
        return a + (b - a) * f
    }

    func render(frames: Int, buffers: UnsafeMutableAudioBufferListPointer) {
        guard buffers.count > 0, let l = buffers[0].mData?.assumingMemoryBound(to: Float.self) else { return }
        let r: UnsafeMutablePointer<Float>? = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
        let sr = sampleRate
        let dt = 1 / sr
        let t = target
        if triggerIgnition {
            triggerIgnition = false
            ignT = 0
            // start the recorded start-up just before its ignition transient
            startupPos = Double(0.30 * sampleSR)
            startupGain = 1
        }
        if triggerPop { triggerPop = false; popT = 0 }
        if triggerClick { triggerClick = false; clickT = 0 }
        while uiRead != uiWrite {
            let e = uiQueue[uiRead & 15]
            uiRead &+= 1
            let v = uiNext & 3
            uiNext &+= 1
            uiKind[v] = e & 0xff
            uiT[v] = 0
            uiPitch[v] = Float(e >> 8) / 1000
        }
        let uiActive = uiKind.contains { $0 >= 0 }
        let table = SynthDSP.sineTable
        let chords = SynthDSP.chords
        let musicOn = musicGain > 0.0005 || musicTarget > 0
        let kSlow = 1 - expf(-dt / 0.06)
        let kFast = 1 - expf(-dt / 0.015)
        let sampleStep = Double(sampleSR / sr)
        let delaySamples = min(Int(0.026 * sr), delay.count - 1)

        for i in 0..<frames {
            vent += (t.vent - vent) * kSlow
            rpm += (t.rpm - rpm) * kSlow
            // roar: fast attack, very fast release (abrupt shutdown cut-off)
            let kc: Float = t.combustion > comb ? kSlow : kFast * 1.5
            comb += (t.combustion - comb) * min(kc, 1)
            pc += (t.pc - pc) * kSlow
            air += (t.air - air) * kSlow
            ground += (t.ground - ground) * kSlow
            dist += (t.distanceGain - dist) * kSlow
            masterS += (master - masterS) * kSlow

            let airLevel = 0.04 + 0.96 * powf(air, 0.6)
            let wn = noise()

            // 1. cryogenic vent hiss (high-passed white noise)
            hpOut = 0.93 * (hpOut + wn - hpPrev)
            hpPrev = wn
            var out = hpOut * vent * 0.16 * powf(air, 0.5)

            // 2. turbopump whine, rising with RPM, masked once the chamber roars
            if rpm > 0.01 {
                let f1 = rpm * 540, f2 = rpm * 1320, f3 = rpm * 3300
                phase1 += f1 * dt; phase2 += f2 * dt; phase3 += f3 * dt
                phase1 -= floorf(phase1); phase2 -= floorf(phase2); phase3 -= floorf(phase3)
                let w = sinf(phase1 * 2 * .pi) * 0.5 + sinf(phase2 * 2 * .pi) * 0.35 + sinf(phase3 * 2 * .pi) * 0.22
                out += w * 0.05 * min(rpm * 3, 1) * (1 - 0.55 * comb) * airLevel
            }

            // 3. ignition crack + thump, 4. pops (preburner light / shutdown)
            if ignT < 1.2 {
                let crack = wn * expf(-ignT / 0.025) * 0.9
                let thump = sinf(2 * .pi * (48 - 20 * ignT) * ignT) * expf(-ignT / 0.22) * 0.7
                out += (crack + thump) * airLevel
                ignT += dt
            }
            if popT < 0.6 {
                out += (wn * expf(-popT / 0.012) * 0.5 + sinf(2 * .pi * 70 * popT) * expf(-popT / 0.08) * 0.35) * airLevel
                popT += dt
            }

            // 5. recorded static-fire: start-up one-shot crossfading into the seamless mainstage loop
            var smp: Float = 0
            let pitch = Double(0.88 + 0.12 * pc)
            if startupPos >= 0 && !startupSample.isEmpty {
                let s = sampleAt(startupSample, startupPos)
                let tS = Float(startupPos) / sampleSR
                // crossfade window 2.3–2.8 s of the recording (already into its mainstage section)
                let x = min(max((tS - 2.3) / 0.5, 0), 1)
                let gS = cosf(x * .pi / 2)
                smp += s * gS * startupGain
                loopGain = max(loopGain, sinf(x * .pi / 2))
                startupPos += sampleStep * pitch
                if Int(startupPos) >= startupSample.count - 2 || x >= 1 { startupPos = -1 }
            }
            if comb > 0.02 && !loopSample.isEmpty {
                if startupPos < 0 && loopGain < 1 { loopGain = min(1, loopGain + dt * 2) }
                smp += sampleAt(loopSample, loopPos) * loopGain
                loopPos += sampleStep * pitch
                if loopPos >= Double(loopSample.count) { loopPos -= Double(loopSample.count) }
            } else if comb <= 0.02 {
                loopGain = 0
            }
            // altitude / throttle tone: low-pass the recording as the air thins and at low throttle
            let fc = (900 + 15_000 * powf(air, 0.7)) * (0.6 + 0.4 * pc)
            let a = min(1, 2 * .pi * fc * dt)
            lpSample += (smp - lpSample) * a
            lpSample2 += (lpSample - lpSample2) * a
            let sampleLevel = comb * (0.55 + 0.45 * pc) * powf(air, 0.65)
            out += lpSample2 * sampleLevel * 0.9

            // 6. procedural roar layer: filtered brown noise + crackle + low rumble
            brown = (brown + wn * 0.02) * 0.998
            let fcR = 160 + 700 * pc * (0.3 + 0.7 * air)
            let aR = min(1, 2 * .pi * fcR * dt)
            lpRoar += (brown * 6 - lpRoar) * aR
            lpRoar2 += (lpRoar - lpRoar2) * aR
            var roar = lpRoar2 * 0.55
            // Poisson crackle (shock-associated N-waves), rate ∝ throttle, needs air
            if noise() * 0.5 + 0.5 < 45 * pc * air * dt { crackle = (noise() > 0 ? 1 : -1) * (0.3 + 0.5 * (noise() * 0.5 + 0.5)) }
            roar += crackle * 0.35
            crackle *= 0.86
            rumbleP1 += 31 * dt; rumbleP2 += 46 * dt
            rumbleP1 -= floorf(rumbleP1); rumbleP2 -= floorf(rumbleP2)
            let rumble = (sinf(rumbleP1 * 2 * .pi) + 0.6 * sinf(rumbleP2 * 2 * .pi)) * (0.6 + 0.4 * lpRoar2 * 4)
            let synthLevel = comb * (0.4 + 0.6 * pc)
            out += roar * synthLevel * airLevel * 0.55
            // vacuum: only a faint structure-borne rumble remains
            out += rumble * synthLevel * (0.04 + 0.12 * air) * 0.5

            // 7. ground reflection: slapback + low-end boost
            let delayed = delay[(delayIdx - delaySamples + delay.count) % delay.count]
            delay[delayIdx] = out
            delayIdx = (delayIdx + 1) % delay.count
            out += delayed * 0.32 * ground + lpRoar2 * 0.25 * ground * comb

            // master, distance, soft clip (rocket / site sounds scale with the SFX slider)
            out = tanhf(out * dist * masterS * 1.1) * sfxVolume

            // builder attach: metallic click (bright pings + noise tick) and a soft low clunk, second "clack" at 55 ms
            if clickT < 0.35 {
                let c1: Float = wn * expf(-clickT / 0.0025) * 0.6
                let ping: Float = (sinf(2 * .pi * 2450 * clickT) * 0.5 + sinf(2 * .pi * 3720 * clickT) * 0.3) * expf(-clickT / 0.03)
                let clunk: Float = sinf(2 * .pi * (120 - 60 * clickT) * clickT) * expf(-clickT / 0.07) * 0.55
                let t2: Float = clickT - 0.055
                let c2: Float = t2 > 0 ? (wn * expf(-t2 / 0.002) * 0.3 + sinf(2 * .pi * 1900 * t2) * expf(-t2 / 0.02) * 0.25) : 0
                out += (c1 + ping * 0.35 + clunk + c2) * 0.5 * sfxVolume * masterS
                clickT += dt
            }

            // UI one-shots (buttons, toggles, detents, part taps) at the SFX volume
            if uiActive {
                var ui: Float = 0
                for v in 0..<4 where uiKind[v] >= 0 {
                    let k = Int(uiKind[v])
                    if k < uiSamples.count && !uiSamples[k].isEmpty {
                        // recorded sample, resampled by the pitch (detent ticks rise with the value)
                        let smp = uiSamples[k]
                        let pos: Float = uiT[v] * sampleSR * uiPitch[v]
                        let i0 = Int(pos)
                        if i0 + 1 < smp.count {
                            let f: Float = pos - Float(i0)
                            ui += (smp[i0] + (smp[i0 + 1] - smp[i0]) * f) / SynthDSP.uiGain
                            uiT[v] += dt
                        } else {
                            uiKind[v] = -1
                        }
                        continue
                    }
                    ui += uiSample(uiKind[v], uiT[v], uiPitch[v], wn)
                    uiT[v] += dt
                    if uiT[v] > SynthDSP.uiDuration(uiKind[v]) { uiKind[v] = -1 }
                }
                out += ui * SynthDSP.uiGain * sfxVolume * masterS
            }

            // ambient space pad (one continuous player: menu, builder, flight, stand)
            if musicOn {
                musicGain += (musicTarget - musicGain) * (1 - expf(-dt / 1.2))
                musicTime += Double(dt)
                let cl = SynthDSP.chordLength
                let pos: Double = musicTime / cl
                let ci = Int(pos) % chords.count
                let ni = (ci + 1) % chords.count
                let frac = Float(pos - floor(pos))
                // hold, then a 4 s cosine crossfade into the next chord
                let xf: Float = frac < 0.72 ? 0 : (1 - cosf((frac - 0.72) / 0.28 * .pi)) * 0.5
                var pad: Float = 0
                for layer in 0..<2 {
                    let chord = layer == 0 ? chords[ci] : chords[ni]
                    let lg: Float = layer == 0 ? 1 - xf : xf
                    if lg < 0.001 { continue }
                    for (v, f0) in chord.enumerated() {
                        // three slightly detuned voices per note, slow breathing amplitude
                        let breath: Float = 0.75 + 0.25 * sinf(Float(musicTime) * (0.11 + 0.03 * Float(v)) + Float(v))
                        let vg: Float = (v == 0 ? 0.9 : 0.55 / Float(v)) * breath
                        for d in 0..<3 {
                            let idx = layer * 15 + v * 3 + d
                            let det: Float = 1 + (Float(d) - 1) * 0.0018
                            padPhase[idx] += f0 * det * dt
                            padPhase[idx] -= floorf(padPhase[idx])
                            pad += table[Int(padPhase[idx] * 4095)] * vg * lg
                        }
                    }
                }
                pad *= 0.06
                // faint solar-wind noise bed
                windLP += (wn - windLP) * 0.004
                pad += windLP * 0.6 * (0.6 + 0.4 * sinf(Float(musicTime) * 0.07))
                // long feedback echo for space
                let e = echo[echoIdx]
                echo[echoIdx] = pad + e * 0.48
                echoIdx = (echoIdx + 1) % min(echo.count, Int(0.43 * sr))
                pad += e * 0.35
                out += tanhf(pad * 1.4) * 0.5 * musicGain * musicVolume * masterS
            }
            l[i] = out
            r?[i] = out
        }
    }
}
