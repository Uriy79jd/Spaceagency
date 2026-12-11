#pragma once
#include "ShaderCommon.h"

// Space.h — the bodies the sky pass draws as real spheres (included by PBR.metal only):
//  - the Sun: limb darkening per channel (stronger in blue), supergranulation (~35,000 km) and granulation (~1,000 km,
//    bright cells in dark lanes), sunspots in the activity belts (umbra ~3,700 K vs 5,700 K → ~10 % and red-brown,
//    lighter filamentary penumbra), faculae near the limb, flares (sudden twin ribbons over the spots) and, off the
//    limb, the chromosphere with spicules, prominences, flare loops / eruptions and the corona with helmet streamers.
//    Close up the view is through a hydrogen-alpha solar filter, as solar telescopes and NASA's SDO show it (otherwise
//    nothing could be seen): the chromospheric network, mottles, filaments, plage, spots and flares on the disk, the
//    spicule fringe and prominences on the limb, mapped through the filter's black–red–orange–yellow–white response.
//  - the Moon: the real near-side maria (positions / sizes from the lunar atlas) and bright craters (Tycho and
//    Copernicus with ray systems, Aristarchus, Kepler; dark-floored Plato and Grimaldi), procedural craters at three
//    scales, Lommel–Seeliger reflectance (no limb darkening, flat full Moon) with the opposition surge, earthshine.
//    Albedo ~0.07 (maria) to ~0.15 (highlands), ~0.18 brightest craters; tidally locked (near side faces the Earth).
//  - the cloud shell seen from high up (above ~12 km the volumetric cloud pass hands over to it).
// References: NASA MSFC solar physics, Tatum "Stellar Atmospheres" (limb darkening u ≈ 0.56 at 600 nm), Sky &
// Telescope (prominences: Hα red, ~1/1000 of the photosphere), NASA eclipse pages (corona: milky white, streamers /
// polar plumes within ~2 R☉), lunar albedo tables.

// ---------- cellular noise (granulation) ----------
inline float2 worley3(float3 p) {
    float3 i = floor(p);
    float3 fr = fract(p);
    float f1 = 8.0, f2 = 8.0;
    for (int z = -1; z <= 1; z++) {
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                float3 g = float3(float(x), float(y), float(z));
                float3 c = i + g;
                float3 o = float3(hash31(c), hash31(c + 19.19), hash31(c + 47.47));
                float3 r = g + o - fr;
                float dd = dot(r, r);
                if (dd < f1) { f2 = f1; f1 = dd; } else if (dd < f2) { f2 = dd; }
            }
        }
    }
    return sqrt(float2(f1, f2));
}

// ---------- the Sun ----------
/// Solar surface point `n` (unit, the Sun's frame) rotated by the Sun's slow spin (features drift over minutes).
inline float3 sunSpin(float3 n, float time) {
    float a = time * 0.004;
    float c = cos(a), s = sin(a);
    return float3(c * n.x + s * n.z, n.y, -s * n.x + c * n.z);
}

/// Active-region field (0..1) and the activity belts (sunspots live 5–35° from the equator).
inline float sunActivity(float3 p) {
    float lat = abs(p.y);
    float belt = smoothstep(0.06, 0.16, lat) * (1.0 - smoothstep(0.45, 0.60, lat));
    return smoothstep(0.50, 0.62, fbm3(p * 4.0 + 13.1, 3)) * belt;
}

/// Flare envelope of the active region at p: each region (cells of ~1/4 R☉) flares on its own clock, a sharp rise
/// (seconds) and a slower decay (tens of seconds) — game-speed, real flares take minutes.
inline float sunFlareEnvelope(float3 p, float time, thread float& seed) {
    // most active regions flare every half-minute to a minute and glow down over ~20 s, so close up there is nearly
    // always one going off somewhere in view
    float3 cell = floor(p * 4.0);
    seed = hash31(cell + 3.3);
    float period = 28.0 + 40.0 * seed;
    float tt = fract(time / period + seed) * period;
    return smoothstep(0.0, 2.0, tt) * exp(-tt / 20.0) * step(0.15, seed);
}

