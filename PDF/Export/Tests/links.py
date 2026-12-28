"""Offline Linux compositor regression. Run python3 -B PDF/Export/Tests/links.py."""
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

import pymupdf


URL = "https://example.com/folio-fixture"


def linked_pdf():
    with pymupdf.open() as doc:
        for label in ("Sheet A", "Private omitted B"):
            doc.new_page(width=350, height=440).insert_text((30, 50), label, fontsize=20)
        page = doc[0]
        page.insert_text((30, 100), "Next sheet")
        page.insert_text((30, 150), "External reference")
        page.insert_link({"kind": pymupdf.LINK_GOTO, "from": pymupdf.Rect(25, 84, 145, 110),
                          "page": 1, "to": pymupdf.Point(0, 0)})
        page.insert_link({"kind": pymupdf.LINK_URI, "from": pymupdf.Rect(25, 134, 165, 160), "uri": URL})
        return doc.tobytes()


def check(source, output, order):
    with pymupdf.open(source) as original, pymupdf.open(output) as copy:
        links = original[0].get_links()
        assert len(links) == 2 and links[0]["page"] == 1 and links[1]["uri"] == URL
        assert len(copy) == len(order)
        for page, index in zip(copy, order):
            assert not page.get_links(), "source link retained"
            assert page.get_text() == original[index].get_text()
            assert page.get_pixmap().samples == original[index].get_pixmap().samples
        # A dangling GoTo can pull a complete omitted page into the file even
        # when it isn't reachable by walking the output's page tree.
        pages = set()
        for ref in range(1, copy.xref_length()):
            if copy.xref_get_key(ref, "Type")[1] == "/Page":
                pages.add(ref)
            assert copy.xref_get_key(ref, "Subtype")[1] != "/Link"
            if copy.xref_is_stream(ref) and 1 not in order:
                stream = copy.xref_stream(ref)
                assert b"Private omitted B" not in stream
                assert b"Private omitted B".hex().encode() not in stream.lower()
        assert pages == {p.xref for p in copy}
        assert URL.encode() not in output.read_bytes()


def main():
    with TemporaryDirectory() as root:
        source = Path(root) / "source.pdf"
        data = linked_pdf()
        source.write_bytes(data)
        for name, order in (("only-A", [0]), ("both", [0, 1])):
            output = Path(root) / (name + ".pdf")
            layers = [dict(sourceIndex=i, size=[350, 440], matrix=[1, 0, 0, 1, 0, 0], marks=[])
                      for i in order]
            subprocess.run([sys.executable, "-B", str(Path(__file__).with_name("compose.py")),
                            str(output), json.dumps(layers)], input=source.read_bytes(), check=True)
            assert source.read_bytes() == data
            check(source, output, order)
    print("PASS source links intact, copies visual only, omitted B absent, output text and pixels preserved")


if __name__ == "__main__":
    main()
