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
            if case == "extra":
                continue  # no reply to op 5, despite a state transition
            if case != "empty-tap":
                reply = dict(tapped=999 if case == "wrong-tap" else 11)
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
            if pages and case in ("duplicate", "unknown"):
                ids.append("current-" + (PAGE if case == "duplicate" else "unknown"))
            reply = dict(nodes=[dict(id=(11 if library else 21) + k, props=dict(testId=i)) for k, i in enumerate(ids)])
            if pages and case == "hidden-duplicate":
                reply["nodes"].append(dict(id=99, hidden=True, props=dict(testId="current-" + PAGE)))
            if case == "extra" and library:
                print(json.dumps(reply) + "\n{}", flush=True)
                continue
        elif cmd == "tap pages":
            pages = case != "no-sheet"
            reply = dict(tapped=21 if case != "wrong-pages-tap" else 11)
        elif cmd.startswith("screenshot "):
            frames += 1
            path = json.loads(cmd.split(" ", 1)[1])
            image = Image.new("RGB", SPEC["size"], "white")
            pen = ImageDraw.Draw(image)
            pen.ellipse(SPEC["badge"], fill="#185b4b")
            if case == "dots":
                pen.point([(92, 30), (98, 36), (104, 30), (108, 24)], fill="white")
            elif case != "obscured":
                pen.line([(92, 30), (98, 36), (108, 24)], fill="white", width=4)
            if case != "blank" and not (case == "delay" and frames == 1):
                x = 125 if case == "misplaced" else 34
                pen.line([(x, 78), (x+30, 78)], fill="#1e52ad", width=5)
            image.save(path)
            reply = dict(screenshot=path, front=True)
            if case == "missing-front":
                del reply["front"]
            elif case.startswith("front-"):
                reply["front"] = json.loads(case[6:])
        else:
            assert cmd == "clock data", cmd
            reply = dict(clock=0, settled=True)
        print(json.dumps(reply), flush=True)


class TestReadiness(unittest.TestCase):
    def run_case(self, case, phase, success=False, control=False, label=False, uncertain=False):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            fixture = root / "fixture.json"
            fixture.write_text(json.dumps(SPEC))
            out = root / "evidence"
            proc = subprocess.run([sys.executable, str(Path(__file__).with_name("verify.py")),
                                   *(["--synthetic"] if label else []),
                                   *(["--control", case] if control else []),
                                   "--timeout", "1.5" if success else ".55", "--launch", "4",
                                   str(fixture), str(out),
                                   *([] if control else [sys.executable, __file__, case])],
                                  capture_output=True, text=True, timeout=10)
            rows = [json.loads(line) for line in (out / "events.jsonl").read_text().splitlines()]
            end = rows[-1]
            expected = (0, "synthetic-pass") if control else (2, "unverified")
            if not success and not uncertain:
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
            self.assertIs(end["readinessObserved"], control)
            if case == "extra":
                self.assertEqual(end["reason"], "unsolicited driver output")
            if success:
                self.assertEqual([r["node"] for r in rows if r["event"] == "tap-ack"], [11, 21])
                self.assertTrue(end["observationsComplete"])
                self.assertEqual(len(list(out.glob("frame-*.png"))), 1)
            print(case, phase, end["ms"], end.get("reason", end["event"]))

    def test_controls(self):
        for case in ("normal", "delay"):
            with self.subTest(case=case):
                self.run_case(case, "confirm", success=True, control=True)

    def test_unverified_identity(self):
        for case in ("normal", "clone"):
            with self.subTest(case=case):
                self.run_case(case, "confirm", success=True)

    def test_synthetic_flag_cannot_promote_external_driver(self):
        self.run_case("clone", "confirm", success=True, label=True)

    def test_control_binding(self):
        for modified in (True, False):
            with self.subTest(modified=modified), tempfile.TemporaryDirectory() as folder:
                fixture = Path(folder) / "fixture.json"
                out = Path(folder) / "evidence"
                fixture.write_text(json.dumps(dict(SPEC, strokes=2) if modified else SPEC))
                driver = [] if modified else [sys.executable, __file__, "clone"]
                result = subprocess.run([sys.executable, str(Path(__file__).with_name("verify.py")),
                                         "--control", "normal", str(fixture), str(out), *driver],
                                        capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode, 2)
                self.assertIn("unexpected control fixture" if modified else "no external driver",
                              result.stderr)
                self.assertFalse(out.exists())

    def test_unverified_receipts(self):
        self.run_case("empty-tap", "continue", uncertain=True, label=True)
        for case in ("missing-front", "front-null", "front-0", "front-false",
                     'front-"inactive"', "front-1"):
            with self.subTest(case=case):
                self.run_case(case, "ink", uncertain=True, label=True)

    def test_refusals(self):
        for case, phase in [("withheld", "continue"), ("unresolved", "continue"),
                            ("unmounted", "writer"), ("no-strokes", "writer"),
                            ("wrong-book", "writer"), ("no-sheet", "pages"),
                            ("no-preview", "preview"), ("blank", "ink"),
                            ("misplaced", "ink"), ("obscured", "marker"), ("stale", "confirm"),
                            ("wrong-marker", "preview"), ("duplicate", "preview"),
                            ("unknown", "preview"), ("hidden-duplicate", "preview"),
                            ("dots", "marker"), ("extra", "library"),
                            ("wrong-tap", "continue"), ("wrong-pages-tap", "pages")]:
            with self.subTest(case=case):
                self.run_case(case, phase)


if __name__ == "__main__":
    if len(sys.argv) == 2:
        double(sys.argv[1])
    else:
        unittest.main()
