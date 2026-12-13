"""
Generate icon-192.png and icon-512.png using only the Python standard library.
Run with: python generate-icons.py
"""
import os, struct, zlib

OUT = os.path.join(os.path.dirname(__file__), "icons")
os.makedirs(OUT, exist_ok=True)

def make_png(size, draw_fn):
    # RGBA buffer
    buf = bytearray(size * size * 4)

    def blend(x, y, r, g, b, a):
        if x < 0 or y < 0 or x >= size or y >= size: return
        i = (y * size + x) * 4
        aa = a / 255
        ia = 1 - aa
        buf[i]   = round(r * aa + buf[i]   * ia)
        buf[i+1] = round(g * aa + buf[i+1] * ia)
        buf[i+2] = round(b * aa + buf[i+2] * ia)
        buf[i+3] = min(255, buf[i+3] + a)

    def fill_rect(x0, y0, w, h, r, g, b, a=255):
        for y in range(y0, y0+h):
            for x in range(x0, x0+w):
                blend(x, y, r, g, b, a)

    def fill_round_rect(x0, y0, w, h, rx, r, g, b, a=255):
        import math
        for y in range(y0, y0+h):
            for x in range(x0, x0+w):
                dx = max(x0+rx - x, 0, x - (x0+w-rx-1))
                dy = max(y0+rx - y, 0, y - (y0+h-rx-1))
                dist = math.sqrt(dx*dx + dy*dy)
                if dist <= rx:
                    blend(x, y, r, g, b, a)
                elif dist <= rx + 1:
                    blend(x, y, r, g, b, round(a*(rx+1-dist)))

    draw_fn(size, fill_rect, fill_round_rect)

    # Encode PNG
    raw = bytearray()
    for y in range(size):
        raw.append(0)  # filter none
        raw += buf[y*size*4:(y+1)*size*4]

    def chunk(tag, data):
        c = zlib.crc32(tag + data) & 0xffffffff
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", c)

    ihdr_data = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    idat_data = zlib.compress(bytes(raw), 9)

    return (
        b'\x89PNG\r\n\x1a\n'
        + chunk(b'IHDR', ihdr_data)
        + chunk(b'IDAT', idat_data)
        + chunk(b'IEND', b'')
    )

def draw_icon(size, fill_rect, fill_round_rect):
    s = size
    pad  = round(s * 0.08)
    rx_card = round(s * 0.14)

    # Background
    fill_rect(0, 0, s, s, 0x11, 0x10, 0x15)

    # Card
    fill_round_rect(pad, pad, s-pad*2, s-pad*2, rx_card, 0x24, 0x21, 0x2c)

    # Three decreasing bars
    bar_h = round(s * 0.09)
    bar_gap = round(s * 0.055)
    bar_x = round(s * 0.2)
    widths = [round(s * w) for w in (0.60, 0.48, 0.36)]
    colors = [(0xb9, 0x6a, 0xff), (0x8a, 0x4d, 0xcc), (0x5e, 0x34, 0x99)]
    total_h = bar_h * 3 + bar_gap * 2
    start_y = round((s - total_h) / 2)
    rx_bar = round(bar_h * 0.4)

    for i, (w, (r, g, b)) in enumerate(zip(widths, colors)):
        y = start_y + i * (bar_h + bar_gap)
        fill_round_rect(bar_x, y, w, bar_h, rx_bar, r, g, b)

for size in (192, 512):
    data = make_png(size, draw_icon)
    path = os.path.join(OUT, f"icon-{size}.png")
    with open(path, "wb") as f:
        f.write(data)
    print(f"icons/icon-{size}.png  ({len(data)} bytes)")
