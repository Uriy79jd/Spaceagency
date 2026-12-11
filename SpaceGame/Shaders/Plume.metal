#include "ShaderCommon.h"

// Exhaust plume, sea-level methalox look: EMISSIVE and TRANSLUCENT (additive glow, almost no absorption).
//   mode 0  free jet (HALF res, upsampled + temporally resolved): white-hot flame from the throat inside the
//           hollow bell, then a magenta / pink / violet shear-layer sheath with flow-aligned streaks and
//           interleaved blue-violet strands, a thin rippling blue lip layer, staying narrow and turning whitish-
//           pink downstream. Clipped against the stand's signed-distance field (never through the pad / curbs /
//           legs) and flattening into a stagnation zone at the hit point.
//   mode 1  ground interaction: stagnation disk + radial wall jet that hugs every surface (distance to the
//           nearest surface from the SDF), cooling pink-white -> dusky rose, rolling/lifting at its edge.
//   plumeCoreFragment (FULL res, additive, no temporal pass): saturated blue/cyan supersonic core + the crisp
//           blue-white Mach-diamond train, drawn analytically inside a thin cylinder (see the end of the file).
// Turbulence comes from the precomputed 3D Perlin-Worley noise texture (2 samples per step).

struct PlumeVOut {
    float4 position [[position]];
    float3 worldPos;
    uint inst [[flat]];          // which plume of the instanced draw (TSR: one per burning engine)
};

constant float3 cubeVerts[8] = {
    float3(0,0,0), float3(1,0,0), float3(0,1,0), float3(1,1,0),
    float3(0,0,1), float3(1,0,1), float3(0,1,1), float3(1,1,1)
};
constant ushort cubeIdx[36] = {
    0,2,1, 1,2,3,  4,5,6, 5,7,6,  0,1,4, 1,5,4,  2,6,3, 3,6,7,  0,4,2, 2,4,6,  1,3,5, 3,7,5
};

// buffer(2) is an ARRAY of PlumeUniforms, one per instance (each instance = one engine's proxy box).
vertex PlumeVOut plumeVertex(uint vid [[vertex_id]],
                             uint iid [[instance_id]],
                             constant FrameUniforms& f [[buffer(1)]],
                             constant PlumeUniforms* us [[buffer(2)]]) {
    constant PlumeUniforms& u = us[iid];
    float3 c = cubeVerts[cubeIdx[vid]];
    float3 p = mix(u.boundsMin.xyz, u.boundsMax.xyz, c);
    PlumeVOut o;
    o.position = f.viewProj * float4(p, 1.0);
    o.worldPos = p;
    o.inst = iid;
    return o;
}

struct PlumeOut {
    float4 color [[color(0)]];
    float4 distort [[color(1)]];
};

inline bool rayBox(float3 ro, float3 rd, float3 bmin, float3 bmax, thread float& t0, thread float& t1) {
    float3 inv = 1.0 / rd;
    float3 a = (bmin - ro) * inv;
    float3 b = (bmax - ro) * inv;
    float3 lo = min(a, b), hi = max(a, b);
    t0 = max(max(lo.x, lo.y), lo.z);
    t1 = min(min(hi.x, hi.y), hi.z);
    return t1 > max(t0, 0.0);
}

// Distance from the camera to the opaque scene behind this half-res pixel.
inline float sceneDistanceHalf(depth2d<float> depth, float4 fragPos, constant FrameUniforms& f) {
    uint2 px = uint2(fragPos.xy * 2.0);
    px = min(px, uint2(depth.get_width() - 1, depth.get_height() - 1));
    float dz = depth.read(px);
    if (dz <= 0.0) return 1e9;            // reversed-Z: 0 = nothing drawn
    float2 uv = (float2(px) + 0.5) * f.screen.zw;
    float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, dz, 1.0);
    return length(w.xyz / w.w);
}

// Interior radius of the bell as a function of distance below the throat (0 … Lb to the exit plane).
// Raptor (test stand): Lb 1.54, throat 0.125, exit 0.651; per instance from PlumeUniforms.bell.
inline float bellInteriorRadius(float d, float Lb, float rt, float re) {
    float t = clamp(d / Lb, 0.0, 1.0);
    return rt + (re - rt) * (1.0 - pow(1.0 - t, 2.2));
}

inline float surfaceDistance(float3 pw, bool outdoor, constant SiteShapes& site) {
    return outdoor ? siteSDF(pw, site) : pw.y;
}

