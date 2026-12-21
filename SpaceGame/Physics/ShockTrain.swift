import Foundation

/// Shock-cell structure of a rocket's free jet ("Mach diamonds"), from the nozzle and the outside air
/// (Dec 2026 plume remake). Shared by RaptorSim (the stand panel's numbers) and Renderer.plumeUniforms (every plume:
/// stand, TV-1, flight engines, Pot's jetpack), mirrored in Tools/PlumePreview/plume2.py (shock_train).
///
///   n = Pe / Pa (exit / ambient pressure)
///   over-expanded (n < 1): the lip shock carries the pressure jump 1/n; from the oblique-shock relation its angle β
///       satisfies Mₑ sin β = Mn₁ with Mn₁² = (ξ(γ+1) + γ−1) / 2γ, ξ = 1/n. It meets the axis (or the edge of the Mach
///       disk) at x₁ = (Rₑ − r_M) / tan β. Strongly over-expanded (n ≲ 0.5, RS-25 class at sea level) the crossing is a
///       Mach reflection: a flat Mach disk, radius ≈ 1.35 (0.55 − n) Rₑ (≈ 0.45 Rₑ at n = 0.2). Near design (Raptor at
///       sea level, n ≈ 0.9) the lip "shock" is almost a Mach wave: x₁ → Rₑ √(Mₑ² − 1) and the diamonds are crossings.
///       Flow separated inside the bell (start-up, low chamber pressure): the disk sits right at the exit.
///   under-expanded (n > 1): Lewis & Carlson Mach-disk distance x_M = 0.69 Dₑ Mₑ √(γ n); a disk once n ≳ 2.
///   spacing after the first cell: Tam, s = 1.1 Dⱼ √(Mⱼ² − 1) (Dⱼ, Mⱼ fully expanded), → x_M when under-expanded;
///       each later cell ~6 % shorter (the shear layer eats the supersonic core).
///   visible cells end with the supersonic core: Lau, L_c = Dⱼ (4.2 + 1.1 Mⱼ²), × 0.75 for a hot jet.
struct ShockTrain {
    var n: Double = 1                // Pe / Pa
    var firstCell: Double = 0        // m, exit plane → first crossing / Mach disk
    var spacing: Double = 1          // m, cell length after the first
    var machDiskRadius: Double = 0   // m, 0 = regular crossing (no disk)
    var coreLength: Double = 0       // m, supersonic core (diamonds end here)
    var offDesign: Double = 0        // 0 ideally expanded … 1 far off design (diamond contrast)

    /// - Parameters: exitMach Mₑ, jetMach / jetRadius = fully expanded Mⱼ / Rⱼ (RaptorSim.computePlume), re physical
    ///   exit radius, separation 0…1 (EngineSpec: share of the bell the flow left).
    static func compute(exitMach me: Double, jetMach mjIn: Double, jetRadius rjIn: Double, exitPressure pe: Double,
                        ambientPressure pa: Double, gamma g: Double, re: Double, separation sep: Double) -> ShockTrain {
        var o = ShockTrain()
        o.n = pe / max(pa, 1e-6)
        guard pa >= 1, me >= 1.05, re > 0 else { return o }
        let n = o.n
        let mj = max(mjIn, 1.05)
        let rj = max(rjIn, 0.2 * re)
        let sTam = 1.1 * 2 * rj * (mj * mj - 1).squareRoot()
        let sepK = min(max(sep, 0) * 3, 1)
        var x1: Double, s: Double, rM: Double
        if n < 1 {
            let pmax = 1 + 2 * g / (g + 1) * (me * me - 1)            // normal-shock pressure jump
            let xi = min(1 / max(n, 1e-4), pmax)
            let mn1 = ((xi * (g + 1) + (g - 1)) / (2 * g)).squareRoot()
            let beta = asin(min(mn1 / me, 1))
            rM = re * clampd(1.35 * (0.55 - n), 0, 0.6)
            rM = max(rM, re * 0.45 * sepK)
            x1 = (re - rM) / max(tan(beta), 0.05)
            x1 *= 1 - 0.85 * sepK
            s = sTam
        } else {
            let x1w = re * (me * me - 1).squareRoot()                  // weak: the lip Mach wave reaches the axis
            let xM = 0.69 * 2 * re * me * (g * n).squareRoot()         // Lewis & Carlson
            let k = smoothstepd(1.2, 3.0, n)
            x1 = x1w + (xM - x1w) * k
            rM = re * clampd(0.2 * (n.squareRoot() - 1.4), 0, 2.5)
            s = sTam + (1.05 * xM - sTam) * k
        }
        o.firstCell = max(x1, 0.05 * re)
        o.spacing = max(s, 0.6 * re)
        o.machDiskRadius = rM
        o.coreLength = max(2 * rj * (4.2 + 1.1 * mj * mj) * 0.75, 4 * re)
        o.offDesign = clampd(abs(log(max(n, 1e-4))) / 0.7, 0, 1)
        return o
    }

    /// Distance from the exit plane to diamond k (k = 0 the first): x₁ + Σ s (1 − 0.06 i). Plume.metal cellStart.
    func cellStart(_ k: Int) -> Double {
        let kd = Double(k)
        return firstCell + spacing * (kd - 0.03 * kd * (kd - 1))
    }

    /// Diamonds that fit inside the supersonic core (1…8).
    var visibleCells: Int {
        var c = 0
        while c < 8 && cellStart(c) < coreLength { c += 1 }
        return max(c, 1)
    }
}