/// Photosphere radiance relative to the disk centre (1 = centre of the quiet Sun). mu = cos(emergence), foot = pixel
/// footprint on the Sun in solar radii, close = 0 far away … 1 close up.
inline float3 sunPhotosphere(float3 n, float mu, float foot, float time, float close) {
    float3 u = float3(0.50, 0.62, 0.78);                       // limb darkening, red → blue (stronger in blue)
    float3 base = (float3(1.0) - u * (1.0 - mu)) * float3(1.0, 0.97, 0.92);
    if (close < 0.001) return base;
    float3 p = sunSpin(n, time);
    float bright = 0.97 + 0.06 * vnoise3(p * 22.0);            // supergranulation network (~35,000 km)
    // granulation (~1,000 km = 0.0014 R☉): bright convection cells, dark intergranular lanes (~15 % contrast),
    // boiling over ~minutes; mesogranular mottling takes over when the granules are below a pixel
    float gv = 1.0 - smoothstep(0.0008, 0.003, foot);
    if (gv > 0.01) {
        float2 w = worley3(p * 700.0 + float3(time * 0.05, time * 0.11, -time * 0.04));
        float lane = smoothstep(0.0, 0.22, w.y - w.x);
        bright *= mix(1.0, 0.80 + 0.26 * lane - 0.06 * w.x, gv);
    }
    float mv = (1.0 - smoothstep(0.004, 0.03, foot)) * (1.0 - gv);
    bright *= mix(1.0, 0.94 + 0.12 * vnoise3(p * 160.0), mv);
    float3 col = base * bright;
    // sunspots: penumbra (~75 %, radial filaments) round a dark red-brown umbra (Planck ratio 3,700 / 5,700 K at
    // 650 / 550 / 450 nm ≈ 0.12 / 0.08 / 0.05)
    float act = sunActivity(p);
    if (act > 0.01) {
        float sn = vnoise3(p * 38.0 + 5.3) * 0.62 + vnoise3(p * 95.0 + 1.1) * 0.38;
        float pen = act * smoothstep(0.57, 0.64, sn);
        float umb = act * smoothstep(0.68, 0.73, sn);
        float fil = vnoise3(p * 900.0) * 0.5 + vnoise3(p * 2100.0) * 0.5;
        col *= mix(1.0, 0.70 + 0.12 * fil * (1.0 - smoothstep(0.004, 0.02, foot)), pen);
        col = mix(col, base * float3(0.12, 0.08, 0.05), umb);
        // faculae: bright plage round the spots, strongest toward the limb
        float fac = act * (1.0 - pen) * smoothstep(0.55, 0.75, vnoise3(p * 60.0)) * pow(1.0 - mu, 1.5);
        col *= 1.0 + 0.45 * fac;
        // flares: two bright ribbons either side of the polarity line, flashing then fading
        float seed;
        float env = sunFlareEnvelope(p, time, seed);
        if (env > 0.001) {
            float line = vnoise3(p * 30.0 + seed * 17.0) - 0.5;
            float rib = 1.0 - smoothstep(0.0, 0.025, abs(abs(line) - 0.04 - 0.01 * (1.0 - env)));
            col += float3(1.0, 0.96, 0.9) * env * rib * act * 1.6;
        }
    }
    return mix(base, col, close);
}

/// The solar filter's colour response: a warm golden Sun (as in white-light / visible-continuum filter photographs and
/// the gold SDO 171 Å images), intensity → dim amber, gold, yellow, white-hot (flares saturate to white). No deep
/// reds: the faint corona and prominences read as golden fire, not blood.
inline float3 solarRamp(float I) {
    I = max(I, 0.0);
    float lum = smoothstep(0.0, 1.05, I) * (0.25 + 0.75 * smoothstep(0.0, 0.5, I));
    float3 tint = mix(float3(1.0, 0.62, 0.2), float3(1.0, 0.86, 0.46), smoothstep(0.25, 1.0, I));
    tint = mix(tint, float3(1.0, 0.98, 0.92), smoothstep(1.05, 1.8, I));
    return tint * lum * (1.0 + 0.35 * smoothstep(1.0, 2.0, I));
}

/// The disk through the filter (close up), ≈ 1 at the quiet disk centre. What a hydrogen-alpha telescope shows:
/// the chromospheric NETWORK outlining the supergranules (~30,000 km cells, bright broken rims), dark mottles /
/// fibrils (spicules seen from above) all over, long dark FILAMENTS (prominences seen against the disk), bright PLAGE
/// round the active regions with the sunspots dark inside them, FLARES as sudden twin ribbons, and when the pixels are
/// small enough the photosphere's granulation showing through. Mild darkening toward the limb.
inline float sunChromosphere(float3 n, float mu, float foot, float time) {
    float3 p = sunSpin(n, time);
    float I = 0.70 + 0.30 * sqrt(mu);
    // network over the supergranules
    // the plasma never sits still: everything is carried along by slow swirling flows
    float3 flow = float3(vnoise3(p * 9.0 + time * 0.05), vnoise3(p * 9.0 + 3.3 - time * 0.04), vnoise3(p * 9.0 + 7.1 + time * 0.03)) - 0.5;
    p += flow * 0.025;
    float2 w = worley3(p * 23.0 + float3(time * 0.006, 0.0, time * 0.004));
    float rim = 1.0 - smoothstep(0.0, 0.20, w.y - w.x);
    float net = rim * smoothstep(0.30, 0.70, vnoise3(p * 95.0));
    // mottles / fibrils (domain-warped so they curl round the network), finest grain only where it can be resolved
    float3 warp = float3(vnoise3(p * 40.0), vnoise3(p * 40.0 + 5.1), vnoise3(p * 40.0 + 9.7));
    float mott = vnoise3(p * 300.0 + warp * 3.0 + time * 0.02);
    float fine = vnoise3(p * 950.0 + warp * 6.0 + time * 0.08);
    float mv = 1.0 - smoothstep(0.0025, 0.012, foot);
    float fv = 1.0 - smoothstep(0.0008, 0.004, foot);
    I *= 0.84 + 0.36 * net + 0.30 * (mott - 0.5) * mv + 0.12 * (fine - 0.5) * fv;
    // granulation underneath, very close only
    float gv = 1.0 - smoothstep(0.0006, 0.0025, foot);
    if (gv > 0.01) {
        float2 g = worley3(p * 700.0 + float3(time * 0.05, time * 0.11, -time * 0.04));
        I *= mix(1.0, 0.86 + 0.22 * smoothstep(0.0, 0.22, g.y - g.x), gv * 0.7);
    }
    // filaments: long, thin, sinuous dark ribbons (ridges of a low-frequency field), polar-crown ones at high latitude
    float ridge = 1.0 - abs(2.0 * fbm3(p * 5.0 + 21.0, 3) - 1.0);
    float fil = smoothstep(0.972, 0.995, ridge) * smoothstep(0.45, 0.7, vnoise3(p * 12.0 + 4.0));
    I *= 1.0 - 0.3 * fil;
    // active regions: plage, spots, flares
    float act = sunActivity(p);
    if (act > 0.01) {
        float pl = smoothstep(0.35, 0.75, vnoise3(p * 28.0 + 2.2) * 0.6 + vnoise3(p * 110.0) * 0.4);
        I += 0.55 * act * pl;
        float sn = vnoise3(p * 38.0 + 5.3) * 0.62 + vnoise3(p * 95.0 + 1.1) * 0.38;
        float pen = act * smoothstep(0.57, 0.64, sn);
        float umb = act * smoothstep(0.68, 0.73, sn);
        I *= 1.0 - 0.45 * pen;
        I = mix(I, 0.10, umb);
        float seed;
        float env = sunFlareEnvelope(p, time, seed);
        if (env > 0.001) {
            float line = vnoise3(p * 30.0 + seed * 17.0) - 0.5;
            float rib = 1.0 - smoothstep(0.0, 0.03, abs(abs(line) - 0.04 - 0.012 * (1.0 - env)));
            I += 2.6 * env * rib * act;
            I += 0.6 * env * act * exp(-abs(line) * 9.0);            // the glow round the ribbons
        }
    }
    return I;
}

