"""Before / after contact sheets of the remade engine flame: plume.py (the old shader) vs plume2.py (the remake).
Usage: python3 -I sheets2.py OUTDIR. CPU renders of the shader maths, not in-game screenshots."""
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from PIL import Image, ImageDraw
import plume as P
import plume2 as Q
import sheets as S

EXP = 0.03


def stack(title, sub, rows, gap=8):
    """rows: [(row label, sheet image)]. One picture, rows under each other with a label strip."""
    W = max(im.width for _, im in rows)
    H = 54 + sum(im.height + 24 for _, im in rows)
    c = Image.new('RGB', (W, H), (14, 15, 20))
    d = ImageDraw.Draw(c)
    d.text((gap + 2, 8), title, font=S.font(19, True), fill=(235, 236, 240))
    d.text((gap + 2, 32), sub, font=S.font(12), fill=(160, 164, 175))
    y = 54
    for lab, im in rows:
        d.text((gap + 2, y + 4), lab, font=S.font(14, True), fill=(255, 196, 120) if lab.startswith('After') else (150, 154, 165))
        c.paste(im, (0, y + 22))
        y += im.height + 24
    return c


def row(panels, labels, gap=8):
    W = sum(p.width for p in panels) + gap * (len(panels) + 1)
    H = panels[0].height + 54
    c = Image.new('RGB', (W, H), (14, 15, 20))
    d = ImageDraw.Draw(c)
    x = gap
    for p, lab in zip(panels, labels):
        c.paste(p, (x, 0))
        for i, ln in enumerate(lab.split('\n')):
            d.text((x + 3, p.height + 4 + 15 * i), ln, font=S.font(12, i == 0), fill=(225, 226, 232) if i == 0 else (150, 154, 165))
        x += p.width + gap
    return c


class Sim2(S.Sim):
    def state(self, eng='methalox', pa=101325.0):
        pl = Q.plume_state(eng, pa, pcFrac=max(self.pc, 1e-3), combustion=self.comb, formation=self.formation,
                           flash=self.flash, thr=self.thr)
        rough = self.comb * (1 - self.formation)
        if rough > 0.01:
            ts = self.tsi if self.tsi >= 0 else self.pt
            sp = 0.5 * math.sin(ts * 37) + 0.3 * math.sin(ts * 61 + 1.3) + 0.2 * math.sin(ts * 113 + 2.1)
            pl['brightness'] *= max(0.2, 1 + 0.35 * rough * sp)
        return pl


def sea_level(out, W=200, H=620):
    names = (('methalox', 'Methalox (Raptor-class)'), ('kerolox', 'Kerolox (Merlin-class)'), ('hydrolox', 'Hydrolox (RS-25-class)'))
    notes = {'methalox': 'clear blue-violet jet,\norange afterburning lower down',
             'kerolox': 'glowing soot: yellow,\nthen orange flame',
             'hydrolox': 'almost invisible,\nbright Mach disks'}
    kw = dict(W=W, H=H, xhalf=5.0, ztop=-3.0, zbot=30.0, N=72)
    before, after = [], []
    for eng, name in names:
        before.append(S.to_img(P.panel(eng, P.uniforms(eng, P.plume_state(eng, P.P0), time=1.3), exposure=EXP, **kw)))
        after.append(S.to_img(Q.panel(eng, Q.uniforms(eng, Q.plume_state(eng, Q.P0), time=1.3), exposure=EXP, **kw)))
    labs = [n for _, n in names]
    stack('Engine fire at full thrust, sea level: before and after', 'Previews made with the shader maths (not in-game '
          'screenshots). Same scale in every panel: 10 m wide, 33 m tall.',
          [('Before (build 197)', row(before, labs)), ('After (remade)', row(after, [n + '\n' + notes[e] for e, n in names]))]) \
        .save(os.path.join(out, '1-sea-level-before-after.png'))
    print('1 done', flush=True)


def climb(out, W=170, H=560):
    alts = ((0, 101325, 'sea level'), (10, 26500, 'under-expanded:\ncells spread out'), (20, 5500, 'big barrel, far\nMach disks'),
            (35, 575, 'diamonds gone,\nwide glowing fan'), (100, 0.03, 'vacuum: faint\nwide fan'))
    kw = dict(W=W, H=H, xhalf=8.0, ztop=-3.0, zbot=38.0, N=72)
    before, after, la, lb = [], [], [], []
    for alt, pa, note in alts:
        before.append(S.to_img(P.panel('methalox', P.uniforms('methalox', P.plume_state('methalox', pa), time=1.3), exposure=EXP, **kw)))
        after.append(S.to_img(Q.panel('methalox', Q.uniforms('methalox', Q.plume_state('methalox', pa), time=1.3), exposure=EXP, **kw)))
        t = 'Sea level' if alt == 0 else 'Vacuum' if alt >= 100 else '%d km' % alt
        lb.append(t); la.append(t + '\n' + note)
    stack('Methalox engine as the rocket climbs: before and after', 'Shock cells from the nozzle pressure vs the air '
          '(Lewis-Carlson Mach disk, Tam spacing). 16 m wide, 41 m tall. Previews, not in-game screenshots.',
          [('Before (build 197)', row(before, lb)), ('After (remade)', row(after, la))]) \
        .save(os.path.join(out, '2-climb-before-after.png'))
    print('2 done', flush=True)


