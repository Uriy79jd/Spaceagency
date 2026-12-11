# Pot's jetpack (rocket belt), sculpted onto his suit: a back plate moulded to the suit's back hump, three upright
# tanks seated on it, tank bands with webs welded to the plate (smooth weld fillets wherever metal meets metal), a
# manifold across the tank tops with a valve block, the gas generators under the outer tanks that the nozzles hang
# from, and a webbing harness (shoulder straps under the collar, a hip belt with a buckle).
# Output (Parts/PotMesh.swift loads them, "POT1", rigid): pot_jetpack_frame.bin (metal: plate, bands, webs,
# manifold, generators and the weld fillets onto the tanks), pot_jetpack_tanks.bin (painted tanks),
# pot_jetpack_harness.bin (webbing). Prints the tank centre z and the nozzle mount points for PotMesh.
# Usage: python3 tools/pot/gen_jetpack.py SpaceGame/Resources/Models
import sys, os
import numpy as np
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_pot import smin, suit_sdf, round_cone, mesh_from_sdf, write, mirror_x
from decimate import decimate

OUT = sys.argv[1]

def smax(a, b, k):
    return -smin(-a, -b, k)

def capsule(p, a, b, r):
    return round_cone(p, np.array(a, float), np.array(b, float), r, r)

def rbox(p, c, h, r):
    q = np.abs(p - np.array(c, float)) - (np.array(h, float) - r)
    return np.linalg.norm(np.maximum(q, 0.0), axis=-1) + np.minimum(np.max(q, axis=-1), 0.0) - r

def rrect2(x, y, hx, hy, r):
    qx = np.abs(x) - (hx - r); qy = np.abs(y) - (hy - r)
    return np.hypot(np.maximum(qx, 0), np.maximum(qy, 0)) + np.minimum(np.maximum(qx, qy), 0) - r

# ---------------- back plate: a shell moulded to the suit's back hump, pressed into it ----------------
PLATE_IN, PLATE_OUT = -0.004, 0.018   # pressed 4 mm into the padded suit: no gap
PY0, PY1 = 0.60, 0.985          # plate bottom / top (y)
def plate_sdf(p, s=None):
    if s is None: s = suit_sdf(p)
    shell = np.abs(s - 0.5 * (PLATE_IN + PLATE_OUT)) - 0.5 * (PLATE_OUT - PLATE_IN)
    region = rrect2(p[..., 0], p[..., 1] - 0.5 * (PY0 + PY1), 0.175, 0.5 * (PY1 - PY0), 0.05)
    d = smax(shell, region, 0.004)
    return smax(d, p[..., 2] + 0.06, 0.004)          # the back only

# tank layout: three upright capsules, seated on the plate where it bulges out most
R_T = 0.054
TY0, TY1 = 0.60, 0.955                                 # capsule axis ends (tank bottom 0.546, top 1.009)
TX = (-0.12, 0.0, 0.12)

def plate_outer_z(x, y):
    """Most-rearward z of the plate's outer face at (x, y) (bisection along z on the suit field)."""
    lo, hi = -0.5, -0.05                                # lo: outside (field > PLATE_OUT), hi: inside the body
    for _ in range(40):
        m = 0.5 * (lo + hi)
        if suit_sdf(np.array([[x, y, m]]))[0] > PLATE_OUT: lo = m
        else: hi = m
    return 0.5 * (lo + hi)

def tank_z(x):
    best = 1.0
    for dx in np.linspace(-0.045, 0.045, 7):
        cz = np.sqrt(R_T * R_T - dx * dx)
        for y in np.linspace(0.64, 0.94, 13):
            best = min(best, plate_outer_z(x + dx, y) - cz)
    return best + 0.003                                  # seated 3 mm into the plate (welded along the contact)

TZ = [tank_z(x) for x in TX]
TZ[0] = TZ[2] = min(TZ[0], TZ[2])                      # symmetric
print('tank centre z', TZ)

def tanks_sdf(p):
    d = None
    for x, z in zip(TX, TZ):
        t = capsule(p, (x, TY0, z), (x, TY1, z), R_T)
        d = t if d is None else np.minimum(d, t)
    return d

# ---------------- metal frame welded to plate and tanks ----------------
BAND_Y = (0.665, 0.885)
GEN_TOP, GEN_BOT = TY0 - R_T + 0.01, 0.497            # gas generator under each outer tank
def frame_parts(p):
    su = suit_sdf(p)
    d = plate_sdf(p, su)
    for x, z in zip(TX, TZ):
        for yb in BAND_Y:
            # band clamped round the tank (flat strap, rounded edges)
            rho = np.hypot(p[..., 0] - x, p[..., 2] - z)
            qa = np.abs(rho - R_T - 0.0015) - 0.0025
            qb = np.abs(p[..., 1] - yb) - 0.0085
            band = np.hypot(np.maximum(qa, 0), np.maximum(qb, 0)) + np.minimum(np.maximum(qa, qb), 0) - 0.0015
            # web from the band to the plate (bridges the gap where the back curves away from the straight tank)
            zp = plate_outer_z(x, yb)
            web = rbox(p, (x, yb, 0.5 * (z + R_T * 0.5 + zp + 0.012)), (0.014, 0.0085, 0.5 * abs(zp + 0.012 - (z + R_T * 0.5))), 0.003)
            d = smin(d, smin(band, web, 0.006), 0.006)
        # mounting rail: a solid saddle from the tank's back down onto the plate, its whole height, so tank and plate
        # are one welded unit from every side (the plate curves away from the straight tank above and below the hump)
        zr0 = z + 0.25 * R_T
        zr1 = max(plate_outer_z(x, 0.63), plate_outer_z(x, 0.95)) + 0.01
        rail = rbox(p, (x, 0.785, 0.5 * (zr0 + zr1)), (0.02, 0.165, 0.5 * (zr1 - zr0)), 0.004)
        d = smin(d, smax(rail, PLATE_IN - su, 0.003), 0.008)                # never into the suit
        # neck from the tank top to the manifold
        d = smin(d, capsule(p, (x, TY1 + R_T - 0.01, z), (x, 1.043, z), 0.011), 0.005)
    zc = TZ[1]
    d = smin(d, capsule(p, (TX[0], 1.043, TZ[0]), (TX[2], 1.043, TZ[2]), 0.0135), 0.006)          # manifold
    d = smin(d, rbox(p, (0.0, 1.046, zc), (0.034, 0.02, 0.021), 0.005), 0.005)                    # valve block
    d = smin(d, capsule(p, (0.0, 1.046, zc - 0.021), (0.0, 1.046, zc - 0.034), 0.008), 0.003)     # valve stem
    for x, z in ((TX[0], TZ[0]), (TX[2], TZ[2])):
        g = capsule(p, (x, GEN_TOP, z), (x, GEN_BOT + 0.012, z), 0.026)
        flange = rbox(p, (x, GEN_BOT + 0.004, z), (0.031, 0.004, 0.031), 0.002)
        d = smin(d, smin(g, flange, 0.003), 0.005)
    # cross brace between the outer tanks' lower bands (behind the middle tank)
    return d