fragment PlumeOut plumeFragment(PlumeVOut in [[stage_in]],
                                constant FrameUniforms& f [[buffer(1)]],
                                constant PlumeUniforms* us [[buffer(2)]],
                                constant SiteShapes& site [[buffer(3)]],
                                depth2d<float> depth [[texture(0)]],
                                texture3d<float> noiseTex [[texture(1)]],
                                texture3d<float> detailTex [[texture(2)]]) {
    constant PlumeUniforms& u = us[in.inst];
    PlumeOut o;
    o.color = float4(0.0);
    o.distort = float4(0.0);
    float3 rd = normalize(in.worldPos);
    float t0, t1;
    if (!rayBox(float3(0.0), rd, u.boundsMin.xyz, u.boundsMax.xyz, t0, t1)) return o;
    t0 = max(t0, 0.0);
    t1 = min(t1, sceneDistanceHalf(depth, in.position, f));
    if (t1 <= t0) return o;

    bool outdoor = f.scene.x > 0.5;
    float3 camW = f.cameraWorld.xyz;
    float time = u.anim.x;
    float bright = u.look.y;
    float Re = u.exitPos.w;
    float Rj = u.shape.x;
    float s = max(u.shape.y, 0.3);
    float vac = u.look.x;
    float after = u.look.z;
    float L = max(u.axis.w, 1.0);
    float zImp = u.axisFar.w;
    float3 axis = u.axis.xyz;
    float3 bend = u.axisFar.xyz - axis;
    float gf = u.ground.w;
    float flash = u.anim.y;
    float rich = u.ground3.w;
    float copper = clamp(u.look.w, 0.0, 1.0);    // engine-rich copper erosion: green emission
    // propellant look (EngineLook.propellant, one shared path for every engine): methalox = 0,0,0 = unchanged.
    // kerolox: bright orange-yellow, sooty, darker fringe, more opaque. hydrolox: nearly transparent pale blue-white.
    float kero = clamp(u.prop.x, 0.0, 1.0);
    float hydro = clamp(u.prop.y, 0.0, 1.0);
    float soot = clamp(u.prop.z, 0.0, 1.0);
    float cold = u.prop.w < 0.0 ? -u.prop.w : 0.0;   // cold-gas RCS jet (GameEngine.tsrRCSJets), 0 = engine
    float air = 1.0 - vac;
    float A = clamp(u.bell.z, 0.0, 1.0);          // under-expansion (altitude look); 0 at sea level = unchanged
    float Aeff = max(A, vac);
    // thin air / vacuum: the jet no longer forms a long column. It fans out sideways right after the lip (half-angle
    // ~27° under-expanded → ~58° in vacuum) and is only visible for a short length (≈30 → 14 exit radii), its
    // emission thinned over the growing cross-section (faint, mostly clear, pale blue). Renderer.plumeUniforms
    // sizes the proxy box with the same three numbers.
    float Lthin = Re * (30.0 - 16.0 * vac);
    float tanFan = 0.5 + 0.5 * A + 0.6 * vac;
    float Lc = mix(L, min(L, 2.75 * Lthin), Aeff);   // visible cut-off (tapered); = L at sea level
    // distance LOD: a far plume covers few pixels, so it gets fewer steps
    float camDist = length(u.exitPos.xyz);
    int steps = max(int(u.anim.z * clamp(140.0 / max(camDist, 1.0), 0.45, 1.0)), 8);
    float jitter = marchJitter(in.position.xy, f.scene.y);

    float3 accum = float3(0.0);
    float T = 1.0;
    float haze = 0.0;

    if (u.anim.w < 0.5) {
        // ---- tighten the march to the jet's bounding cylinder around the axis (big early-out) ----
        float Rmax = u.boundsMin.w;
        float3 oc = -u.exitPos.xyz;
        float3 dperp = oc - axis * dot(oc, axis);
        float3 rperp = rd - axis * dot(rd, axis);
        float qa = dot(rperp, rperp);
        if (qa > 1e-5) {
            float qb = 2.0 * dot(dperp, rperp);
            float qc = dot(dperp, dperp) - Rmax * Rmax;
            float disc = qb * qb - 4.0 * qa * qc;
            if (disc <= 0.0) return o;
            float sq = sqrt(disc);
            t0 = max(t0, (-qb - sq) / (2.0 * qa));
            t1 = min(t1, (-qb + sq) / (2.0 * qa));
            if (t1 <= t0) return o;
        }
        float dt = (t1 - t0) / float(steps);
        float Lb = u.bell.x > 0.05 ? u.bell.x : 1.54;
        float rThroat = u.bell.x > 0.05 ? u.bell.y : 0.125;
        float zThroat = -Lb;
        // basis perpendicular to the nozzle axis (flow-aligned noise coordinates)
        float3 b1 = normalize(abs(axis.y) < 0.9 ? cross(axis, float3(0.0, 1.0, 0.0)) : cross(axis, float3(1.0, 0.0, 0.0)));
        float3 b2 = cross(axis, b1);
        for (int i = 0; i < steps; i++) {
            if (T < 0.03) break;
            float t = t0 + (float(i) + jitter) * dt;
            float3 p = rd * t;
            float3 q = p - u.exitPos.xyz;
            float z0 = dot(q, axis);
            if (z0 < zThroat) continue;
            float3 qc = q - bend * (max(z0, 0.0) * max(z0, 0.0) / (2.0 * L));   // far-field lag
            float z = dot(qc, axis);
            if (z > min(Lc, zImp + 0.6)) continue;
            float r = length(qc - axis * z);
            // never inside or through solid geometry; fades in the last ~0.6 m above any surface
            // (no ground clip once the vehicle is far above / beyond the flat site on the round Earth: earthMisc.z)
            float surf = f.earthMisc.z > 0.5 ? 1e6 : surfaceDistance(p + camW, outdoor, site);
            if (surf <= 0.0) continue;
            float clipK = smoothstep(0.0, 0.6, surf);

            float3 e = float3(0.0);
            float sigma = 0.0;
            if (flash > 0.01) {
                float fl = exp(-(z * z * 1.2 + r * r * 5.0)) * step(r, Re * 1.2);
                e += float3(1.0, 0.85, 1.0) * fl * flash * 260.0;
                // hard start (RaptorSim: flash during the ramp's pressure spike): the over-pressure fireball
                // balloons out of the bell
                float fbz = (z - 1.2 * Re) / (2.5 * Re), fbr = r / (2.2 * Re);
                e += float3(1.0, 0.62, 0.30) * exp(-(fbz * fbz + fbr * fbr)) * flash * 40.0;
            }
            if (cold > 0.0) {
                // ---- cold-gas RCS jet: short directional cone that widens fast; white at the nozzle fading to clear
                //      (condensation in air), a wide faint blue-grey fan in vacuum. Not a flame: no bell glow, no core.
                if (z >= 0.0) {
                    float tanC = mix(0.22, 1.1, vac);              // vacuum: the gas fans out wide (Camren 12-11)
                    float Rc = Re + z * tanC;
                    float xc = r / Rc;
                    if (xc < 1.3) {
                        float fadeC = exp(-z / (0.35 * L)) * (1.0 - smoothstep(0.7 * L, L, z));
                        float bodyC = exp(-2.2 * xc * xc);
                        float areaC = clamp(Re * 3.0 / Rc, 0.02, 1.0);
                        float dC = bodyC * fadeC * cold * mix(1.0, 0.18, vac);
                        float3 cC = mix(float3(0.95, 0.96, 1.0), float3(0.62, 0.72, 0.95), vac);
                        e += cC * dC * (1.2 + 2.5 * areaC) * mix(1.0, 0.5, vac);
                        sigma += dC * 2.5 * air * areaC;          // condensation: a little opacity in air
                    }
                }
            } else if (z < 0.0) {
                // ---- inside the bell: flame from the throat filling the nozzle, white-hot ----
                float Rb = bellInteriorRadius(z - zThroat, Lb, rThroat, Re * 0.979);
                float x = r / Rb;
                // HOLLOW bell: only a thin, mostly transparent core here so the white-hot liner (drawn as
                // geometry, two-sided) reads through. Dense near the throat, faint mid-bell, thin again at the exit.
                if (x < 0.6) {
                    float core = smoothstep(0.6, 0.05, x);
                    float nearThroat = 1.0 - smoothstep(zThroat, zThroat + 0.357 * Lb, z);
                    float nearExit = smoothstep(-0.35, 0.0, z);
                    float3 cIn = mix(float3(0.80, 0.88, 1.0), float3(1.0, 0.72, 0.45), rich);   // blue-white, not cream
                    cIn = mix(cIn, float3(1.0, 0.80, 0.50), kero);                               // kerolox: yellow-white
                    cIn = mix(cIn, float3(0.82, 0.90, 1.0), hydro);
                    e += cIn * core * (1.5 + 30.0 * nearThroat + 8.0 * nearExit) * bright * (1.0 - 0.5 * hydro);
                }
            } else {
                // ---- free jet: translucent EMISSIVE sheath (sea-level methalox) ----
                // The supersonic core and the Mach-diamond train are thin and sharp, so they are NOT marched here
                // (this layer is half res + temporally resolved): plumeCoreFragment draws them analytically at full
                // resolution, straight into the HDR target. This layer is the shear-layer gas around them: magenta /
                // pink / violet, streaky along the flow, almost no absorption (the background shows through), staying
                // narrow (≈2.5° half-angle near field) and turning whitish-pink downstream.
                // shock-cell breathing of the boundary; with altitude its amplitude and persistence fade (an
                // under-expanded jet with Rj >> Re used to swing Re ↔ 2Rj every cell = serrated sawtooth fins)
                float amp = (Re - Rj) * (1.0 - A) * (1.0 - A) * (Rj > Re ? 0.45 : 1.0);   // softer bulges once under-expanded
                float Rb = Rj + amp * cos(6.2831853 * z / s) * exp(-z / (2.5 * s * (1.0 - 0.6 * A)));
                float grow = 0.045 * min(z, 20.0) + 0.06 * max(z - 20.0, 0.0) + 0.15 * Re * smoothstep(0.5 * s, 3.0 * s, z);
                // thin air / vacuum: a wide smooth fan straight from the lip (no long column)
                float Rfan = Re + z * tanFan;
                float R = mix(Rb + grow, Rfan, Aeff);
                float nearG = smoothstep(zImp - 2.6 * Rj, zImp, z) * gf;          // flattens into the plate shock
                R *= 1.0 + 1.8 * nearG * nearG;
                R = max(R, 0.05);
                float farT = smoothstep(4.0 * s, 0.45 * L, z) * air;
                if (r < R * 1.5) {
                    // flow-aligned streak turbulence: noise stretched ~8× along the axis and fine across it,
                    // convecting downstream (with the temporal resolve it smears into streaks along the flow)
                    float Rn = max(R, 0.5);
                    float2 qp = float2(dot(qc, b1), dot(qc, b2));
                    float3 tp = float3(qp.x / (0.9 * Rn), z / (7.0 * Rn) - time * 2.2, qp.y / (0.9 * Rn));
                    float w = noiseDetail(detailTex, tp * float3(2.3, 1.0, 2.3) + float3(0.0, time * 0.9, 0.0)) - 0.5;
                    float2 nb = noiseBase(noiseTex, tp + float3(w * 0.25, 0.0, w * 0.25));
                    float streak = clamp((nb.r - 0.38) * 2.2, 0.0, 1.0);
                    // ragged edge: tight at the lip, fraying downstream
                    float rag = 1.0 - 0.75 * Aeff;                                   // soft edge in thin air
                    float x = r / R + ((streak - 0.5) * (0.08 + 0.45 * smoothstep(0.5 * s, 6.0 * s, z)) + w * 0.15 * farT) * rag;
                    if (x < 1.2) {
                        float bodySL = smoothstep(0.95, 0.25, x);
                        float bodySoft = exp(-2.4 * x * x) * smoothstep(1.2, 0.85, x);  // gaussian glow, no hard rim
                        float body = mix(bodySL, bodySoft, Aeff);
                        float sh = (x - 0.74) / 0.20;
                        float shell = exp(-sh * sh) * (1.0 - 0.8 * Aeff);              // brighter shear layer
                        float fadeSL = exp(-z / (0.55 * L));
                        float fadeThin = exp(-z / (0.55 * Lthin));
                        float fade = mix(fadeSL, fadeThin, Aeff) * (1.0 - smoothstep(0.75 * Lc, Lc, z));
                        float lipIn = smoothstep(-0.05, mix(0.6 * s, 0.5 * Re, Aeff), z);
                        float streakD = mix(0.08 + 2.2 * streak * streak, 0.55 + 0.5 * streak, Aeff);   // low contrast
                        float dens = (0.45 * body + 0.9 * shell) * streakD * fade * lipIn;
                        dens *= mix(1.0, 0.35, A);                                      // thins with altitude
                        // colour: violet-blue at the lip → magenta → pink → whitish pink downstream; violet fringe
                        float zc = z / s;
                        float3 col = mix(float3(0.45, 0.35, 1.0), float3(1.0, 0.18, 0.70), smoothstep(0.2, 1.5, zc));
                        col = mix(col, float3(1.0, 0.30, 0.65), smoothstep(2.0, 6.0, zc));
                        col = mix(col, float3(1.0, 0.60, 0.80), smoothstep(0.22 * L, 0.70 * L, z));
                        col = mix(col, float3(0.62, 0.32, 1.0), smoothstep(0.75, 1.20, x) * 0.5);
                        // interleaved blue-violet streaks (low-frequency Worley channel), fading downstream
                        col = mix(col, float3(0.38, 0.40, 1.0), smoothstep(0.55, 0.30, nb.g) * 0.5 * (1.0 - smoothstep(0.2 * L, 0.6 * L, z)));
                        col = mix(col, float3(1.0, 0.45, 0.15), rich);
                        // engine-rich: the hot oxygen burns the copper liner: saturated green, strongest in the streaks
                        col = mix(col, float3(0.25, 1.0, 0.40), min(copper * 1.4, 1.0) * (0.55 + 0.45 * streak));
                        col = mix(col, float3(1.0, 0.58, 0.50), nearG * 0.5);           // warm stagnation near the pad
                        col = mix(col, float3(0.60, 0.72, 1.0), 0.8 * smoothstep(0.2, 0.8, Aeff));   // thin air: pale methalox blue
                        // propellant (0 for methalox): kerolox orange-yellow core → deep orange downstream, sooty
                        // darker fringe; hydrolox pale blue-white and nearly clear
                        float3 cKero = mix(float3(1.0, 0.82, 0.40), float3(1.0, 0.52, 0.16), smoothstep(0.15 * L, 0.6 * L, z));
                        cKero = mix(cKero, float3(0.45, 0.22, 0.10), soot * smoothstep(0.70, 1.10, x) * air);
                        cKero = mix(cKero, float3(1.0, 0.70, 0.40), 0.5 * Aeff);
                        col = mix(col, cKero, kero);
                        col = mix(col, mix(float3(0.78, 0.86, 1.0), float3(0.92, 0.95, 1.0), smoothstep(0.2, 1.0, x)), hydro);
                        float propGain = (1.0 + 0.6 * kero) * (1.0 - 0.9 * hydro) * (1.0 + 0.8 * copper);   // burning copper is bright
                        // energy spreads as the jet widens: sea level (emission per metre ∝ 1/R, floored); thin air /
                        // vacuum: emission per volume falls as (1.3 Re / R)^1.2 over the widening fan (plus the short
                        // fade), so the fan stays a faint, mostly clear veil instead of piling up into a white blob
                        float spreadSL = clamp(2.0 * Rj / R, 0.25, 1.0);
                        float kArea = max(pow(clamp(1.3 * Re / R, 0.0, 1.0), 1.2), 0.002);
                        float spread = mix(spreadSL, 0.45 * kArea, Aeff);
                        // past the first shock cells in air the glowing sheath hands over to the burning mixing layer
                        // (below): the coloured column thins out so the flame tongues, with clear gaps, carry the light.
                        // Methalox keeps its clear violet jet for a few cells; kerolox / fuel-rich burn almost at once.
                        float early = max(kero, rich);
                        float handK = after * air * (1.0 - A) * smoothstep(mix(2.5, 1.0, early) * s, mix(6.0, 3.5, early) * s, z);
                        dens *= 1.0 - 0.72 * handK;
                        e += col * dens * 11.0 * bright * spread * air * propGain;
                        sigma += dens * 0.05 * air * (1.0 - 0.8 * A) * (1.0 - hydro);   // emissive gas: barely absorbs
                        // kerolox soot: a real absorber, densest in the cooler fringe (more opaque, darker edge)
                        sigma += dens * soot * (0.35 + 1.4 * smoothstep(0.6, 1.1, x)) * air * (1.0 - 0.7 * A);

                        // white-hot root: the gas leaving the exit plane is at its hottest and densest, a bright,
                        // slightly pinched glow over the first ~1.5 exit diameters (what makes the flame read as hot)
                        float root = exp(-z / (2.6 * Re)) * smoothstep(1.0, 0.15, r / max(mix(Rb, Rfan, Aeff), 0.05));
                        float3 cRoot = mix(float3(1.0, 0.86, 1.0), float3(1.0, 0.80, 0.52), kero);
                        cRoot = mix(cRoot, float3(1.0, 0.62, 0.32), rich);
                        cRoot = mix(cRoot, float3(0.55, 1.0, 0.55), min(copper * 1.3, 1.0));
                        cRoot = mix(cRoot, float3(0.80, 0.88, 1.0), hydro);
                        e += cRoot * root * 9.0 * bright * (1.0 - 0.75 * hydro) * (1.0 - 0.6 * vac);

                        // afterburning flame: the fuel-rich exhaust meets the air in the mixing layer and burns in
                        // ragged, fast-moving tongues, breathing in big slow lumps; each tongue is hot in the middle
                        // and deep orange at its edge (blackbody ramp), with clear gaps between tongues, so it reads
                        // as burning gas and not a coloured fog. Kerolox / fuel-rich strongest and from the lip,
                        // methalox salmon-orange further down, hydrolox faint, none in thin air or vacuum.
                        float onAB = smoothstep(mix(2.5, 0.8, early), mix(6.0, 3.0, early), z / s) * (1.0 - smoothstep(0.6 * Lc, Lc, z));
                        float ringAB = smoothstep(0.10, 0.60, x) * (1.0 - smoothstep(1.05, 1.30, x));
                        float abK = after * air * (1.0 - A) * onAB * ringAB;
                        if (abK > 0.002 && cold <= 0.0) {
                            float Rl = max(R, 0.5) * 1.6;
                            float3 fp = float3(qp.x / Rl, z / (2.2 * Rl) - time * 3.4, qp.y / Rl);
                            float2 fb = noiseBase(noiseTex, fp + float3(0.0, 0.0, time * 0.37));
                            float fd = noiseDetail(detailTex, fp * float3(2.7, 2.2, 2.7) + float3(0.0, -time * 2.1, 0.0));
                            float big = noiseBase(noiseTex, fp * float3(0.35, 0.30, 0.35) + float3(0.31, -time * 0.55, 0.17)).g;
                            float flame = clamp((fb.r * 0.75 + fd * 0.35 - 0.58) * 6.0, 0.0, 1.0) * (0.35 + 1.3 * smoothstep(0.30, 0.70, big));
                            float heat = clamp(flame * 0.80 - 0.40 * smoothstep(0.3 * L, 0.9 * L, z) + 0.15 * kero, 0.0, 1.0);
                            float3 cFl = mix(float3(0.70, 0.12, 0.02), float3(1.0, 0.42, 0.08), heat);
                            cFl = mix(cFl, float3(1.0, 0.72, 0.30), heat * heat);
                            cFl = mix(cFl, float3(1.0, 0.92, 0.75), max(heat - 0.8, 0.0) * 1.5);
                            cFl = mix(cFl, float3(0.30, 1.0, 0.35), min(copper * 1.2, 1.0));
                            float abGain = (1.0 - 0.98 * hydro) * (0.75 + 0.9 * kero + 0.8 * rich);
                            float abD = flame * flame * abK * abGain;
                            e += cFl * abD * 34.0 * bright * spread;
                            sigma += abD * (0.03 + 0.5 * soot);               // smoky where kerolox / fuel-rich burns
                        }

                        // thin blue-violet lip shear layer with rippling flow lines over the first ~1.5 D
                        float az = atan2(qp.x, qp.y);
                        float ripple = 0.5 + 0.5 * sin(az * 16.0 + z * 5.0 + 6.0 * w);
                        float ls = (r / R - 0.93) / 0.09;
                        float lip = exp(-ls * ls) * exp(-z / (2.2 * Re)) * (0.35 + 0.65 * ripple * ripple * ripple) * air * (1.0 - A);
                        float3 cLip = mix(float3(0.35, 0.45, 1.0), float3(1.0, 0.5, 0.2), rich);
                        cLip = mix(cLip, float3(1.0, 0.62, 0.25), kero);
                        cLip = mix(cLip, float3(0.30, 1.0, 0.40), min(copper * 1.3, 1.0));
                        e += cLip * lip * 8.0 * bright * (1.0 - 0.7 * hydro);

                        // vacuum: wide, faint, smooth, almost clear pale blue glow, strongest at the nozzle (RVac)
                        float vplume = body * vac * fade * kArea;
                        e += mix(float3(0.42, 0.60, 1.0), float3(1.0, 0.66, 0.36), kero) * vplume * 0.9 * bright * (1.0 - 0.5 * hydro);

                        // compressed, brightened stagnation zone right above the hit point
                        e += float3(1.0, 0.72, 0.86) * nearG * body * 5.0 * bright;
                        haze += body * fade * dt * clipK * air * mix(1.0, kArea, Aeff);   // no shimmer without air
                    }
                }
            }
            e *= clipK;
            sigma *= clipK;
            accum += T * e * dt;
            T *= exp(-sigma * dt);
        }
    } else {
        // ================= ground interaction: stagnation + radial wall jet hugging every surface =================
        float Rw = max(u.ground2.x, 1.0);
        float uVis = u.ground2.y;
        float ringAge = u.ground2.z;
        float tiltS = u.ground2.w;
        float2 hAxis = u.ground3.xy;
        float rj = max(Rj, Re) * 1.15;
        float3 impW = u.ground.xyz + camW;
        float dt = (t1 - t0) / float(steps);
        for (int i = 0; i < steps; i++) {
            if (T < 0.03) break;
            float t = t0 + (float(i) + jitter) * dt;
            float3 p = rd * t;
            float3 pw = p + camW;
            float hgt = surfaceDistance(pw, outdoor, site);          // distance to the nearest surface
            if (hgt <= 0.0) continue;
            float2 rel = pw.xz - impW.xz;
            float r = length(rel);
            float2 er = r > 1e-3 ? rel / r : float2(1.0, 0.0);
            float asym = max(1.0 + 2.5 * tiltS * dot(er, hAxis), 0.25);
            float rEff = r / sqrt(asym);
            float yAbove = max(pw.y - impW.y, 0.0);

            float scale = 1.0 / (1.6 + 0.12 * r);
            float3 nq = float3((rel.x - er.x * time * uVis * 0.5) * scale, yAbove * 1.4 * scale - time * 0.2,
                               (rel.y - er.y * time * uVis * 0.5) * scale);
            float turb = 0.5;
            if (r < Rw * 1.2 && yAbove < 0.45 * Rw + 1.5) {
                float2 nb = noiseBase(noiseTex, nq);
                turb = clamp((nb.r - 0.3) * 1.5, 0.0, 1.0);
            }

            float stag = exp(-pow(r / (rj * 1.15), 4.0)) * exp(-yAbove / 0.45);
            float delta = 0.3 + 0.11 * rEff;
            delta *= 1.0 + 1.4 * smoothstep(0.45 * Rw, Rw, rEff);                 // thickens / rolls up at its edge
            float on = smoothstep(0.4 * rj, 1.2 * rj, r);
            float decay = pow(rj / max(rEff, rj), 1.1);
            float reach = 1.0 - smoothstep(0.55 * Rw, Rw, rEff + (turb - 0.5) * Rw * 0.3);
            float wall = on * decay * reach * exp(-hgt / delta) * smoothstep(0.0, 0.05, hgt) * (0.3 + 1.4 * turb * turb);
            // rolling vortex ring lifting into billows at the outer edge
            float ringR = 0.78 * Rw;
            float ringH = 0.10 * Rw + 0.6;
            float dr = (rEff - ringR) / (0.20 * Rw);
            float dh = (yAbove - ringH) / (0.12 * Rw + 0.5);
            float edge = exp(-dr * dr - dh * dh) * smoothstep(0.35, 0.75, turb);

            float cool = clamp(r / (0.6 * Rw), 0.0, 1.0);
            // same emissive palette as the jet: pink-white stagnation, the wall jet cooling to dusky rose (no cream)
            float3 cStag = mix(float3(1.0, 0.78, 0.92), float3(1.0, 0.6, 0.3), rich);
            float3 cHot = mix(float3(1.0, 0.62, 0.84), float3(0.95, 0.48, 0.42), cool);
            // propellant (EngineLook): kerolox orange, hydrolox pale (0 = methalox, unchanged)
            float gk = clamp(u.prop.x, 0.0, 1.0), gh = clamp(u.prop.y, 0.0, 1.0);
            cStag = mix(mix(cStag, float3(1.0, 0.80, 0.45), gk), float3(0.85, 0.90, 1.0), gh);
            cHot = mix(mix(cHot, float3(1.0, 0.55, 0.22), gk), float3(0.80, 0.86, 1.0), gh);
            // afterburning: fuel-rich gas re-ignites in the entrained air -> rolling orange billows
            float fire = wall * smoothstep(0.45, 0.85, turb) * smoothstep(0.15, 0.6, cool) * after;
            float3 e = cStag * stag * 45.0 + cHot * wall * 9.0 * (0.6 + 0.4 * after) * (1.0 - 0.5 * cool)
                     + float3(1.0, 0.48, 0.20) * fire * 5.0
                     + float3(0.95, 0.55, 0.50) * edge * (1.6 + 2.0 * after);
            if (ringAge < 0.5) {
                float rr = rj + 55.0 * pow(ringAge, 0.7);
                float ring = exp(-pow((r - rr) / (0.6 + rr * 0.08), 2.0)) * exp(-hgt / 0.8) * (1.0 - ringAge / 0.5);
                e += float3(1.0, 0.75, 0.6) * ring * 10.0;
            }
            float sigma = (wall * 0.15 + edge * 0.25 + stag * 0.05) * gf;   // glowing gas, mostly transparent
            accum += T * e * bright * gf * dt;
            T *= exp(-sigma * dt);
            haze += (wall * 2.0 + stag * 2.0 + edge) * gf * dt;
        }
    }
    o.color = float4(accum, 1.0 - T);
    o.distort = float4(min(haze * 0.12, 0.8), 0.0, 0.0, 0.0);
    return o;
}

