"""PDF export backend for Linux tests and an independent Poppler output check."""
import io
import json
from pathlib import Path
import plistlib
import subprocess
import sys

from PIL import Image, ImageChops
import pymupdf
from pypdf import PdfReader, PdfWriter

sys.path.insert(0, str(Path("PDF/Tests").resolve()))
from fixture import lecture, snapshot


def compose(layers, stage):
    # Only the Apple drawing implementation is replaced. Use the Swift job's
    # ordered sheets, page transforms and opaque synthetic point archives.
    from reportlab.pdfgen.canvas import Canvas

    data = sys.stdin.buffer.read()
    source = PdfReader(io.BytesIO(data))
    # Exercise the separate Linux module compositor with actual captured layers.
    # Page 3 shares Page 1's dimensions but has different searchable text.
    if [layer["sourceIndex"] for layer in layers] == [0, 2]:
        assert not any(layer["ink"] for layer in layers)
        script = Path(__file__).with_name("compose.py")
        layers = [dict(layer, marks=[]) for layer in layers]
        subprocess.run([sys.executable, "-B", script, stage, json.dumps(layers)], input=data, check=True)
        return
    writer = PdfWriter()
    for layer in layers:
        page = source.pages[layer["sourceIndex"]]
        width, height = layer["size"]
        target = writer.add_blank_page(width, height)
        target.merge_transformed_page(page, layer["matrix"])
        if layer["ink"]:
            stream = io.BytesIO()
            pen = Canvas(stream, pagesize=(width, height), invariant=True)
            pen.setStrokeColorRGB(0, 0, 1)
            pen.setLineWidth(4)
            pen.setLineJoin(1)
            path = pen.beginPath()
            for i, (x, y) in enumerate(layer["ink"]):
                (path.lineTo if i else path.moveTo)(x, height - y)
            pen.drawPath(path)
            pen.save()
            target.merge_page(PdfReader(stream).pages[0])
    with stage.open("xb") as file:
        writer.write(file)


def render(path, n):
    args = ["pdftoppm", "-cropbox", "-r", "72", "-singlefile", "-f", str(n), "-png", str(path)]
    return Image.open(io.BytesIO(subprocess.check_output(args))).convert("RGB")


def verify(original, output, indices=(0, 1)):
    assert output.is_file() and not output.samefile(original)
    assert output.read_bytes() != original.read_bytes()
    with pymupdf.open(output) as document:
        assert len(document) == len(indices)
        for position, i in enumerate(indices):
            size = [(280, 380), (420, 310), (280, 380)][i]
            page = document[position]
            assert page.rotation == 0 and tuple(page.rect)[2:] == size
            expected = "Physics / " + str(i + 1)
            assert page.search_for(expected) and page.get_text().strip() == expected, "text"
            args = ["pdftotext", "-f", str(position+1), "-l", str(position+1), str(output), "-"]
            assert subprocess.check_output(args).decode().strip() == expected
            before, after = render(original, i+1), render(output, position+1)
            assert before.size == after.size == size
            diff = ImageChops.difference(before, after)
            if i == 1:
                # A blue arrow from (40,180) to (110,180), with two 15pt barbs.
                for point in [(40, 180), (75, 180), (109, 180), (98, 168), (98, 192)]:
                    assert before.getpixel(point) == (255, 255, 255)
                    assert after.getpixel(point) == (0, 0, 255), "arrow"
                diff.paste((0, 0, 0), (38, 162, 114, 198))
            assert diff.getbbox() is None, f"background {i+1}"


def check_oracle(original, output):
    # A copy with matching size and page count alone must never pass.
    for name, reason in [("extra", "background 1"), ("absent", "arrow"), ("flat", "text")]:
        changed = output.with_name(name + ".pdf")
        with pymupdf.open(output) as doc:
            if name == "extra":
                doc[0].draw_rect((40, 160, 60, 180), fill=(0, 0, 1))
            elif name == "absent":
                doc[1].draw_rect((38, 162, 114, 198), color=None, fill=(1, 1, 1))
            else:
                first = doc[0].get_pixmap()
                doc.delete_page(0)
                page = doc.new_page(pno=0, width=first.width, height=first.height)
                page.insert_image(page.rect, pixmap=first)
            doc.save(changed)
        try:
            verify(original, changed)
        except AssertionError as error:
            assert str(error) == reason, (name, error)
        else:
            raise AssertionError(f"Oracle accepted {name}")
    print("PASS rejected altered neighbor, erased arrow and image-only source text", flush=True)


