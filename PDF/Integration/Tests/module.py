"""Drive FolioInkModule through its public Linux probe. All notes live in a fresh directory."""
import json
import plistlib
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path("PDF/Tests").resolve()))
from fixture import lecture, snapshot


class Writer:
    def __init__(self, executable, root):
        self.proc = subprocess.Popen([executable, root], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def send(self, **fields):
        self.proc.stdin.write(json.dumps(fields) + "\n")
        self.proc.stdin.flush()
        return json.loads(self.proc.stdout.readline())["response"]

    def state(self):
        s = self.send(op="state")
        assert s.get("ready") is True, s
        return s

    def mount(self, expected):
        s = self.state()
        assert not s["inLibrary"]
        self.send(fixture="props", props=dict(bookId=s["book"], pageId=s["active"], visitId=s["visit"],
                                             inkTool="pen", penColor="#23272c", penWidth="3.35"))
        assert self.state()["canvasMounted"]
        assert self.send(fixture="inspect") == {"drawing": expected, "input": True}
        return s

    def action(self, op, s, page=None, **extra):
        return self.send(op=op, page=page or s["active"], source=s["active"], revision=s["revision"],
                         book=s["book"], visit=s["visit"], folder="", **extra)["ok"]

    def leave(self):
        assert self.action("returnToLibrary", self.state())
        self.send(fixture="detach")
        s = self.state()
        assert s["inLibrary"] and not s["canvasMounted"]
        return s["shelf"]

    def resume(self, shelf, position):
        return self.send(op="openNotebook", book=position["notebookID"], page=position["pageID"],
                         source="", revision="", visit=shelf["visit"], folder="")["ok"]

    def mark(self, value, x, y):
        assert self.send(fixture="stroke", value=value, x=x, y=y)["ok"]
        s = self.state()
        assert not s["failed"] and not s["dirty"]
        return s

    def stop(self):
        self.proc.stdin.close()
        assert self.proc.wait(timeout=10) == 0


def turn_contacts(executable, root):
    root.mkdir()
    (root / ".synthetic-test").touch()
    lecture(root / "Lecture.pdf", "Turn contact")
    w = Writer(executable, root)

    def check(kind):
        requests = w.send(fixture="feedback")["requests"]
        fit = w.send(fixture="viewport")
        assert fit["min"] == fit["scale"] and fit["max"] == 8 * fit["min"], (kind, fit)
        assert (fit["min"] == 1) == (kind == "ordinary"), (kind, fit)
        files = snapshot(root)
        start = w.state()
        zoom = w.send(fixture="viewport", zoom=1.5 if kind == "ordinary" else 4, x=21, y=32)
        assert w.state()["canvasMounted"], (kind, fit, zoom)
        assert w.send(fixture="turnContact", phase="idle")["ok"]
        assert w.state()["visit"] == start["visit"] and snapshot(root) == files
        edited = w.mark(17, 39, 49)
        if kind == "ordinary":
            pattern = w.send(fixture="paperFrame")
            assert pattern["ink"] == [[17, 37.5, 41.5, 6, 6]], pattern["ink"]
            w.send(fixture="props", props=dict(bookId=start["book"], visitId=start["visit"],
                                               pageId=start["active"], inkTool="eraser"))
            assert w.send(fixture="eraseLast")["ok"]
            edited = w.state()
            assert w.send(fixture="inspect")["drawing"] == []
            assert w.send(fixture="viewport") == zoom
            assert w.action("undo", edited, ticket=edited["undoTicket"])
            edited = w.state()
            assert w.send(fixture="paperFrame") == pattern
        for action, expected in (("undo", []), ("redo", [17])):
            assert w.action(action, edited, ticket=edited[action + "Ticket"])
            edited = w.state()
            assert edited["canvasMounted"] and edited["visit"] == start["visit"]
            assert w.send(fixture="inspect")["drawing"] == expected
            assert w.send(fixture="viewport") == zoom, (kind, action, zoom, w.send(fixture="viewport"))
        assert w.send(fixture="viewport", zoom=1, x=fit["offset"][0], y=fit["offset"][1]) == fit
        before = w.state()
        print("PASS", kind, "zoomed turn refused, Undo and Redo preserved the transform")
        keys = ("book", "visit", "active", "pages", "revision", "dirty", "failed", "canUndo", "canRedo")
        files = snapshot(root)
        for tool in ("pen", "eraser"):
            w.send(fixture="props", props=dict(bookId=before["book"], visitId=before["visit"],
                                               pageId=before["active"], inkTool=tool))
            for phase in ("begin", "move", "release", "queued"):
                assert w.send(fixture="turnContact", phase=phase) == {"ok": True, "tool": tool}
                after = w.state()
                assert after["canvasMounted"] and all(after[k] == before[k] for k in keys), (kind, tool, phase)
                assert w.send(fixture="inspect") == {"drawing": [17], "input": True}
                assert snapshot(root) == files, (kind, tool, phase)
        assert w.send(fixture="feedback")["requests"] == requests
        assert w.send(fixture="turnContact", phase="idle") == {"ok": True, "tool": "eraser"}
        w.mount([])
        fresh = w.state()
        assert w.send(fixture="feedback")["requests"] == requests + 1
        assert fresh["book"] == before["book"] and fresh["visit"] != before["visit"]
        source = [p["id"] for p in before["pages"]].index(before["active"])
        assert fresh["active"] == fresh["pages"][source + 1]["id"]
        if kind == "ordinary":
            assert len(fresh["pages"]) == 2 and fresh["pages"][:1] == before["pages"]
        else:
            assert fresh["pages"] == before["pages"] and fresh["pdfSheet"]
        for path, data in files.items():
            if path.suffix in (".folio-page", ".pdf"):
                assert (root / path).read_bytes() == data
        print("PASS", kind, "Pen and Eraser contact at begin, move, release and dequeue, then one fitted turn")

    w.mount([])
    check("ordinary")
    shelf = w.leave()
    assert w.send(op="importPDF", visit=shelf["visit"])["ok"]
    assert w.mount([])["fixedPages"]
    check("standalone")
    shelf = w.leave()
    assert w.send(op="fileNotebook", visit=shelf["visit"], folder="", title="Mixed", destination="createNotebook")["ok"]
    opened = w.mount([])
    shelf = w.leave()
    book = next(item["id"] for item in shelf["items"] if item["title"] == "Mixed")
    assert opened["book"] == book == shelf["recent"]
    assert w.resume(shelf, next(p for p in shelf["positions"] if p["notebookID"] == book))
    page = w.mount([])
    w.send(fixture="paperFrame", width=800, height=900)
    w.send(fixture="props", props=dict(bookId=book, visitId=page["visit"], pageId=page["active"],
                                       inkTool="pen", pageTray="1"))
    for action in ("begin", "after"):
        s = w.state()
        assert w.send(op="insertPDF", action=action, book=book, page=s["active"], visit=s["visit"],
                      revision=s["revision"], ticket=s["insertTicket"])["ok"], (action, bool(s["insertTicket"]))
    mixed = w.mount([])
    assert w.action("openPage", mixed, mixed["pages"][1]["id"])
    w.mount([])
    inserted = w.state()
    assert inserted["pdfSheet"] and not inserted["fixedPages"]
    check("inserted")
    w.stop()


def main(executable, root):
    root.mkdir()
    (root / ".synthetic-test").touch()
    selected = root / "Lecture.pdf"
    cancel = root / "cancel"
    library = root / "folio-pdfs"
    w = Writer(executable, root)
    ordinary = w.mount([])
    assert not ordinary["fixedPages"]
    w.mark(10, 20, 30)
    shelf = w.leave()
    assert shelf["recent"] == ordinary["book"]
    before = snapshot(root)
    assert not w.send(op="importPDF", visit=shelf["visit"], url="Lecture.pdf")["ok"]
    assert not w.send(op="importPDF", visit=ordinary["visit"])["ok"]
    cancel.touch()
    assert w.send(op="importPDF", visit=shelf["visit"])["ok"]
    cancel.rename(root / "cancelled")
    assert not w.send(op="importPDF", visit=shelf["visit"])["ok"]
    assert w.state()["shelf"] == shelf
    assert all((root / path).read_bytes() == data for path, data in before.items() if data is not None)
    assert not (library / "library.plist").exists()
    print("PASS actual module rejects unscoped and stale requests, cancellation and missing selection keep Continue")
    lecture(selected, "Synthetic geometry")
    replaced = root / "replace-origin"
    replaced.touch()
    before_pick = snapshot(root)
    assert not w.send(op="importPDF", visit=shelf["visit"])["ok"]
    assert snapshot(root) == before_pick and w.state()["shelf"] == shelf
    replaced.rename(root / "replaced")
    assert w.send(op="importPDF", visit=shelf["visit"])["ok"]
    first = w.mount([])
    assert first["fixedPages"] and len(first["pages"]) == 2 and first["book"] != ordinary["book"]
    assert not w.send(op="importPDF", visit=shelf["visit"])["ok"]
    folder = library / first["book"]
    owned = folder / "source.pdf"
    assert owned.read_bytes() == selected.read_bytes()
    selected.rename(root / "absent.pdf")
    records = [folder / "folio-pages" / (p["id"] + ".folio-page") for p in first["pages"]]
    a = w.mark(11, 39, 49)
    assert w.action("openPage", a, first["pages"][1]["id"])
    b = w.mount([])
    assert b["book"] == a["book"] and b["active"] == a["pages"][1]["id"]
    b = w.mark(22, 364, 271)
    assert not w.action("newPage", b) and not w.action("openPage", a, b["active"])
    for gesture in ["zoomed", "cancel", "duplicate"]:
        w.send(fixture="gesture", mode=gesture)
        assert w.state()["active"] == b["active"] and w.state()["pages"] == first["pages"]
    for n, (value, x, y) in enumerate([(11, 39, 49), (22, 364, 271)]):
        saved = plistlib.loads(records[n].read_bytes())
        assert saved["id"] == first["pages"][n]["id"]
        assert json.loads(saved["ink"]) == [dict(ink=str(value), box=[[x, y], [4, 4]])]
    print("PASS separate marks on mapped pages, stale jump, cancellation, zoom and duplicate final turn")
    w.stop()
    unchanged = snapshot(root)
    w = Writer(executable, root)
    cold = w.mount([22])
    assert cold["book"] == b["book"] and cold["active"] == b["active"] and cold["visit"] != b["visit"]
    assert not selected.exists()
    held = w.leave()
    assert held["recent"] == b["book"] and held["positions"][1]["pageID"] == b["active"]
    assert not w.resume(held, {**held["positions"][0], "pageID": b["active"]})
    assert w.resume(held, held["positions"][1])
    w.mount([22])
    changed = w.mark(23, 350, 260)
    assert w.action("undo", changed, ticket=changed["undoTicket"])
    assert w.send(fixture="inspect")["drawing"] == [22]
    undo = w.state()
    assert undo["canvasMounted"] and undo["redoTicket"] and not undo["error"], undo
    assert w.action("redo", undo, ticket=undo["redoTicket"])
    assert w.send(fixture="inspect")["drawing"] == [22, 23]
    w.stop()
    new = snapshot(root)
    assert unchanged.keys() == new.keys()
    assert [p for p in unchanged if unchanged[p] != new[p]] == [records[1].relative_to(root)]
    print("PASS cold saved page, Continue, edit, Undo and Redo changed only page two")
    w = Writer(executable, root)
    w.mount([22, 23])
    w.send(fixture="gesture", mode="right")
    assert w.mount([11])["active"] == a["active"]
    w.send(fixture="gesture", mode="left")
    assert w.mount([22, 23])["active"] == b["active"]
    w.stop()
    hidden = owned.rename(root / "temporarily-unavailable.pdf")
    before = snapshot(root)
    w = Writer(executable, root)
    recovery = w.state()
    assert recovery["inLibrary"] and recovery["error"] and recovery["shelf"]["recent"] is None
    assert snapshot(root) == before
    assert not w.resume(recovery["shelf"], held["positions"][1])
    assert w.resume(recovery["shelf"], held["positions"][0])
    assert w.mount([10])["book"] == ordinary["book"]
    w.send(fixture="gesture", mode="duplicate")
    assert len(w.mount([])["pages"]) == 2
    w.stop()
    hidden.rename(owned)
    w = Writer(executable, root)
    assert w.mount([])["book"] == ordinary["book"]
    recovered = w.leave()
    assert w.resume(recovered, recovered["positions"][1])
    assert w.mount([22, 23])["active"] == b["active"]
    w.stop()
    print("PASS both directions, explicit recovery, ordinary append and restored PDF identity")


if __name__ == "__main__":
    main(sys.argv[1], Path(sys.argv[2]))
    turn_contacts(sys.argv[1], Path(sys.argv[2] + "-contact"))
