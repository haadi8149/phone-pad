"""Slice the deconstructed Xbox sheet into named transparent parts."""

from __future__ import annotations

import json
from collections import deque
from pathlib import Path

import numpy as np
from PIL import Image

SRC = Path(r"C:\Users\M.AbdulHadi\Downloads\Deconstructed Xbox Controller Asset Sheet.png")
OUT = Path(r"c:\Users\M.AbdulHadi\Documents\Phone_Game_Controller\assets\controller\parts")
SCALE = 2


def connected_boxes(mask: np.ndarray, min_area: int = 80) -> list[tuple[int, int, int, int, int]]:
    h, w = mask.shape
    seen = np.zeros_like(mask, dtype=bool)
    boxes: list[tuple[int, int, int, int, int]] = []
    for y in range(h):
        row = mask[y]
        for x in range(w):
            if not row[x] or seen[y, x]:
                continue
            q = deque([(y, x)])
            seen[y, x] = True
            minx = maxx = x
            miny = maxy = y
            n = 0
            while q:
                cy, cx = q.popleft()
                n += 1
                if cx < minx:
                    minx = cx
                elif cx > maxx:
                    maxx = cx
                if cy < miny:
                    miny = cy
                elif cy > maxy:
                    maxy = cy
                for ny, nx in ((cy - 1, cx), (cy + 1, cx), (cy, cx - 1), (cy, cx + 1)):
                    if 0 <= ny < h and 0 <= nx < w and mask[ny, nx] and not seen[ny, nx]:
                        seen[ny, nx] = True
                        q.append((ny, nx))
            if n >= min_area:
                boxes.append((minx, miny, maxx, maxy, n))
    return boxes


def crop_rgba(arr: np.ndarray, box: tuple[int, int, int, int], pad: int = 2) -> tuple[Image.Image, tuple[int, int, int, int]]:
    h, w = arr.shape[:2]
    x0, y0, x1, y1 = box
    x0 = max(0, x0 - pad)
    y0 = max(0, y0 - pad)
    x1 = min(w - 1, x1 + pad)
    y1 = min(h - 1, y1 + pad)
    tile = arr[y0 : y1 + 1, x0 : x1 + 1].copy()
    vis = tile[:, :, 3] > 24
    tile[~vis, 3] = 0
    return Image.fromarray(tile, "RGBA"), (x0, y0, x1, y1)


