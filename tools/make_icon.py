"""Wayfinder app icon: 1-bit dithered mountains, drawn on a 64x64 grid and scaled to 1024.

Usage: python3 -I tools/make_icon.py Wayfinder/Assets.xcassets/AppIcon.appiconset/AppIcon.png [PREVIEW.png]
Needs Pillow. The output is deterministic (fixed random seed).
"""
import random
import sys

from PIL import Image

N = 64
W, B = 1, 0
rnd = random.Random(11)
img = [[W] * N for _ in range(N)]


def put(x, y, v):
    if 0 <= x < N and 0 <= y < N:
        img[y][x] = v


def mountain(px, py, ls, rs, streak_gap, lit_depth, shadow_streaks):
    """A peak at (px, py). ls/rs: rows dropped per column on the left/right flank.

    The left (sunlit) face gets white streaks parallel to the left ridge, breaking up
    and thinning toward the centre line; the right face stays mostly black.
    """
    # Jagged silhouette: a random walk of small steps on top of the straight flanks.
    tops = {}
    wobble = 0
    for x in range(px, -1, -1):
        wobble = max(-1, min(1, wobble + rnd.choice([-1, 0, 0, 1]))) if x < px - 2 else 0
        tops[x] = int(round(py + (px - x) * ls)) + wobble
    wobble = 0
    for x in range(px + 1, N):
        wobble = max(-1, min(1, wobble + rnd.choice([-1, 0, 0, 1]))) if x > px + 2 else 0
        tops[x] = int(round(py + (x - px) * rs)) + wobble

    for x in range(N):
        for y in range(max(tops[x], 0), N):
            img[y][x] = B

    # Streaks: band index from the distance to the left ridge, measured along the row.
    bands = {}
    for y in range(max(py, 0), N):
        ridge_x = px - (y - py) / ls  # left flank at this row
        for x in range(int(ridge_x), px + 1):
            if not (0 <= x < N) or y < tops[x]:
                continue
            d = x - ridge_x  # 0 at the ridge, grows toward the centre line
            depth = y - py
            if d < 1.2:
                continue  # the snow edge is drawn from the silhouette below
            band = int(d // streak_gap)
            # Each streak is one pixel wide, with random breaks; fewer toward the centre and lower down.
            if d % streak_gap < 1:
                key = (band, depth // 4)
                if key not in bands:
                    bands[key] = rnd.random()
                fade = (1 - d / max(1, (px - ridge_x) + 1)) * (1 - depth / lit_depth)
                if bands[key] < 0.25 + fade * 1.1:
                    put(x, y, W)

    # Snow edge: a black outline pixel on top (so the ridge reads against the white sky),
    # then a white line just inside it, doubled near the summit.
    for x in range(0, px):
        put(x, tops[x] + 1, W)
        if tops[x] - py < 10:
            put(x, tops[x] + 2, W)

    # A few thin streaks on the shadow side, like light catching gullies.
    for _ in range(shadow_streaks):
        sx = px + rnd.randint(2, 9)
        sy = tops.get(sx, N) + rnd.randint(1, 4)
        for k in range(rnd.randint(3, 7)):
            put(sx - k // 2, sy + k, W)
    return tops


# Back to front.
mountain(14, 22, 1.25, 1.05, 3.0, 30, 1)   # left
mountain(53, 19, 1.15, 1.1, 3.0, 28, 1)    # right
main = mountain(35, 8, 1.2, 1.15, 3.0, 40, 3)  # main summit, in front of both
mountain(23, 38, 1.0, 0.95, 2.5, 20, 0)    # front-left shoulder

# Foreground: solid dark ground with a gentle crest.
for x in range(N):
    top = int(round(53 + abs(x - 44) / 6 + rnd.choice([0, 0, 1])))
    for y in range(top, N):
        img[y][x] = B

# Summit flag: where the trail leads.
fx, fy = 35, 2
for y in range(fy, fy + 6):
    put(fx, y, B)
for y, w in ((fy, 4), (fy + 1, 3), (fy + 2, 1)):
    for x in range(fx + 1, fx + 1 + w):
        put(x, y, B)

# Breadcrumb trail: 2x2 white crumbs with black halos, switchbacking up the shadow side.
trail = [(46, 59), (50, 55), (47, 51), (43, 48), (46, 44), (49, 40), (45, 37),
         (42, 33), (45, 29), (42, 25), (39, 22), (41, 18), (38, 14)]
for x, y in trail:
    for dy in range(-1, 3):
        for dx in range(-1, 3):
            put(x + dx, y + dy, B)
for x, y in trail:
    for dy in (0, 1):
        for dx in (0, 1):
            put(x + dx, y + dy, W)


# Falling snow: single dots and tiny crosses, only in open sky.
def open_sky(x, y, r=2):
    return all(0 <= xx < N and 0 <= yy < N and img[yy][xx] == W
               for yy in range(y - r, y + r + 1) for xx in range(x - r, x + r + 1))


for gy in range(3, 44, 5):
    for gx in range(2 + (gy // 5 % 2) * 3, N - 1, 6):
        x, y = gx + rnd.randint(-1, 1), gy + rnd.randint(-1, 1)
        if not open_sky(x, y):
            continue
        if rnd.random() < 0.12:
            for dx, dy in ((0, 0), (-1, 0), (1, 0), (0, -1), (0, 1)):
                put(x + dx, y + dy, B)
        else:
            put(x, y, B)

out = Image.new("RGB", (N, N))
out.putdata([(255, 255, 255) if v else (0, 0, 0) for row in img for v in row])
big = out.resize((1024, 1024), Image.NEAREST)
big.save(sys.argv[1])
if len(sys.argv) > 2:
    # Full size, plus home-screen sizes with the iOS corner mask, on a grey background.
    sheet = Image.new("RGB", (1024 + 300, 1024), (60, 60, 60))
    sheet.paste(big, (0, 0))
    from PIL import ImageDraw
    for size, top in ((180, 20), (120, 240), (60, 400)):
        small = big.resize((size, size), Image.LANCZOS)
        mask = Image.new("L", (size, size), 0)
        ImageDraw.Draw(mask).rounded_rectangle((0, 0, size - 1, size - 1), radius=int(size * 0.225), fill=255)
        sheet.paste(small, (1024 + 60, top), mask)
    sheet.save(sys.argv[2])
