"""Build a sharp app icon from the minimal controller mark."""

from collections import deque
from pathlib import Path

from PIL import Image

root = Path(r"c:\Users\M.AbdulHadi\Documents\Phone_Game_Controller")
src = Path(
    r"C:\Users\M.AbdulHadi\.cursor\projects\c-Users-M-AbdulHadi-Documents-Phone-Game-Controller\assets\phone-pad-minimal-icon.jpg"
)
png_out = root / "assets" / "icon" / "app_icon.png"
ico_out = root / "windows" / "runner" / "resources" / "app_icon.ico"
ios_out = root / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset" / "Icon-App-1024x1024@1x.png"


def _outside_white_to_alpha(img: Image.Image) -> Image.Image:
    img = img.convert("RGBA")
    w, h = img.size
    pix = img.load()
    seen = bytearray(w * h)
    q = deque()

    def push(x: int, y: int) -> None:
        if x < 0 or y < 0 or x >= w or y >= h:
            return
        i = y * w + x
        if seen[i]:
            return
        seen[i] = 1
        q.append((x, y))

    for x in range(w):
        push(x, 0)
        push(x, h - 1)
    for y in range(h):
        push(0, y)
        push(w - 1, y)

    while q:
        x, y = q.popleft()
        r, g, b, _a = pix[x, y]
        if r < 236 or g < 236 or b < 236:
            continue
        pix[x, y] = (r, g, b, 0)
        push(x + 1, y)
        push(x - 1, y)
        push(x, y + 1)
        push(x, y - 1)

    for _ in range(3):
        clear = []
        for y in range(h):
            for x in range(w):
                r, g, b, a = pix[x, y]
                if a == 0 or min(r, g, b) < 220:
                    continue
                if any(
                    0 <= nx < w and 0 <= ny < h and pix[nx, ny][3] == 0
                    for nx, ny in ((x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1))
                ):
                    clear.append((x, y))
        for x, y in clear:
            pix[x, y] = (0, 0, 0, 0)
    return img


def main() -> None:
    icon = _outside_white_to_alpha(Image.open(src))
    side = min(icon.size)
    left = (icon.size[0] - side) // 2
    top = (icon.size[1] - side) // 2
    icon = icon.crop((left, top, left + side, top + side)).resize((1024, 1024), Image.Resampling.LANCZOS)
    png_out.parent.mkdir(parents=True, exist_ok=True)
    icon.save(png_out, "PNG")
    if ios_out.parent.exists():
        icon.save(ios_out, "PNG")
    ico_out.parent.mkdir(parents=True, exist_ok=True)
    icon.save(
        ico_out,
        format="ICO",
        sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
    )
    print("wrote", png_out)
    print("wrote", ico_out)


if __name__ == "__main__":
    main()