def color_hits(tile: np.ndarray) -> dict[str, int]:
    r, g, b = tile[:, :, 0].astype(int), tile[:, :, 1].astype(int), tile[:, :, 2].astype(int)
    a = tile[:, :, 3]
    live = a > 20
    return {
        "yellow": int(((r > 180) & (g > 150) & (b < 90) & live).sum()),
        "blue": int(((b > 140) & (r < 90) & (g > 40) & (g < 200) & live).sum()),
        "red": int(((r > 170) & (g < 90) & (b < 90) & live).sum()),
        "green": int(((g > 140) & (r < 90) & (b < 110) & live).sum()),
        "white": int(((r > 210) & (g > 210) & (b > 210) & live).sum()),
    }


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    im = Image.open(SRC).convert("RGBA")
    arr = np.array(im)
    h, w = arr.shape[:2]
    vis = arr[:, :, 3] > 40
    small = vis[::SCALE, ::SCALE]
    raw = connected_boxes(small, min_area=40)
    refined: list[dict] = []
    for sx0, sy0, sx1, sy1, _n in raw:
        x0, y0, x1, y1 = sx0 * SCALE, sy0 * SCALE, min(w - 1, (sx1 + 1) * SCALE), min(h - 1, (sy1 + 1) * SCALE)
        region = vis[y0:y1, x0:x1]
        ys, xs = np.where(region)
        if xs.size < 80:
            continue
        bx0, bx1 = int(xs.min()) + x0, int(xs.max()) + x0
        by0, by1 = int(ys.min()) + y0, int(ys.max()) + y0
        tile, box = crop_rgba(arr, (bx0, by0, bx1, by1))
        tw, th = tile.size
        hits = color_hits(np.array(tile))
        refined.append(
            {
                "box": box,
                "w": tw,
                "h": th,
                "area": int(xs.size),
                "cx": (box[0] + box[2]) / 2 / w,
                "cy": (box[1] + box[3]) / 2 / h,
                "hits": hits,
                "image": tile,
            }
        )
    refined.sort(key=lambda p: p["area"], reverse=True)

    named: dict[str, dict] = {}
    leftover = list(refined)

    def take(name: str, pred) -> None:
        for i, p in enumerate(leftover):
            if pred(p):
                named[name] = leftover.pop(i)
                return

    take("shell", lambda p: p is leftover[0])
    take("btn_y", lambda p: p["hits"]["yellow"] > 80)
    take("btn_x", lambda p: p["hits"]["blue"] > 80)
    take("btn_b", lambda p: p["hits"]["red"] > 80)
    take("btn_a", lambda p: p["hits"]["green"] > 80)
    take("guide", lambda p: p["hits"]["white"] > 400 and 0.7 < p["w"] / max(p["h"], 1) < 1.3 and p["w"] > 40)
    take("lt", lambda p: p["cy"] < 0.22 and p["cx"] > 0.52 and p["w"] > 80 and p["cx"] < 0.78)
    take("rt", lambda p: p["cy"] < 0.22 and p["cx"] > 0.78 and p["w"] > 80)
    take("lb", lambda p: 0.18 < p["cy"] < 0.32 and p["cx"] > 0.55 and p["cx"] < 0.78 and p["w"] > 70)
    take("rb", lambda p: 0.18 < p["cy"] < 0.32 and p["cx"] > 0.78 and p["w"] > 70)

    roundish = [p for p in leftover if 0.75 < p["w"] / max(p["h"], 1) < 1.35]
    roundish.sort(key=lambda p: p["cy"] * 10 + p["cx"])
    stick_caps = [p for p in roundish if p["area"] > 1800 and p["cy"] > 0.55 and p["cx"] < 0.45]
    stick_caps.sort(key=lambda p: p["cx"])
    if len(stick_caps) >= 2:
        named["stick_l"] = stick_caps[0]
        leftover.remove(stick_caps[0])
        named["stick_r"] = stick_caps[1]
        leftover.remove(stick_caps[1])

    rings = [p for p in leftover if 0.85 < p["w"] / max(p["h"], 1) < 1.2 and p["cy"] > 0.62 and p["cx"] < 0.42 and 400 < p["area"] < 2500]
    rings.sort(key=lambda p: p["cx"])
    if len(rings) >= 2:
        named["ring_l"] = rings[0]
        leftover.remove(rings[0])
        named["ring_r"] = rings[1]
        leftover.remove(rings[1])

    take("dpad", lambda p: 0.78 < p["w"] / max(p["h"], 1) < 1.25 and p["cx"] < 0.55 and p["cy"] > 0.55 and p["area"] > 2500)
    take("view", lambda p: p["hits"]["white"] > 20 and p["cx"] > 0.7 and p["cy"] > 0.28 and p["w"] < 90)
    take("menu", lambda p: p["hits"]["white"] > 20 and p["cx"] > 0.8 and p["cy"] > 0.28 and p["w"] < 90)
    take("share", lambda p: p["hits"]["white"] > 20 and p["cx"] > 0.7 and p["cy"] > 0.38 and p["w"] < 90)

    meta = {"sheet": [w, h], "parts": {}}
    for name, p in named.items():
        path = OUT / f"{name}.png"
        p["image"].save(path)
        meta["parts"][name] = {
            "file": f"assets/controller/parts/{name}.png",
            "box": p["box"],
            "size": [p["w"], p["h"]],
            "cx": round(p["cx"], 4),
            "cy": round(p["cy"], 4),
        }

    # leftover debug
    for i, p in enumerate(leftover):
        name = f"extra_{i}"
        p["image"].save(OUT / f"{name}.png")
        meta["parts"][name] = {
            "file": f"assets/controller/parts/{name}.png",
            "box": p["box"],
            "size": [p["w"], p["h"]],
            "cx": round(p["cx"], 4),
            "cy": round(p["cy"], 4),
        }

    (OUT / "meta.json").write_text(json.dumps(meta, indent=2), encoding="utf-8")
    print("named", sorted(named))
    print("leftover", len(leftover))
    print(json.dumps({k: {kk: vv for kk, vv in v.items() if kk != "image"} for k, v in named.items()}, indent=2))


if __name__ == "__main__":
    main()