/// Above the limb through the filter, relative to the disk centre: e = direction from the Sun's centre to the ray's
/// closest approach, hR = its height above the photosphere (solar radii). The spicule fringe of the chromosphere,
/// prominences (arches and hedgerows of threads, tens of thousands of km), flare loop arcades and eruptions over the
/// active regions, and the faint inner corona.
inline float sunLimbIntensity(float3 e, float hR, float time) {
    float3 p = sunSpin(e, time);
    float hpos = max(hR, 0.0);
    float I = 0.0;
    // the chromosphere's ragged rim: a "burning prairie" of spicules, 5–10,000 km
    float sp = vnoise3(p * 900.0 + float3(time * 0.1, time * 0.3, 0.0));
    float spH = 0.004 + 0.008 * sp * sp;
    I += 0.9 * exp(-hpos / spH) * step(-0.004, hR);
    // prominences
    float site = smoothstep(0.46, 0.64, fbm3(p * 3.0 + 7.7, 3));
    if (site > 0.01 && hR > -0.002) {
        float tall = 0.04 + 0.12 * vnoise3(p * 6.0 + 2.0);
        // threads of plasma draining down and lifting along the field lines, the whole arch swaying
        float threads = fbm3(p * float3(70.0, 70.0, 70.0) + float3(sin(time * 0.15) * 0.3, hpos * 45.0 - time * 0.15, 0.0), 3);
        float arch = 1.0 - smoothstep(tall * 0.5, tall, hpos * (1.0 + 0.6 * sin(dot(p, float3(40.0, 13.0, 27.0)) + time * 0.1)));
        I += 0.85 * smoothstep(0.44, 0.70, threads) * arch * site;
    }
    // flare loops / eruptions
    float act = sunActivity(p);
    if (act > 0.01) {
        float seed;
        float env = sunFlareEnvelope(p, time, seed);
        if (env > 0.001) {
            float loopH = 0.03 + 0.07 * seed;
            float arc = abs(sin((p.x + p.z) * 160.0 + seed * 30.0));
            float loops = smoothstep(0.72, 1.0, arc) * (1.0 - smoothstep(loopH * 0.7, loopH, hpos)) * step(0.0, hR);
            I += 2.2 * loops * env * act;
            float tt = (1.0 - env) * 0.25 + hpos;
            // eruption: a bright knot of plasma thrown off and climbing away as the flare decays (a CME's core)
            float blobH = (0.05 + 0.6 * (1.0 - env)) * step(0.55, seed);
            float blob = exp(-pow((hpos - blobH) / 0.04, 2.0)) * smoothstep(0.42, 0.7, vnoise3(p * 25.0 + tt * 4.0));
            I += 1.1 * blob * act;
        }
    }
    // inner corona: faint, radial (pattern depends on the position angle only), streamers near the equator
    float r = 1.0 + hpos;
    float eq = 1.0 - smoothstep(0.25, 0.75, abs(p.y));
    float str = 0.55 + 0.9 * eq * smoothstep(0.35, 0.85, vnoise3(p * 5.0 + 1.3));
    I += 0.3 * (0.6 * pow(r, -7.0) + 0.4 * pow(r, -2.6)) * str * (0.8 + 0.4 * vnoise3(p * 60.0 + time * 0.03)) * step(-0.002, hR);
    return I;
}

