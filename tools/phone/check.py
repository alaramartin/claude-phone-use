# Decides, from a screenshot of the phone, whether the banner at the top of
# the screen is this app's chat banner, and whether the view that opened is
# this app's chat. The banner is known by the character in its thumbnail: its
# exact orange, at the size it is drawn there, on its cream tile. The chat is
# known by its cream panel.
import io
from PIL import Image

ORANGE = (217, 119, 87)
CREAM = (250, 249, 245)


def near(pixel, colour, tolerance):
    return all(abs(pixel[i] - colour[i]) <= tolerance for i in range(3))


def find_character(image, box, width_range):
    """Bounding box of the character inside `box`, or None. `width_range` is
    how wide, in pixels, the character's body with its arms may be. Each
    separate patch of orange is judged on its own, so the floating character
    showing below the banner does not hide the one in the banner."""
    left, top, right, bottom = box
    pixels = image.load()
    orange = set()
    for y in range(top, min(bottom, image.height), 2):
        for x in range(left, min(right, image.width), 2):
            if near(pixels[x, y], ORANGE, 20):
                orange.add((x, y))
    if len(orange) < 40:
        return None, "no orange"
    reasons = []
    while orange:
        start = orange.pop()
        patch, stack = [start], [start]
        while stack:
            x, y = stack.pop()
            for dx in (-2, 0, 2):
                for dy in (-2, 0, 2):
                    neighbour = (x + dx, y + dy)
                    if neighbour in orange:
                        orange.remove(neighbour)
                        patch.append(neighbour)
                        stack.append(neighbour)
        if len(patch) < 40:
            continue
        xs, ys = [p[0] for p in patch], [p[1] for p in patch]
        x0, x1, y0, y1 = min(xs), max(xs), min(ys), max(ys)
        width, height = x1 - x0 + 2, y1 - y0 + 2
        if not (width_range[0] <= width <= width_range[1]):
            reasons.append(f"orange is {width}px wide")
            continue
        if not (1.25 <= width / height <= 1.95):
            reasons.append(f"orange is {width}x{height}")
            continue
        filled = len(patch) * 4 / (width * height)
        if filled < 0.5:
            reasons.append(f"orange fills {filled:.2f}")
            continue
        ring, cream = 0, 0
        for x in range(x0 - 8, x1 + 10, 4):
            for y in (y0 - 8, y1 + 10):
                if 0 <= x < image.width and 0 <= y < image.height:
                    ring += 1
                    cream += near(pixels[x, y], CREAM, 14)
        if ring == 0 or cream / ring < 0.8:
            reasons.append(f"cream around it {cream}/{ring}")
            continue
        return (x0, y0, x1, y1), "found"
    return None, "; ".join(reasons) or "no orange"


def is_our_banner(png_bytes):
    image = Image.open(io.BytesIO(png_bytes)).convert("RGB")
    scale = image.width / 402
    # The banner may be at rest or pulled down a little by the finger.
    box = (int(250 * scale), int(55 * scale), int(400 * scale), int(165 * scale))
    return find_character(image, box, (13 * scale, 30 * scale))


def find_floating_window(png_bytes):
    """Centre and side of the floating window, in phone points, when it is
    larger than its smallest size. The character in it is then more than 80
    points wide."""
    image = Image.open(io.BytesIO(png_bytes)).convert("RGB")
    scale = image.width / 402
    found, why = find_character(image, (0, 0, image.width, image.height), (80 * scale, 240 * scale))
    if not found:
        return None, why
    x0, y0, x1, y1 = found
    side = (x1 - x0) / scale / 0.56
    return ((x0 + x1) / 2 / scale, (y0 + y1) / 2 / scale, side), "found"


def is_our_chat(png_bytes):
    """The chat is a cream panel nearly as wide as the display. The floating
    character's own tile is the same cream but a third as wide, and other
    apps' views are white, grey or dark."""
    image = Image.open(io.BytesIO(png_bytes)).convert("RGB")
    scale = image.width / 402
    pixels = image.load()
    left, right = int(30 * scale), int(372 * scale)
    rows = 0
    for y in range(int(40 * scale), min(image.height, int(420 * scale)), 2):
        cream = sum(near(pixels[x, y], CREAM, 5) for x in range(left, right, 3))
        if cream / ((right - left) / 3) >= 0.8:
            rows += 1
    if rows >= 15:
        return True, f"{rows} cream rows"
    return None, f"{rows} cream rows"


if __name__ == "__main__":
    import sys
    data = open(sys.argv[1], "rb").read()
    print("banner:", is_our_banner(data))
    print("chat:", is_our_chat(data))
