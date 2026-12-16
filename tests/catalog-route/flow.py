"""Real Exact Contract entry and TS bridge. Scripted replies only, no native canvas or disk saves."""
import json
import os
import time
from playwright.sync_api import expect, sync_playwright

A, B, F, A1, B1, B2, EDIT = [f"11111111-1111-4111-8111-{i:012d}" for i in range(1, 8)]
TITLE = "Field notes"
PROTOCOL = "folio-catalog/1"


def state(number, book="", page="", *, created=False, existing=False, recent=None, at=B2, failed=False, saved=False):
    items, positions = [], []
    if created:
        items.append(dict(id=A, title=TITLE, parentID=None, kind="notebook", pageIDs=[]))
    else:
        if number > 0:
            items.append(dict(id=A, title=TITLE, parentID=None, kind="notebook", pageIDs=[A1]))
            positions.append(dict(notebookID=A, pageID=A1, reachable=True))
    if existing:
        items += [dict(id=F, title="Studio", parentID=None, kind="folder", pageIDs=[]),
                  dict(id=B, title=TITLE, parentID=F, kind="notebook", pageIDs=[B1, B2])]
        positions.append(dict(notebookID=B, pageID=at, reachable=True))
    visit = f"99999999-0000-4000-8000-{number:012d}"
    ids = next((i["pageIDs"] for i in items if i["id"] == book), [])
    catalog = dict(protocol=PROTOCOL, visit=visit, book=book, positions=positions, items=items,
                   firstPage=dict(notebookID=A, pageID=None) if created else None,
                   recent=recent, canCreate=True, edit=EDIT if failed else "", revision="1" if saved else "0")
    return dict(catalog=catalog, ready=bool(book), canvasMounted=bool(book), visibleStrokeCount=int(saved or failed),
                pages=[dict(id=pid, title=f"Page {i}") for i, pid in enumerate(ids, 1)], active=page,
                error="", dirty=failed, failed=failed, canUndo=False, canRedo=False,
                tool=dict(color="#23272c", width=3.35, custom=[], recents=[]))


class Script:
    def __init__(self, initial):
        self.live = initial
        self.next = None
        self.held = None
        self.requests = []
        self.default_fallback = None
        self.next_current = None

    def expect(self, action, target, destination, folder, result, fault=""):
        assert not self.next
        self.next = (action, target, destination, folder, result, fault)

    def respond(self, route):
        req = route.request.post_data_json
        op = req["op"]
        self.requests.append(req)
        if op == "state":
            return route.fulfill(json=self.default_fallback or self.live)
        assert req["protocol"] == PROTOCOL
        if op == "catalogState":
            assert req["visit"] == self.live["catalog"]["visit"]
            observed = self.live
            if req["phase"] == "current" and self.next_current:
                observed, self.next_current = self.next_current, None
            return route.fulfill(json=dict(phase=req["phase"], serial=req["serial"], state=observed))
        assert op == "catalogAction" and self.next, req
        action, target, destination, folder, result, fault = self.next
        self.next = None
        prior = self.live["catalog"]
        assert req == dict(op=op, protocol=PROTOCOL, fromVisit=prior["visit"], serial=req["serial"],
                           action=action, book=prior["book"], page=self.live["active"], target=target,
                           destination=destination, folder=folder, title=TITLE if action == "createNotebook" else "",
                           edit=prior["edit"], revision=prior["revision"]), req
        if fault == "delay":
            self.held = route
            return
        if fault == "refuse":
            return route.fulfill(json=dict(ok=False))
        ack = dict(ok=True, serial=req["serial"], fromVisit=req["fromVisit"], action=action,
                   toVisit=result["catalog"]["visit"], book=result["catalog"]["book"], page=result["active"],
                   savedEdit=prior["edit"], revision=result["catalog"]["revision"])
        if fault == "stale":
            ack["serial"] -= 1
        elif fault == "foreign":
            ack["book"] = B if target == A else A
        else:
            self.live = result
        route.fulfill(json=ack)