/// The Sun along ray d: x = radiance (already × transmittance through the air), w = coverage of the disk (0..1, for
/// hiding what lies behind it). `trans` / `air` as for sunDiskRadiance (air = aureole weight, 0 in space).
inline float4 sunSphere(float3 d, constant FrameUniforms& f, float3 trans, float air) {
    float R = f.sunCentre.w;
    float3 oc = f.sunCentre.xyz;
    float dist = length(oc);
    if (R <= 0.0 || dist <= R * 1.001) return float4(sunDiskRadiance(d, f.sunDir.xyz, f.sunDir.w, trans, air), 0.0);
    float3 cd = oc / dist;
    float cosA = dot(d, cd);
    float sinA = length(cross(d, cd));
    float angR = asin(min(R / dist, 1.0));
    float ang = atan2(sinA, cosA);
    float close = f.space.y;
    // far away: the white disk at its real radiance; close up: still a white-hot, blooming ball (exposure fixed at 2),
    // its surface only readable where it is less than blinding — toward the orange limb, in the spots and filaments.
    // Scale handed over in log space.
    float kScale = exp(mix(7.3132, -0.2, close));
    float pAng = max(f.space.x, 1e-6);
    float pR = dist * sinA / R;                                  // ray's closest approach, in solar radii
    float3 col = float3(0.0);
    float cov = 0.0;
    if (cosA > 0.0) {
        float aa = max(pAng / max(angR, 1e-7), 1e-4) * 1.2;      // one pixel, in units of the disk radius
        if (pR < 1.0) {
            float mu = sqrt(max(1.0 - pR * pR, 0.0));
            float t = dist * cosA - R * mu;
            float3 n = normalize(d * t - oc);
            float foot = pAng * t / R;
            cov = 1.0 - smoothstep(1.0 - aa, 1.0, pR);
            float3 white = sunPhotosphere(n, mu, foot, f.sky.z, 0.0);
            float3 filtered = close > 0.001 ? solarRamp(1.35 * sunChromosphere(n, mu, foot, f.sky.z)) : float3(0.0);
            col += mix(white, filtered, close) * kScale * cov;
        }
        if (close > 0.001 && pR > 0.9 && pR < 6.0) {
            float3 e = normalize(d * (dist * cosA) - oc);
            col += solarRamp(1.2 * sunLimbIntensity(e, pR - 1.0, f.sky.z)) * (1.0 - cov) * kScale * close;
        }
    }
    // aureole: forward scattering in the air round the disk (ground / low altitude only)
    float glow = 6.0 * exp(-ang / 0.010) + 1.2 * exp(-ang / 0.045);
    col += float3(1.0, 0.97, 0.93) * glow * air * (1.0 - close);
    return float4(col * trans, cov);
}

// ---------- the Moon ----------
// ---------- the Moon's relief: mirror of Engine/MoonTerrain.swift (same hashes, cells, salts and crater profiles) ----
// The craters seen from orbit ARE the craters Pot walks among: the height field is evaluated here, every generation
// whose cells are a few pixels or bigger, with its analytic slope (no extra samples) for the sphere's normal.
#define kMoonR 1737400.0f                       // CelestialBody.moon.radius = MoonTerrain.R

inline uint moonHash(int a, int b, int c) {
    uint h = uint(a) * 0x8da6b343u;
    h ^= uint(b) * 0xd8163841u;
    h ^= uint(c) * 0xcb1ab31fu;
    h ^= h >> 16; h *= 0x7feb352du; h ^= h >> 15; h *= 0x846ca68bu; h ^= h >> 16;
    return h;
}
inline uint moonNext(uint h) {
    uint x = h + 0x9e3779b9u;
    x ^= x >> 16; x *= 0x7feb352du; x ^= x >> 15; x *= 0x846ca68bu; x ^= x >> 16;
    return x;
}
inline float moonUnit(uint h) { return float(h >> 8) * 5.9604645e-08; }

/// MoonTerrain.vnoise with its gradient: (value, d/dx, d/dy) in noise-cell units.
inline float3 moonVnoiseD(float x, float y, int salt) {
    float xf = floor(x), yf = floor(y);
    float fx = x - xf, fy = y - yf;
    float ux = fx * fx * (3.0 - 2.0 * fx), uy = fy * fy * (3.0 - 2.0 * fy);
    float dux = 6.0 * fx * (1.0 - fx), duy = 6.0 * fy * (1.0 - fy);
    int ix = int(xf), iy = int(yf);
    float a = moonUnit(moonHash(ix, iy, salt)), b = moonUnit(moonHash(ix + 1, iy, salt));
    float c = moonUnit(moonHash(ix, iy + 1, salt)), d = moonUnit(moonHash(ix + 1, iy + 1, salt));
    float v = a + (b - a) * ux + (c - a) * uy + (a - b - c + d) * ux * uy;
    return float3(v, ((b - a) + (a - b - c + d) * uy) * dux, ((c - a) + (a - b - c + d) * ux) * duy);
}

