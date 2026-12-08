import Foundation
import Synchronization

// Real-time-safe parameter transport between the game / UI threads (producers) and the audio render callback
// (the single consumer).
//
// Rules for anything the render thread touches (see SynthDSP.render):
//   • no locks, no allocation, no ARC retain/release of class objects, no Swift collection access or growth,
//     no print / logging, no Objective-C messaging;
//   • only plain-old-data (`SynthControl`, Int32 codes) crosses the thread boundary, through raw memory that is
//     allocated once in `init` and freed in `deinit`;
//   • ordering comes from `Synchronization.Atomic` (iOS 18+, deployment target is iOS 26).
//
// Three channels:
//   1. Continuous controls (`SynthControl`): a lock-free triple buffer. The producer writes its private back slot
//      and publishes it with one atomic exchange (release); the render thread swaps the published slot in with one
//      atomic exchange (acquire) at the start of each buffer, only when the dirty bit is set. Neither side waits.
//   2. One-shot triggers (ignition / pop / click / boom; a boom's gain / size / distance ride in the controls,
//      published just before the trigger): monotonically increasing UInt32 counters. The producer bumps
//      them (release); the render thread compares with the last value it saw, so a trigger is never lost or doubled
//      even if several land inside one buffer (they coalesce into one hit, which is what we want for a sound).
//   3. UI one-shots: a single-producer / single-consumer ring of 16 Int32 codes with atomic head / tail. A full
//      ring drops the newest code (never blocks, never overwrites one the consumer may be reading).
//
// The producer side may be called from any non-real-time thread: it serializes producers with a `Mutex`
// (allowed there; the render thread never takes it), so "single producer" holds even if the UI and the game loop
// ever call in from different threads.

/// Continuous synth controls (plain old data; copied by value across threads).
struct SynthControl: Equatable {
    var vent: Float = 0          // cryogenic venting 0..1
    var rpm: Float = 0           // turbopump speed fraction
    var combustion: Float = 0    // 0..1
    var pc: Float = 0            // chamber pressure fraction (throttle)
    var air: Float = 1           // ambient pressure / sea level
    var ground: Float = 0        // ground-reflection factor
    var distanceGain: Float = 1
    var deluge: Float = 0        // pad deluge level 0..1 (SynthDSP 6b)
    var master: Float = 1        // sound on / off (smoothed on the render side)
    var sfxVolume: Float = 1     // Settings SFX slider 0..1
    var musicVolume: Float = 0.6 // Settings music slider 0..1
    var musicTarget: Float = 0   // generative pad on / off (only used when no music tracks are bundled)
    var sampleRate: Float = 48_000
    // crashes (GameEngine+Crash): the next boom's parameters (published before its .boom trigger) and the fire level
    var boomGain: Float = 0      // 0..1.5 at the listener
    var boomSize: Float = 0      // 0 small crack … 1 huge (longer, lower)
    var boomDistance: Float = 0  // m: the air takes the top end off far away
    var fire: Float = 0          // burning fireball / ground fire roar + crackle 0..1
}

/// One-shot kinds carried as counters.
enum SynthTrigger: Int {
    case ignition = 0, pop = 1, click = 2, boom = 3
}

final class SynthControlBridge: @unchecked Sendable {
    // MARK: shared memory (allocated once; the render thread only reads / writes through these raw pointers)

    /// Triple-buffer slots. Ownership: one slot belongs to the producer, one to the consumer, one is "published".
    private let slots: UnsafeMutablePointer<SynthControl>
    /// Published slot index in bits 0-1, bit 2 = dirty (published since the consumer last swapped).
    private let published = Atomic<Int>(1)
    /// Consumer-owned slot index (render thread only; kept in raw memory so no exclusivity bookkeeping runs).
    private let consumerSlot: UnsafeMutablePointer<Int>

    private let ignitionCount = Atomic<UInt32>(0)
    private let popCount = Atomic<UInt32>(0)
    private let clickCount = Atomic<UInt32>(0)
    private let boomCount = Atomic<UInt32>(0)
    /// Last counter values the render thread acted on (render thread only).
    private let seenCounts: UnsafeMutablePointer<UInt32>

    static let uiCapacity = 16                         // power of two
    private let uiRing: UnsafeMutablePointer<Int32>
    private let uiHead = Atomic<Int>(0)                // next write position (producer)
    private let uiTail = Atomic<Int>(0)                // next read position (consumer)

    // MARK: producer state (non-real-time side only, under the mutex)

