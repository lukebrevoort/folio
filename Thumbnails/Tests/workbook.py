"""Generate a fresh, disposable 100-sheet PDF, with a different landmark per page."""
from pathlib import Path
import sys
import pymupdf

path = Path(sys.argv[1])
assert (path.parent / ".synthetic-test").is_file()
with pymupdf.open() as doc:
    for number in range(1, 101):
        sheet = doc.new_page(width=318, height=398)
        sheet.insert_text((36, 74), f"Sheet {number:03}", fontsize=37)
        sheet.draw_rect((12, 12, 46, 42), fill=(number / 255, 0.5, 0.2), color=None)
    doc.save(path, garbage=3, deflate=True)