/// MoonTerrain.crater: height (x) and d height / d x (y) at x = distance / radius.
inline float2 moonCrater(float x, float rad, float fr) {
    float D = 2.0 * rad;
    float depth, rimH;
    if (D < 18000.0) {
        depth = D * (0.07 + 0.13 * fr);
        rimH = D * (0.012 + 0.035 * fr);
        if (x < 1.0) return float2(-depth + (depth + rimH) * x * x, 2.0 * (depth + rimH) * x);
    } else {
        depth = 1044.0 * pow(D / 1000.0, 0.301) * (0.55 + 0.45 * fr);
        rimH = depth * 0.28;
        if (x < 1.0) {
            const float xf = 0.42;
            if (x < xf) {
                float k = x / 0.13;
                float peak = fr > 0.25 ? depth * 0.42 * exp(-k * k) : 0.0;
                return float2(-depth + peak, -2.0 * k / 0.13 * peak);
            }
            float sx = (x - xf) / (1.0 - xf);
            float w = sx + 0.04 * sin(sx * 6.0 * M_PI_F);
            float dw = (1.0 + 0.04 * 6.0 * M_PI_F * cos(sx * 6.0 * M_PI_F)) / (1.0 - xf);
            return float2(-depth + (depth + rimH) * w * w * (3.0 - 2.0 * w), (depth + rimH) * 6.0 * w * (1.0 - w) * dw);
        }
    }
    float t = clamp((x - 1.8) / 0.4, 0.0, 1.0);
    float sm = 1.0 - t * t * (3.0 - 2.0 * t);
    float dsm = (x > 1.8 && x < 2.2) ? -6.0 * t * (1.0 - t) / 0.4 : 0.0;
    float e = rimH * exp(-(x - 1.0) * 3.2);
    return float2(e * sm, -3.2 * e * sm + e * dsm);
}

/// Cube face of body-frame direction q (MoonTerrain.face): face index, (u, v), and the face's axes (normal, u, v).
inline int moonFace(float3 q, thread float2& uv, thread float3& Fn, thread float3& Au, thread float3& Av) {
    float3 a = abs(q);
    if (a.x >= a.y && a.x >= a.z) {
        uv = q.yz / a.x; Fn = float3(sign(q.x), 0.0, 0.0); Au = float3(0, 1, 0); Av = float3(0, 0, 1);
        return q.x > 0.0 ? 0 : 1;
    }
    if (a.y >= a.z) {
        uv = q.xz / a.y; Fn = float3(0.0, sign(q.y), 0.0); Au = float3(1, 0, 0); Av = float3(0, 0, 1);
        return q.y > 0.0 ? 2 : 3;
    }
    uv = q.xy / a.z; Fn = float3(0.0, 0.0, sign(q.z)); Au = float3(1, 0, 0); Av = float3(0, 1, 0);
    return q.z > 0.0 ? 4 : 5;
}

/// The relief at body-frame direction q seen with pixels of footM metres: the surface normal (body frame) and the
/// fresh-ejecta brightness. Generations / noise octaves smaller than ~2 px fade out instead of aliasing.
inline float3 moonRelief(float3 q, float footM, thread float& fresh) {
    float2 uv; float3 Fn, Au, Av;
    int fc = moonFace(q, uv, Fn, Au, Av);
    float U = uv.x * kMoonR, V = uv.y * kMoonR;
    int fs = fc * 64;
    float2 g = float2(0.0);                                   // dh/dU, dh/dV (m / m)
    const float relA[5] = {420.0, 180.0, 110.0, 34.0, 9.0};
    const float relL[5] = {70000.0, 24000.0, 9000.0, 2300.0, 520.0};
    const int relS[5] = {5, 6, 1, 2, 3};
    for (int i = 0; i < 5; i++) {
        float vis = smoothstep(2.0, 6.0, relL[i] / footM);
        if (vis < 0.01) break;
        float3 n = moonVnoiseD(U / relL[i], V / relL[i], fs + relS[i]);
        g += n.yz * (relA[i] / relL[i]) * vis;
    }
    const float cells[8] = {65536.0, 16384.0, 4096.0, 1024.0, 256.0, 64.0, 16.0, 4.0};
    const float presence[8] = {0.55, 0.5, 0.42, 0.55, 0.6, 0.62, 0.58, 0.5};
    const int salts[8] = {40, 41, 16, 17, 18, 19, 20, 21};
    fresh = 0.0;
    for (int k = 0; k < 8; k++) {
        float cs = cells[k];
        float vis = smoothstep(1.5, 5.0, cs / footM);
        if (vis < 0.01) break;
        int ci = int(floor(U / cs)), cj = int(floor(V / cs));
        int salt = fs + salts[k];
        for (int dj = -1; dj <= 1; dj++) {
            for (int di = -1; di <= 1; di++) {
                int ix = ci + di, iy = cj + dj;
                uint hs = moonHash(ix, iy, salt);
                if (moonUnit(hs) > presence[k]) continue;
                hs = moonNext(hs); float r1 = moonUnit(hs);
                hs = moonNext(hs); float r2 = moonUnit(hs);
                hs = moonNext(hs); float r3 = moonUnit(hs);
                hs = moonNext(hs); float fr = moonUnit(hs);
                float cx = (float(ix) + 0.2 + 0.6 * r1) * cs, cy = (float(iy) + 0.2 + 0.6 * r2) * cs;
                float rad = cs * (0.06 + 0.38 * pow(r3, 2.2));
                float dx = U - cx, dy = V - cy;
                float d2 = dx * dx + dy * dy;
                float reach = rad * 2.2;
                if (d2 > reach * reach) continue;
                float dl = sqrt(d2);
                float x = dl / rad;
                float2 c = moonCrater(x, rad, fr);
                if (dl > 1e-3) g += float2(dx, dy) / dl * (c.y / rad) * vis;
                if (fr > 0.72) fresh += (fr - 0.72) * 3.6 * (x < 1.0 ? 0.7 : exp(-(x - 1.0) * 1.4)) * vis;
            }
        }
    }
    fresh = min(fresh, 1.0);
    // slope → normal: d dir / du on the gnomonic face, and metres along the ground per metre of face coordinate
    float3 p = Fn + Au * uv.x + Av * uv.y;
    float L = length(p);
    float3 dU = (Au - q * dot(q, Au)) / L, dV = (Av - q * dot(q, Av)) / L;
    float3 grad = dU * (g.x / max(dot(dU, dU), 1e-6)) + dV * (g.y / max(dot(dV, dV), 1e-6));
    return normalize(q - grad);
}

