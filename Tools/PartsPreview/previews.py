"""Render the parts-library preview pictures (CPU, same shape code as the game, not in-game screenshots).
Usage: python3 previews.py [outdir]"""
import math, os, sys
import numpy as np
from PIL import Image, ImageDraw, ImageFont
import parts_geom as PG
import render_parts as R
from stack_geom import T, Rot

OUT = sys.argv[1] if len(sys.argv) > 1 else "/mnt/project-files/space-agency/parts/previews"
os.makedirs(OUT, exist_ok=True)
import stack_geom as SG
FONT = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"; BOLD = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf"
PI = math.pi
SUN = (-0.45, 0.75, 0.55)

def pose(theta, y, r):
    """CraftAttach surface pose: on the skin at angle theta, +X pointing outward (Craft.localPose)."""
    return T((r * math.cos(theta), y, r * math.sin(theta))) @ Rot((0, 1, 0), -theta)

def label(path, items, title=None, sub=None):
    im = Image.open(path).convert("RGBA")
    f = ImageFont.truetype(FONT, max(14, im.width // 70)); fb = ImageFont.truetype(BOLD, max(18, im.width // 48))
    if title:
        band = Image.new("RGBA", im.size, (0, 0, 0, 0)); bd = ImageDraw.Draw(band)
        bd.rectangle((0, 0, im.width, 18 + fb.size + 8 + (f.size + 14 if sub else 6)), fill=(14, 15, 18, 170))
        im = Image.alpha_composite(im, band)
    im = im.convert("RGB"); d = ImageDraw.Draw(im)
    for x, y, text in items:
        w = d.textlength(text, font=f)
        d.text((x - w / 2 + 1, y + 1), text, font=f, fill=(0, 0, 0)); d.text((x - w / 2, y), text, font=f, fill=(235, 236, 240))
    if title:
        d.text((24, 18), title, font=fb, fill=(240, 240, 244))
    if sub:
        d.text((24, 18 + fb.size + 8), sub, font=f, fill=(190, 192, 200))
    foot = "Preview render from the game's part shapes (CPU renderer), not an in-game screenshot"
    fs = ImageFont.truetype(FONT, max(11, im.width // 110))
    d.text((im.width - d.textlength(foot, font=fs) - 16, im.height - fs.size - 12), foot, font=fs, fill=(150, 152, 160))
    im.save(path)

def screen(eye, target, fov, W, H, p):
    view = R.look_at(eye, target); proj = R.perspective(math.radians(fov), W / H, 0.05, 6000)
    h = proj @ view @ np.r_[p, 1.0]; h = h[:3] / h[3]
    return (h[0] * 0.5 + 0.5) * W, (1 - (h[1] * 0.5 + 0.5)) * H

# ------------------------------------------------------------------ 1. engines line-up
def engines_lineup():
    order = ["pixie", "pixievac", "ember", "corvid", "halberd", "lumenvac", "granite", "colossus"]
    s = R.Scene(); x = 0.0; xs = []
    for e in order:
        rad = PG.ENGINE_DEFS[e][1] / 2
        x += max(rad, 0.55) + 0.75; xs.append(x)
        s.add(PG.engine(e), T((x, PG.ENGINE_DEFS[e][0], 0)))
        x += max(rad, 0.55)
    s.finish()
    cx = x / 2; W, H = 2400, 1000
    eye, tgt = (cx, 4.2, 23), (cx, 2.2, 0)
    path = f"{OUT}/01_engines_lineup.png"
    R.render(s, eye, tgt, 26, W, H, SUN, path, shadow_box=((cx, 2, 0), 14))
    items = []
    for e, xx in zip(order, xs):
        sx, sy = screen(eye, tgt, 26, W, H, (xx, -0.1, 1.2))
        d = PG.ENGINE_DEFS[e]
        items.append((sx, sy + 10, PG.ENGINE_NAMES[e])); items.append((sx, sy + 38, f"{d[0]:.1f} m"))
    label(path, items, "Eight new engines, shown to scale", "Turbopumps, preburners, gas generators, valves, ducts and regen-cooled or radiative nozzle extensions")

# ------------------------------------------------------------------ 2. engine close-ups
def engine_closeups():
    tiles = []
    for e in ("halberd", "colossus", "lumenvac", "granite"):
        H_, ex, _ = PG.ENGINE_DEFS[e]
        s = R.Scene(); s.add(PG.engine(e)); s.finish()
        dist = max(H_, ex) * 2.0
        eye = (dist * 0.5, -H_ * 0.3, dist * 0.87); tgt = (0, -H_ * 0.5, 0)
        p = f"/tmp/pv_{e}.png"
        R.render(s, eye, tgt, 40, 800, 900, SUN, p, ground=False, shadow_box=((0, -H_ / 2, 0), H_))
        tiles.append((e, Image.open(p)))
    sheet = Image.new("RGB", (1600, 1800))
    for i, (e, im) in enumerate(tiles):
        sheet.paste(im, ((i % 2) * 800, (i // 2) * 900))
    path = f"{OUT}/02_engine_closeups.png"; sheet.save(path)
    label(path, [(400 + (i % 2) * 800, (i // 2) * 900 + 850, PG.ENGINE_NAMES[e]) for i, (e, _) in enumerate(tiles)],
          "Engine close-ups", "Halberd (staged combustion), Colossus (gas generator, fluted tube-wall bell), Lumen Vac, Granite")

# ------------------------------------------------------------------ 3. booster with fins, legs, pins, cutaway
def booster(cutaway, x0, s, deploy=1.0):
    tp = PG.Part("tank", 6.0, 26.0, aftSkirt=2.0, forwardSkirt=1.5, propellant="methalox")
    s.add(PG.tankCutaway(tp) if cutaway else PG.tank(tp), T((x0, 0, 0)))
    r = tp.radius
    # nine engines under the aft skirt
    for i in range(9):
        a = i / 8 * 2 * PI; rr = 0 if i == 8 else 2.0
        s.add(PG.engine("corvid"), T((x0 + rr * math.cos(a), 0, rr * math.sin(a))))
    # COPVs hidden inside the tank (upper tank, behind the cut)
    for a in (PI * 1.25, PI * 1.5, PI * 1.75):
        cr = 0.45; L = 3.2
        s.add(PG.copv(cr, L), T((x0 + math.cos(a) * (r - cr - 0.12), 18.5, math.sin(a) * (r - cr - 0.12))))
    # grid fins, landing legs, catch pins
    fin = PG.Part("gridFin", 2.2, 2.0)
    for a in (PI * 0.25, PI * 0.75, PI * 1.25, PI * 1.75):
        s.add(PG.articulate(fin, PG.gridFin(fin), deploy), T((x0, 0, 0)) @ pose(a, tp.top - 1.4, r))
    leg = PG.Part("landingLeg", 1.0, 9.0)
    for a in (0, PI / 2, PI, 1.5 * PI):
        a2 = a + PI / 4 * 0 + 0.0
        s.add(PG.articulate(leg, PG.landingLeg(leg), deploy), T((x0, 0, 0)) @ pose(a2 + PI / 4, 0.6, r))
    pin = PG.Part("catchPin", 0.7, 0.9)
    for a in (PI * 0.5 + 0.35, PI * 1.5 - 0.35):
        s.add(PG.catchPin(pin), T((x0, 0, 0)) @ pose(a, tp.top - 4.2, r))
    return tp

def booster_sheet():
    s = R.Scene(); lift = 4.1
    booster(False, -5.5, s); booster(True, 5.5, s); s.finish()
    s.P = s.P + np.array([0, lift, 0])
    W, H = 1500, 1900
    eye, tgt = (6, 16, 58), (0, 16.5, 0)
    path = f"{OUT}/03_booster_fins_legs_pins.png"
    R.render(s, eye, tgt, 36, W, H, SUN, path, shadow_box=((0, 14, 0), 26), exposure=0.66)
    lab = lambda p: screen(eye, tgt, 36, W, H, np.array(p) + np.array([0, lift, 0]))
    items = []
    for txt, p in (("grid fins", (-11.2, 28.6, 0)), ("catch pins", (-11.2, 25.4, 0)), ("landing legs", (-11.5, 0.2, 0)),
                   ("COPV helium tanks", (11.6, 19.6, 0)), ("common dome", (11.4, 12.6, 0)), ("slosh baffles", (11.4, 6.8, 0)),
                   ("feed line", (11.4, 2.8, 0))):
        x, y = lab(p); items.append((x, y, txt))
    label(path, items, "Booster parts", "Left: grid fins and legs deployed, catch pins near the top. Right: tank cut-away with RCS/helium tanks hidden inside")

# ------------------------------------------------------------------ 4. lander (tank + crew cabin)
def lander(cutaway, x0, s):
    tp = PG.Part("tank", 7.0, 13.0, aftSkirt=1.5, forwardSkirt=0.0)
    s.add(PG.tankCutaway(tp) if cutaway else PG.tank(tp), T((x0, 0, 0)))
    cab = PG.Part("crewCabin", 7.0, 8.2)
    base = tp.top + tp.radius * 0.32 * 0  # cabin sits on the tank's forward ring
    s.add(PG.crewCabin(cab, cutaway), T((x0, tp.top, 0)))
    win = PG.Part("window", 0.8, 0.2)
    Hb = cab.height - min(cab.radius * 0.35, cab.height * 0.22); base = cab.cabinFloorBase
    dh = (Hb - base) / cab.cabinDecks
    for kd in range(cab.cabinDecks):
        for a in (PI * 0.3, PI * 0.42, PI * 0.58, PI * 0.7, PI * 1.3, PI * 1.42, PI * 1.58, PI * 1.7):
            if cutaway and math.sin(a) > 0: continue
            s.add(PG.window(win), T((x0, 0, 0)) @ pose(a, tp.top + base + 1.5 + kd * dh, cab.radius))
    leg = PG.Part("landingLeg", 1.1, 7.5)
    for a in (PI / 4, 3 * PI / 4, 5 * PI / 4, 7 * PI / 4):
        s.add(PG.articulate(leg, PG.landingLeg(leg), 1.0), T((x0, 0, 0)) @ pose(a, 0.5, tp.radius))
    for i in range(3):
        a = i / 3 * 2 * PI
        s.add(PG.engine("halberd"), T((x0 + 1.6 * math.cos(a), 0, 1.6 * math.sin(a))))
    return tp, cab

def lander_sheet():
    s = R.Scene(); lift = 3.6
    lander(False, -5.5, s); lander(True, 5.5, s); s.finish()
    s.P = s.P + np.array([0, lift, 0])
    W, H = 1600, 1500
    eye, tgt = (3, 13.5, 46), (0, 12.6, 0)
    path = f"{OUT}/04_lander_tank_and_cabin.png"
    R.render(s, eye, tgt, 40, W, H, SUN, path, shadow_box=((0, 10, 0), 20), exposure=0.66, fill=0.18)
    lab = lambda p: screen(eye, tgt, 40, W, H, np.array(p) + np.array([0, lift, 0]))
    items = []
    tp = 14.5; cab = PG.Part("crewCabin", 7.0, 8.2); base = cab.cabinFloorBase; dh = (8.2 - min(3.5 * 0.35, 8.2 * 0.22) - base) / cab.cabinDecks
    for txt, p in (("flight deck", (11.6, tp + base + 1.0, 0)), ("sleeping quarters", (11.6, tp + base + dh + 1.0, 0)),
                   ("windows", (-11.5, tp + 2.7, 0)), ("crew cabin", (-11.5, tp + 6.6, 0)), ("tank", (-11.5, 7.5, 0))):
        x, y = lab(p); items.append((x, y, txt))
    label(path, items, "Lander: crew cabin on a tank", "The cabin is resizable; it gains decks as it gets taller. Right: cut-away")

# ------------------------------------------------------------------ 5. cabin interior close-up
def cabin_interior():
    s = R.Scene()
    cab = PG.Part("crewCabin", 7.0, 8.2)
    s.add(PG.crewCabin(cab, True)); s.finish()
    W, H = 1600, 1100
    path = f"{OUT}/05_cabin_interior.png"
    eye, tgt = (0.6, 4.0, 7.5), (0, 3.4, -1.2)
    R.render(s, eye, tgt, 52, W, H, (0.2, 0.6, 0.77), path, ground=False, shadow_box=((0, 4, 0), 6), exposure=0.55, fill=0.12)
    label(path, [], "Crew cabin inside (cut-away)", "Seats facing the flight console, sleeping pods with curtains, lockers, galley table, ladder through floor hatches, handrails and light strips")

# ------------------------------------------------------------------ 6. satellite
def satellite_sheet():
    s = R.Scene()
    bus = PG.Part("satBus", 1.8, 1.6)
    s.add(PG.satBus(bus))
    arr = PG.Part("solarArray", 2.0, 7.0)
    rr = 0.9 * 0.96 * math.cos(PI / 8)
    for a in (PI / 2, -PI / 2):
        s.add(PG.articulate(arr, PG.solarArray(arr), 1.0, 0.35), pose(a, 0.8, rr))
    ant = PG.Part("antenna", 1.4, 0.6)
    s.add(PG.antenna(ant), T((0, 1.6 + 0.1, 0)) @ Rot((0, 0, 1), PI / 2))
    s.finish()
    W, H = 1800, 1100
    path = f"{OUT}/06_satellite.png"
    R.render(s, (8.5, 6.5, 15.0), (0, 0.6, 0), 48, W, H, SUN, path, ground=False, shadow_box=((0, 1, 0), 9))
    label(path, [], "Satellite parts", "Bus with gold insulation, radiators, star trackers and thrusters; two solar arrays unfolded and tilted toward the Sun; dish antenna")

# ------------------------------------------------------------------ 7. small parts and how they move
def small_parts():
    s = R.Scene(); items = []
    fin = PG.Part("gridFin", 1.6, 1.4); leg = PG.Part("landingLeg", 0.6, 4.0); arr = PG.Part("solarArray", 1.4, 4.0)
    # backing plates so the hinged parts read as mounted on a hull
    turn = Rot((0, 1, 0), -PI / 3)   # three-quarter view: the parts' outward +X turned toward the camera
    plate = lambda x, h: s.add([("hull", PG.box((0.1, h, 1.6)), PG.stainless)], T((x, 0, 0)) @ turn @ T((-0.05, h / 2, 0)))
    xs = {}
    x = 0.0
    for key, parts, h in (("fin0", PG.articulate(fin, PG.gridFin(fin), 0), 2.2), ("fin1", PG.articulate(fin, PG.gridFin(fin), 1), 2.2),
                          ("leg0", PG.articulate(leg, PG.landingLeg(leg), 0), 4.5), ("leg1", PG.articulate(leg, PG.landingLeg(leg), 1), 4.5),
                          ("pin", PG.catchPin(PG.Part("catchPin", 0.6, 0.9)), 1.6), ("win", PG.window(PG.Part("window", 0.8, 0.2)), 1.6)):
        plate(x, h)
        yoff = 1.2 if key.startswith("fin") or key in ("pin", "win") else 0.0
        if key == "leg1": yoff = 3.6
        if key == "leg0": yoff = 0.2
        s.add(parts, T((x, yoff, 0)) @ turn)
        xs[key] = (x, yoff); x += 3.6 if key != "leg1" else 3.6
    ax = x + 1.0
    for i, f in enumerate((0.0, 0.5, 1.0)):
        y = 6.0 - i * 2.4
        s.add([("hull", PG.box((0.1, 1.2, 1.2)), PG.stainless)], T((ax - 0.05, y, 0)))
        s.add(PG.articulate(arr, PG.solarArray(arr), f), T((ax, y, 0)))
    s.finish()
    W, H = 2400, 1100
    cx = (ax + 4) / 2
    eye, tgt = (cx + 1, 5.0, 17.5), (cx, 2.6, 0)
    path = f"{OUT}/07_small_parts_and_motion.png"
    R.render(s, eye, tgt, 42, W, H, SUN, path, shadow_box=((cx, 2, 0), 12))
    names = {"fin0": "grid fin stowed", "fin1": "grid fin deployed", "leg0": "leg stowed", "leg1": "leg deployed", "pin": "catch pin", "win": "window"}
    for k, (xx, yy) in xs.items():
        sx, sy = screen(eye, tgt, 42, W, H, (xx + 0.5, -0.2, 0.6)); items.append((sx, sy + 6, names[k]))
    for i, f in enumerate(("folded", "half open", "open")):
        sx, sy = screen(eye, tgt, 42, W, H, (ax + 2.6, 6.0 - i * 2.4 - 0.85, 0)); items.append((sx, sy, f"solar array {f}"))
    label(path, items, "Smaller parts and how they move", "Fins fold up against the hull, legs swing down on their struts, arrays unfold panel by panel")

# ------------------------------------------------------------------ 12. RCS thruster kinds
def rcs_sheet():
    """The four RCS kinds on a piece of tank wall (r 4.5 m), with each nozzle's exhaust drawn as an arrow."""
    import stack_geom as G
    s = R.Scene(); r = 4.5
    hull = G.lathe_arc([(r, 3.2), (r, -1.4)], math.pi / 2 - 0.66, math.pi / 2 + 0.66, 72)
    s.add([("hull", hull, PG.stainless)], T((0, 0, 0)))
    thetas = (0.45, 0.15, -0.15, -0.45)       # around the hull, facing the camera (+X); +Z is screen-left
    for st, th in zip(PG.RCS_STYLES, thetas):
        s.add(PG.rcsStyled(st), pose(th, 1.0, r))
    s.finish()
    W, H = 2400, 1200
    eye, tgt = (r + 6.0, 2.3, 0.0), (r, 0.9, 0.0)
    fov = 29
    path = f"{OUT}/12_rcs_thruster_kinds.png"
    R.render(s, eye, tgt, fov, W, H, SUN, path, ground=False, exposure=0.7)
    im = Image.open(path).convert("RGB"); d = ImageDraw.Draw(im)
    names = {"quad": "Quad block", "flush": "Flush ports", "linear": "Single nozzle", "biprop": "Biprop pod"}
    items = []
    for st, th in zip(PG.RCS_STYLES, thetas):
        M = pose(th, 1.0, r)
        for pos, ex in PG.rcs_ports(st):
            a = (M @ np.r_[np.asarray(pos, float), 1.0])[:3]
            b = a + (M[:3, :3] @ ex) * 0.55
            ax, ay = screen(eye, tgt, fov, W, H, a); bx, by = screen(eye, tgt, fov, W, H, b)
            d.line((ax, ay, bx, by), fill=(90, 200, 255), width=5)
            dx, dy = bx - ax, by - ay; L = max(math.hypot(dx, dy), 1e-3); ux, uy = dx / L, dy / L
            d.polygon([(bx + ux * 14, by + uy * 14), (bx - uy * 9, by + ux * 9), (bx + uy * 9, by - ux * 9)], fill=(90, 200, 255))
        f, isp, kg = PG.RCS_INFO[st]
        n = len(PG.rcs_ports(st))
        sx, sy = screen(eye, tgt, fov, W, H, (M @ np.r_[0.0, -1.15, 0.0, 1.0])[:3])
        items.append((sx, sy, names[st])); items.append((sx, sy + 42, f"{n} x {f/1000:.1f} kN, Isp {isp} s, {kg} kg"))
    im.save(path)
    label(path, items, "RCS thruster kinds", "Blue arrows: where each nozzle's gas goes (the push is the opposite way). Shown on a 9 m tank")

# ------------------------------------------------------------------ 13. one-side heat shield tiles + body flaps
def tiles_sheet():
    """Two ships (9 m tank + nose cone) with heat tiles dropped on one side, and body flaps at the tile edges."""
    tank = PG.Part("tank", 9.0, 24.0, 2.0, 0.0); noseP = PG.Part("noseCone", 9.0, 12.0)
    aftF = PG.Part("flap", 3.0, 8.0); fwdF = PG.Part("flap", 2.2, 3.6)
    r = 4.5; noseY = tank.top
    pitch2 = 2 * PG.TILE_PITCH
    def ship(s, x0, ths):
        base = T((x0, 0, 0))
        cov = PG.TileCover(ths, PI, 0.0); tank.raceway = ths + PI
        s.add(PG.tank(tank, cov), base); s.add(PG.tiles(tank, cov), base)
        nb = base @ T((0, noseY, 0))
        s.add(PG.nose(noseP), nb); s.add(PG.tiles(noseP, PG.TileCover(ths, PI, round(noseY % pitch2, 2))), nb)
        for f, y in ((aftF, 0.6), (fwdF, noseY + 0.3)):
            for thf in (ths + PI / 2, ths - PI / 2):
                cov = PG.TileCover(math.atan2(math.sin(ths - thf), math.cos(ths - thf)), PI, round(y % pitch2, 2))
                s.add(PG.flap(f, cov), base @ pose(thf, y, r))
    xs = (-11.0, 11.0); sides = (PI / 2 - 0.55, -0.35)
    s = R.Scene()
    for x0, th in zip(xs, sides): ship(s, x0, th)
    s.finish()
    W, H = 1500, 1600
    eye, tgt, fov = (0.0, 20.0, 78.0), (0.0, 18.5, 0.0), 34
    p1 = f"{OUT}/_13a.png"
    R.render(s, eye, tgt, fov, W, H, SUN, p1, shadow_box=((0, 18, 0), 30))
    # close-up: where the tank meets the nose, on the second ship (tile rows run straight across the join)
    W2 = 900
    eye2, tgt2, fov2 = (xs[1] + 3.0, noseY + 1.5, 15.0), (xs[1] + 1.4, noseY - 0.3, 0.0), 32
    p2 = f"{OUT}/_13b.png"
    R.render(s, eye2, tgt2, fov2, W2, H, SUN, p2, ground=False)
    a, b = Image.open(p1).convert("RGB"), Image.open(p2).convert("RGB")
    out = Image.new("RGB", (W + W2, H)); out.paste(a, (0, 0)); out.paste(b, (W, 0))
    d = ImageDraw.Draw(out); d.line((W, 0, W, H), fill=(20, 20, 24), width=4)
    path = f"{OUT}/13_heat_shield_tiles.png"; out.save(path); os.remove(p1); os.remove(p2)
    items = []
    for x0, txt in zip(xs, ("Tiles dropped on the side facing you", "Same ship, tiled side turned to the right")):
        sx, sy = screen(eye, tgt, fov, W, H, (x0, -1.2, 0)); items.append((sx, sy, txt))
    items.append((W + W2 / 2, H - 120, "Close-up: rows line up across the tank and nose join"))
    sx, sy = screen(eye, tgt, fov, W, H, (0.0, noseY + 9.0, 0)); items.append((sx, sy, "Nose cone tiled on the same side"))
    sx, sy = screen(eye, tgt, fov, W, H, (xs[0] + 9.5, 9.5, 0)); items.append((sx + 40, sy, "Body flaps at the tile edges"))
    label(path, items, "Heat shield tiles on one side", "One drop covers half the ship (180°, can be 120° or 240°); flaps get tiles on the same side")

def frost_sheet():
    """Two fuelled tanks on launch mounts with the cold-wall fog of GameEngine+Frost.swift / Particles.metal (same
    spawn rule and motion, stepped here on the CPU): left nearly full, right a third full, light wind to the right."""
    Hd = 9.0; r = 4.5; skirt = 2.0; L = 30.0
    tankP = PG.Part("tank", 9.0, L, skirt, 0.0); noseP = PG.Part("noseCone", 9.0, 12.0)
    conc = SG.MAT((0.52, 0.51, 0.49), 0.0, 0.85, "concrete"); steel = SG.MAT((0.22, 0.22, 0.23), 0.6, 0.5)
    frostM = SG.MAT((0.86, 0.88, 0.91), 0.0, 0.8)
    ships = ((-14.0, 0.85), (14.0, 0.32))
    s = R.Scene()
    for x0, fill in ships:
        s.add([("deck", SG.box((20.0, 1.2, 20.0)), conc)], T((x0, Hd - 0.6, 0)))
        for lx in (-8.0, 8.0):
            for lz in (-8.0, 8.0):
                s.add([("leg", SG.box((2.0, Hd - 1.2, 2.0)), steel)], T((x0 + lx, (Hd - 1.2) / 2, lz)))
        base = T((x0, Hd, 0))
        s.add(PG.tank(tankP), base); s.add(PG.nose(noseP), base @ T((0, tankP.top, 0)))
        # frost from the bottom of the wall up to a little above the liquid (ragged line)
        top = skirt + fill * L + 0.6
        prof = [(r + 0.012, top), (r + 0.012, skirt)]
        s.add([("frost", SG.lathe(prof, 96), frostM)], base)
    s.finish()
    # ---- the fog, same rules as the game
    rng = np.random.default_rng(7); dt = 0.05; wind = np.array([2.0, 0.0, 0.0])
    P, Vv, A, Lf, WT, S0, S1, SD = [], [], [], [], [], [], [], []
    acc = 0.0
    def sdf(q):
        d = q[:, 1] + 0.02
        for x0, _ in ships:
            c = np.abs(q - np.array([x0, Hd - 0.6, 0])) - np.array([10.0, 0.6, 10.0])
            bd = np.linalg.norm(np.maximum(c, 0), axis=1) + np.minimum(c.max(1), 0)
            d = np.minimum(d, bd)
        return d
    pos = np.zeros((0, 3)); vel = np.zeros((0, 3)); age = np.zeros(0); life = np.zeros(0); wt = np.zeros(0)
    s0 = np.zeros(0); s1 = np.zeros(0); sd_ = np.zeros(0)
    lo = Hd + skirt; rr = r + 0.08
    for step in range(int(70 / dt)):
        new = []
        for x0, fill in ships:
            hi = lo + fill * L; cl = hi - lo
            rate = min(cl * 2 * PI * rr / 12, 40)
            n = rng.poisson(rate * dt)
            if n == 0: continue
            ang = rng.random(n) * 2 * PI; y = lo + cl * rng.random(n)
            out = np.stack([np.sin(ang), np.zeros(n), np.cos(ang)], 1)
            p = np.stack([x0 + rr * np.sin(ang), y, rr * np.cos(ang)], 1)
            onw = (y - lo) / 2.5
            v = out * (0.05 + 0.15 * rng.random((n, 1))) + np.array([0, -1.0, 0]) * (2.5 * (0.6 + 0.4 * rng.random((n, 1))))
            new.append((p, v, onw + 7 + 3 * rng.random(n), np.minimum(onw, 40), np.full(n, 0.45), 2.2 + 1.8 * rng.random(n), rng.random(n)))
        for p, v, lf, w, a0, a1, sd in new:
            pos = np.vstack([pos, p]); vel = np.vstack([vel, v]); age = np.r_[age, np.zeros(len(lf))]; life = np.r_[life, lf]
            wt = np.r_[wt, w]; s0 = np.r_[s0, a0]; s1 = np.r_[s1, a1]; sd_ = np.r_[sd_, sd]
        age = age + dt; keep = age < life
        pos, vel, age, life, wt, s0, s1, sd_ = pos[keep], vel[keep], age[keep], life[keep], wt[keep], s0[keep], s1[keep], sd_[keep]
        onw = age < wt
        vel[onw] += (np.array([0, -2.5, 0]) - vel[onw]) * min(1.0, 1.5 * dt)
        off = ~onw
        cold = np.exp(-(age[off] - wt[off]) / 8.0)
        vel[off] += (wind - vel[off]) * min(1.0, 0.5 * dt); vel[off, 1] -= 2.0 * cold * dt
        ph = sd_ * 2 * PI
        vel[:, 0] += np.sin(age * 1.3 + ph) * 0.4 * dt; vel[:, 2] += np.cos(age * 1.1 + ph * 1.7) * 0.4 * dt
        npos = pos + vel * dt
        d = sdf(npos); hit = d < 0.15
        if hit.any():
            q = npos[hit]; e = 0.02
            n = np.stack([sdf(q + [e, 0, 0]) - sdf(q - [e, 0, 0]), sdf(q + [0, e, 0]) - sdf(q - [0, e, 0]), sdf(q + [0, 0, e]) - sdf(q - [0, 0, e])], 1)
            n /= np.maximum(np.linalg.norm(n, axis=1, keepdims=True), 1e-9)
            q = q + n * (0.15 - d[hit])[:, None]
            v = vel[hit]; vn = (v * n).sum(1); down = vn < 0
            vt = v - n * vn[:, None]; tl = np.linalg.norm(vt, axis=1)
            sx = np.array([[x0, 0, 0] for x0, _ in ships])[(q[:, 0] > 0).astype(int)]
            fb = np.c_[q[:, 0] - sx[:, 0], np.zeros(len(q)), q[:, 2]] + [1e-3, 0, 0]
            sdv = np.where((tl > 0.05)[:, None], vt / np.maximum(tl, 1e-9)[:, None], fb)
            sdv -= n * (sdv * n).sum(1, keepdims=True); sdv /= np.maximum(np.linalg.norm(sdv, axis=1, keepdims=True), 1e-6)
            v = np.where(down[:, None], vt + sdv * (-vn)[:, None] * 0.8, v)
            npos[hit] = q; vel[hit] = v
        pos = npos
    print("fog particles alive:", len(pos), flush=True)
    t = age / life; size = s0 + (s1 - s0) * np.sqrt(t)
    alpha = 0.24 * np.minimum(1, age / 0.15) * (1 - t * t)
    def post(img, zmap, view, proj, Wi, Hi, sun):
        h = np.c_[pos, np.ones(len(pos))] @ (proj @ view).T
        w = h[:, 3]; sx = (h[:, 0] / w * 0.5 + 0.5) * Wi; sy = (1 - (h[:, 1] / w * 0.5 + 0.5)) * Hi
        rad = size * proj[1, 1] * Hi / 2 / w
        col = np.array([0.92, 0.94, 0.97]) * (3.0 * 0.45 + 0.45)
        for i in np.argsort(-w):
            if w[i] <= 0.1: continue
            R_ = rad[i]; x0, x1 = int(max(0, sx[i] - R_)), int(min(Wi, sx[i] + R_ + 1)); y0, y1 = int(max(0, sy[i] - R_)), int(min(Hi, sy[i] + R_ + 1))
            if x0 >= x1 or y0 >= y1: continue
            yy, xx = np.mgrid[y0:y1, x0:x1]
            q = ((xx + 0.5 - sx[i]) ** 2 + (yy + 0.5 - sy[i]) ** 2) / (R_ * R_)
            sh = np.clip(1 - q, 0, 1) ** 2
            dz = np.linalg.norm(pos[i] - np.asarray(EYE14, float))
            soft = np.clip((zmap[y0:y1, x0:x1] - dz) / 1.5, 0, 1)
            a = (alpha[i] * sh * soft)[..., None]
            img[y0:y1, x0:x1] = img[y0:y1, x0:x1] * (1 - a) + col * a
        return img
    W, H = 1700, 1500
    eye, tgt, fov = EYE14, (0.0, 18.0, 0.0), 40
    path = f"{OUT}/14_frost_vapor.png"
    R.render(s, eye, tgt, fov, W, H, SUN, path, shadow_box=((0, 18, 0), 40), post=post)
    items = []
    sx, sy = screen(eye, tgt, fov, W, H, (-14.0, -2.0, 0)); items.append((sx, sy, "Nearly full: fog off the whole frosted wall"))
    sx, sy = screen(eye, tgt, fov, W, H, (14.0, -2.0, 0)); items.append((sx, sy, "A third full: only the cold lower wall makes fog"))
    label(path, items, "Frost vapor runs down the cold tanks", "It starts on the frosted wall, flows down the sides, falls off the bottom and spreads over the mount and ground, drifting downwind")
EYE14 = (0.0, 22.0, 82.0)

if __name__ == "__main__":
    which = sys.argv[2:] or ["1", "2", "3", "4", "5", "6", "7"]
    fns = {"1": engines_lineup, "2": engine_closeups, "3": booster_sheet, "4": lander_sheet, "5": cabin_interior, "6": satellite_sheet, "7": small_parts, "12": rcs_sheet, "13": tiles_sheet, "14": frost_sheet}
    for w in which:
        fns[w](); print("done", w, flush=True)
