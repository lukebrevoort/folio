"""Check both orderings of a Pages toggle and the resulting paper resize."""
import json
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

from module import Writer, snapshot


class Observer(Writer):
    def send(self, **fields):
        self.proc.stdin.write(json.dumps(fields) + "\n")
        self.proc.stdin.flush()
        message = json.loads(self.proc.stdout.readline())
        self.notices = message["notices"]
        return message["response"]


def check(w, root):
    w.mount([])
    live = w.mark(17, 39, 49)
    props = dict(bookId=live["book"], visitId=live["visit"], pageId=live["active"],
                 inkTool="pen", penColor="#23272c", penWidth="3.35", sheetWindow="320/768")

    def resize(height):
        frame = w.send(fixture="paperFrame", width=320, height=height, dark=False)
        assert len(frame["ink"]) == 1 and frame["ink"][0][0] == 17

    def stamp():
        state = w.state()
        assert all(state[k] == live[k] for k in ("book", "visit", "active", "revision"))
        assert state["canvasMounted"] and not state["dirty"] and not state["failed"]
        assert state["thumbnailSession"]
        return state["thumbnailSession"]

    w.send(fixture="props", props=props)
    resize(644)
    previous = stamp()
    files = snapshot(root)
    for early in (False, True):
        for tray, height in (("3" if early else "1", 346), ("", 644)):
            before = w.notices
            w.send(fixture="props", props=dict(props, pageTray=tray))
            assert w.notices > before
            if early:
                assert stamp() == previous
            notified = w.notices
            resize(height)
            assert w.notices - notified == int(early), (early, height, notified, w.notices)
            current = stamp()
            assert current != previous
            previous = current
            assert snapshot(root) == files
    # A window resize without any tray action still publishes new geometry.
    before = w.notices
    resize(600)
    assert w.notices > before and stamp() != previous
    assert snapshot(root) == files
    print("PASS tray and read order, live stamps, window resize and saved ink")


if __name__ == "__main__":
    with TemporaryDirectory() as folder:
        root = Path(folder)
        (root / ".synthetic-test").touch()
        writer = Observer(sys.argv[1], root)
        try:
            check(writer, root)
        finally:
            writer.stop()