inline float3 selenoDir(float latDeg, float lonDeg) {
    float la = latDeg * 0.0174533, lo = lonDeg * 0.0174533;
    return float3(cos(la) * sin(lo), sin(la), cos(la) * cos(lo));   // x east, y north, z toward the Earth
}

/// Ray system of a young crater (Tycho, Copernicus, Kepler, Aristarchus) at q: long, narrow, broken bright streaks
/// of fresh ejecta flung out along great circles, as in the full-Moon photos (Tycho's run ~1,500 km, some across whole
/// maria). Two sets: long main rays and shorter feathery secondaries, each a few tens of km wide (wider the farther
/// out), broken into segments along their length, over a bright streaky blanket just outside the rim. c = crater
/// centre, rr its radius and reach the longest ray (radians), salt per crater. 0…~1.
/// MoonTerrain.rays (Swift) is the same function, so the ground under Pot sits in or out of a ray as seen from orbit.
inline float moonRays(float3 q, float3 c, float rr, float reach, int salt) {
    float a = acos(clamp(dot(q, c), -1.0, 1.0));
    if (a > reach || a < rr * 0.9) return 0.0;
    float3 t1 = normalize(cross(c, float3(0.0, 1.0, 0.0)));
    float3 t2 = cross(c, t1);
    float3 tq = q - c * dot(q, c);
    float az = atan2(dot(tq, t2), dot(tq, t1));
    float km = a * 1737.4;
    float sa = max(sin(a), 1e-4);
    float sum = 0.0;
    for (int o = 0; o < 2; o++) {
        int K = o == 0 ? 30 : 76;
        float x = (az + M_PI_F) / (2.0 * M_PI_F) * float(K);
        int ci = int(floor(x));
        float wKm = (o == 0 ? 9.0 : 5.0) + 0.022 * km;
        float wC = wKm / 1737.4 / sa * float(K) / (2.0 * M_PI_F);
        for (int dc = -1; dc <= 1; dc++) {
            int cell = ((ci + dc) % K + K) % K;
            uint h = moonHash(cell, o, salt);
            float u1 = moonUnit(h); h = moonNext(h);
            float u2 = moonUnit(h); h = moonNext(h);
            float u3 = moonUnit(h);
            if (u3 > (o == 0 ? 0.78 : 0.62)) continue;
            float L = reach * (o == 0 ? 0.3 + 0.7 * sqrt(u2) : 0.12 + 0.38 * u2);
            if (a > L) continue;
            float xc = float(ci + dc) + 0.15 + 0.7 * u1;
            float dx = (x - xc) / wC;
            float across = exp(-dx * dx);
            if (across < 0.01) continue;
            // broken along its length: bright knots and gaps every few tens of km, never a clean painted line
            float seg = smoothstep(0.28, 0.72, vnoise2(float2(km / (o == 0 ? 45.0 : 25.0), float(cell) * 1.71 + float(salt))));
            float fade = (1.0 - smoothstep(0.5 * L, L, a)) * (0.45 + 0.55 * (1.0 - a / L));
            sum = max(sum, across * (0.35 + 0.65 * seg) * fade * (o == 0 ? 1.0 : 0.65));
        }
    }
    // the continuous bright ejecta blanket just past the rim, itself streaky
    float streaks = vnoise2(float2((az + M_PI_F) * 26.0, km / 30.0 + float(salt)));
    float blanket = (1.0 - smoothstep(rr * 1.15, rr * 3.0, a)) * (0.5 + 0.5 * streaks);
    return max(sum, blanket) * smoothstep(rr * 0.9, rr * 1.2, a);
}

