"""Snow on glass: soft edges, broken residue and individually melting chips.

Generated SVGs stay in the shared atlas. Connected snow and stuck fragments have
separate sprites so the splash can stay on the glass while the main mass slides.
"""
import math
import random
from pathlib import Path


def contour(points):
    a, b = points[-1], points[0]
    d = f'M{(a[0] + b[0]) / 2:.2f} {(a[1] + b[1]) / 2:.2f}'
    for i, a in enumerate(points):
        b = points[(i + 1) % len(points)]
        d += f' Q{a[0]:.2f} {a[1]:.2f} {(a[0] + b[0]) / 2:.2f} {(a[1] + b[1]) / 2:.2f}'
    return d + ' Z'


def blob(rng, x, y, radius, n=10, jitter=0.16):
    points = []
    for i in range(n):
        angle = i * math.tau / n
        r = radius * (1 + rng.uniform(-jitter, jitter))
        points.append((x + math.cos(angle) * r, y + math.sin(angle) * r))
    return contour(points)


def silhouette(seed, sliding=False):
    rng = random.Random(seed)
    # Deliberately unequal fingers: two broad shoulders, a high spray, a short
    # right tongue, and a heavy lower-left fold. Soft tips, no regular star.
    lobes = [(-2.83, 27, .22), (-2.15, 11, .29), (-1.44, 17, .27),
             (-.63, 13, .26), (-.03, 29, .22), (.66, 8, .30),
             (1.87, 10, .29), (2.51, 18, .26)]
    lobes = [(a + rng.uniform(-.10, .10), h * rng.uniform(.85, 1.12), w) for a, h, w in lobes]
    points = []
    for i in range(112):
        a = i * math.tau / 112
        r = 70 + 5.5 * math.sin(7 * a + .7) + 4 * math.sin(13 * a - .8) + rng.uniform(-2, 2)
        for angle, height, width in lobes:
            delta = (a - angle + math.pi) % math.tau - math.pi
            r += height * math.exp(-.5 * (delta / width) ** 2) * (.83 if sliding else 1)
        points.append((150 + r * math.cos(a) * 1.03, 132 + r * math.sin(a) * (.88 if not sliding else .94)))
    return contour(points)


def drip(x, top, bottom, width, bend):
    return (f'M{x-width:.1f} {top:.1f} '
            f'C{x-width+bend:.1f} {top+25:.1f} {x-width*.5-bend:.1f} {bottom-18:.1f} {x-width*.65:.1f} {bottom-8:.1f} '
            f'C{x-width*1.5:.1f} {bottom+8:.1f} {x+width*1.5:.1f} {bottom+9:.1f} {x+width*.75:.1f} {bottom-6:.1f} '
            f'C{x+width*.4-bend:.1f} {bottom-24:.1f} {x+width+bend:.1f} {top+25:.1f} {x+width:.1f} {top:.1f}Z')


def splat(seed, sliding=False):
    rng = random.Random(seed + 102)
    shape = silhouette(seed, sliding)
    tails = [drip(114, 175, 240 if sliding else 222, 6.5, -2),
             drip(153, 181, 260 if sliding else 245, 8, 3),
             drip(185, 169, 221 if sliding else 207, 5, -3)]
    bodies = [shape] + tails
    paths = ''.join(f'<path d="{d}"/>' for d in bodies)
    grains = []
    for _ in range(100):
        angle, radius = rng.uniform(0, math.tau), 53 * math.sqrt(rng.random())
        x, y = 150 + radius * math.cos(angle), 132 + radius * math.sin(angle) * .82
        grains.append(f'<ellipse cx="{x:.1f}" cy="{y:.1f}" rx="{rng.uniform(.6, 1.8):.1f}" ry="{rng.uniform(.5, 1.3):.1f}" fill="#B7CBDF" opacity="{rng.uniform(.15, .38):.2f}"/>')
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="300" height="300" viewBox="0 0 300 300">
  <!-- Full snow splash, rounded fingers and attached drips. snowball_art.py. -->
  <defs>
    <linearGradient id="snow" x1="0.3" y1="0" x2="0.6" y2="1">
      <stop stop-color="#FFFFFF"/><stop offset=".52" stop-color="#FFFFFF"/><stop offset="1" stop-color="#E3ECF7"/>
    </linearGradient>
    <radialGradient id="mound" cx=".34" cy=".23" r=".85">
      <stop stop-color="#FFFFFF"/><stop offset=".62" stop-color="#F5F8FD"/><stop offset="1" stop-color="#DCE7F5"/>
    </radialGradient>
  </defs>
  <g transform="translate(0 1)" fill="#B7CBDF" opacity=".1">{paths}</g>
  <g fill="url(#snow)" stroke="#DCE7F5" stroke-opacity=".72" stroke-width="1.2" stroke-linejoin="round">{paths}</g>
  <g fill="url(#snow)">{paths}</g>
  <g>
    <!-- Keep shade geometry inside the snow: native SVG readers vary in clip support. -->
    <path d="M87 149 C100 169 112 162 124 168 C143 191 177 179 202 157 C201 175 181 190 162 190 C146 195 123 185 112 179 C100 180 90 165 87 149Z" fill="#B7CBDF" opacity=".42"/>
    <path d="M91 150 C103 145 115 158 125 166 C141 178 151 164 161 168 C176 178 190 161 202 158 C196 175 178 186 161 185 C144 193 123 179 113 176 C101 180 92 165 91 150Z" fill="url(#mound)"/>
    <path d="M91 130 C83 109 105 88 127 95 C138 80 162 86 167 103 C180 101 192 111 187 124 C178 137 165 133 152 129 C133 143 112 139 91 130Z" fill="url(#mound)" opacity=".7"/>
    <path d="M100 112 Q105 102 116 104 M141 100 Q151 97 160 106 M130 141 Q139 135 146 137" fill="none" stroke="#FFFFFF" stroke-width="4" stroke-linecap="round"/>
    {''.join(grains)}
    <path d="M111 193 L109 212 M149 206 Q147 224 151 233 M181 187 L183 197" fill="none" stroke="#FFFFFF" stroke-opacity=".7" stroke-width="2.2" stroke-linecap="round"/>
  </g>
