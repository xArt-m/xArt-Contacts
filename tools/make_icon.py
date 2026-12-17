"""xArt Contacts icon (monochrome): silver address-book card ring + glowing person silhouette + side tabs, on black."""
import math, os, sys
from PIL import Image, ImageDraw, ImageFilter, ImageChops
import numpy as np

S = 2048
CX, CY = S * 0.5, S * 0.5

def grid():
    yy, xx = np.mgrid[0:S, 0:S].astype(np.float32)
    return xx, yy

def background():
    xx, yy = grid()
    d = np.clip(np.sqrt((xx - S*.5)**2 + (yy - S*.45)**2) / (S*.75), 0, 1)
    c0, c1 = np.array([34, 34, 36], np.float32), np.array([0, 0, 0], np.float32)
    img = c0[None, None, :] * (1 - d[..., None]) + c1[None, None, :] * d[..., None]
    bg = Image.fromarray(img.astype(np.uint8), "RGB").convert("RGBA")
    glow = Image.new("RGBA", (S, S), (0, 0, 0, 0)); g = ImageDraw.Draw(glow)
    g.ellipse([S*.55, S*.60, S*1.1, S*1.15], fill=(255, 255, 255, 24))
    g.ellipse([-S*.1, -S*.1, S*.45, S*.4], fill=(255, 255, 255, 28))
    return Image.alpha_composite(bg, glow.filter(ImageFilter.GaussianBlur(S*.12)))

def conic(colors):
    xx, yy = grid()
    ang = (np.arctan2(yy - CY, xx - CX) + math.pi) / (2 * math.pi)
    n = len(colors); pos = ang * n
    i0 = np.floor(pos).astype(int) % n; f = (pos - np.floor(pos))[..., None]
    cols = np.array(colors, np.float32)
    return Image.fromarray((cols[i0] * (1 - f) + cols[(i0 + 1) % n] * f).astype(np.uint8), "RGB").convert("RGBA")

def card_mask():
    w, h, T = S*.46, S*.56, S*.058
    box = [CX - w/2, CY - h/2, CX + w/2, CY + h/2]
    m = Image.new("L", (S, S), 0); d = ImageDraw.Draw(m)
    d.rounded_rectangle(box, radius=S*.09, outline=255, width=int(T))
    # address-book tabs on the right edge
    for k, y in enumerate((CY - h*.28, CY - h*.02, CY + h*.24)):
        d.rounded_rectangle([CX + w/2 - T*.2, y - S*.035, CX + w/2 + S*.07, y + S*.035], radius=S*.03, fill=255)
    return m.filter(ImageFilter.GaussianBlur(1.2)), box, T

def person_mask(box):
    m = Image.new("L", (S, S), 0); d = ImageDraw.Draw(m)
    cx, top = CX, box[1] + (box[3] - box[1]) * .22
    r = S * .068
    d.ellipse([cx - r, top, cx + r, top + 2*r], fill=255)                        # head
    sh_w, sh_h = S * .20, S * .125
    y0 = top + 2*r + S*.028
    d.pieslice([cx - sh_w, y0, cx + sh_w, y0 + 2*sh_h], 180, 360, fill=255)        # shoulders
    d.rectangle([cx - sh_w, y0 + sh_h - 2, cx + sh_w, y0 + sh_h + S*.012], fill=255)
    return m

def sparkle(cx, cy, R):
    m = Image.new("L", (S, S), 0); d = ImageDraw.Draw(m)
    pts = []
    for i in range(8):
        a = math.pi/4*i - math.pi/2; rad = R if i % 2 == 0 else R*.22
        pts.append((cx + rad*math.cos(a), cy + rad*math.sin(a)))
    d.polygon(pts, fill=255); return m

