import Foundation

/// Fixed-timestep frame clock (sim core: Foundation only, no UIKit / QuartzCore, so it can be checked headless).
///
/// Policy
/// - The simulation always advances in whole steps of exactly `step` seconds (1/120 s): results depend only on the
///   number of steps, never on the frame rate (the TSR harness steps the same size directly).
/// - A frame's wall-clock delta is clamped to `maxFrameDt` (a long stall cannot inject seconds of sim time).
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

    struct Advance {
        /// Whole sim steps to run this frame.
        var steps: Int
        /// Wall-clock delta used for this frame (clamped), for frame-rate-dependent animation (camera, builder).
        var frameDt: Double
        /// Leftover fraction of a step after `steps` (render interpolation factor, 0…1).
        var alpha: Double
        /// Sim seconds deliberately discarded this frame (backlog overflow / clamped stall).
        var dropped: Double
        /// True when the step budget ran out with at least one whole step still owed.
        var hitCap: Bool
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
            // first frame (or a bogus timestamp): establish the clock, simulate nothing
            if now.isFinite { lastTime = now }
            return Advance(steps: 0, frameDt: 0, alpha: alpha, dropped: 0, hitCap: false)
        }
        let raw: Double = max(0, now - last)          // a clock that goes backwards counts as no time
        lastTime = now
        var dropped: Double = 0
        let dt: Double = min(raw, maxFrameDt)
        if raw > dt { dropped += raw - dt }
        accumulator += dt

        // step budget: what this frame's own time needs, plus a little catch-up, under the hard ceiling
        let ownSteps: Int = Int((dt / step).rounded(.up))
        let budget: Int = min(maxStepsPerFrame, ownSteps + catchUpStepsPerFrame)
        let owed: Int = Int((accumulator / step).rounded(.down))
        let steps: Int = min(owed, max(budget, 0))
        accumulator -= Double(steps) * step
        if accumulator < 0 { accumulator = 0 }        // float dust
        let hitCap: Bool = owed > steps

        // bounded backlog: drop the excess deliberately (sim slows down instead of spiralling)
        if accumulator > maxBacklog {
            dropped += accumulator - maxBacklog
            accumulator = maxBacklog
        }
        return Advance(steps: steps, frameDt: dt, alpha: alpha, dropped: dropped, hitCap: hitCap)
    }

    /// Leftover fraction of a step (0…1); 1 while a backlog of whole steps is still owed.
    var alpha: Double { min(accumulator / step, 1) }

    /// Forget the backlog and the last timestamp: the next `advance` starts a fresh clock (no catch-up).
    mutating func reset() {
        accumulator = 0
        lastTime = nil
    }
}
