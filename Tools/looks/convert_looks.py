"""A7 IV "camera-look v2" JSON -> look tables for the Geopix app (offline tool, data only).

Input colour = what the camera's ST JPEG holds (sRGB). Each look is a set of native Sony integers:
16 hue sectors x 6 matrix terms, a tone curve, 8 chroma terms, and a 5x9x9 correction grid.
  scene = inverse_ST(jpeg);  out = grid( chroma( curve( matrix(scene) ) ) )
Reference constants (both MIT): ST baseline and measured grid response from QAQLeonard/a7c2-tools
(A7C II, same 33 MP generation; the A7 IV's own ST record was not available). Colour path re-written
from the description in 751K/sony-look-bridge (MIT).
"""
import json, struct, sys, glob, os
import numpy as np

REF = os.environ.get('LOOK_REFERENCE', '')     # a7c2-tools/src/looks/looktool/r5fit/data
MAX = 16383.0

tpl = json.load(open(REF + '/template.json'))
rsp = json.load(open(REF + '/response.json'))


class Native:
    """terms: 16x6 (/1024 units), curve x,y in 0..1, chroma: 8 raw shorts."""
    words = struct.unpack('<69I', bytes.fromhex(tpl['baseline']['matrix_780f_hex']))
    KN = [(words[0] >> 11) & 1023, words[0] & 1023]
    for _w in words[1:5]:
        KN += [_w >> 22, (_w >> 11) & 1023, _w & 1023]
    KN += [words[5] >> 22, (words[5] >> 11) & 1023]
    _pos = [(0x3f, 8), (0x3f, 0)] + [(w, s) for w in (0x40, 0x41, 0x42) for s in (24, 16, 8, 0)] + [(0x43, 24), (0x43, 16)]
    TAIL = []
    for _w, _s in _pos:
        TAIL.append(((words[_w] >> _s) & 255) / 128)
    TAIL = np.array(TAIL)
    KN = np.array(KN, float)

    def __init__(self, terms, cx, cy, chroma, grid=None):
        self.t = np.asarray(terms, float) / 1024
        self.cx, self.cy = np.asarray(cx, float), np.asarray(cy, float)
        self.c = np.asarray(chroma, float)
        self.grid = grid

    @classmethod
    def st(cls):
        b = tpl['baseline']
        s = np.array(struct.unpack_from('<96h', bytes.fromhex(b['matrix_780f_hex']), 24)).reshape(6, 16) / 4
        s = s[:, np.arange(16) ^ 1].T
        x = np.array(tpl['gamma_7805_x'], float) / 128 / 16384
        return cls(s, x, np.array(b['gamma_7806_y'], float) / 16 / MAX, b['cc1_direct_raw'])

    @classmethod
    def look(cls, path):
        p = json.load(open(path))['parameters']
        f = p['photo']
        raw = bytes(f['gamma']['records'][6])
        y = np.array(struct.unpack_from('<129I', raw), float) * 2 / 16 / MAX
        widths = (32, 32, 64, 128, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768)
        x, at = [0], 0
        for w, d in zip(widths, raw[0x204:0x210]):
            x += [at + (w >> d) * (k + 1) for k in range(1 << d)]
            at += w
        co = np.array(f['coefficients']['values'], float)
        eff = co[0] + co[1]
        raw8 = [eff[k] * (1 if i < 4 else 2) for i, k in enumerate((3, 0, 1, 2, 7, 4, 5, 6))]
        g = None
        if p['grid']['mode'] == 'custom':
            g = np.array(p['grid']['photo'], float).reshape(3, 405).T
        return cls(f['matrices']['values'][0], np.array(x) / 65536, np.minimum(y, 1), raw8, g)

    def matrix(self, v):
        r, g, b = v.T
        lum = (109 * r + 366 * g + 37 * b) / 512
        hue = np.mod(np.arctan2(r - lum, b - lum) / (2 * np.pi) * 1024, 1024)
        k = self.KN
        right = np.searchsorted(k, hue, side='right') % 16
        left = (right - 1) % 16
        span = np.mod(k[right] - k[left], 1024)
        w = (np.mod(hue - k[left], 1024) / span)[:, None]
        t = self.t[left] * (1 - w) + self.t[right] * w
        ta = (self.t * self.TAIL[:, None])
        q = ta[left] * (1 - w) + ta[right] * w
        lin = np.stack([r + t[:, 0] * (r - g) + t[:, 1] * (r - b),
                        g + t[:, 2] * (g - r) + t[:, 3] * (g - b),
                        b + t[:, 4] * (b - r) + t[:, 5] * (b - g)], 1)
        r2, g2, b2 = r * r, g * g, b * b
        quad = np.stack([q[:, 0] * (g2 - r2) + q[:, 1] * (b2 - r2),
                         q[:, 2] * (r2 - g2) + q[:, 3] * (b2 - g2),
                         q[:, 4] * (r2 - b2) + q[:, 5] * (g2 - b2)], 1)
        return np.clip(lin + np.maximum(quad, 0), 0, 1)

    def chroma(self, e):
        r, g, b = e.T
        c = self.c
        y = .299 * r + .587 * g + .114 * b
        rg, bg = r - g, b - g
        cb = bg + np.where(rg < 0, c[3], c[1]) / 1024 * rg
        cr = rg + np.where(bg < 0, c[2], c[0]) / 1024 * bg
        cb = cb * .5 * np.where(cb < 0, c[6], c[4]) / 512
        cr = cr * .5 * np.where(cr < 0, c[7], c[5]) / 512
        return np.stack([y + 1.402 * cr, y - .714136 * cr - .344136 * cb, y + 1.772 * cb], 1)

    def native(self, lin):
        return self.chroma(np.interp(self.matrix(lin), self.cx, self.cy))

    def __call__(self, lin):
        out = np.clip(self.native(lin), 0, 1)
        return out if self.grid is None else apply_grid(out, self.grid)


