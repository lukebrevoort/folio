"""Fresh processes, synthetic page marks and independent checks of the saved files."""
import plistlib
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path("PDF/Tests").resolve()))
from fixture import lecture, snapshot


def check(exe, root):
    root.mkdir()
    source = root / "Lecture.pdf"
    library = root / "folio-pdfs"
    index = library / "library.plist"
    lecture(source, "Synthetic geometry")
    original = source.read_bytes()

    def run(test):
        subprocess.run([exe, test, root], check=True)

    def plist(path):
        return plistlib.loads(path.read_bytes())

    def existing():
        return {p: data for p, data in snapshot(root).items() if data is not None}

    run("ordinary")
    old = existing()
    run("failures")
    assert existing() == old, "Failed import left a file or changed a saved notebook"
    run("import")
    for path, data in old.items():
        assert (root / path).read_bytes() == data
    first = plist(index)
    assert len(first["documents"]) == 1
    doc = first["documents"][0]
    assert doc["receipt"]["package"] == first["recent"] and "parked" not in doc
    package = library / first["recent"]
    owned = package / "source.pdf"
    assert owned.read_bytes() == original and not source.samefile(owned)
    ids = doc["order"]
    assert [p["id"] for p in plist(package / "source.plist")["pages"]] == ids
    assert plist(package / "folio-notebook.plist")["active"] == ids[1]
    records = [package / "folio-pages" / (uid + ".folio-page") for uid in ids]
    assert [plist(p)["ink"] for p in records] == [bytes([1, 39, 49]), bytes([2, 1, 108, 1, 15])]
    before = existing()
    run("failures")
    assert existing() == before, "A failed second import changed saved notes or Continue"
    first_before = snapshot(package)
    run("second")
    assert len(plist(index)["documents"]) == 2 and snapshot(package) == first_before
    assert plist(index)["recent"] == first["recent"]
    source.rename(root / "absent.pdf")
    before = existing()
    run("cold")
    after = existing()
    assert before.keys() == after.keys() and not source.exists()
    assert [p for p in before if before[p] != after[p]] == [records[1].relative_to(root)]
    assert plist(records[1])["revision"] == 2
    print("PASS separate process, only second-page bytes changed across cold edit")
    saved = snapshot(package)
    run("back")
    assert snapshot(package) == saved
    assert plist(index)["recent"] == first["ordinary"]
    assert len(plist(root / "folio-notebook.plist")["order"]) == 3
    owned.rename(root / "unavailable.pdf")
    before = existing()
    run("missing")
    assert existing() == before and not owned.exists()


def writable(exe, root):
    root.mkdir()
    lecture(root / "Lecture.pdf", "Synthetic geometry")
    library = root / "folio-pdfs"
    books = root / "folio-notebooks"

    def run(mode):
        subprocess.run([exe, mode, root], check=True)

    def read(path):
        return plistlib.loads(path.read_bytes())

    run("blank")
    index = read(library / "library.plist")
    assert index["version"] == 2 and not index["documents"]
    travel, = index["notebooks"]
    first = books / travel["id"]
    assert list(books.iterdir()) == [first] and index["recent"] == first.name
    assert not (first / "source.pdf").exists()
    order = read(first / "folio-notebook.plist")["order"]
    assert len(order) == 2 and travel["order"] == order[:1]
    assert [read(first / "folio-pages" / (key + ".folio-page"))["ink"] for key in order] == [b"\x0b", b"\x16"]
    ordinary = snapshot(root / "folio-pages")
    run("blankCold")
    parked = read(library / "library.plist")
    travel, weather = parked["notebooks"]
    assert travel["order"] == order and travel["parked"] == order[0]
    second = books / weather["id"]
    assert read(second / "folio-pages" / (weather["parked"] + ".folio-page"))["ink"] == b"!"
    neighbor = snapshot(second)
    saved = snapshot(first)
    run("blankBack")
    assert snapshot(first) == saved
    held = root / "held"
    first.rename(held)
    run("blankMissing")
    assert not first.exists()
    held.rename(first)
    run("blankRecovered")
    assert snapshot(first) == saved and snapshot(second) == neighbor
    assert snapshot(root / "folio-pages") == ordinary


if __name__ == "__main__":
    check(sys.argv[1], Path(sys.argv[2]))
    writable(sys.argv[1], Path(sys.argv[2] + "-writable"))
