"""Align the design study's control groups with the measured Exact layout."""
from pathlib import Path
import re
import sys

measurements = Path(sys.argv[1])
study = Path(__file__).with_name("preview.svg")
svg = study.read_text()
for width, panel in [(320, "split"), (768, "wide")]:
    paper, *rows = (measurements / f"{width}.frames").read_text().splitlines()
    edge = float(paper.split()[1])
    frames = [tuple(map(float, row.split())) for row in rows]
    assert len(frames) == 14
    start = svg.index(f'clip-path="url(#{panel})"')
    end = svg.index("</g>", start)
    body = svg[start:end]
    # Fixed illustration details within each group, positions from the kernel.
    for name, index in [("add", 2), ("tools", 3), ("colors", 9)]:
        x, y, _, _ = frames[index]
        body, count = re.subn(
            rf'<use xlink:href="#{name}" x="[.0-9]+" y="[.0-9]+"/>',
            f'<use xlink:href="#{name}" x="{x:g}" y="{y:g}"/>', body)
        assert count == 1
    assert f'<rect y="{edge:g}" width="{width}"' in body
    assert frames[9][1] + 44 <= edge
    svg = svg[:start] + body + svg[end:]

if "--update" in sys.argv:
    study.write_text(svg)
elif svg != study.read_text():
    raise SystemExit("Control positions changed. Check the design study against the measured frames.")