def start_stop(out, W=130, H=500):
    kw = dict(W=W, H=H, xhalf=3.6, ztop=-2.6, zbot=20.0, N=60)
    panels, labels = [], []
    sim = Sim2(); t = 0.0
    ign = S.Sim.spin + S.Sim.preburner
    for dt_after, name in ((0.02, 'ignition'), (0.12, 'light-up'), (0.35, 'flow separated,\ndisk at the exit'),
                           (0.7, 'cells push out'), (1.1, 'diamonds form'), (1.9, 'mainstage')):
        t = S.run_to(sim, ign + dt_after, t)
        U = Q.uniforms('methalox', sim.state(), rich=sim.richness, time=t)
        panels.append(S.to_img(Q.panel('methalox', U, exposure=EXP, seed=int(t * 100), **kw)))
        labels.append('+%.2f s\n%s' % (dt_after, name))
    t = S.run_to(sim, t + 1.0, t)
    sim.enter('shut'); t0 = t
    for dt_after, name in ((0.06, 'valves close'), (0.16, 'cells pull back'), (0.3, 'rich tail-off'), (0.5, 'last flame')):
        t = S.run_to(sim, t0 + dt_after, t)
        U = Q.uniforms('methalox', sim.state(), rich=sim.richness, time=t)
        panels.append(S.to_img(Q.panel('methalox', U, exposure=EXP, seed=int(t * 100), **kw)))
        labels.append('off +%.2f s\n%s' % (dt_after, name))
    S.sheet('Start-up and shutdown on the test stand (remade)', panels, labels,
            'As chamber pressure rises the Mach disk moves out of the nozzle and the diamonds spread down the jet; '
            'on shutdown they pull back in. Preview, not an in-game screenshot.') \
        .save(os.path.join(out, '3-startup-shutdown.png'))
    print('3 done', flush=True)


def failures(out, W=180, H=560):
    kw = dict(W=W, H=H, xhalf=5.0, ztop=-3.0, zbot=26.0, N=72)
    panels, labels = [], []
    U = Q.uniforms('methalox', Q.plume_state('methalox', Q.P0), time=1.3)
    panels.append(S.to_img(Q.panel('methalox', U, exposure=EXP, **kw))); labels.append('Nominal\nclean methalox flame')
    sim = Sim2(overshoot=0.7); t = S.run_to(sim, S.Sim.spin + S.Sim.preburner + S.Sim.mainIgn + 1.12, 0.0)
    U = Q.uniforms('methalox', sim.state(), rich=sim.richness, time=t)
    panels.append(S.to_img(Q.panel('methalox', U, exposure=EXP, **kw))); labels.append('Hard start\npressure spike, fireball')
    U = Q.uniforms('methalox', Q.plume_state('methalox', Q.P0, pcFrac=0.78, mixture_k=0.75), time=1.3)
    panels.append(S.to_img(Q.panel('methalox', U, exposure=EXP, **kw))); labels.append('Engine-rich\nburning copper: green')
    pl = Q.plume_state('methalox', Q.P0, pcFrac=0.62, mixture_k=-0.8); pl['brightness'] *= 0.9
    U = Q.uniforms('methalox', pl, time=1.3)
    panels.append(S.to_img(Q.panel('methalox', U, exposure=EXP, **kw))); labels.append('Fuel-rich (LOX starved)\norange, sooty, smoky')
    S.sheet('Test-stand faults with the remade flame', panels, labels,
            'Each one can still be set off on the test stand. 10 m wide, 29 m tall. Preview, not an in-game screenshot.') \
        .save(os.path.join(out, '4-faults.png'))
    print('4 done', flush=True)


if __name__ == '__main__':
    out = sys.argv[1] if len(sys.argv) > 1 else '/tmp/plume2/out'
    os.makedirs(out, exist_ok=True)
    which = sys.argv[2:] or ['1', '2', '3', '4']
    for w, fn in (('1', sea_level), ('2', climb), ('3', start_stop), ('4', failures)):
        if w in which:
            fn(out)