M, MI = np.array(rsp['matrix']), np.array(rsp['inverse'])
AFF, K = np.array(rsp['coordinate_affine']), np.array(rsp['knots'])
SL = np.array(rsp['curve']['curves'])
ENC = np.array([np.r_[0, np.cumsum(np.diff(K) * s)] for s in SL])
ENC -= np.array([np.interp(0, K, e) for e in ENC])[:, None]


def apply_grid(rgb, grid):
    u = rgb @ M.T * 255
    e = np.stack([np.interp(u[:, 1], K, ENC[0]), np.interp(u[:, 2], K, ENC[1])], 1)
    q = np.c_[u[:, 0] / 255, e / 255, np.ones(len(u))] @ AFF
    at = np.clip(q * [4, 8, 8] + [0, 4, 4], 0, [4, 8, 8])
    lo = np.minimum(at.astype(int), [3, 7, 7])
    f = at - lo
    d = np.zeros_like(rgb)
    for c in np.ndindex(2, 2, 2):
        i = lo + c
        d += np.prod(np.where(c, f, 1 - f), 1)[:, None] * grid[i[:, 0] * 81 + i[:, 1] * 9 + i[:, 2]]
    o = np.stack([u[:, 0] + d[:, 0], np.interp(e[:, 0] + d[:, 1], ENC[0], K), np.interp(e[:, 1] + d[:, 2], ENC[1], K)], 1)
    return np.clip(o @ MI.T / 255, 0, 1)


def invert_st(rgb, st, start=None, rounds=60):
    """Scene colour whose ST rendering is rgb (Gauss-Newton on the curve's own scale), plus what is left
    over where ST can not make that colour at all."""
    cx, cy = st.cx, st.cy.copy()
    cy = np.maximum.accumulate(cy + np.linspace(0, 1e-5, len(cy)))      # strictly rising over the clipped top
    cy = cy / cy[-1]
    enc = lambda l: np.interp(l, cx, cy)
    dec = lambda e: np.interp(e, cy, cx)
    st2 = Native(st.t * 1024, cx, cy, st.c)
    f = lambda e: st2.native(dec(np.clip(e, 0, 1)))
    e = (rgb if start is None else start).copy()
    best, berr = e.copy(), np.full(len(e), 9.)
    for it in range(rounds):
        r = rgb - f(e)
        n = np.abs(r).max(1)
        up = n < berr
        best[up], berr[up] = e[up], n[up]
        J = np.stack([(f(e + h) - f(e - h)) / .008 for h in np.eye(3) * .004], 2)
        A = np.einsum('nji,njk->nik', J, J) + np.eye(3) * 3e-3
        step = np.linalg.solve(A, np.einsum('nji,nj->ni', J, r)[..., None])[..., 0]
        e = np.clip(e + np.clip(step, -.15, .15) * (.9 if it < 30 else .5), 0, 1)
    return dec(best), rgb - f(best), berr


KNEE, TOP = .62, .80


def soften(rgb):
    """Very pure colours are beyond what ST itself can make, so the inverse jumps between solutions there.
    They are read from a slightly less pure neighbour (HSV saturation, soft knee) and the purity is put back
    on the result. Returns (softened colour, factor k); k = 1 for everything ordinary."""
    v = rgb.max(1, keepdims=True)
    s = np.where(v > 0, (v - rgb.min(1, keepdims=True)) / np.maximum(v, 1e-9), 0)
    room = TOP - KNEE
    t = np.where(s > KNEE, KNEE + room * np.tanh((s - KNEE) / room), s)
    k = np.where(s > 0, t / np.maximum(s, 1e-9), 1)
    return v - (v - rgb) * k, k


def scene_of(rgb, st, steps=24):
    """inverse ST for look baking: soften, then walk from grey out to the colour so that neighbours stay on
    the same branch of the inverse. Returns (scene, k)."""
    c, k = soften(rgb)
    v = c.max(1, keepdims=True)
    e = np.repeat(v, 3, 1)
    for i in range(1, steps + 1):
        lin, _, _ = invert_st(v - (v - c) * i / steps, st, e, 4 if i < steps else 30)
        e = st_encode(lin, st)
    return lin, k


