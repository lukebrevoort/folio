"""Run from the repository root with the Linux PDF integration writer as argv[1]."""
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path("PDF/Integration/Tests").resolve()))
from module import Writer, lecture, snapshot


def check(writer, root, *, fixed, pdf):
    writer.mount([])
    page = writer.mark(17, 39, 49)
    assert (page["fixedPages"], page["pdfSheet"]) == (fixed, pdf)

    def props(tray):
        values = dict(bookId=page["book"], pageId=page["active"], visitId=page["visit"],
                      inkTool="eraser", pageTray=tray)
        assert writer.send(fixture="props", props=values)["ok"]

    def state():
        return writer.send(op="state", eraserModes=True)

    props("")
    legacy = writer.state()
    initial = state()
    assert legacy.keys().isdisjoint({"eraserMode", "eraserTicket"})
    assert initial.keys() == legacy.keys() | {"eraserMode", "eraserTicket"}
    assert initial["eraserMode"] == "stroke" and initial["eraserTicket"]
    old = dict(op="eraserMode", mode="pixel", ticket=initial["eraserTicket"], book=page["book"],
               visit=page["visit"], page=page["active"], revision=page["revision"])
    files = snapshot(root)
    props("1")
    assert not state()["eraserTicket"] and not writer.send(**old)["ok"]
    props("")
    assert not writer.send(**old)["ok"]
    for field in ("visit", "book", "revision", "page", "ticket", "mode"):
        request = old | {"ticket": state()["eraserTicket"], field: "wrong"}
        assert not writer.send(**request)["ok"] and state()["eraserMode"] == "stroke"
    good = old | {"ticket": state()["eraserTicket"]}
    assert writer.send(**good) == dict(ok=True, error="", receipt=good)
    assert not writer.send(**good)["ok"] and state()["eraserMode"] == "pixel"
    assert snapshot(root) == files
    assert writer.send(fixture="eraseLast")["ok"]
    for action, masked in ((None, True), ("undo", False), ("redo", True)):
        if action:
            edited = state()
            assert writer.action(action, edited, ticket=edited[action + "Ticket"])
        assert state()["eraserMode"] == "pixel"
        assert writer.send(fixture="masks", page=page["active"]) == {"matches": True, "masked": [masked]}
    print("PASS legacy/opt-in", len(legacy), len(initial), "tray retirement, six invalid packets, "
          "single-use choice without writes, Pixel history", "fixed", fixed, "pdf", pdf)


def run(writer, root):
    check(writer, root, fixed=False, pdf=False)
    shelf = writer.leave()
    assert writer.send(op="importPDF", visit=shelf["visit"])["ok"]
    check(writer, root, fixed=True, pdf=True)
    shelf = writer.leave()
    assert writer.send(op="fileNotebook", visit=shelf["visit"], folder="", title="Mixed",
                       destination="createNotebook")["ok"]
    opened = writer.mount([])
    shelf = writer.leave()
    book = next(i["id"] for i in shelf["items"] if i["title"] == "Mixed")
    assert opened["book"] == book == shelf["recent"]
    assert writer.resume(shelf, next(p for p in shelf["positions"] if p["notebookID"] == book))
    page = writer.mount([])
    writer.send(fixture="paperFrame", width=800, height=900)
    writer.send(fixture="props", props=dict(bookId=book, visitId=page["visit"], pageId=page["active"],
                                           inkTool="pen", pageTray="1"))
    for action in ("begin", "after"):
        page = writer.state()
        assert writer.send(op="insertPDF", action=action, book=book, page=page["active"],
                           visit=page["visit"], revision=page["revision"], ticket=page["insertTicket"])["ok"]
    mixed = writer.mount([])
    assert writer.action("openPage", mixed, mixed["pages"][1]["id"])
    check(writer, root, fixed=False, pdf=True)


if __name__ == "__main__":
    with TemporaryDirectory() as directory:
        root = Path(directory)
        (root / ".synthetic-test").touch()
        lecture(root / "Lecture.pdf", "Modes")
        writer = Writer(sys.argv[1], root)
        try:
            run(writer, root)
        finally:
            writer.stop()
