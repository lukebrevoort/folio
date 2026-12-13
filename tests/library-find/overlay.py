"""Generate a private Library app entry point in the test scratch directory."""
from pathlib import Path
import sys

source = Path("tests/library/app.contract").read_text()
imports = '''use LibraryFind from "./find.contract"
use SearchRow from "./search.contract"
'''
state = '''
  state finding = true
  state query = ""
  state token = 1
  derive requestID = `r${token}`
  derive matches = [SearchRow(key="pin", title="Tide pools", detail="Pinned · Page 2 · Field notes", label="Open Tide pools, Pinned · Page 2 · Field notes"), SearchRow(key="recent", title="Coastal survey", detail="Recent · Page 1 · Field notes", label="Open Coastal survey, Recent · Page 1 · Field notes")].filter(item => scenario != "empty" and (query == "late" or query == "" or item.title.includes(query)))

  action search(value: string)
    query = value
    token = token + 1

  action mode
    if atLibrary
      finding = not finding
      token = token + 1

  action scale
    large = not large

  action setSave(status: string)
    saveStatus = status
    token = token + 1

  action lock
    saveStatus = settled ? "pending" : "settled"
    token = token + 1

  action route(id: string, key: string)
    if atLibrary and finding and id == requestID and matches.filter(item => item.key == key).length == 1
      overview = false
      blocked = none
      opened = some("936592E4-4ECE-4B97-880F-2466DDC6D789")
      page = some(key == "pin" ? "ED236735-B06F-47CA-89A9-370805EAAB4D" : "B7897238-692A-4996-A7CE-F717CDBA2238")
      dispatches = dispatches + 1

'''
start = source.index("        NotebookLibrary(")
end = source.index("\n", start)
mount = '''        if finding
          LibraryFind(query=query, requestID=requestID, replyID=(query == "late" ? "old" : requestID), rows=matches, settled=settled, large=large, edit=search, choose=route, browse=mode)
        else
          button "Find" press=mode testId="find" min-height=48
  ''' + source[start:end] + '''
        row
          button "Scale" press=scale testId="scale"
          button "Save" press=lock testId="lock"'''
app = imports + source[:start] + mount + source[end:]
app = app.replace("        for book in active", '''        row flex-wrap="wrap"
          for status in ["pending", "failed", "unknown", "settled"] key=status
            button status press=setSave(status) testId=status
        text `${positions.length}` testId="position-count"
        text saveStatus testId="save-state"
        for book in active''')
Path(sys.argv[1]).write_text(app.replace("  action setup", state + "  action setup"))