def grid_scene(n, st):
    """scene_of() on the n^3 LUT nodes; a node that landed on another branch than its neighbours is solved
    again from their mean."""
    ax = cube_axis(n)
    lin, k = scene_of(ax, st)
    c, _ = soften(ax)
    e = st_encode(lin, st)
    for _ in range(12):
        g = e.reshape(n, n, n, 3)
        p = np.pad(g, ((1, 1),) * 3 + ((0, 0),), constant_values=np.nan)
        near = np.stack([p[2:, 1:-1, 1:-1], p[:-2, 1:-1, 1:-1], p[1:-1, 2:, 1:-1], p[1:-1, :-2, 1:-1], p[1:-1, 1:-1, 2:], p[1:-1, 1:-1, :-2]])
        mid = np.nanmedian(near, 0).reshape(-1, 3)
        bad = np.abs(e - mid).max(1) > 4 / (n - 1)
        if not bad.any():
            break
        e[bad] = mid[bad]
        lin[bad] = np.interp(mid[bad], st_encode(st.cx, st), st.cx)
    return lin, k, int(bad.sum())


def bake(look, scene):
    """Look table for scenes from scene_of()."""
    lin, k = scene[:2]
    o = look(lin)
    v = o.max(1, keepdims=True)
    return np.clip(v - (v - o) / k, 0, 1)


def st_encode(lin, st):
    cy = np.maximum.accumulate(st.cy + np.linspace(0, 1e-5, len(st.cy)))
    return np.interp(lin, st.cx, cy / cy[-1])


def lab(c):
    l = np.where(c <= .04045, c / 12.92, ((c + .055) / 1.055) ** 2.4)
    x = l @ np.array([[.4124564, .3575761, .1804375], [.2126729, .7151522, .0721750], [.0193339, .1191920, .9503041]]).T / [.95047, 1, 1.08883]
    f = np.where(x > (6 / 29) ** 3, np.cbrt(x), x / (3 * (6 / 29) ** 2) + 4 / 29)
    return np.stack([116 * f[:, 1] - 16, 500 * (f[:, 0] - f[:, 1]), 200 * (f[:, 1] - f[:, 2])], 1)


def de00(a, b):
    a, b = lab(a), lab(b)
    c1, c2 = np.hypot(a[:, 1], a[:, 2]), np.hypot(b[:, 1], b[:, 2])
    m = ((c1 + c2) / 2) ** 7
    g = .5 * (1 - np.sqrt(m / (m + 25 ** 7)))
    p1, p2 = a[:, 1] * (1 + g), b[:, 1] * (1 + g)
    c1, c2 = np.hypot(p1, a[:, 2]), np.hypot(p2, b[:, 2])
    h1, h2 = np.degrees(np.arctan2(a[:, 2], p1)) % 360, np.degrees(np.arctan2(b[:, 2], p2)) % 360
    dh = (h2 - h1 + 180) % 360 - 180
    dh = np.where(c1 * c2 == 0, 0, dh)
    dH = 2 * np.sqrt(c1 * c2) * np.sin(np.radians(dh / 2))
    L, C = (a[:, 0] + b[:, 0]) / 2, (c1 + c2) / 2
    H = np.where(c1 * c2 == 0, h1 + h2, (h1 + dh / 2) % 360)
    T = 1 - .17 * np.cos(np.radians(H - 30)) + .24 * np.cos(np.radians(2 * H)) + .32 * np.cos(np.radians(3 * H + 6)) - .2 * np.cos(np.radians(4 * H - 63))
    sl, sc, sh = 1 + .015 * (L - 50) ** 2 / np.sqrt(20 + (L - 50) ** 2), 1 + .045 * C, 1 + .015 * C * T
    rt = -np.sin(np.radians(60 * np.exp(-((H - 275) / 25) ** 2))) * 2 * np.sqrt(C ** 7 / (C ** 7 + 25 ** 7))
    dl, dc, dH = (b[:, 0] - a[:, 0]) / sl, (c2 - c1) / sc, dH / sh
    return np.sqrt(dl ** 2 + dc ** 2 + dH ** 2 + rt * dc * dH)


def cube_axis(n):
    a = np.linspace(0, 1, n)
    b, g, r = np.meshgrid(a, a, a, indexing='ij')      # red fastest
    return np.stack([r, g, b], -1).reshape(-1, 3)


def sample(table, rgb):
    n = round(len(table) ** (1 / 3))
    at = np.clip(rgb, 0, 1) * (n - 1)
    lo = np.minimum(at.astype(int), n - 2)
    f = at - lo
    out = np.zeros_like(rgb)
    for c in np.ndindex(2, 2, 2):
        i = lo + c
        out += np.prod(np.where(c, f, 1 - f), 1)[:, None] * table[i[:, 2] * n * n + i[:, 1] * n + i[:, 0]]
    return out