// ================= full-resolution supersonic core + Mach-diamond train (additive, no temporal blur) =================
// Drawn straight into the full-res HDR target after the half-res layer is composited, with (one, one) blending:
// pure emission, so order against the translucent sheath does not matter, and nothing here goes through the
// half-res march, the bilateral upsample or the temporal resolve — the diamonds stay crisp and bloom picks
// them up. The march is confined to the thin cylinder (radius ≈ exit radius) around the first few shock cells,
// so it only runs on the few thousand pixels the core covers.
//   uniforms: the jet's PlumeUniforms, with boundsMin/Max = the core capsule's AABB, boundsMin.w = core
//   cylinder radius, boundsMax.w = core length (m below the exit plane), anim.z = steps.

inline float sceneDistanceFull(depth2d<float> depth, float4 fragPos, constant FrameUniforms& f) {
    uint2 px = min(uint2(fragPos.xy), uint2(depth.get_width() - 1, depth.get_height() - 1));
    float dz = depth.read(px);
    if (dz <= 0.0) return 1e9;            // reversed-Z: 0 = nothing drawn
    float2 uv = (float2(px) + 0.5) * f.screen.zw;
    float4 w = f.invViewProj * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, dz, 1.0);
    return length(w.xyz / w.w);
}

/// Emission of the shock core at (z below the exit plane, r from the axis). Shared shape with the CPU preview
/// (Tools/PlumePreview/plume.py, core()).
inline float3 shockCoreEmission(float z, float r, float s, float Rj, float dstr, float rich, float copper, float time, float soft,
                                 float kero, float hydro, float Re) {
    // the shock train is not a rigid pattern: each cell breathes with the chamber's pressure fluctuations and the
    // shear layer's eddies (a few % of a cell, more downstream), and every diamond shimmers on its own
    float zc0 = z / s;
    float k0 = floor(zc0);
    float wob = (vnoise2(float2(time * (6.0 + 1.5 * k0), k0 * 3.7)) - 0.5) * (0.05 + 0.025 * k0) * (1.0 - 0.6 * soft);
    float zc = zc0 + wob;
    float k = floor(zc);
    float uu = zc - k;
    float decay = pow(mix(0.74, 0.5, soft), k);          // thin air: the train dies out after ~2 cells
    // Mach diamond in each cell: long taper from an apex upstream, widest at the Mach disk, short close downstream
    // under-expanded (thin air): the first cell is a barrel that already starts open at the lip (no point apex) and
    // every diamond is as wide as the jet it sits in (Rj grows with the jet, Renderer.plumeUniforms), so higher up
    // the cells grow into big soft lenses inside the bloom instead of stretching into thin needles
    const float up = 0.64, a1 = 0.93;
    float a0 = mix(0.10, -0.30, soft);
    float prof = uu < up ? (uu - a0) / (up - a0) : (a1 - uu) / (a1 - up);
    prof = clamp(prof, 0.0, 1.0);
    float wD = Rj * (k < 0.5 ? 0.40 : 0.34) * mix(1.0, 1.35, soft) * (1.0 + 0.06 * k);
    float rD = wD * pow(prof, 0.8);
    float edge = 0.018 + 0.12 * rD + 0.5 * soft * rD;   // crisp rim at sea level, soft in thin air
    float dia = smoothstep(rD + 0.5 * edge, rD - edge, r) * step(1e-3, prof) * (0.30 + 0.70 * prof);
    // the Mach disk itself: a thin bright lens at the widest point
    float dd = (uu - up) / (0.045 * (1.0 + 2.0 * soft));
    float disk = exp(-dd * dd) * smoothstep(wD * 1.05, wD * 0.6, r);
    float shimmer = 0.78 + 0.44 * vnoise2(float2(time * 21.0, k * 5.3 + 1.7));
    dia = (dia + 0.8 * disk) * decay * (1.0 - 0.5 * soft) * shimmer;   // capped contrast
    // saturated blue/cyan supersonic core, breathing with the shock cells, fading over ~4 cells
    float rc = Rj * (0.60 + 0.20 * cos(6.2831853 * (uu - up)));
    // in thin air the supersonic core is a short bright cone at the nozzle (≈4 exit diameters), not a column that
    // grows with the cell spacing (it used to stretch into a long breathing blue string higher up)
    float rcThin = Re * 0.85 * max(1.0 - z / (8.0 * Re), 0.0);
    rc = max(mix(rc, rcThin, soft), 0.02);
    float zDec = mix(2.4 * s, 3.0 * Re, soft);
    // combustion roughness carried down the core at jet speed (not a uniform pulse): lumps of brighter and
    // dimmer gas convecting through the diamonds
    float flick = 0.82 + 0.36 * vnoise2(float2(z * 1.6 / s - time * 36.0, time * 4.0 + k * 0.7));
    float core = smoothstep(rc, rc * 0.45, r) * exp(-z / zDec) * (1.0 + 1.5 * exp(-z / (0.45 * s))) * flick;
    float3 cCore = mix(float3(0.06, 0.32, 1.0), float3(1.0, 0.45, 0.12), rich);
    // white-hot centre, blue rim
    float3 cDia = mix(float3(0.62, 0.80, 1.0), float3(0.20, 0.45, 1.0), smoothstep(0.25, 1.0, r / max(wD, 1e-3)));
    // the shock-heated gas behind each Mach disk glows white-hot at its centre
    cDia = mix(cDia, float3(1.0, 0.94, 1.0), smoothstep(0.5, 0.0, r / max(wD, 1e-3)) * 0.6);
    cDia = mix(cDia, float3(1.0, 0.75, 0.45), rich);
    cCore = mix(cCore, float3(0.25, 1.0, 0.45), min(copper * 1.3, 1.0));
    cDia = mix(cDia, float3(0.55, 1.0, 0.60), min(copper * 1.1, 1.0));
    // propellant (EngineLook; 0 = methalox): kerolox yellow core, diamonds half hidden by soot; hydrolox faint
    // pale core with crisp, clearly visible white-blue shock diamonds at sea level
    cCore = mix(mix(cCore, float3(1.0, 0.62, 0.20), kero), float3(0.55, 0.70, 1.0), hydro);
    cDia = mix(mix(cDia, float3(1.0, 0.85, 0.55), kero), float3(0.85, 0.92, 1.0), hydro);
    float coreK = (1.0 - 0.6 * hydro) * (1.0 + 0.8 * copper);
    float diaK = (1.5 - kero) * (1.0 + 0.3 * hydro);
    return cCore * core * 16.0 * coreK + cDia * dia * dstr * 80.0 * diaK;
}

