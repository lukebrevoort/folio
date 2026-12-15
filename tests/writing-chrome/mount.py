"""Compose in the test runner's throwaway copy. Never write to the checkout."""
from pathlib import Path
import sys

root = Path(sys.argv[1]).resolve()
assert root != Path(__file__).resolve().parents[2] and (root / "check").is_file()
toolbar = (root / "toolbar.contract").read_text()
toolbar = 'use InkHistory, ChromeCopy from "./writing-chrome.contract"\n\n' + toolbar
toolbar = toolbar.replace("    chooseWidth: action", """    chooseWidth: action
    words: ChromeCopy
    undoBlocked: bool
    redoBlocked: bool
    undo: action
    redo: action""", 1)
a = toolbar.index('      row role="group" aria-label="Favorite colors"')
b = toolbar.index('      row role="group" aria-label="Pen widths"')
c = toolbar.index('      column popover=', b)
header = toolbar[:a].replace('justify-content="center" flex-shrink=0',
                             'justify-content="flex-start" padding=8 box-sizing="border-box" flex-shrink=0', 1)
history = '      InkHistory(words=words, undoBlocked=undoBlocked, redoBlocked=redoBlocked, undo=undo, redo=redo)\n'
(root / "toolbar.contract").write_text(header + history + toolbar[b:c] + toolbar[a:b] + toolbar[c:])

app = (root / "app.contract").read_text()
app = 'use NotebookRail, ChromeCopy from "./writing-chrome.contract"\n' + app
app = app.replace('  action togglePages', '''  derive words = ChromeCopy(library="Library", pages="Pages", add="Add Page", undo="Undo", redo="Redo", history="Ink history", rtl=false, largeText=false)
  derive numberHere = writing.pages.map(p => p.id).indexOf(writing.active) + 1
  derive position = numberHere > 0 ? `${numberHere}/${writing.pages.length}` : ""

  action togglePages''')
a = app.index('        row gap=4 align-items="center" flex-wrap="wrap" padding=4 testId="page-controls"')
b = app.index('        if writing.ready\n          PaperToolbar', a)
zoom = app.find('          if writing.ready\n            WriterZoom', a, b)
rail = '''        row flex-wrap="wrap" align-items="center" background-color="light-dark(#eef3ef, #1c2926)"
          NotebookRail(words=words, position=position, pageName=`${words.pages} ${position} ${activeTitle}`, expanded=showingPages, hasLibrary=false, homeBlocked=true, pagesBlocked=(blocked or writing.failed), addBlocked=(blocked or writing.failed), home=run("libraryHome", writing.active), browse=togglePages, add=run("newPage", writing.active))
'''
if "disabled=(blocked or writing.failed or writing.dirty)" in app[a:b]:
    rail = rail.replace("pagesBlocked=(blocked or writing.failed)", "pagesBlocked=(blocked or writing.failed or writing.dirty)")
app = app[:a] + rail + app[zoom if zoom >= 0 else b:]
app = app.replace('chooseWidth=chooseWidth)', 'chooseWidth=chooseWidth, words=words, undoBlocked=(blocked or not writing.canUndo), redoBlocked=(blocked or not writing.canRedo), undo=run("undo", writing.active), redo=run("redo", writing.active))')
(root / "app.contract").write_text(app)
# Synthetic host variant only. Integration has no libraryHome operation yet.
demo = app.replace('hasLibrary=false, homeBlocked=true', 'hasLibrary=true, homeBlocked=(blocked or writing.dirty)')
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
(root / "rtl.contract").write_text(rtl.replace("rtl=false", "rtl=true").replace(
    'main testId="folio"', 'main direction="rtl" testId="folio"'))
(root / "large.contract").write_text(demo.replace("largeText=false", "largeText=true"))