    private struct ProducerState {
        var pending = SynthControl()
        var lastPublished = SynthControl()
        var writeSlot = 0
        var everPublished = false
    }
    private let producer = Mutex(ProducerState())

    init(initial: SynthControl = SynthControl()) {
        slots = .allocate(capacity: 3)
        slots.initialize(repeating: initial, count: 3)
        consumerSlot = .allocate(capacity: 1)
        consumerSlot.initialize(to: 2)
        seenCounts = .allocate(capacity: 4)
        seenCounts.initialize(repeating: 0, count: 4)
        uiRing = .allocate(capacity: SynthControlBridge.uiCapacity)
        uiRing.initialize(repeating: -1, count: SynthControlBridge.uiCapacity)
        producer.withLock { st in
            st.pending = initial
            st.lastPublished = initial
        }
    }

    /// The owner must guarantee the render callback can no longer run (engine stopped, node detached).
    deinit {
        slots.deinitialize(count: 3); slots.deallocate()
        consumerSlot.deinitialize(count: 1); consumerSlot.deallocate()
        seenCounts.deinitialize(count: 4); seenCounts.deallocate()
        uiRing.deinitialize(count: SynthControlBridge.uiCapacity); uiRing.deallocate()
    }

    // MARK: producer API (game / UI threads; never call from the render callback)

    /// Edit the pending controls and publish them (skipped when nothing changed).
    func update(_ edit: (inout SynthControl) -> Void) {
        producer.withLock { st in
            edit(&st.pending)
            if st.everPublished && st.pending == st.lastPublished { return }
            slots[st.writeSlot] = st.pending
            // release: the slot write above happens-before the consumer's acquire exchange that picks it up
            let old = published.exchange(st.writeSlot | 4, ordering: .acquiringAndReleasing)
            st.writeSlot = old & 3
            st.lastPublished = st.pending
            st.everPublished = true
        }
    }

    /// Current pending controls (producer-side copy).
    var current: SynthControl { producer.withLock { $0.pending } }

    func fire(_ t: SynthTrigger) {
        switch t {
        case .ignition: _ = ignitionCount.wrappingAdd(1, ordering: .releasing)
        case .pop: _ = popCount.wrappingAdd(1, ordering: .releasing)
        case .click: _ = clickCount.wrappingAdd(1, ordering: .releasing)
        case .boom: _ = boomCount.wrappingAdd(1, ordering: .releasing)
        }
    }

    /// Queue a UI one-shot code. Returns false (dropped) when the ring is full.
    @discardableResult
    func pushUI(_ code: Int32) -> Bool {
        producer.withLock { _ -> Bool in
            let head = uiHead.load(ordering: .relaxed)
            let tail = uiTail.load(ordering: .acquiring)
            if head &- tail >= SynthControlBridge.uiCapacity { return false }
            uiRing[head & (SynthControlBridge.uiCapacity - 1)] = code
            uiHead.store(head &+ 1, ordering: .releasing)
            return true
        }
    }

    // MARK: consumer API (render thread only: lock-free, allocation-free, ARC-free)

    /// Latest published controls. Call once at the start of each render buffer.
    @inline(__always)
    func acquireControls() -> SynthControl {
        if published.load(ordering: .relaxed) & 4 != 0 {
            let old = published.exchange(consumerSlot.pointee, ordering: .acquiringAndReleasing)
            consumerSlot.pointee = old & 3
        }
        return slots[consumerSlot.pointee]
    }

    /// True once per producer `fire` burst since the last call (render thread only).
    @inline(__always)
    func consumeTrigger(_ t: SynthTrigger) -> Bool {
        let now: UInt32
        switch t {
        case .ignition: now = ignitionCount.load(ordering: .acquiring)
        case .pop: now = popCount.load(ordering: .acquiring)
        case .click: now = clickCount.load(ordering: .acquiring)
        case .boom: now = boomCount.load(ordering: .acquiring)
        }
        let i = t.rawValue
        if now == seenCounts[i] { return false }
        seenCounts[i] = now
        return true
    }

    /// Pop the next UI code, or nil when the ring is empty (render thread only).
    @inline(__always)
    func popUI() -> Int32? {
        let tail = uiTail.load(ordering: .relaxed)
        let head = uiHead.load(ordering: .acquiring)
        if tail == head { return nil }
        let code = uiRing[tail & (SynthControlBridge.uiCapacity - 1)]
        uiTail.store(tail &+ 1, ordering: .releasing)
        return code
    }
}