fragment float4 plumeCoreFragment(PlumeVOut in [[stage_in]],
                                  constant FrameUniforms& f [[buffer(1)]],
                                  constant PlumeUniforms* us [[buffer(2)]],
                                  depth2d<float> depth [[texture(0)]]) {
    constant PlumeUniforms& u = us[in.inst];
    float3 rd = normalize(in.worldPos);
    float t0, t1;
    if (!rayBox(float3(0.0), rd, u.boundsMin.xyz, u.boundsMax.xyz, t0, t1)) return float4(0.0);
    t0 = max(t0, 0.0);
    t1 = min(t1, sceneDistanceFull(depth, in.position, f));
    float3 axis = u.axis.xyz;
    float3 ex = u.exitPos.xyz;
    float Rc = u.boundsMin.w;
    float zEnd = u.boundsMax.w;
    // clip the ray to the core cylinder (radius Rc around the axis) …
    float3 oc = -ex;
    float3 dperp = oc - axis * dot(oc, axis);
    float3 rperp = rd - axis * dot(rd, axis);
    float qa = dot(rperp, rperp);
    if (qa > 1e-6) {
        float qb = 2.0 * dot(dperp, rperp);
        float qc = dot(dperp, dperp) - Rc * Rc;
        float disc = qb * qb - 4.0 * qa * qc;
        if (disc <= 0.0) return float4(0.0);
        float sq = sqrt(disc);
        t0 = max(t0, (-qb - sq) / (2.0 * qa));
        t1 = min(t1, (-qb + sq) / (2.0 * qa));
    }
    // … and to the slab 0 ≤ z ≤ zEnd along it
    float da = dot(rd, axis), z0 = -dot(ex, axis);       // z(t) = z0 + t·da
    if (abs(da) > 1e-5) {
        float ta = (0.0 - z0) / da, tb = (zEnd - z0) / da;
        t0 = max(t0, min(ta, tb));
        t1 = min(t1, max(ta, tb));
    }
    if (t1 <= t0) return float4(0.0);

    float s = max(u.shape.y, 0.3);
    float Rj = u.shape.x;
    float dstr = u.shape.z;
    float bright = u.look.y;
    float gain = u.bell.w;
    float soft = max(clamp(u.bell.z, 0.0, 1.0), u.look.x);                               // core gain (1 − vacuumness before the altitude look)
    float copper = clamp(u.look.w, 0.0, 1.0);
    float rich = u.ground3.w;
    float kero = clamp(u.prop.x, 0.0, 1.0);
    float hydro = clamp(u.prop.y, 0.0, 1.0);
    float time = u.anim.x;
    int steps = max(int(u.anim.z), 6);
    // fixed mid-point steps (no per-frame jitter: there is no temporal pass here to average it out)
    float dt = (t1 - t0) / float(steps);
    float3 acc = float3(0.0);
    for (int i = 0; i < steps; i++) {
        float t = t0 + (float(i) + 0.5) * dt;
        float3 q = rd * t - ex;
        float z = dot(q, axis);
        float r = length(q - axis * z);
        acc += shockCoreEmission(z, r, s, Rj, dstr, rich, copper, time, soft, kero, hydro, u.exitPos.w);
    }
    // zEnd sits on a cell boundary (between diamonds) unless the pad cuts the train short
    return float4(acc * dt * bright * gain, 0.0);
}
