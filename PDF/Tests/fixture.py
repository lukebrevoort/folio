"""Synthetic Linux test codec and independent Poppler pixel oracle."""
import json
from pathlib import Path
import subprocess
import sys

import fitz
from PIL import Image, ImageChops


def generate():
    doc = fitz.open()
    for i in range(5):
        p = doc.new_page(width=300 + i * 10, height=420)
        p.draw_rect((30, 40, 90, 100), fill=(1, 0.3, 0.1))
        p.insert_text((30, 150), f"Folio sheet {i}", fontsize=20)
        p.set_cropbox(fitz.Rect(10, 20, 290 + i * 10, 400))
        p.set_rotation((i % 4) * 90)
    doc.save("input.pdf")
    # Pad before the xref table so all object offsets remain valid.
    data = Path("input.pdf").read_bytes()
    body, offset = data.rsplit(b"startxref\n", 1)
    pos = int(offset.splitlines()[0])
    assert body[pos:].startswith(b"xref")
    limit = 16 * 1024 * 1024
    tail = body[pos:] + b"startxref\n00000000\n%%EOF\n"
    new_pos = limit - len(tail)
    assert len(str(new_pos)) == 8
    tail = body[pos:] + f"startxref\n{new_pos}\n%%EOF\n".encode()
    Path("at-bytes.pdf").write_bytes(body[:pos].ljust(new_pos) + tail)
    doc.save("locked.pdf", encryption=fitz.PDF_ENCRYPT_AES_256,
             owner_pw="fixture-owner", user_pw="fixture-reader")
    for _ in range(95):
        doc.new_page()
    doc.save("hundred.pdf")
    doc.new_page()
    doc.save("many.pdf")
    budget = fitz.open()
    for _ in range(4):
        budget.new_page(width=4096, height=4096)
    budget.save("at-budget.pdf")
    budget.new_page(width=1, height=1)
    budget.save("over-budget.pdf")
    huge = fitz.open()
    huge.new_page(width=5000, height=500)
    huge.save("oversize.pdf")


def codec(mode, source, dest):
    try:
        doc = fitz.open(source)
    except fitz.FileDataError:
        sys.exit(3)
    if doc.needs_pass or doc.metadata.get("encryption"):
        sys.exit(2)
    if not doc.is_pdf or doc.is_repaired:
        sys.exit(3)
    if len(doc) > 100:
        sys.exit(4)
    if mode == "inspect":
        Path(dest).write_text(json.dumps([
            dict(width=p.cropbox.width, height=p.cropbox.height, rotation=p.rotation)
            for p in doc
        ]))
        return
    result = fitz.open()
    for item in json.load(sys.stdin):
        n = item["index"]
        frame = item["frame"]
        p = result.new_page(width=frame["width"], height=frame["height"])
        angle = doc[n].rotation
        doc[n].set_rotation(0)
        p.show_pdf_page(p.rect, doc, n, rotate=-angle)
        for line in item["lines"]:
            p.draw_line((line["x1"], line["y1"]), (line["x2"], line["y2"]),
                        color=(0, 0, 1), width=4)
    result.save(dest)


def render(path, n, stem):
    subprocess.run(["pdftoppm", "-r", "72", "-cropbox", "-png", "-singlefile",
                    "-f", str(n + 1), str(path), stem], check=True)
    return Image.open(stem + ".png").convert("RGB")


def verify():
    output, = Path("private").glob("*/export.pdf")
    source, = Path("private").glob("*/source.pdf")
    assert source.read_bytes() == Path("input.pdf").read_bytes()
    assert len(fitz.open(output)) == 4
    for j, i in enumerate([3, 0, 2, 1]):
        original = render("input.pdf", i, f"before-{j}")
        after = render(output, j, f"after-{j}")
        assert original.size == after.size
        diff = ImageChops.difference(original, after)
        y = 200 + i * 10
        assert after.getpixel((60, y)) == (0, 0, 255)
        diff.paste((0, 0, 0), (28, y - 4, 104, y + 4))
        assert diff.getbbox() is None, (j, diff.getbbox())
    print("PASS Poppler: four ordered rotated crops, ink placement, no unrelated pixel changes")


if __name__ == "__main__":
    if sys.argv[1] == "generate":
        generate()
    elif sys.argv[1] == "verify":
        verify()
    else:
        codec(*sys.argv[1:])
