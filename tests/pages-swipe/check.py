"""Exercise touch swipes and clicked controls against the synthetic Pages adapter."""
import os
import subprocess
import sys
from playwright.sync_api import expect, sync_playwright

if not __debug__:
    raise RuntimeError("Enable Python assertions for this check")
url = "http://127.0.0.1:8921"


def verify(page):
    errors = []
    page.on("pageerror", lambda error: errors.append(str(error)))
    page.goto(url)
    get = page.get_by_test_id
    expect(get("paper")).to_be_visible()
    session = page.context.new_cdp_session(page)

    def state():
        return page.evaluate("""async () => (await fetch('/edit', {
            method:'POST', headers:{'Content-Type':'application/json'},
            body:JSON.stringify({op:'state'})
        })).json()""")

    def swipe():
        box = get("paper").bounding_box()
        for i in range(9):
            point = {"x": box["x"] + 490 - i * 42, "y": box["y"] + 220}
            session.send("Input.dispatchTouchEvent", {
                "type": "touchMove" if i else "touchStart", "touchPoints": [point]
            })
            page.wait_for_timeout(24)
        session.send("Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []})

    original = state()["pages"]

    def check(receipt, count=2):
        expect(get("receipt")).to_contain_text(receipt)
        expect(get("pages")).to_contain_text(f"Page {count}")
        expect(get("count")).to_have_text(f"{count} pages · {count - 2} created")
        value = state()
        pages = value["pages"]
        assert pages[:2] == original and len(pages) == count
        assert len({p["id"] for p in pages}) == count and value["active"] == pages[-1]["id"]
        assert value["visibleStrokeCount"] == (1 if count == 2 else 0)
        print("PASS", count, value["receipt"])
        return value

    assert check("draft")["dirty"]
    swipe()
    assert check("Save held")["held"]
    expect(get("saving")).to_be_visible()
    swipe()
    assert check("Swipe blocked")["held"]
    get("refuse").click()
    assert check("Save refused")["failed"]
    swipe()
    assert check("Swipe blocked")["failed"]
    get("retry-save").click()
    saved = check("Retry saved")
    assert not saved["dirty"] and not saved["failed"]
    get("zoom").click()
    zoom = check("2× zoom")
    before = get("paper").screenshot()
    swipe()
    pan = check("Panned")
    assert zoom["zoom"] == pan["zoom"] == 2 and pan["panX"] > zoom["panX"]
    assert get("paper").screenshot() != before
    get("fit").click()
    assert check("Fitted")["zoom"] == 1
    swipe()
    third = check("Created one blank", 3)
    get("duplicate").click()
    assert check("Duplicate release ignored", 3)["pages"] == third["pages"]
    get("pages").click()
    expect(get("page-list").get_by_role("button")).to_have_count(3)
    assert not errors, errors
    print("PASS Pages lists three entries")


with sync_playwright() as pw:
    browser = pw.chromium.launch(executable_path=os.getenv("CHROME", "/usr/bin/chromium"))
    server = subprocess.Popen([sys.executable, "-B", sys.argv[1], sys.argv[2], "8921"],
                              stdout=subprocess.PIPE, text=True)
    try:
        assert url in server.stdout.readline()
        verify(browser.new_page(viewport={"width": 1024, "height": 800},
                                has_touch=True, color_scheme="light"))
    finally:
        server.terminate()
        server.wait()
        browser.close()