def run(port, out, record=False):
    origin = f"http://127.0.0.1:{port}"
    out.mkdir(exist_ok=True)
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=os.environ["CHROME"], headless=True,
                                     args=["--no-sandbox", "--disable-dev-shm-usage"])
        script = Script(state(0))
        video = dict(record_video_dir=out, record_video_size=dict(width=774, height=1032)) if record else {}
        context = browser.new_context(viewport=dict(width=1032, height=1376), color_scheme="light", **video)
        page = context.new_page()
        page.set_default_timeout(12000)
        errors = []
        page.on("pageerror", lambda e: errors.append(str(e)[:160]))
        # There is deliberately no web implementation for the iOS-only folio-ink module.
        page.on("response", lambda r: errors.append(r.url) if r.status >= 400 and
                not (r.status == 404 and r.url.split("?")[0].endswith("/modules/index.js")) else None)
        page.route(origin + "/__fixture", script.respond)
        get = page.get_by_test_id
        def snap(label):
            page.screenshot(path=out / (label + ".png"))
            if record:
                page.wait_for_timeout(850)
        def settle():
            reply = page.evaluate("() => globalThis.exact.agentSettled({op:'clock', settle:true})")
            assert reply.get("settled") is True, reply
        def click(id):
            get(id).click()
            settle()
        try:
            page.goto(origin + '/?agent=1&platform=ios')
            get("library-empty").wait_for()
            expect(get("library-add")).to_have_count(0)
            snap("01-library")
            click("begin-notebook")
            get("notebook-title").fill(TITLE)
            script.expect("createNotebook", "", "", "", state(1, created=True))
            click("create-notebook")
            get("library-open-"+A).wait_for()
            snap("02-offer")
            script.expect("openFirstPage", A, "", "", state(2, A, A1, recent=A))
            click("library-open-"+A)
            get("return-library").wait_for()
            snap("03-writer")
            def writer(book, selected, visit):
                get("catalog-ink").wait_for()
                assert not script.next
                data = page.evaluate("()=>globalThis.exact.agentSettled({op:'state'})")
                current = data["resources"]["writing"]
                props = json.loads(get("catalog-ink").get_attribute("data-nativeviewprops"))
                assert props["notebookId"] == book and props["pageId"] == selected
                assert props["visitId"] == state(visit)["catalog"]["visit"] and props["inkTool"] == "pen"
                assert current["catalog"]["book"] == book and current["active"] == selected
                assert current["catalog"]["visit"] == state(visit)["catalog"]["visit"]
                expect(get("new-page")).to_have_count(0)
                for tool in ("pen", "eraser", "undo", "redo", "pen-palette-toggle", "pen-width-toggle"):
                    expect(get(tool)).to_be_disabled()
                assert get("writer-palette").locator("button:enabled").count() == 0
                return current

            writer(A, A1, 2)
            paper = get("catalog-ink").element_handle()
            # An unsaved edit appears between the last render and departure.
            size = len(script.requests)
            script.live = state(2, A, A1, recent=A, failed=True)
            click("return-library")
            expect(get("route-error")).to_be_visible()
            expect(get("return-library")).to_be_disabled()
            expect(get("pages")).to_be_disabled()
            expect(get("retry-save")).to_be_enabled()
            assert not [r for r in script.requests[size:] if r["op"] == "catalogAction"]
            assert writer(A, A1, 2)["dirty"]
            for fault in ["refuse", ""]:
                script.expect("retry", A, A1, "", state(2, A, A1, recent=A, saved=True), fault)
                click("retry-save")
                result = writer(A, A1, 2)
                assert paper.evaluate("n => n.isConnected"), "Retry replaced the active view"
                if fault:
                    assert result["failed"] and result["dirty"]
                    expect(get("retry-save")).to_be_enabled()
                    snap("04-refused")
                else:
                    assert not result["dirty"] and result["catalog"]["revision"] == "1"
                    expect(get("return-library")).to_be_enabled()
                    expect(get("retry-save")).to_have_count(0)
            script.expect("returnToLibrary", "", "", "", state(3, recent=A))
            click("return-library")
            expect(get("continue-target")).to_have_text(TITLE + " · Page 1")
            print("PASS fresh create, offered page, pending edit blocks departure, refusal and matching Retry", flush=True)

            # Start a fresh Exact page. The receiver supplies two books with the same title.
            script.live = state(4, existing=True, recent=A)
            page.reload()
            get("library-open-"+F).wait_for()
            script.expect("openNotebook", A, A1, "", state(5, A, A1, existing=True, recent=A), "delay")
            get("library-open-"+A).click()
            deadline = time.monotonic() + 10
            while not script.held and time.monotonic() < deadline:
                page.wait_for_timeout(25)
            assert script.held
            get("library-open-"+F).press("Enter")
            expect(get("library-title")).to_have_text("Library")
            expect(get("library-open-"+F)).to_be_focused()
            # The old host shape is valid only at startup. A refused catalog
            # open must never refresh into an unrelated default notebook.
            script.default_fallback = state(5, B, B2, existing=True, recent=B)
            del script.default_fallback["catalog"]
            start = len(script.requests)
            script.held.fulfill(json=dict(ok=False))
            settle()
            expect(get("route-error")).to_be_visible()
            expect(get("library-title")).to_have_text("Library")
            expect(get("folio-ink")).to_have_count(0)
            expect(get("new-page")).to_have_count(0)
            snap("first-refusal")
            assert not [r for r in script.requests[start:] if r["op"] == "state"]
            script.default_fallback = None
            get("library-open-"+F).press("Enter")
            settle()
            expect(get("library-back")).to_be_focused()
            get("library-back").press("Enter")
            settle()
            expect(get("library-open-"+F)).to_be_focused()
            click("library-open-"+F)
            expect(get("library-title")).to_have_text("Studio")
            for fault in ["stale", "foreign", ""]:
                script.expect("openNotebook", B, B2, F, state(5, B, B2, existing=True, recent=B), fault)
                click("library-open-"+B)
                if fault:
                    expect(get("route-error")).to_be_visible()
                    expect(get("library-title")).to_have_text("Studio")
                    expect(get("catalog-ink")).to_have_count(0)
                    assert not script.next
            writer(B, B2, 5)
            expect(get("route-error")).to_have_count(0)
            click("pages")
            expect(get("pages-organizer")).to_be_visible()
            expect(get("tile-"+B2)).to_have_attribute("aria-current", "page")
            expect(get("tile-"+A1)).to_have_count(0)
            for forbidden in ["plus", "add", "import", "select", "export", "delete", "new-page"]:
                expect(get(forbidden)).to_have_count(0)
            snap("05-organizer")
            for fault in ["stale", ""]:
                script.expect("openPage", B, B1, F, state(6, B, B1, existing=True, recent=B, at=B1), fault)
                get("tile-"+B1).press("Enter")
                settle()
                if fault:
                    writer(B, B2, 5)
                    expect(get("tile-"+B2)).to_have_attribute("aria-current", "page")
                    expect(get("route-error")).to_be_visible()
            writer(B, B1, 6)
            expect(get("tile-"+B2)).to_have_count(0)
            script.expect("returnToLibrary", "", "", F, state(7, existing=True, recent=B, at=B1))
            click("return-library")
            expect(get("library-title")).to_have_text("Studio")
            snap("06-return")
            click("library-back")
            expect(get("continue-label")).to_have_text("Continue in Studio")
            expect(get("continue-target")).to_have_text(TITLE + " · Page 1")
            snap("07-continue")
            print("PASS pending browse refused, keyboard round trip, wrong owner and serial, Page 2 to Page 1, exact origin", flush=True)
            script.live = state(8, existing=True, recent=B, at=B1)
            page.reload()
            get("library-continue").wait_for()
            script.expect("openNotebook", B, B1, "", state(9, B, B1, existing=True, recent=B, at=B1))
            click("library-continue")
            writer(B, B1, 9)
            script.expect("returnToLibrary", "", "", "", state(10, existing=True, recent=B, at=B1))
            click("return-library")
            expect(get("library-back")).to_have_count(0)
            script.expect("openNotebook", A, A1, "", state(11, A, A1, existing=True, recent=A, at=B1, saved=True))
            click("library-open-"+A)
            assert writer(A, A1, 11)["visibleStrokeCount"] == 1
            print("PASS fresh browser reload, Continue to Studio and independent root notebook, scripted count only")
            script.live = state(12, existing=True, recent=A)
            long_title = "LongNotebookTitle" * 7
            script.live["catalog"]["items"][0]["title"] = long_title
            page.set_viewport_size(dict(width=320, height=667))
            page.reload()
            expect(get("library-name-"+A)).to_have_text(long_title)
            assert get("library-name-"+A).evaluate("n => n.scrollWidth <= n.clientWidth + 1")
            assert get("library").evaluate("n => n.scrollWidth <= n.clientWidth + 1")
            snap("08-compact")
            page.set_viewport_size(dict(width=1032, height=1376))
            script.live = state(13, recent=A)
            page.reload()
            get("library-continue").wait_for()
            pending = state(14, A, A1, recent=A)
            pending["canvasMounted"] = False
            script.expect("openNotebook", A, A1, "", pending)
            click("library-continue")
            writer(A, A1, 14)
            expect(get("pending-canvas")).to_be_visible()
            expect(get("pages")).to_be_disabled()
            expect(get("return-library")).to_be_disabled()
            snap("09-pending")
            print("PASS unconfirmed canvas visibly pending, no navigation or tool changes")
            script.live = state(15, existing=True, recent=A)
            page.reload()
            get("library-continue").wait_for()
            script.expect("openNotebook", A, A1, "", state(16, A, A1, existing=True, recent=A))
            # Only the last read changes. The neighboring page still exists.
            script.next_current = state(16, A, A1, existing=True, recent=A, at=B1)
            click("library-continue")
            expect(get("route-error")).to_be_visible()
            expect(get("folio-ink")).to_have_count(0)
            expect(get("new-page")).to_have_count(0)
            assert script.next_current is None
            snap("changed-current")
            click("retry-load")
            result = writer(A, A1, 16)
            assert result["catalog"]["positions"][1]["pageID"] == B2
            expect(get("route-error")).to_have_count(0)
            print("PASS first refusal cannot downgrade to legacy, changed neighbor on current read refused and recovered")
            assert not errors, errors
            print("PASS compact title wraps, no horizontal overflow. Synthetic replies, no native canvas or storage.")
        except Exception:
            print("RUNNER",str(page.evaluate("()=>globalThis.exact.agentSettled({op:'state'})"))[:960])
            print("DOM",page.locator('body').inner_text()[:500])
            snap("failed")
            raise
        finally:
            context.close()
            if record:
                page.video.save_as(out / "linux-exact.webm")
                page.video.delete()
            browser.close()
