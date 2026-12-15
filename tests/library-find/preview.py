"""Draw a schematic from the synthetic Kernel test frames. No native rasterization."""
import sys
from html import escape
from textwrap import wrap

print('<svg xmlns="http://www.w3.org/2000/svg" width="668" height="502" font-family="DejaVu Sans">')
print('<rect width="100%" height="100%" fill="#23372f"/>')
for line in sys.stdin:
    if not line.startswith("320 "):
        continue
    _, size, key, *rest = line.rstrip().split(maxsplit=7)
    large = size == "true"
    x, y, w, h = map(float, rest[:4])
    x += 340 if large else 8
    y += 44
    if key == "headline":
        left = 340 if large else 8
        caption = "Large type" if large else "Standard type"
        print(f'<rect x="{left}" y="44" width="320" height="450" rx="14" fill="#f7f6f1"/>')
        print(f'<text x="{left+10}" y="29" font-size="15" fill="white">{caption} · Exact layout study</text>')
    if key in ("query", "browse", "hit-pin", "hit-recent"):
        color = "#285c50" if key == "browse" else "white"
        print(f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="14" fill="{color}"/>')
    if key.startswith("hit"):
        continue
    role = key.split("-")[0]
    font = dict(query=(18,24), browse=(17,23), headline=(28,36), section=(18,24),
                title=(19,26), detail=(16,22))[role][large]
    label = rest[4] if len(rest)>4 else ("Browse" if key=="browse" else "Search titles")
    if role in ("query", "browse"):
        x += 6 if large else 12
        y += (h-font)/2-2
    fill = dict(browse="white", section="#285c50", detail="#486257", query="#708278").get(role,"#23372f")
    weight = 700 if role in ("headline", "title", "section") else 400
    for part in wrap(label, width=int(w/(font*0.60))):
        print(f'<text x="{x}" y="{y+font}" font-weight="{weight}" font-size="{font}" fill="{fill}">{escape(part)}</text>')
        y += font*1.2
print("</svg>")
