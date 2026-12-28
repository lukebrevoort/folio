"""Synthetic view events exercise the same surface code without an Apple framework."""
import json
from pathlib import Path
import plistlib
import sys
from module import Writer, lecture, snapshot


def open_pdf(executable, root):
    root.mkdir()
    (root / ".synthetic-test").touch()
    lecture(root / "Lecture.pdf", "Paper boundaries")
    writer = Writer(executable, root)
    writer.mount([])
    shelf = writer.leave()
    assert writer.send(op="importPDF", visit=shelf["visit"])["ok"]
    writer.mount([])
    return writer


def failure(executable, root):
    w = open_pdf(executable, root)
    try:
        s = w.state()
        assert s["fingerMode"] == "draw" and s["fingerTicket"]
        assert w.action("fingerInput", s, mode="swipe", ticket=s["fingerTicket"])
        live = w.state()
        assert live["fingerMode"] == "swipe" and live["canvasMounted"]
        assert not w.action("returnToLibrary", live)
        before = snapshot(root)
        assert w.send(fixture="render", refuse=True)["failed"]
        failed = w.state()
        assert not failed["canvasMounted"] and failed["error"] and not failed["fingerTicket"]
        assert not w.action("openPage", failed, s["pages"][1]["id"])
        assert not w.action("newPage", failed)
        returned = w.action("returnToLibrary", failed)
        assert failed["fingerMode"] == "" and returned, ("stuck after paint failure", failed["fingerMode"], returned)
        w.send(fixture="detach")
        assert w.state()["inLibrary"] and before == snapshot(root)
        print("PASS Swipe blocks Library while working, releases it after failure with no write")
    finally:
        w.stop()


def bounds(executable, root):
    w = open_pdf(executable, root)
    try:
        # Page one is 280 by 380. Fit it between 100-point side margins.
        fit = w.send(fixture="render", width=480, height=380)
        assert fit["visible"] and fit["scale"] == 1 and fit["offset"] == [-100, 0], fit
        assert fit["center"] and not fit["corner"]
        s = w.mark(11, 20, 100)
        archive = root / "folio-pdfs" / s["book"] / "folio-pages" / (s["active"] + ".folio-page")
        assert w.send(fixture="props", props=dict(bookId=s["book"], pageId=s["active"],
                    visitId=s["visit"], inkTool="lasso", penColor="#23272c", penWidth="3.35"))["ok"]

        def submit(action, path="", captured=None):
            frame = captured or w.state()
            return w.action("lasso", frame, ticket=frame["selection"]["ticket"], action=action, path=path)

        def marks():
            return json.loads(plistlib.loads(archive.read_bytes())["ink"])

        owner = w.state()
        # Paths are relative to the actual Exact interaction rectangle.
        area = owner.get("paperArea", {"left": 0})
        x = 122 - area["left"]
        assert submit("select", f"{x-8},90 {x+8},90 {x+8},112 {x-8},112")
        held = w.state()
        assert held["selection"]["count"] == 1
        saved = snapshot(root)
        accepted = submit("move", f"{x},102 {x-100},102", held)
        assert not accepted and snapshot(root) == saved, ("committed a move into the margin", marks())
        assert area == {"left": 100, "top": 0, "width": 280, "height": 380}, area
        # The endpoint is on paper but part of the selected stroke would fall off its edge.
        assert not submit("move", f"{x},102 1,102")
        assert snapshot(root) == saved
        assert submit("move", f"{x},102 274,102")
        assert marks()[0]["box"][0] == [272, 100]
        assert submit("copy") and submit("paste")
        assert len(marks()) == 2 and all(0 <= m["box"][0][0] <= 276 for m in marks())
        first = snapshot(root)
        stale = w.state()
        rotated = w.send(fixture="render", width=280, height=580)
        assert rotated["visible"] and rotated["offset"] == [0, -100]
        assert w.state()["paperArea"] == {"left": 0, "top": 100, "width": 280, "height": 380}
        assert not submit("paste", captured=stale)
        zoom = w.send(fixture="render", scale=2)
        assert zoom["visible"] and zoom["corner"] and zoom["scale"] == 2
        assert w.state()["paperArea"] == {"left": 0, "top": 0, "width": 280, "height": 580}
        assert first == snapshot(root)
        print("PASS gutter and partial moves refused, legal move and paste visible, old layout retired on rotation")
    finally:
        w.stop()


if __name__ == "__main__":
    path = Path(sys.argv[2])
    path.mkdir()
    failures = []
    for case in (failure, bounds):
        try:
            case(sys.argv[1], path / case.__name__)
        except AssertionError as e:
            failures.append([case.__name__, str(e)])
    assert not failures, failures