/// Albedo of the Moon at q (selenographic unit vector): maria, highlands, named craters and rays. MoonTerrain.albedo
/// (Swift) is the same map, so the ground round Pot has the tone of the place seen from orbit.
inline float3 moonAlbedo(float3 q) {
    // near-side maria: lat, lon (deg), radius (km), blue tint (titanium-rich basalt)
    const float4 maria[19] = {
        float4(32.8, -15.6, 560.0, 0.2),   // Imbrium
        float4(28.0, 17.5, 345.0, 0.0),    // Serenitatis
        float4(8.5, 31.4, 430.0, 1.0),     // Tranquillitatis
        float4(17.0, 59.1, 275.0, 0.3),    // Crisium
        float4(-7.8, 51.3, 330.0, 0.4),    // Fecunditatis
        float4(-3.0, 56.0, 220.0, 0.4),    // Fecunditatis (north lobe)
        float4(-15.2, 35.5, 165.0, 0.3),   // Nectaris
        float4(-21.3, -16.6, 350.0, 0.3),  // Nubium
        float4(-24.4, -38.6, 190.0, 0.3),  // Humorum
        float4(13.3, 3.6, 120.0, 0.1),     // Vaporum
        float4(-10.0, -23.0, 185.0, 0.4),  // Cognitum
        float4(7.5, -30.9, 250.0, 0.6),    // Insularum
        float4(18.0, -57.0, 520.0, 0.8),   // Oceanus Procellarum (centre)
        float4(32.0, -60.0, 420.0, 0.8),   // Procellarum (north)
        float4(-2.0, -48.0, 420.0, 0.8),   // Procellarum (south)
        float4(5.0, -68.0, 260.0, 0.7),    // Procellarum (west)
        float4(56.0, -18.0, 190.0, 0.1),   // Frigoris (west)
        float4(57.0, 8.0, 180.0, 0.1),     // Frigoris (east)
        float4(55.0, 30.0, 150.0, 0.1)     // Frigoris (far east)
    };
    float m = 0.0, blue = 0.0;
    for (int i = 0; i < 19; i++) {
        float4 mr = maria[i];
        float3 c = selenoDir(mr.x, mr.y);
        float a = acos(clamp(dot(q, c), -1.0, 1.0));
        float rr = mr.z / 1737.4;
        float wob = (fbm3(q * 7.0 + float(i) * 3.1, 2) - 0.5) * 0.45 * rr;
        float mi = 1.0 - smoothstep(rr * 0.82, rr * 1.06, a + wob);
        m = max(m, mi);
        blue = max(blue, mi * mr.w);
    }
    // the giant South Pole–Aitken basin on the far side: subtly darker, browner highlands
    float spa = 1.0 - smoothstep(0.6, 0.85, acos(clamp(dot(q, selenoDir(-53.0, 169.0)), -1.0, 1.0)));
    float tex = fbm3(q * 25.0, 3);
    float3 high = float3(0.150, 0.140, 0.128) * (0.86 + 0.28 * tex) * (1.0 - 0.18 * spa);
    float3 mare = float3(0.072, 0.068, 0.064) * (0.85 + 0.30 * fbm3(q * 40.0 + 2.2, 2));
    float3 alb = mix(high, mare, m);
    alb = mix(alb, alb * float3(0.93, 0.98, 1.09), blue * m);
    // named craters: bright young craters with rays, dark-floored old ones
    const float4 craters[6] = {
        float4(-43.3, -11.2, 43.0, 1.0),   // Tycho (rays up to ~1,500 km)
        float4(9.6, -20.1, 47.0, 0.6),     // Copernicus
        float4(8.1, -38.0, 16.0, 0.3),     // Kepler
        float4(23.7, -47.4, 20.0, 0.25),   // Aristarchus (brightest spot on the Moon)
        float4(51.6, -9.4, 51.0, -1.0),    // Plato (dark lava floor)
        float4(-5.2, -68.6, 86.0, -1.0)    // Grimaldi (dark floor)
    };
    for (int i = 0; i < 6; i++) {
        float4 cr = craters[i];
        float3 c = selenoDir(cr.x, cr.y);
        float a = acos(clamp(dot(q, c), -1.0, 1.0));
        float rr = cr.z / 1737.4;
        if (cr.w < 0.0) {
            alb = mix(alb, float3(0.055, 0.052, 0.050), 1.0 - smoothstep(rr * 0.75, rr * 0.95, a));
            continue;
        }
        alb = mix(alb, float3(0.20, 0.19, 0.18), 1.0 - smoothstep(rr * 0.9, rr * 1.6, a));
        if (i == 0) { float z = (a - rr * 1.25) / (rr * 0.18); alb *= 1.0 - 0.22 * exp(-z * z); }   // Tycho's dark collar
        if (cr.w > 0.2) alb += float3(0.075, 0.073, 0.070) * moonRays(q, c, rr, cr.w * 0.9, 7100 + i);
        if (i == 3) alb = mix(alb, float3(0.30, 0.29, 0.28), 1.0 - smoothstep(rr * 0.6, rr * 1.3, a));  // Aristarchus
    }
    return alb;
}

