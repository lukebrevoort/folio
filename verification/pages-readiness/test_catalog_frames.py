"""Fresh synthetic paper crops only. No app, driver or native images."""
from copy import deepcopy
from dataclasses import replace
from io import BytesIO
from pathlib import Path
import plistlib
import sys
import unittest

from PIL import Image, ImageDraw

sys.path.insert(0, str(Path(__file__).resolve().parent))
from catalog_frames import Frame, Reading, SIZE, Visit, classify


def crop(kind):
    if kind not in {"root", "blank", "neighbor", "shift", "transparent", "blue", "orange",
                    "clipped", "broken", "duplicate", "rotated"}:
        raise ValueError("unknown fixture")
    # Independent high-resolution strokes give the detector antialiased input.
    image = Image.new("RGB", (360, 320), "white")
    draw = ImageDraw.Draw(image)
    if kind == "transparent":
        image = image.convert("RGBA")
        draw = ImageDraw.Draw(image)
    color = {"blue": "navy", "orange": "#ffa500"}.get(kind, "#af3028")
    if kind == "neighbor":
        draw.rectangle((50, 50, 290, 274), outline=color, width=12)
        draw.line((50, 50, 290, 274), fill=color, width=10)
    elif kind != "blank":
        dx = 4 if kind == "shift" else 0
        draw.line([(44+dx, 264), (180+dx, 48), (316+dx, 264), (44+dx, 264)], fill=color, width=10)
        if kind == "clipped":
            draw.rectangle((0, 0, 359, 69), fill="white")
        if kind == "broken":
            draw.line((0, 157, 359, 157), fill="white", width=5)
        if kind == "transparent":
            image.putalpha(0)
        if kind == "duplicate":
            draw.polygon([(68, 264), (204, 48), (340, 264)], outline=color, width=10)
    output = BytesIO()
    image.resize((160, 180) if kind == "rotated" else SIZE, Image.Resampling.LANCZOS).save(output, format="PNG")
    return output.getvalue()


class TestFrames(unittest.TestCase):
    def setUp(self):
        self.owner = Visit("root", "one", "A1", 0, b"synthetic mark")
        self.state = dict(ready=True, active="one", canvasMounted=True, visibleStrokeCount=1,
                          dirty=False, failed=False, error="", pages=[dict(id="one")], catalog=dict(
                              protocol="folio-catalog/1", book="root", recent="root", visit="A1",
                              items=[dict(id="root", kind="notebook", pageIDs=["one"])],
                              revision="0", edit="", positions=[
                                  dict(notebookID="root", pageID="one", reachable=True)]))
        self.disk = dict(id="one", format=1, revision=0, ink=self.owner.ink)
        self.reading = Reading(self.state, plistlib.dumps(self.disk, fmt=plistlib.FMT_BINARY))

    def series(self, *kinds):
        return [Frame(i, 10*i, 10*i+5, self.reading, crop(kind), self.reading)
                for i, kind in enumerate(kinds, 1)]

    def test_sequence_keeps_the_first_failure(self):
        for expected, kinds in [
            ("single-blank", ["blank"]), ("single-visible", ["root"]),
            ("repeated-blank", ["blank", "blank", "blank"]),
            ("visible-pair", ["root", "root"]), ("visible-pair", ["shift", "root"]),
            ("late-visible", ["blank", "root", "root"]),
            ("unstable", ["blank", "root"]), ("unstable", ["root", "root", "blank"]),
            ("unstable", ["root", "blank", "root", "root"]),
        ]:
            with self.subTest(kinds=kinds):
                self.assertEqual(classify(self.owner, self.series(*kinds)), expected)

    def test_shape_and_color(self):
        for kind in ("blue", "orange", "neighbor", "duplicate", "clipped", "broken"):
            with self.subTest(kind=kind):
                self.assertEqual(classify(self.owner, self.series(kind, "root", "root")), "wrong-mark")

    def test_invalid_crop(self):
        for kind in ("transparent", "rotated"):
            with self.assertRaises(ValueError):
                classify(self.owner, self.series("root", kind))

    def test_unknown_fixture(self):
        with self.assertRaises(ValueError):
            crop("misspelled")

    def test_animation_is_not_a_still(self):
        a, b = self.series("root", "root")
        animation = BytesIO()
        with Image.open(BytesIO(b.png)) as first, Image.open(BytesIO(crop("blank"))) as last:
            first.save(animation, format="PNG", save_all=True, append_images=[last], duration=[10, 1000])
        with self.assertRaises(ValueError):
            classify(self.owner, [a, replace(b, png=animation.getvalue())])

    def test_empty_identity(self):
        self.state["catalog"]["visit"] = " "
        with self.assertRaises(ValueError):
            classify(replace(self.owner, visit=" "), self.series("root", "root"))

    def test_missing_or_contradictory_membership(self):
        a, b = self.series("root", "root")
        for ids, cards in [([], []), (["other"], ["other"]), (["one"], ["other"]),
                           (["one", "one"], ["one", "one"]), (["one", "two"], ["two", "one"])]:
            with self.subTest(ids=ids, cards=cards):
                state = deepcopy(self.state)
                state["catalog"]["items"][0]["pageIDs"] = ids
                state["pages"] = [dict(id=page) for page in cards]
                wrong = Reading(state, self.reading.stored_page)
                with self.assertRaises(ValueError):
                    classify(self.owner, [a, replace(b, after=wrong)])

    def test_same_title_independent_notebooks(self):
        catalog = self.state["catalog"]
        catalog["items"][0]["title"] = "Sketch"
        other = dict(id="studio", kind="notebook", title="Sketch", pageIDs=["two"])
        catalog["items"].insert(0, other)
        catalog["positions"].insert(0, dict(notebookID="studio", pageID="two", reachable=True))
        self.assertEqual(classify(self.owner, self.series("root", "root")), "visible-pair")
        other["pageIDs"].append("one")
        with self.assertRaises(ValueError):
            classify(self.owner, self.series("root", "root"))

    def test_independent_requests(self):
        a, b = self.series("root", "root")
        for frames in ([], [a, a], [a, replace(b, number=3)], [a, replace(b, start=a.end)]):
            with self.assertRaises(ValueError):
                classify(self.owner, frames)

    def test_bracket(self):
        a, b = self.series("root", "root")
        wrong = []
        for key, value in [("book", "other"), ("visit", "A2"), ("recent", "other"),
                           ("revision", "1"), ("edit", "pending"), ("positions", []),
                           ("positions", self.state["catalog"]["positions"] * 2),
                           ("items", []), ("items", self.state["catalog"]["items"] * 2),
                           ("items", [dict(id="root", kind="folder", pageIDs=["one"])])]:
            state = deepcopy(self.state)
            state["catalog"][key] = value
            wrong.append(Reading(state, self.reading.stored_page))
        offline = deepcopy(self.state)
        offline["catalog"]["positions"][0]["reachable"] = False
        wrong.append(Reading(offline, self.reading.stored_page))
        for key, value in [("active", "other"), ("dirty", True), ("failed", True),
                           ("canvasMounted", "false"), ("canvasMounted", False), ("visibleStrokeCount", True)]:
            wrong.append(Reading(self.state | {key: value}, self.reading.stored_page))
        for key, value in [("ink", b"synthetic marK"), ("revision", 1), ("id", "two")]:
            wrong.append(Reading(self.state, plistlib.dumps(self.disk | {key: value})))
        for bad in wrong:
            for side in ("before", "after"):
                with self.assertRaises(ValueError):
                    classify(self.owner, [a, replace(b, **{side: bad})])


if __name__ == "__main__":
    unittest.main()