</svg>
'''


def flecks():
    rng = random.Random(71)
    pieces = []
    # Clusters rather than a perfect ring. Each island has a large clump and crumbs.
    for angle, radius, size in [(-2.8, 127, 7), (-2.1, 124, 5.2), (-1.4, 123, 7.5),
                                 (-.75, 132, 5), (-.28, 137, 7), (.48, 126, 5.4),
                                 (1.0, 135, 4), (2.4, 128, 7.5), (2.92, 126, 4.2)]:
        x, y = 150 + math.cos(angle) * radius, 135 + math.sin(angle) * radius * .88
        for dx, dy, r in [(0, 0, size), (rng.uniform(-10, 10), rng.uniform(-12, 12), size * .32)]:
            shape = blob(rng, x + dx, y + dy, r, jitter=.25)
            pieces.append(f'<path d="{shape}" fill="#FFFFFF" stroke="#8FA9D1" stroke-opacity=".65" stroke-width="1.3"/>')
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="300" height="300" viewBox="0 0 300 300">
  <!-- Detached snow islands stay on the glass when the main splat slides. -->
  {''.join(pieces)}
</svg>
'''


def residue():
    """A small, discontinuous patch; Visit lays these down separately in time."""
    rng = random.Random(317)
    marks = []
    for x, y, r in [(39, 42, 10), (103, 71, 7), (61, 122, 12), (115, 165, 5), (27, 153, 6)]:
        marks.append(f'<path d="{blob(rng, x, y, r, jitter=.45)}" fill="#FFFFFF" opacity="{rng.uniform(.07,.16):.2f}"/>')
    for x,y,length in [(43,36,25),(102,69,18),(56,119,35),(112,159,16)]:
        marks.append(f'<path d="M{x} {y} q-3 {length*.45:.1f} 1 {length}" fill="none" stroke="#FFFFFF" stroke-opacity=".2" stroke-width="1.4" stroke-linecap="round"/>')
    for _ in range(17):
        marks.append(f'<ellipse cx="{rng.uniform(22,132):.1f}" cy="{rng.uniform(20,184):.1f}" rx="{rng.uniform(.8,2.2):.1f}" ry="{rng.uniform(1.2,3.5):.1f}" fill="#FFFFFF" opacity="{rng.uniform(.1,.32):.2f}"/>')
    return '<svg xmlns="http://www.w3.org/2000/svg" width="160" height="200" viewBox="0 0 160 200">'+''.join(marks)+'</svg>\n'


def snow_chip(index):
    rng = random.Random(911+index)
    shapes = [blob(rng,24,24,15,9,.27),
        'M11 15 Q20 8 27 15 L37 23 Q40 31 30 34 L18 29 Q9 26 11 15Z',
        'M17 9 Q25 5 27 17 L33 30 Q34 39 24 40 Q14 37 17 28 L13 18Z',
        'M9 26 Q7 18 16 17 Q17 6 26 14 Q36 8 38 20 Q45 31 33 32 Q27 42 20 33 Q11 36 9 26Z',
        'M11 16 L29 12 Q40 17 32 23 L23 26 Q17 37 10 31 L15 23Z'][index]
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="48" height="48" viewBox="0 0 48 48">
  <defs><linearGradient id="snow" x1="0" y1="0" x2=".7" y2="1">
    <stop stop-color="#FFFFFF"/><stop offset=".65" stop-color="#F5F8FD"/><stop offset="1" stop-color="#DCE7F5"/>
  </linearGradient></defs>
  <path d="{shapes}" fill="url(#snow)" stroke="#DCE7F5" stroke-width=".7"/>
</svg>
'''


DROP = '''<svg xmlns="http://www.w3.org/2000/svg" width="24" height="40" viewBox="0 0 24 40">
  <defs><linearGradient id="water" x1="0" y1="0" x2="1" y2="1">
    <stop stop-color="#FFFFFF" stop-opacity=".65"/><stop offset="1" stop-color="#DCE7F5" stop-opacity=".9"/>
  </linearGradient></defs>
  <path d="M12 5 C8 12 9 18 6 24 C2 32 9 37 14 34 C21 33 20 26 17 22 C14 15 16 11 12 5Z" fill="url(#water)" stroke="#8FA9D1" stroke-opacity=".5" stroke-width=".9"/>
  <path d="M10 24 Q7 29 11 31" fill="none" stroke="#FFFFFF" stroke-width="1.8" stroke-linecap="round"/>
</svg>
'''


def write_art():
    for i, seed in enumerate((7, 23)):
        Path(f'splat-{i}.svg').write_text(splat(seed))
    for name, svg in [('smear', residue()), ('sliding-snow', splat(7, sliding=True)),
                      ('melt-drop', DROP), ('splash-flecks', flecks())]:
        Path(f'{name}.svg').write_text(svg)
    for i in range(5):
        Path(f'snow-chip-{i}.svg').write_text(snow_chip(i))


if __name__ == '__main__':
    write_art()
