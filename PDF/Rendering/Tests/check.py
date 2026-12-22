"""Compare the Swift layout with independently rendered crop pixels in a temporary notebook."""
import json
import math
import subprocess
import sys
from pathlib import Path

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "Tests"))
from fixture import lecture, snapshot


def placement(paper, size, zoom, anchor):
    scale = zoom * min(v / p for v, p in zip(size, paper))
    extent = [p * scale for p in paper]
    origin = []
    for v, e, a in zip(size, extent, anchor):
        edge = v - e
        origin.append(edge / 2 if edge >= 0 else max(edge, min(0, v / 2 - a * scale)))
    return scale, origin, extent


def check_close(actual, expected):
    assert len(actual) == len(expected) and all(
        math.isclose(a, b, abs_tol=0.0001) for a, b in zip(actual, expected)), (actual, expected)


def check_probes(rows, paper, mark, n, size):
    rotated = size[::-1]
    zoom, start, _ = placement(paper, size, 2, mark)
    center = [(v/2 - x) / zoom for v, x in zip(size, start)]
    steps = [
        ("fit", size, 1, mark), ("zoom", size, 2, mark), ("resize", rotated, 2, center),
        ("reveal", rotated, 2, mark), ("away", rotated, 4, (0, 0) if n else paper),
    ]
    for step, viewport, factor, anchor in steps:
        row = rows.pop(0)
        assert (row["sheet"], row["step"], row["size"]) == (n, step, viewport)
        scale, origin, extent = placement(paper, viewport, factor, anchor)
        expected = [x + p * scale for x, p in zip(origin, mark)]
        visible = [max(0, x) for x in origin]
        clipped = [min(v, x + e) - left for v, x, e, left in zip(viewport, origin, extent, visible)]
        check_close(row["paper"][0], origin)
        check_close(row["paper"][1], extent)
        check_close(row["visible"][0], visible)
        check_close(row["visible"][1], clipped)
        check_close(row["point"], expected)
        assert row["hit"] == all(0 <= p < v for p, v in zip(expected, viewport))


def main(exe, work):
    imports = work / "imports"
    imports.mkdir(parents=True)
    source = work / "lecture.pdf"
    lecture(source, "Synthetic lecture")
    subprocess.run([exe, "publish", work], check=True)
    source.rename(work / "held.pdf")
    before = snapshot(imports)
    subprocess.run([exe, "probe", work], check=True)
    assert not source.exists() and snapshot(imports) == before
    print("PASS absent original, saved position restored and all notebook bytes unchanged")

    copy, = imports.glob("*/source.pdf")
    subprocess.run(["pdftoppm", "-cropbox", "-r", "72", "-png", copy, work / "sheet"], check=True)
    rows = json.loads((work / "probes.json").read_text())
    assert len(rows) == 30
    assert sum(not row["hit"] for row in rows if row["step"] == "resize") == 3
    for n, color in enumerate([(255, 0, 0), (0, 0, 255)]):
        with Image.open(work / f"sheet-{n+1}.png") as image:
            coords = [(x, y) for y in range(image.height) for x in range(image.width)
                      if image.getpixel((x, y)) == color]
            assert len(coords) == 144
            # Average the centers of the independently rendered marker pixels.
            mark = [sum(axis) / len(axis) + 0.5 for axis in zip(*coords)]
            for size in [[820, 1180], [1180, 820], [320, 568]]:
                check_probes(rows, image.size, mark, n, size)
    assert not rows
    print("PASS 30 independent viewport checks including 3 clipped corners, 6 reveals and 6 pans away")


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Assertions must be enabled")
    main(Path(sys.argv[1]), Path(sys.argv[2]))