def main(exe, root):
    root.mkdir()
    for variant in ("subsets", "seed", "zoom", "reversed"):
        book = root / variant
        book.mkdir()
        original = book / "Lecture.pdf"
        lecture(original, "Physics")
        if variant == "subsets":
            with pymupdf.open(original) as doc:
                page = doc.new_page(width=280, height=380)
                page.insert_text((52, 135), "Physics / 3", fontsize=18)
                doc.saveIncr()
        if variant == "reversed":
            with pymupdf.open(original) as doc:
                for page in doc:
                    page.set_rotation(page.rotation + 180)
                doc.saveIncr()
        with pymupdf.open(original) as doc:
            doc.select([0])
            doc.save(book / "one.pdf")

        def run(case, out):
            subprocess.run([exe, case, book, out], check=True, timeout=30)

        output = root / (variant + ".pdf")
        run("zoom" if variant == "zoom" else "seed", output)
        held = original.rename(root / (variant + "-provider.pdf"))
        original_bytes = held.read_bytes()
        owned, = book.glob("folio-pdfs/*/source.pdf")
        assert owned.read_bytes() == original_bytes and not held.samefile(owned)
        baseline = snapshot(book)
        if variant == "subsets":
            run("subsets", root)
            for indices in [(1,), (0, 2), (1, 2)]:
                verify(held, root / ("".join(map(str, indices)) + ".pdf"), indices)
            assert snapshot(book) == baseline and held.read_bytes() == original_bytes
            print("PASS rotated marked page, discontiguous non-active pages, trailing pair, unchanged files", flush=True)
            continue
        if variant == "seed":
            for case in ("busy", "wrongBook", "wrongPage", "wrongVisit", "wrongRevision",
                         "preCancel", "detached", "pending", "refused", "missing", "archive", "short", "partial", "cancel",
                         "cancelRender", "cancelTask"):
                run(case, output)
                assert not output.exists() and snapshot(book) == baseline, case
            fresh = root / "fresh.pdf"
            run("supersede", fresh)
            verify(held, fresh)
            assert snapshot(book) == baseline
            occupied = root / "occupied.pdf"
            occupied.write_bytes(b"prior user copy")
            run("occupied", occupied)
            assert occupied.read_bytes() == b"prior user copy" and snapshot(book) == baseline

        run("export", output)
        assert not original.exists() and not output.samefile(owned)
        assert snapshot(book) == baseline and held.read_bytes() == original_bytes
        verify(held, output)
        print("PASS", variant, "ordered searchable pages, unchanged neighbor and arrow at saved coordinates", flush=True)
        if variant == "zoom":
            for n in [1, 2]:
                assert render(output, n).tobytes() == render(root / "seed.pdf", n).tobytes()
            print("PASS fit vs zoom/pan pixel equality", flush=True)
        if variant == "seed":
            check_oracle(held, output)
            # A live edit and navigation happen after admission, before rendering.
            later = root / "frozen.pdf"
            run("laterEdit", later)
            verify(held, later)
            index = plistlib.loads(owned.with_name("folio-notebook.plist").read_bytes())
            assert index["active"] == index["order"][0]
            second = owned.parent / "folio-pages" / (index["order"][1] + ".folio-page")
            assert plistlib.loads(second.read_bytes())["ink"] == b""
            assert {key for key, value in snapshot(book).items() if baseline[key] != value} == {
                second.relative_to(book), owned.with_name("folio-notebook.plist").relative_to(book)}
            print("PASS admitted Page 2 snapshot survived later edit and Page 1 selection", flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Assertions required")
    if sys.argv[1] == "compose":
        compose(json.loads(sys.argv[2]), Path(sys.argv[3]))
    else:
        main(sys.argv[1], Path(sys.argv[2]))
