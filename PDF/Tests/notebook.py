"""Run via notebook.sh inside an empty disposable working directory."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import uuid

import fitz
from PIL import ImageChops
from fixture import render


def run(mode):
    codec = Path(__file__).resolve().with_name("fixture.py")
    subprocess.run([sys.argv[1], str(codec), mode], check=True)


def snapshot(folder):
    return {path: path.read_bytes() if path.is_file() else None
            for path in folder.rglob("*")}


def main():
    if not __debug__:
        raise RuntimeError("Assertions required")
    source = Path("two.pdf")
    packages = Path("packages")
    unrelated = Path("unrelated")
    with fitz.open() as doc:
        for n, color in enumerate([(1, 0.3, 0.1), (0.1, 0.8, 0.3)]):
            p = doc.new_page(width=300 + 30*n, height=420 + 40*n)
            p.draw_rect((30, 40, 90, 100), fill=color)
            p.insert_text((30, 150), f"Sheet {n+1}", fontsize=20)
            p.set_cropbox(fitz.Rect(10, 20, 290 + 30*n, 400 + 40*n))
            p.set_rotation(90*n)
        doc.save(source)
    original = source.read_bytes()
    run("seed")
    other = snapshot(unrelated)
    assert len(list(unrelated.rglob("*.folio-page"))) == 1

    run("import")
    book = packages / Path("book-id").read_text()
    assert list(packages.iterdir()) == [book]
    assert len(list(book.rglob("*.folio-page"))) == 2
    copy, = book.glob("*/source.pdf")
    assert not copy.samefile(source) and copy.read_bytes() == source.read_bytes() == original
    assert snapshot(unrelated) == other
    print("PASS two distinct catalog pages and a private source copy")
    preserved = snapshot(book)
    before = snapshot(packages)
    run("abort")
    assert snapshot(packages) == before and snapshot(unrelated) == other
    assert source.read_bytes() == original
    print("PASS invalid second-page ink publishes no partial notebook")

    # Simulate loss of access to the original provider path after process exit.
    held = source.rename("held.pdf")
    run("export")
    output, = packages.glob("*/export.pdf")
    assert output.parent != book and not source.exists()
    assert len(list(packages.iterdir())) == 2
    assert snapshot(book) == preserved
    with fitz.open(output) as doc:
        assert len(doc) == 2
        assert [p.rotation for p in doc] == [0, 0]
    print("PASS fresh process reopens and exports two pages without original path")
    for n, size in enumerate([(280, 380), (420, 310)]):
        first = render(held, n, f"original-{n}")
        last = render(output, n, f"output-{n}")
        assert first.size == last.size == size
        assert first.getpixel((75, 180)) == (255, 255, 255)
        diff = ImageChops.difference(first, last)
        if n == 1:
            assert last.getpixel((75, 180)) == (0, 0, 255)
            diff.paste((0, 0, 0), (38, 176, 114, 184))
        assert diff.getbbox() is None, (n, diff.getbbox())
    print("PASS ordered 280x380 and rotated 420x310 backgrounds, only page two marked")

    def reject(path, replacement, why):
        old = path.read_bytes()
        assert replacement != old
        try:
            path.write_bytes(replacement)
            damaged = snapshot(packages)
            run("reject")
            assert snapshot(packages) == damaged
            print("PASS refused " + why + " without publishing or rewriting")
        finally:
            path.write_bytes(old)

    saved = snapshot(packages)
    parked = copy.rename("parked.pdf")
    try:
        copy.symlink_to(held.resolve())
        run("reject")
        assert copy.is_symlink()
    finally:
        copy.unlink()
        parked.rename(copy)
    assert snapshot(packages) == saved
    print("PASS refused a symlink to identical PDF bytes")

    with fitz.open(copy) as doc:
        doc.set_metadata({"title": "Changed"})
        replacement = doc.tobytes()
    reject(copy, replacement, "same-geometry PDF substitution")
    manifest = copy.with_name("pages.json")
    pages = json.loads(manifest.read_bytes())
    reject(manifest, json.dumps(pages[::-1]).encode(), "reordered manifest")
    pages[1]["id"] = str(uuid.uuid4())
    reject(manifest, json.dumps(pages).encode(), "detached page identity")
    pages = json.loads(manifest.read_bytes())
    pages[1]["sheet"]["rotation"] = 0
    reject(manifest, json.dumps(pages).encode(), "wrong rotation")
    assert held.read_bytes() == copy.read_bytes() == original and not source.exists()
    assert snapshot(unrelated) == other
    print("PASS original PDF and unrelated notebook remain byte-identical")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as scratch:
        cwd = Path.cwd()
        try:
            os.chdir(scratch)
            main()
        finally:
            os.chdir(cwd)
