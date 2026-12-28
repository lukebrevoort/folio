"""Disposable synthetic PDFs, Linux box reader and independent on-disk/pixel checks."""
import base64
import hashlib
import io
import json
import plistlib
import struct
import subprocess
import sys
from pathlib import Path


def boxes(data):
    from pypdf import PdfReader

    def rect(box):
        return [[float(box.left), float(box.bottom)], [float(box.width), float(box.height)]]

    doc = PdfReader(io.BytesIO(data))
    if doc.is_encrypted:
        raise SystemExit(1)
    if not 1 <= len(doc.pages) <= 100:
        raise SystemExit(2)
    print(json.dumps([dict(media=rect(p.mediabox), crop=rect(p.cropbox), rotation=p.rotation,
                           userUnit=float(p.user_unit)) for p in doc.pages]))


def lecture(path, title):
    import pymupdf

    with pymupdf.open() as doc:
        for n, (x, y, color) in enumerate([(49, 351, (1, 0, 0)), (281, 384, (0, 0, 1))]):
            height = 420 + 40*n
            page = doc.new_page(width=300 + 30*n, height=height)
            page.insert_text((52, 135), f"{title} / {n+1}", fontsize=18)
            page.draw_rect((x-6, height-y-6, x+6, height-y+6), color=None, fill=color)
            page.set_cropbox(pymupdf.Rect(10, 20, 290 + 30*n, 400 + 40*n))
            page.set_rotation(90*n)
        doc.save(path)


def snapshot(path):
    return {p.relative_to(path): None if p.is_dir() else p.read_bytes() for p in path.rglob("*")}


def check(exe, base):
    import pymupdf
    from PIL import Image

    def run(operation):
        subprocess.run([exe, operation, base], check=True)

    def plist(path):
        return plistlib.loads(path.read_bytes())

    imports = base / "imports"
    imports.mkdir(parents=True)
    source = base / "lecture.pdf"
    lecture(source, "Synthetic lecture")
    original = source.read_bytes()
    run("seed")
    ordinary = snapshot(base / "ordinary")
    run("publish")
    receipt = json.loads((base / "receipt.json").read_bytes())
    folder = imports / receipt["package"]
    assert list(imports.iterdir()) == [folder]
    copy, manifest = folder / "source.pdf", folder / "source.plist"
    assert not source.samefile(copy) and source.read_bytes() == copy.read_bytes() == original
    assert hashlib.sha256(manifest.read_bytes()).digest() == base64.b64decode(receipt["manifestSHA256"])
    pages = plist(manifest)["pages"]
    assert plist(manifest)["sourceSHA256"] == hashlib.sha256(original).digest()
    assert [p["sourceIndex"] for p in pages] == [0, 1]
    ids = [p["id"] for p in pages]
    index = folder / "folio-notebook.plist"
    assert plist(index)["order"] == ids and plist(index)["active"] == ids[0]
    records = [folder / "folio-pages" / (uid + ".folio-page") for uid in ids]
    assert ids[0] != ids[1] and all(plist(p)["ink"] == b"" for p in records)
    print("PASS one owned copy, two stable page IDs and empty ink records")

    before = snapshot(imports)
    (base / "link.pdf").symlink_to(source)
    for operation in ["refuse", "cancel", "local"]:
        run(operation)
        assert snapshot(imports) == before and source.read_bytes() == original
    print("PASS no new files or directories after refusal, cancellation or non-local/linked input")
    for count, size, padding in [(101, 100, 0), (5, 4096, 0), (1, 4097, 0), (1, 100, 16*1024*1024)]:
        with pymupdf.open() as doc:
            for _ in range(count):
                doc.new_page(width=size, height=size)
            if padding:
                doc.set_metadata({"subject": "A" * padding})
            doc.save(base / "large.pdf")
        run("limit")
        assert snapshot(imports) == before
    print("PASS page count, total crop area, edge and byte budgets")

    held = source.rename(base / "held.pdf")
    run("mark")
    assert not source.exists() and plist(index)["active"] == ids[1]
    subprocess.run(["pdftoppm", "-cropbox", "-r", "72", "-png", copy, base / "sheet"], check=True)
    for n, (size, pixel, color) in enumerate([((280, 380), (39, 49), (255, 0, 0)),
                                             ((420, 310), (364, 271), (0, 0, 255))]):
        record = plist(records[n])
        assert record["id"] == ids[n] and record["revision"] == 1
        assert struct.unpack(">BBHH", record["ink"]) == (1, n, *pixel)
        with Image.open(base / f"sheet-{n+1}.png") as rendered:
            assert rendered.size == size and rendered.getpixel(pixel) == color
            assert rendered.getpixel((pixel[0]-12, pixel[1])) != color
    print("PASS source absent, fitted turn selects page two, token positions match independent Poppler pixels")

    saved = snapshot(folder)
    run("fixed")
    assert snapshot(folder) == saved
    print("PASS final PDF swipe refused, duplicate ignored, no extra sheet or competing writer")
    run("edit")
    after = snapshot(folder)
    assert after.keys() == saved.keys()
    assert [p for p in after if after[p] != saved[p]] == [records[1].relative_to(folder)]
    assert plist(records[1])["revision"] == 2
    run("verify")
    assert snapshot(folder) == after
    print("PASS cold edit and reopen, only page two changed")

    other = base / "other.pdf"
    lecture(other, "Different lecture")
    reversed_index = dict(plist(index), order=ids[::-1])
    for path, replacement in [(copy, other.read_bytes()), (index, plistlib.dumps(reversed_index)),
                              (manifest, plistlib.dumps(dict(plist(manifest), pages=pages[::-1])))]:
        path.write_bytes(replacement)
        changed = snapshot(imports)
        run("reject")
        assert snapshot(imports) == changed
        path.write_bytes(after[path.relative_to(folder)])
    missing = records[0].rename(base / "unavailable")
    changed = snapshot(imports)
    run("reject")
    assert snapshot(imports) == changed
    missing.rename(records[0])
    run("verify")
    assert snapshot(folder) == after and snapshot(base / "ordinary") == ordinary
    assert not source.exists() and held.read_bytes() == copy.read_bytes() == original
    print("PASS wrong source, order, mapping and missing neighbor refused without repairs; original and ordinary unchanged")