def frame_sdf(p):
    F = frame_parts(p)
    T = tanks_sdf(p)
    welded = smin(F, T, 0.007)                          # weld fillets where frame meets tank
    d = smax(welded, F - 0.007, 0.001)                   # keep the frame and its fillets, not the tanks themselves
    return np.maximum(d, -(T + 0.0008))                  # the part buried in the tanks is not needed

# ---------------- webbing harness (separate fabric mesh, lying on the suit) ----------------
H_IN, H_OUT = 0.0045, 0.0125    # webbing lying on the suit
def webbing(p):
    s = suit_sdf(p)
    return np.abs(s - 0.5 * (H_IN + H_OUT)) - 0.5 * (H_OUT - H_IN)

def straps_sdf(p):
    # one shoulder strap (x > 0; mirrored): over the shoulder under the collar, down the chest to a buckle tab
    w = webbing(p)
    band = np.abs(p[..., 0] - 0.125) - 0.019
    d = smax(w, band, 0.003)
    d = smax(d, 0.80 - p[..., 1], 0.004)                # from the plate top over to the chest, down to y 0.80
    tab = rbox(p, (0.125, 0.805, 0.0), (0.024, 0.016, 0.5), 0.004)
    tab = smax(tab, webbing(p) - 0.003, 0.002)
    tab = smax(tab, -p[..., 2], 0.002)                  # the tab in front only
    return np.minimum(d, tab)

BELT_Y, BELT_H = 0.628, 0.024
def belt_sdf(p):
    w = webbing(p)
    d = smax(w, np.abs(p[..., 1] - BELT_Y) - BELT_H, 0.003)
    d = smax(d, np.abs(p[..., 0]) - 0.31, 0.003)        # round the waist only (not round the arms)
    # buckle at the front
    b = rbox(p, (0.0, BELT_Y, 0.0), (0.03, BELT_H + 0.004, 0.5), 0.004)
    b = smax(b, suit_sdf(p) - (H_OUT + 0.005), 0.002)
    b = smax(b, -(suit_sdf(p) - H_IN), 0.002)
    b = smax(b, -p[..., 2], 0.002)
    return np.minimum(d, b)

def cat(*ms):
    V, N, F = [], [], []
    off = 0
    for v, n, f in ms:
        V.append(v); N.append(n); F.append(f + off); off += len(v)
    return np.concatenate(V), np.concatenate(N), np.concatenate(F)

def chunked(f):
    return lambda P: np.concatenate([f(P[i:i + 400000]) for i in range(0, len(P), 400000)])

ST = 0.0026
fv, fn, ff = mesh_from_sdf(chunked(frame_sdf), (-0.2, 0.47, -0.43), (0.2, 1.075, -0.16), ST)
print('frame', len(fv), 'verts', len(ff), 'tris')
fv, fn, ff = decimate(fv, ff, 16000, sdf=chunked(frame_sdf))
print('frame decimated', len(fv), 'verts', len(ff), 'tris')
write(OUT + '/pot_jetpack_frame.bin', fv, fn, ff)
sv, sn, sf = mesh_from_sdf(chunked(straps_sdf), (0.09, 0.76, -0.33), (0.16, 1.08, 0.27), 0.0026)
sv, sn, sf = decimate(sv, sf, 2400, sdf=chunked(straps_sdf))
bv, bn, bf = mesh_from_sdf(chunked(belt_sdf), (-0.27, 0.59, -0.33), (0.27, 0.67, 0.27), 0.0028)
bv, bn, bf = decimate(bv, bf, 4000, sdf=chunked(belt_sdf))
hv, hn, hf = cat((sv, sn, sf), mirror_x(sv, sn, sf), (bv, bn, bf))
print('harness', len(hv), 'verts', len(hf), 'tris')
write(OUT + '/pot_jetpack_harness.bin', hv, hn, hf)
# the tanks themselves are lathed in Swift (PotMesh: crisp, few triangles) at these centres
print('TANKS x', TX, 'z', [float(z) for z in TZ], 'axis y', TY0, TY1, 'r', R_T)
print('nozzle mounts (x, y, z):', [(x, GEN_BOT, float(z)) for x, z in ((TX[0], TZ[0]), (TX[2], TZ[2]))])