/// The Moon along ray d: rgb radiance, a = coverage (0..1). t = distance to the surface (−1 when missed).
inline float4 moonSphere(float3 d, constant FrameUniforms& f, thread float& tHit) {
    tHit = -1.0;
    float R = f.moonCentre.w;
    if (R <= 0.0) return float4(0.0);
    float3 oc = f.moonCentre.xyz;
    float dist = length(oc);
    // standing on it (crater floors lie below the mean radius): the smooth sphere just under the eye still fills the
    // view beyond the meshed ground round Pot (Renderer+Moon), instead of the Moon vanishing
    R = min(R, dist - 3.0);
    if (R <= 0.0) return float4(0.0);
    float3 cd = oc / dist;
    float cosA = dot(d, cd);
    if (cosA <= 0.0) return float4(0.0);
    float sinA = length(cross(d, cd));
    float pR = dist * sinA / R;
    if (pR >= 1.0) return float4(0.0);
    float pAng = max(f.space.x, 1e-6);
    float angR = asin(min(R / dist, 1.0));
    float aa = max(pAng / max(angR, 1e-7), 1e-4) * 1.2;
    float cov = 1.0 - smoothstep(1.0 - aa, 1.0, pR);
    float mu = sqrt(max(1.0 - pR * pR, 0.0));
    float t = dist * cosA - R * mu;
    tHit = t;
    float3 n = normalize(d * t - oc);
    // tidally locked frame: z toward the Earth, y the lunar north (≈ the Earth's spin axis), x east
    float3 toE = normalize(f.earth.xyz - oc);
    float3 axisN = float3(0.0, 0.4384, -0.8988);
    float3 X = normalize(cross(axisN, toE));
    float3 Y = cross(toE, X);
    float3 q = float3(dot(n, X), dot(n, Y), dot(n, toE));
    // pixel footprint on the ground (m), stretched where the surface is seen slantwise
    float footM = pAng * t / max(mu, 0.2);
    float fresh;
    float3 nq = moonRelief(q, max(footM, 1.0), fresh);
    float3 alb = moonAlbedo(q) * (1.0 + 0.55 * fresh);
    float3 Np = normalize(X * nq.x + Y * nq.y + toE * nq.z);
    float3 L = f.sunDir.xyz;
    float mu0 = dot(Np, L);
    float mv = max(dot(Np, -d), 0.02);
    float ls = mu0 > 0.0 ? 2.0 * mu0 / (mu0 + mv) : 0.0;           // Lommel–Seeliger (normalised to Lambert at 0°)
    float g = acos(clamp(dot(L, -d), -1.0, 1.0));                  // phase angle
    float opp = 1.0 + 0.45 * exp(-g / 0.08);                       // opposition surge (the full Moon flares up)
    float term = smoothstep(-0.02, 0.06, dot(n, L));               // the geometric terminator stays sharp
    float3 E = float3(1.0, 0.97, 0.93) * 4.6;
    float3 col = alb / M_PI_F * E * ls * opp * term;
    // earthshine on the night side: the sunlit Earth, full when the Moon is new
    float earthFull = 0.5 * (1.0 + dot(L, -toE));
    col += alb * E * max(dot(n, toE), 0.0) * earthFull * 0.0012 * float3(0.85, 0.92, 1.0);
    return float4(col, cov);
}

// ---------- cloud shell seen from high up ----------
/// Cloud cover (0..1) of the global cloud field at unit direction n from the Earth's centre: domain-warped fbm with
/// the climate's latitude structure (convective clusters along the equator, clear subtropical highs, frontal swirls
/// and cloud bands in the mid-latitudes), octaves faded by the pixel footprint (n units).
inline float earthCloudCover(float3 n, float foot, float amount) {
    float3 axisN = float3(0.0, 0.4384, -0.8988);
    float sl = dot(n, axisN);
    float lat = abs(sl);
    float3 w = float3(fbm3(n * 2.3 + 1.1, 3), fbm3(n * 2.3 + 5.7, 3), fbm3(n * 2.3 + 9.3, 3)) - 0.5;
    float3 q = n * 6.0 + w * (1.6 + 1.4 * smoothstep(0.5, 0.8, lat));   // stronger swirls in the storm belts
    float a = 0.5, s = 0.0, norm = 0.0;
    for (int i = 0; i < 6; i++) {
        float wl = 1.0 / (6.0 * exp2(float(i)));                    // wavelength of this octave (n units)
        float k = 1.0 - smoothstep(1.5, 4.0, foot / wl);
        s += a * vnoise3(q) * k + a * 0.5 * (1.0 - k);
        norm += a;
        q = q * 2.03 + float3(1.7, 9.2, 3.1);
        a *= 0.5;
    }
    s /= norm;
    // climate: ITCZ (cloudy), subtropical highs ~20–35° (clear), storm tracks 45–65° (cloudy), poles moderate
    float itcz = exp(-pow(sl / 0.12, 2.0));
    float subtrop = exp(-pow((lat - 0.45) / 0.12, 2.0));
    float storm = exp(-pow((lat - 0.80) / 0.12, 2.0));
    float thresh = 0.52 - 0.10 * itcz + 0.12 * subtrop - 0.10 * storm;
    // the Clouds slider (FrameUniforms.scene.z): 0 nearly clear, 0.5 normal, 1 nearly overcast
    thresh += (0.5 - amount) * 0.72;
    return smoothstep(thresh, thresh + 0.16, s);
}
