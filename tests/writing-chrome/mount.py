"""Compose in the test runner's throwaway copy. Never write to the checkout."""
from pathlib import Path
import sys

root = Path(sys.argv[1]).resolve()
assert root != Path(__file__).resolve().parents[2] and (root / "check").is_file()
app = (root / "app.contract").read_text()
# Leave the actual entry intact. The design-study variants preview an
# optional Library and a page count instead of the active page title.
app = app.replace("title=activeTitle,", 'title="",')
# Synthetic host variant only. Integration has no libraryHome operation yet.
demo = app.replace('hasLibrary=false, homeBlocked=true', 'hasLibrary=true, homeBlocked=(blocked or writing.dirty)')
demo = demo.replace("home=refreshWriting", 'home=run("libraryHome", writing.active)')
(root / "demo.contract").write_text(demo)
(root / "blocked.contract").write_text(demo.replace("derive blocked = ", "derive blocked = true or "))
(root / "organizer.contract").write_text(demo.replace("pagesBlocked=(blocked or writing.failed)", "pagesBlocked=(blocked or writing.failed or writing.dirty)"))
def localized(labels):
    result = demo
    for old, new in zip(["Library", "Pages", "Add Page", "Undo", "Redo", "Ink history"], labels):
        result = result.replace(f'"{old}"', f'"{new}"')
    return result


(root / "italian.contract").write_text(localized(
    ["Libreria", "Pagine", "Aggiungi", "Annulla", "Ripeti", "Cronologia"]))
(root / "german.contract").write_text(localized(
    ["Bibliothek", "Seiten", "Seite hinzufügen", "Letzten Schritt zurücknehmen",
     "Letzten Schritt wiederherstellen", "Verlauf"]))
rtl = localized(["المكتبة", "الصفحات", "إضافة صفحة", "تراجع", "إعادة", "سجل الكتابة"])
(root / "rtl.contract").write_text(rtl.replace('rtl=(host.dir == "rtl")', "rtl=true").replace(
    'main testId="folio"', 'main direction="rtl" testId="folio"'))
(root / "large.contract").write_text(demo.replace("largeText=chromePreferences.accessibilityTextSize", "largeText=true"))
