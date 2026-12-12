"""Exercise the actual CLI with a deterministic Exact line-protocol double."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest

from PIL import Image, ImageDraw

PAGE = "00000000-0000-4000-8000-000000000001"
OTHER = "00000000-0000-4000-8000-000000000002"
SPEC = dict(notebook="legacy", pages=[PAGE, OTHER], active=PAGE, strokes=1,
            size=[200, 240], paper=[20, 60, 180, 220], badge=[80, 10, 120, 50])


def double(case):
    library, pages, frames = True, False, 0
    for raw in sys.stdin:
        cmd = raw.strip()
        reply = {}
        if cmd == "tap library-continue":
            if case == "withheld":
                print("synthetic main-loop probe missed", file=sys.stderr, flush=True)
                sys.stdin.read()  # wait for verifier to close its end, never reply
                return
            if case == "delay":
                time.sleep(.15)
            library = case == "unresolved"
        elif cmd == "state legacy":
            reply = dict(id="other" if case == "wrong-book" and not library else "legacy",
                         pageIDs=[PAGE, OTHER])
            if case == "clone":
                # A second instance can repeat every observable field. Even a
                # claimed verification flag is not a durable source of identity.
                reply["sameNotebookVerified"] = True
        elif cmd == "state writing":
            reply = dict(ready=True, canvasMounted=not library and case != "unmounted",
                         visibleStrokeCount=0 if library or case == "no-strokes" else 1,
                         inLibrary=library, failed=False, dirty=False,
                         pages=[dict(id=PAGE), dict(id=OTHER)],
                         active=OTHER if frames and case == "stale" else PAGE)
        elif cmd == "tree":
            ids = ["library-continue"] if library else ["pages", "folio-ink"]
            if pages:
                ids += ["page-list", "page-grid", "open-page-" + PAGE, "current-" + (OTHER if case == "wrong-marker" else PAGE)]
                if case != "no-preview":
                    ids.append("preview-" + PAGE)
            reply = dict(nodes=[dict(props=dict(testId=i)) for i in ids])
        elif cmd == "tap pages":
            pages = case != "no-sheet"
        elif cmd.startswith("screenshot "):
            frames += 1
            path = json.loads(cmd.split(" ", 1)[1])
            image = Image.new("RGB", SPEC["size"], "white")
            pen = ImageDraw.Draw(image)
            pen.ellipse(SPEC["badge"], fill="#185b4b")
            if case != "obscured":
                pen.line([(92, 30), (98, 36), (108, 24)], fill="white", width=4)
            if case != "blank" and not (case == "delay" and frames == 1):
                x = 125 if case == "misplaced" else 34
                pen.line([(x, 78), (x+30, 78)], fill="#1e52ad", width=5)
            image.save(path)
            reply = dict(screenshot=path, front=True)
        else:
            assert cmd == "clock data", cmd
        print(json.dumps(reply), flush=True)


class TestReadiness(unittest.TestCase):
    def run_case(self, case, phase, success=False, synthetic=False):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            fixture = root / "fixture.json"
            fixture.write_text(json.dumps(SPEC))
            out = root / "evidence"
            proc = subprocess.run([sys.executable, str(Path(__file__).with_name("verify.py")),
                                   *(["--synthetic"] if synthetic else []),
                                   "--timeout", "1.5" if success else ".55", "--launch", "4",
                                   str(fixture), str(out), sys.executable, __file__, case],
                                  capture_output=True, text=True, timeout=10)
            rows = [json.loads(line) for line in (out / "events.jsonl").read_text().splitlines()]
            end = rows[-1]
            expected = (0, "synthetic-pass") if synthetic else (2, "unverified")
            if not success:
                expected = (1, "fail")
            self.assertEqual((proc.returncode, end["phase"], end["event"]),
                             (expected[0], phase, expected[1]),
                             (end, proc.stderr))
            if case == "withheld":
                self.assertEqual(end["op"], 5)
                self.assertEqual(rows[-2]["command"], "tap library-continue")
                self.assertFalse(any(row["phase"] == "pages" for row in rows))
                self.assertEqual(end["reason"], "response withheld")
                self.assertIn("probe missed", (out / "agent.stderr").read_text())
            if case == "delay":
                self.assertGreaterEqual(end["ms"], 250)
                self.assertEqual(len([r for r in rows if r["event"] == "pixels"]), 2)
            self.assertIs(end["sameNotebookVerified"], False)
            self.assertFalse(any(row["event"] == "pass" for row in rows))
            if success:
                self.assertIs(end["readinessObserved"], True)
                self.assertEqual(len(list(out.glob("frame-*.png"))), 1)
            print(case, phase, end["ms"], end.get("reason", end["event"]))

    def test_controls(self):
        for case in ("normal", "delay"):
            with self.subTest(case=case):
                self.run_case(case, "confirm", success=True, synthetic=True)

    def test_unverified_identity(self):
        for case in ("normal", "clone"):
            with self.subTest(case=case):
                self.run_case(case, "confirm", success=True)

    def test_refusals(self):
        for case, phase in [("withheld", "continue"), ("unresolved", "continue"),
                            ("unmounted", "writer"), ("no-strokes", "writer"),
                            ("wrong-book", "writer"), ("no-sheet", "pages"),
                            ("no-preview", "preview"), ("blank", "ink"),
                            ("misplaced", "ink"), ("obscured", "marker"), ("stale", "confirm"),
                            ("wrong-marker", "confirm")]:
            with self.subTest(case=case):
                self.run_case(case, phase)


if __name__ == "__main__":
    if len(sys.argv) == 2:
        double(sys.argv[1])
    else:
        unittest.main()