def foreground():
    fg = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ring, box, T = card_mask()
    gl = conic([(255,255,255), (150,150,155), (225,225,228), (110,110,115), (245,245,247), (170,170,175)])
    glow = Image.new("RGBA", (S, S), (0, 0, 0, 0)); glow.paste(gl, mask=ring.filter(ImageFilter.GaussianBlur(S*.03)))
    glow.putalpha(glow.getchannel("A").point(lambda v: int(v*.7)))
    fg = Image.alpha_composite(fg, glow)
    # glass fill
    fill = Image.new("L", (S, S), 0); ImageDraw.Draw(fill).rounded_rectangle([box[0]+T*.6, box[1]+T*.6, box[2]-T*.6, box[3]-T*.6], radius=S*.07, fill=255)
    fl = Image.new("RGBA", (S, S), (40, 40, 44, 0)); fl.putalpha(fill.filter(ImageFilter.GaussianBlur(2)).point(lambda v: int(v*.55)))
    fg = Image.alpha_composite(fg, fl)
    rl = Image.new("RGBA", (S, S), (0, 0, 0, 0)); rl.paste(gl, mask=ring); fg = Image.alpha_composite(fg, rl)
    # specular arc (top-left corner)
    sp = Image.new("L", (S, S), 0)
    ImageDraw.Draw(sp).arc([box[0]+T*.3, box[1]+T*.3, box[0]+T*.3+S*.18, box[1]+T*.3+S*.18], 180, 270, fill=235, width=int(T*.22))
    sw = Image.new("RGBA", (S, S), (255, 255, 255, 0)); sw.putalpha(sp.filter(ImageFilter.GaussianBlur(3))); fg = Image.alpha_composite(fg, sw)
    # glowing person
    pm = person_mask(box)
    g = Image.new("RGBA", (S, S), (255, 255, 255, 0)); g.putalpha(pm.filter(ImageFilter.GaussianBlur(S*.016)).point(lambda v: min(255, int(v*1.5))))
    fg = Image.alpha_composite(fg, g)
    pl = Image.new("RGBA", (S, S), (255, 255, 255, 0)); pl.putalpha(pm); fg = Image.alpha_composite(fg, pl)
    # sparkles
    for (sx, sy, sr) in ((box[2] + S*.12, box[1] - S*.02, S*.05), (box[0] - S*.08, box[3] - S*.02, S*.028)):
        sm = sparkle(sx, sy, sr)
        sg = Image.new("RGBA", (S, S), (235, 235, 238, 0)); sg.putalpha(sm)
        fg = Image.alpha_composite(fg, sg.filter(ImageFilter.GaussianBlur(S*.01))); fg = Image.alpha_composite(fg, sg)
    return fg

def save(img, path, size):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.resize((size, size), Image.LANCZOS).save(path)

def main(out, res):
    bg, fg = background(), foreground()
    full = Image.alpha_composite(bg, fg)
    save(full, f"{out}/icon_master.png", 1024); save(full, f"{out}/logo.png", 512)
    scale = 0.80
    fgs = fg.resize((int(S*scale), int(S*scale)), Image.LANCZOS)
    canvas = Image.new("RGBA", (S, S), (0, 0, 0, 0)); o = (S - fgs.width)//2; canvas.paste(fgs, (o, o), fgs)
    save(canvas, f"{res}/mipmap-xxxhdpi/ic_launcher_foreground.png", 432)
    save(bg, f"{res}/mipmap-xxxhdpi/ic_launcher_background.png", 432)
    for d, px in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
        mk = Image.new("L", (S, S), 0); ImageDraw.Draw(mk).rounded_rectangle([0, 0, S-1, S-1], radius=S*.24, fill=255)
        ic = Image.new("RGBA", (S, S), (0, 0, 0, 0)); ic.paste(full, mask=mk); save(ic, f"{res}/mipmap-{d}/ic_launcher.png", px)
        rm = Image.new("L", (S, S), 0); ImageDraw.Draw(rm).ellipse([0, 0, S-1, S-1], fill=255)
        rc = Image.new("RGBA", (S, S), (0, 0, 0, 0)); rc.paste(full, mask=rm); save(rc, f"{res}/mipmap-{d}/ic_launcher_round.png", px)
    print("icons ok")

if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
