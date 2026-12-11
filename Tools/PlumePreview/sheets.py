"""Contact sheets of the engine-flame preview (plume.py). Usage: python3 -I sheets.py OUTDIR
CPU renders of the shader logic, not in-game screenshots."""
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numpy as np
from PIL import Image, ImageDraw, ImageFont
import plume as P

FONT = '/usr/share/fonts/opentype/inter/Inter-Medium.otf'
FONTB = '/usr/share/fonts/opentype/inter/Inter-Bold.otf'


def font(sz, bold=False):
    try:
        return ImageFont.truetype(FONTB if bold else FONT, sz)
    except OSError:
        return ImageFont.load_default()


def to_img(a):
    return Image.fromarray((np.clip(a, 0, 1) * 255 + 0.5).astype(np.uint8))


def sheet(title, panels, labels, sub=None, gap=8):
    W = sum(p.width for p in panels) + gap * (len(panels) + 1)
    top = 54 if sub else 38
    H = panels[0].height + top + 56
    c = Image.new('RGB', (W, H), (14, 15, 20))
    d = ImageDraw.Draw(c)
    d.text((gap + 2, 8), title, font=font(19, True), fill=(235, 236, 240))
    if sub:
        d.text((gap + 2, 32), sub, font=font(12), fill=(160, 164, 175))
    x = gap
    for p, lab in zip(panels, labels):
        c.paste(p, (x, top))
        lines = lab.split('\n')
        for i, ln in enumerate(lines):
            d.text((x + 3, top + p.height + 5 + 15 * i), ln, font=font(12, i == 0), fill=(225, 226, 232) if i == 0 else (150, 154, 165))
        x += p.width + gap
    return c


# ---------------------------------------------------------------- RaptorSim start / shutdown (fullFlow profile)
class Sim:
    """The stand engine's phase machine (RaptorSim.step), enough of it for the flame: pcFrac, combustion,
    flash, formation, richness and the start sputter."""
    spin, preburner, mainIgn, ramp, rampHold, shutTau, shutTime = 0.9, 0.6, 0.25, 1.4, 1.45, 0.12, 0.9

    def __init__(self, overshoot=0.0):
        self.phase = 'spin'; self.pt = 0.0; self.pc = 0.0; self.comb = 0.0; self.flash = 0.0
        self.tsi = -1.0; self.thr = 1.0; self.overshoot = overshoot

    def enter(self, p):
        self.phase = p; self.pt = 0.0
        if p == 'ign':
            self.flash = 1.0; self.tsi = 0.0

    def step(self, dt):
        self.pt += dt
        if self.tsi >= 0:
            self.tsi += dt
        ap = lambda x, t, tau: x + (t - x) * (1 - math.exp(-dt / tau))
        if self.phase == 'spin':
            self.pc = ap(self.pc, 0.02, 0.3)
            if self.pt > self.spin: self.enter('pre')
        elif self.phase == 'pre':
            self.pc = ap(self.pc, 0.10, 0.25)
            if self.pt > self.preburner: self.enter('ign')
        elif self.phase == 'ign':
            self.pc = ap(self.pc, 0.28, 0.08); self.comb = ap(self.comb, 1, 0.05)
            if self.pt > self.mainIgn: self.enter('ramp')
        elif self.phase == 'ramp':
            t = min(max(self.pt / self.ramp, 0), 1); s = t * t * (3 - 2 * t)
            target = 0.28 + (self.thr - 0.28) * s
            if self.overshoot > 0:
                spike = math.exp(-((self.pt - 1.15) / 0.22) ** 2)
                target *= 1 + self.overshoot * spike + 0.1 * self.overshoot * math.sin(self.pt * 90)
                self.flash = max(self.flash, 0.55 * self.overshoot * spike)   # NEW (RaptorSim): hard-start fireball
            self.pc = ap(self.pc, target, 0.06); self.comb = ap(self.comb, 1, 0.05)
            if self.pt > self.rampHold: self.enter('main')
        elif self.phase == 'main':
            self.pc = ap(self.pc, self.thr, 0.12); self.comb = 1
        elif self.phase == 'shut':
            self.pc *= math.exp(-dt / self.shutTau)
            if self.pc < 0.03: self.comb = ap(self.comb, 0, 0.05)
            if self.pt > self.shutTime: self.enter('purge')
        elif self.phase == 'purge':
            self.pc *= math.exp(-dt / 0.1); self.comb = max(0, self.comb - dt * 4)
        self.flash *= math.exp(-dt / 0.09)

    @property
    def formation(self):
        if self.phase in ('ign', 'ramp'):
            return min(max((self.pc - 0.2) / max(self.thr - 0.2, 0.1), 0), 1)
        if self.phase in ('shut', 'purge'):
            return min(max((self.pc - 0.05) / 0.55, 0), 1)
        return 1.0 if self.comb > 0 else 0.0

    @property
    def richness(self):
        if self.phase in ('shut', 'purge') and self.comb > 0.05:
            return min(max(1 - self.pc / 0.35, 0), 1) * self.comb
        if self.tsi < 0 or self.comb <= 0.05:
            return 0.0
        t = min(max((self.tsi - 0.45) / 0.5, 0), 1)
        return 1 - t * t * (3 - 2 * t)

    def state(self, eng='methalox', pa=101325.0):
        pl = P.plume_state(eng, pa, pcFrac=max(self.pc, 1e-3), combustion=self.comb, formation=self.formation,
                           flash=self.flash, thr=self.thr)
        rough = self.comb * (1 - self.formation)
        if rough > 0.01:
            ts = self.tsi if self.tsi >= 0 else self.pt
            sp = 0.5 * math.sin(ts * 37) + 0.3 * math.sin(ts * 61 + 1.3) + 0.2 * math.sin(ts * 113 + 2.1)
            pl['brightness'] *= max(0.2, 1 + 0.35 * rough * sp)
        return pl


