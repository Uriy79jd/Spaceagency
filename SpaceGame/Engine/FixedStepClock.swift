import Foundation

/// Fixed-timestep frame clock (sim core: Foundation only, no UIKit / QuartzCore, so it can be checked headless).
///
/// Policy
/// - The simulation always advances in whole steps of exactly `step` seconds (1/120 s): results depend only on the
///   number of steps, never on the frame rate (the TSR harness steps the same size directly).
/// - A gap longer than `maxFrameDt` (0.25 s: app background, debugger break, a long hang) is an *interruption*:
///   the clock resets cleanly (no backlog, no catch-up, no steps that frame) instead of replaying the gap. The
///   owner can also call `reset()` explicitly when it knows the view was paused (MetalView resign / become active).
/// - Each frame runs the steps its own time needs plus at most `catchUpStepsPerFrame` extra, and never more than
///   `maxStepsPerFrame` (CPU guard). Time not stepped stays in the accumulator as a *backlog* and is caught up
///   over the next frames instead of in one burst.
/// - The backlog is bounded by `maxBacklog`. Anything beyond it is dropped deliberately (and counted): when the
///   device cannot keep up, sim time runs slower than wall time instead of spiralling (each frame trying to run
///   ever more steps, taking ever longer).
/// - `alpha` = leftover fraction of a step after stepping (0…1), for render interpolation between the previous
///   and current sim state.
struct FixedStepClock {
    let step: Double
    let maxFrameDt: Double
    let maxStepsPerFrame: Int
    let catchUpStepsPerFrame: Int
    let maxBacklog: Double

    /// Unstepped sim time carried to the next frame (always < maxBacklog + step after `advance`).
    private(set) var accumulator: Double = 0
    private var lastTime: Double?
    /// Set by `reset()`: the next timestamp only re-establishes the clock.
    private var resumePending = false

    /// Running health counters (debug overlay: Settings → FPS counter). Monotonic until `resetStats()`.
    struct Stats: Equatable {
        /// Sim seconds deliberately discarded because the device could not keep up (backlog overflow).
        var droppedSimSeconds: Double = 0
        /// Frames whose step budget ran out with whole steps still owed.
        var capFrames: Int = 0
        /// Longest wall-clock gap between two frames seen while running (seconds; includes interruptions).
        var longestStall: Double = 0
        /// Gaps > maxFrameDt that reset the clock (background, debugger, hangs).
        var interruptions: Int = 0
        /// Wall-clock seconds skipped by those interruptions (not simulated, by design).
        var interruptedSeconds: Double = 0
        /// Explicit `reset()` calls (view paused / resumed).
        var resets: Int = 0
    }
    private(set) var stats = Stats()

    struct Advance {
        /// Whole sim steps to run this frame.
        var steps: Int
        /// Wall-clock delta used for this frame (clamped), for frame-rate-dependent animation (camera, builder).
        var frameDt: Double
        /// Leftover fraction of a step after `steps` (render interpolation factor, 0…1).
        var alpha: Double
        /// Sim seconds deliberately discarded this frame (backlog overflow).
        var dropped: Double
        /// True when the step budget ran out with at least one whole step still owed.
        var hitCap: Bool
        /// True when this frame followed an interruption (gap > maxFrameDt) or an explicit reset: the clock was
        /// re-established and nothing was simulated.
        var resumed: Bool = false
    }

    init(step: Double = 1.0 / 120.0, maxFrameDt: Double = 0.25, maxStepsPerFrame: Int = 12,
         catchUpStepsPerFrame: Int = 3, maxBacklog: Double = 0.1) {
        self.step = step
        self.maxFrameDt = maxFrameDt
        self.maxStepsPerFrame = max(1, maxStepsPerFrame)
        self.catchUpStepsPerFrame = max(0, catchUpStepsPerFrame)
        self.maxBacklog = max(step, maxBacklog)
    }

    /// Advance to wall-clock time `now` (seconds, monotonic).
    mutating func advance(now: Double) -> Advance {
        guard let last = lastTime, now.isFinite else {
            // first frame, after reset(), or a bogus timestamp: establish the clock, simulate nothing
            if now.isFinite { lastTime = now }
            let resumed = resumePending
            resumePending = false
            return Advance(steps: 0, frameDt: 0, alpha: alpha, dropped: 0, hitCap: false, resumed: resumed)
        }
        let raw: Double = max(0, now - last)          // a clock that goes backwards counts as no time
        lastTime = now
        if raw > stats.longestStall { stats.longestStall = raw }
        if raw > maxFrameDt {
            // interruption: start clean rather than replaying (or partially replaying) the gap
            stats.interruptions += 1
            stats.interruptedSeconds += raw
            accumulator = 0
            return Advance(steps: 0, frameDt: 0, alpha: 0, dropped: 0, hitCap: false, resumed: true)
        }
        var dropped: Double = 0
        let dt: Double = raw
        accumulator += dt

        // step budget: what this frame's own time needs, plus a little catch-up, under the hard ceiling
        let ownSteps: Int = Int((dt / step).rounded(.up))
        let budget: Int = min(maxStepsPerFrame, ownSteps + catchUpStepsPerFrame)
        let owed: Int = Int((accumulator / step).rounded(.down))
        let steps: Int = min(owed, max(budget, 0))
        accumulator -= Double(steps) * step
        if accumulator < 0 { accumulator = 0 }        // float dust
        let hitCap: Bool = owed > steps
        if hitCap { stats.capFrames += 1 }

        // bounded backlog: drop the excess deliberately (sim slows down instead of spiralling)
        if accumulator > maxBacklog {
            dropped += accumulator - maxBacklog
            accumulator = maxBacklog
            stats.droppedSimSeconds += dropped
        }
        return Advance(steps: steps, frameDt: dt, alpha: alpha, dropped: dropped, hitCap: hitCap)
    }

    /// Leftover fraction of a step (0…1); 1 while a backlog of whole steps is still owed.
    var alpha: Double { min(accumulator / step, 1) }

    /// Forget the backlog and the last timestamp: the next `advance` starts a fresh clock (no catch-up).
    mutating func reset() {
        accumulator = 0
        lastTime = nil
        resumePending = true
        stats.resets += 1
    }

    mutating func resetStats() { stats = Stats() }
}