def worker():
    """Reuse imports only. Each request runs in a fresh Linux child."""
    import os
    import traceback

    stream = sys.stdin.buffer
    while header := stream.readline():
        operation, length = header.split()
        data = stream.read(int(length))
        if len(data) != int(length):
            raise EOFError("partial fixture input")
        if operation == b"boxes":
            import pypdf  # preload library code, never a document
        read, write = os.pipe()
        pid = os.fork()
        if pid == 0:
            os.close(read)
            try:
                with os.fdopen(write, "wb") as out:
                    if operation == b"boxes":
                        import contextlib
                        text = io.StringIO()
                        with contextlib.redirect_stdout(text):
                            boxes(data)
                        out.write(text.getvalue().encode())
                    elif operation == b"digest":
                        out.write(hashlib.sha256(data).digest())
                    else:
                        raise ValueError("unexpected operation")
            except SystemExit as error:
                os._exit(error.code)
            except Exception:
                traceback.print_exc()
                os._exit(1)
            os._exit(0)
        os.close(write)
        with os.fdopen(read, "rb") as pipe:
            result = pipe.read()
        _, status = os.waitpid(pid, 0)
        code = os.waitstatus_to_exitcode(status)
        sys.stdout.buffer.write(struct.pack(">BI", code if code >= 0 else 1, len(result)) + result)
        sys.stdout.buffer.flush()
        del data, result


if __name__ == "__main__":
    if sys.argv[1] == "worker":
        worker()
    elif sys.argv[1] == "digest":
        sys.stdout.buffer.write(hashlib.sha256(sys.stdin.buffer.read()).digest())
    elif sys.argv[1] == "boxes":
        boxes(sys.stdin.buffer.read())
    else:
        if not __debug__:
            raise RuntimeError("Assertions must be enabled")
        check(Path(sys.argv[1]), Path(sys.argv[2]))