def run_to(sim, t_end, t_now, dt=1 / 240):
    while t_now < t_end - 1e-9:
        sim.step(dt); t_now += dt
    return t_now


def main(out):
    os.makedirs(out, exist_ok=True)
    EXP = 0.03
    # 1. three propellants at full thrust, sea level
    panels, labels = [], []
    for eng, name, note in (('methalox', 'Methalox (Raptor-class)', 'violet jet, bright diamonds,\nthen it catches fire'),
                            ('kerolox', 'Kerolox (Merlin-class)', 'orange-yellow, burns from the lip,\nsooty dark streaks'),
                            ('hydrolox', 'Hydrolox (RS-25-class)', 'nearly clear,\ncrisp white diamonds')):
        U = P.uniforms(eng, P.plume_state(eng, P.P0), time=1.3)
        panels.append(to_img(P.panel(eng, U, exposure=EXP, W=230, H=700, xhalf=5.0, ztop=-3.0, zbot=30.0, N=84)))
        labels.append(name + '\n' + note)
    sheet('Engine fire at full thrust, sea level', panels, labels,
          'CPU render of the plume shader logic (not an in-game screenshot). Same scale in all three: 10 m wide, 33 m tall.') \
        .save(os.path.join(out, '08_flame_full_thrust.png'))
    print('08 done', flush=True)

    # 2. the methalox engine climbing: sea level -> vacuum
    panels, labels = [], []
    for alt, pa, note in ((0, 101325, 'over-expanded a little:\ntight jet, diamonds 1.5 D apart'),
                          (10, 26500, 'under-expanded: cells\nlengthen, jet starts to swell'),
                          (20, 5500, 'big soft lenses in a\nwide pale bloom'),
                          (35, 575, 'short white-hot cone,\ndiamonds gone'),
                          (100, 0.03, 'vacuum: a faint wide\nglow, no diamonds')):
        U = P.uniforms('methalox', P.plume_state('methalox', pa), time=1.3)
        panels.append(to_img(P.panel('methalox', U, exposure=EXP, W=200, H=640, xhalf=8.0, ztop=-3.0, zbot=38.0, N=84)))
        labels.append(('Sea level' if alt == 0 else 'Vacuum' if alt >= 100 else '%d km' % alt) + '\n' + note)
    sheet('Methalox engine as the rocket climbs', panels, labels,
          'Shape from chamber pressure, nozzle expansion ratio and outside air pressure. 16 m wide, 41 m tall.') \
        .save(os.path.join(out, '09_flame_sea_level_to_vacuum.png'))
    print('09 done', flush=True)

    # 3. start and shutdown strip
    panels, labels = [], []
    sim = Sim(); t = 0.0
    ign = Sim.spin + Sim.preburner
    for dt_after, name in ((0.02, 'ignition'), (0.12, 'light-up'), (0.35, 'fuel-rich'), (0.7, 'ramp'),
                           (1.1, 'diamonds form'), (1.9, 'mainstage')):
        t = run_to(sim, ign + dt_after, t)
        U = P.uniforms('methalox', sim.state(), rich=sim.richness, time=t)
        panels.append(to_img(P.panel('methalox', U, exposure=EXP, W=130, H=520, xhalf=3.6, ztop=-2.6, zbot=20.0, N=64, seed=int(t * 100))))
        labels.append('+%.2f s\n%s' % (dt_after, name))
    t = run_to(sim, t + 1.0, t)
    sim.enter('shut'); t0 = t
    for dt_after, name in ((0.06, 'valves close'), (0.16, 'cells pull up'), (0.3, 'rich tail-off'), (0.5, 'last flame')):
        t = run_to(sim, t0 + dt_after, t)
        U = P.uniforms('methalox', sim.state(), rich=sim.richness, time=t)
        panels.append(to_img(P.panel('methalox', U, exposure=EXP, W=130, H=520, xhalf=3.6, ztop=-2.6, zbot=20.0, N=64, seed=int(t * 100))))
        labels.append('off +%.2f s\n%s' % (dt_after, name))
    sheet('Start-up and shutdown, methalox on the test stand', panels, labels,
          'Times from the stand engine model: ignition flash, fuel-rich orange light-up, diamonds appearing one by one, then shutdown.') \
        .save(os.path.join(out, '10_flame_startup_shutdown.png'))
    print('10 done', flush=True)

    # 4. off-nominal scenarios
    panels, labels = [], []
    U = P.uniforms('methalox', P.plume_state('methalox', P.P0), time=1.3)
    panels.append(to_img(P.panel('methalox', U, exposure=EXP, W=200, H=620, xhalf=5.0, ztop=-3.0, zbot=26.0, N=80)))
    labels.append('Nominal\nclean methalox flame')
    sim = Sim(overshoot=0.7); t = run_to(sim, Sim.spin + Sim.preburner + Sim.mainIgn + 1.12, 0.0)
    U = P.uniforms('methalox', sim.state(), rich=sim.richness, time=t)
    panels.append(to_img(P.panel('methalox', U, exposure=EXP, W=200, H=620, xhalf=5.0, ztop=-3.0, zbot=26.0, N=80)))
    labels.append('Hard start\npressure spike, fireball')
    pl = P.plume_state('methalox', P.P0, pcFrac=0.78, mixture_k=0.75)
    U = P.uniforms('methalox', pl, time=1.3)
    panels.append(to_img(P.panel('methalox', U, exposure=EXP, W=200, H=620, xhalf=5.0, ztop=-3.0, zbot=26.0, N=80)))
    labels.append('Engine-rich (oxygen-rich)\nburning its copper: green')
    pl = P.plume_state('methalox', P.P0, pcFrac=0.62, mixture_k=-0.8)
    pl['brightness'] *= 0.9
    U = P.uniforms('methalox', pl, time=1.3)
    panels.append(to_img(P.panel('methalox', U, exposure=EXP, W=200, H=620, xhalf=5.0, ztop=-3.0, zbot=26.0, N=80)))
    labels.append('Fuel-rich (LOX starved)\norange, smoky, low pressure')
    sheet('Things going wrong, methalox at sea level', panels, labels,
          'Each one can be set off on the test stand. 10 m wide, 29 m tall.') \
        .save(os.path.join(out, '11_flame_failures.png'))
    print('11 done', flush=True)


if __name__ == '__main__':
    main(sys.argv[1] if len(sys.argv) > 1 else '/tmp/plume/out')
