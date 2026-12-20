"""Drive the Exact browser through one test-owned catalog, across real receiver exits."""
import base64
from io import BytesIO
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
from urllib.parse import urlsplit

from PIL import Image, ImageChops
from playwright.sync_api import expect, sync_playwright

if not __debug__ or os.geteuid() == 0:
    raise RuntimeError("Run unprivileged with assertions enabled")
stage = Path(sys.argv[1]).resolve()
origin = "http://127.0.0.1:8941"


def run(pw, root):
    store = root / "CatalogDemo-v1"
    store.mkdir()
    studio, a, a1, a2, b, b1, b2 = subprocess.check_output([stage / "seed", store], text=True).split()
    library = store / "folio-library"
    target = library / b / (b2 + ".folio-page")
    history = library / "reading-positions.plist"
    history.write_bytes(plistlib.dumps(dict(format=1, recent=a, positions=[
        dict(book=a, page=a2), dict(book=b, page=b2)]), fmt=plistlib.FMT_BINARY))

    def disk():
        return {p: p.read_bytes() if p.is_file() else None for p in root.rglob("*")}

    initial = disk()
    marks = [
        dict(color="#23272c", points=[[100, 170], [180, 320], [260, 170]]),
        dict(color="#1e52ad", points=[[380, 170], [380, 320], [520, 320], [520, 170], [380, 170]]),
        dict(color="#ad3946", points=[[630, 320], [710, 170], [790, 320], [630, 320]]),
    ]
    for mark in marks:  # The final pointerup samples the release position again.
        mark["points"].append(mark["points"][-1])
    pids, visits = set(), set()
    assert len({a, a1, a2, b, b1, b2}) == 6
    neighbors = [library / book / (page + ".folio-page") for book, page in [(a, a1), (a, a2), (b, b1)]]
    assert len({initial[p] for p in neighbors}) == 3
    baseline = initial
    renders = {}

    for launch in range(3):
        packets, errors = [], []
        process = subprocess.Popen([stage / "receiver", root], stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, text=True)

        def exchange(q):
            process.stdin.write(json.dumps(q) + "\n")
            process.stdin.flush()
            return json.loads(process.stdout.readline())

        def intercept(route):
            request = route.request
            assert request.url.startswith(origin + "/"), request.url
            path = urlsplit(request.url).path
            if path != "/__fixture":
                asset = stage / "web" / (path.lstrip("/") or "index.html")
                assert asset.resolve().is_relative_to(stage / "web") and asset.is_file(), path
                return route.fulfill(path=asset)
            q = request.post_data_json
            if launch == 1 and q.get("test") == "attach":
                # Independent host controls before binding the cold browser's actual surface.
                before = disk()
                for wrong in (dict(book=a, page=a2), dict(page=b1), dict(visit=next(iter(visits)))):
                    assert exchange({**q, **wrong}) == {"refused": True}
                assert disk() == before
                print("PASS refused same-title book, adjacent page and expired visit without writes")
            refuse = q.get("test") == "save" and launch == 0 and sum(
                prior.get("test") == "save" for prior, _ in packets) == 1
            mode = stat.S_IMODE(target.parent.stat().st_mode)
            if refuse:
                target.parent.chmod(0o500)
            try:
                response = exchange(q)
            finally:
                if refuse:
                    target.parent.chmod(mode)
            packets.append((q, response))
            if refuse:
                assert response == {"refused": True}
                return route.fulfill(status=409)
            value = response["value"]
            if q.get("test") == "attach":
                value = dict(value, archive=base64.b64decode(value["archive"], validate=True).decode())
            return route.fulfill(json=value if isinstance(value, dict) else dict(value=value))

        try:
            assert json.loads(process.stdout.readline()) == {"startup": True}
            assert process.pid not in pids
            pids.add(process.pid)
            browser = pw.chromium.launch(executable_path=os.environ.get("CHROME") or shutil.which("chromium"))
            try:
                page = browser.new_page(viewport=dict(width=1040, height=784), color_scheme="light",
                                        service_workers="block")
                page.on("pageerror", lambda error: errors.append(str(error)))
                page.set_default_timeout(5500)
                page.route("**/*", intercept)
                page.goto(origin + "/?agent=1&platform=ios")
                get = page.get_by_test_id
                expect(get("continue-target")).to_have_text("Field notes · Page 2")
                expect(get("continue-label")).to_have_text("Continue in " + ("Studio" if launch else "Library"))
                page.screenshot(path=stage / f"{launch}-library.png")
                if not launch:
                    expect(get("library-open-" + a)).to_have_accessible_name("Open notebook Field notes")
                    get("library-open-" + studio).click()
                    expect(get("library-title")).to_have_text("Studio")
                    expect(get("library-open-" + b)).to_have_accessible_name("Open notebook Field notes")
                    page.screenshot(path=stage / "0-studio.png")
                    get("library-open-" + b).click()
                else:
                    get("library-continue").click()

                def settle():
                    page.evaluate("()=>exact.agentSettled({op:'clock', to:exact.clock.now+16})")
                    assert page.evaluate("()=>exact.agentSettled({op:'clock',settle:true})")["settled"]

                settle()
                expect(get("status")).to_have_text("Saved")
                confirmed = page.evaluate("()=>exact.agentSettled({op:'state'})")["slots"]["confirmed"]
                assert confirmed["catalog"]["book"] == b and confirmed["active"] == b2
                assert [p["id"] for p in confirmed["pages"]] == [b1, b2]
                visit = confirmed["catalog"]["visit"]
                assert visit not in visits
                visits.add(visit)
                assert [q for q, _ in packets if q.get("test") == "attach"] == [
                    dict(test="attach", book=b, page=b2, visit=visit)]
                opened, = [q for q, _ in packets if q.get("action") == "openNotebook"]
                assert (opened["target"], opened["destination"], opened["folder"]) == (b, b2, "" if launch else studio)
                if not launch:
                    positions = plistlib.loads(history.read_bytes())
                    assert positions["recent"] == b
                    assert positions["positions"] == [dict(book=a, page=a2), dict(book=b, page=b2)]
                    baseline = {**initial, history: history.read_bytes()}
                assert disk() == baseline, "Opening changed the archive or neighbors"
                frame = get("paper").bounding_box()
                assert frame["width"] == 1008 and frame["height"] == 674, frame

                def draw(i):
                    line = marks[i]
                    get("pen-favorite-" + line["color"][1:]).click()
                    for j, (x, y) in enumerate(line["points"][:-1]):
                        page.mouse.move(frame["x"] + x, frame["y"] + y)
                        if j == 0:
                            page.mouse.down()
                    expect(get("live")).to_be_visible()
                    page.mouse.up()
                    settle()

                def check(revision, pending=False):
                    expect(get("status")).to_have_text("Unsaved ink" if pending else "Saved")
                    expect(get("revision")).to_have_text(f"Revision {revision}")
                    value = plistlib.loads(target.read_bytes())
                    assert (value["id"], value["revision"]) == (b2, revision)
                    assert json.loads(value["ink"]) == marks[:revision], value["ink"]
                    count = revision + int(pending)
                    expect(get("ink").locator("polyline")).to_have_count(count)
                    image = Image.open(BytesIO(get("paper").screenshot())).convert("RGB")
                    # The current and cold surfaces may differ by a few rounding levels at edges.
                    diff = ImageChops.difference(image, renders.setdefault(count, image))
                    peak = max(high for _, high in diff.getextrema())
                    mass = sum(i * n for channel in diff.split() for i, n in enumerate(channel.histogram()))
                    assert peak <= 3 and mass <= 24, ("Changed paper", count, peak, mass)
                    status = "refused" if pending else "saved"
                    page.screenshot(path=stage / f"{launch}-r{revision}-{status}.png")
                    for i, mark in enumerate(marks):
                        x, y = mark["points"][0]
                        color = tuple(bytes.fromhex(mark["color"][1:]))
                        assert (image.getpixel((x, y)) == color) == (i < count), (i, image.getpixel((x,y)))
                        if i < count:
                            expected = " ".join(f"{x},{y}" for x, y in mark["points"])
                            expect(get(f"stroke-{i}")).to_have_attribute("points", expected)
                    assert disk() == {**baseline, target: target.read_bytes()}, "Unexpected file change"
                    assert not errors, errors

                if launch == 0:
                    check(0)
                    draw(0)
                    check(1)
                    before = disk()
                    draw(1)
                    check(1, pending=True)
                    assert disk() == before
                    expect(get("retry")).to_be_enabled()
                    get("retry").click()
                    settle()
                    check(2)
                    assert [r for q, r in packets if q.get("test") == "save"] == [
                        {"value": "1"}, {"refused": True}]
                    refused, = [q["edit"] for q, r in packets if r.get("refused")]
                    (retry, ack), = ((q, r["value"]) for q, r in packets if q.get("action") == "retry")
                    assert (retry["target"], retry["destination"], retry["fromVisit"]) == (b, b2, visit)
                    assert retry["edit"] == ack["savedEdit"] == refused
                    assert (ack["toVisit"], ack["revision"]) == (visit, "2")
                    print("PASS refused second save at revision 1, retained blue ink, exact Retry at revision 2")
                elif launch == 1:
                    check(2)
                    draw(2)
                    check(3)
                    print("PASS recovered both marks on disk and screen, added red ink at revision 3")
                else:
                    check(3)
                baseline = {**baseline, target: target.read_bytes()}
            finally:
                browser.close()
        finally:
            process.stdin.close()
            assert process.wait(timeout=8) == 0
        assert disk() == baseline, "Receiver exit changed the archive"
        print(f"PASS exit {launch + 1} pid {process.pid}, visit {visit}, Studio {b} Page 2 {b2}, "
              f"revision {plistlib.loads(baseline[target])['revision']}, three neighbors unchanged", flush=True)


with tempfile.TemporaryDirectory() as directory, sync_playwright() as playwright:
    run(playwright, Path(directory))
