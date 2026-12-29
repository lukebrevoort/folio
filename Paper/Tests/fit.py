"""Current-canvas Fit refusal checks on a disposable Linux writer."""
from pathlib import Path
from tempfile import TemporaryDirectory
import sys

sys.path.insert(0, str(Path("PDF/Integration/Tests").resolve()))
from module import Writer, snapshot


def check(w, root):
    page = w.mount([])
    assert "fitTicket" not in page
    def ticket():
        return w.send(op="state", fitPage=True)["fitTicket"]

    def grant():
        t = ticket()
        assert t
        return dict(op="fitPage", ticket=t, page=page["active"], book=page["book"],
                    visit=page["visit"], revision=page["revision"])

    def vp(**fields):
        return w.send(fixture="viewport", **fields)

    assert not ticket()
    fitted = vp()
    zoom = vp(zoom=2.5, x=21, y=32)
    before = snapshot(root)
    for phase in ("pan", "zoom", "decelerate", "draw"):
        packet = grant()
        assert w.send(fixture="fitContact", phase=phase)["ok"]
        assert not w.send(**packet)["ok"] and not ticket()
        assert w.send(fixture="fitContact", phase="idle")["ok"]
        assert not w.send(**packet)["ok"] and vp() == zoom
    packet = grant()
    for field in ("page", "book", "visit", "revision", "ticket"):
        assert not w.send(**(packet | {field: "wrong"}))["ok"]
    assert not w.send(**packet, extra="")["ok"]
    assert ticket() == packet["ticket"]
    vp(x=25, y=32)
    assert vp(x=21, y=32) == zoom
    assert not w.send(**packet)["ok"]
    held = grant()
    w.send(fixture="detach")
    w.mount([])
    vp(zoom=2.5, x=21, y=32)
    assert not w.send(**held)["ok"]
    good = grant()
    assert w.send(**good) == dict(ok=True, error="", receipt=good)
    assert vp() == fitted and not ticket()
    vp(zoom=2.5, x=21, y=32)
    assert not w.send(**good)["ok"] and vp() == zoom
    assert snapshot(root) == before
    print("PASS motion, contact, malformed, stale transform, remount, replay and no writes")
    held = grant()
    live, away = root / "folio-pages", root / "offline"
    live.rename(away)
    try:
        live.write_text("test obstruction")
        assert w.send(fixture="stroke", value=17)["ok"]
        failed = w.state()
        assert failed["failed"] and failed["dirty"] and not ticket()
        assert not w.send(**held)["ok"] and vp() == zoom
    finally:
        live.rename(root / "obstruction")
        away.rename(live)
    assert w.action("retry", failed)
    assert not w.send(**held)["ok"] and vp() == zoom
    print("PASS dirty save and stale pre-retry Fit refused")


if __name__ == "__main__":
    with TemporaryDirectory() as folder:
        root = Path(folder)
        (root / ".synthetic-test").touch()
        w = Writer(sys.argv[1], root)
        try:
            check(w, root)
        finally:
            w.stop()
