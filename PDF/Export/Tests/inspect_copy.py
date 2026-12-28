"""Independent output oracle: no access to app packets, Swift or compositor."""
from io import BytesIO
from pathlib import Path
import subprocess
import sys
import tempfile

from PIL import Image, ImageChops
import pymupdf


def render(path, number):
    data = subprocess.check_output(["pdftoppm", "-cropbox", "-singlefile", "-r", "72",
                                    "-f", str(number), "-png", str(path)])
    return data, Image.open(BytesIO(data)).convert("RGB")


def check(source, copy, indices=(0, 1)):
    images = []
    with pymupdf.open(copy) as doc:
        assert len(doc) == len(indices), "page count"
        for output, index in enumerate(indices):
            size = ((280, 380), (420, 310))[index]
            page, number = doc[output], str(output + 1)
            assert page.rotation == 0 and tuple(page.rect) == (0, 0, *size), "geometry"
            text = "Workshop pages / " + str(index + 1)
            assert page.get_text().strip() == text and page.search_for(text), "source"
            assert subprocess.check_output(["pdftotext", "-f", number, "-l", number,
                                            str(copy), "-"]).decode().strip() == text, "text"
            _, before = render(source, index + 1)
            png, after = render(copy, number)
            assert before.size == after.size == size, "paper"
            change = ImageChops.difference(before, after).getbbox()
            if index == 0:
                assert change is None, "neighbor"
            else:
                # Exactly 81 x 4 red pixels, including both end points. No
                # blue Algebra mark, stray geometry or change anywhere else.
                assert change == (244, 227, 325, 231), "extent"
                assert before.crop(change).getcolors() == [(324, (255, 255, 255))], "background"
                assert after.crop(change).getcolors() == [(324, (177, 40, 40))], "ink"
            images.append(png)
    return images


def main(out):
    assert (out / "store/.synthetic-test").is_file()
    source, copy = out / "Second.pdf", out / "Files/Annotated.pdf"
    for index in range(2):
        check(source, out / f"Selected-{index+1}.pdf", (index,))
    print("PASS single-page copies retain original text, paper, rotation and exact mark isolation")
    for i, data in enumerate(check(source, copy), start=1):
        (out / f"export-page-{i}.png").write_bytes(data)
    print("PASS independent two-page geometry, selectable Studio text, pixel-identical page 1, only red 81x4 on page 2")
    # Deliberately modify fresh, throwaway copies, never the accepted PDF.
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        for reason, (page, rect, color) in {
            "extent": (1, (65, 59, 107, 63), (0, 0, 1)),
            "neighbor": (0, (52, 210, 87, 214), (1, 0, 0)),
            "ink": (1, (244, 227, 325, 231), (0, 0, 1)),
        }.items():
            path = Path(tmp) / (reason + ".pdf")
            with pymupdf.open(copy) as doc:
                doc[page].draw_rect(rect, color=None, fill=color)
                doc.save(path)
            try:
                check(source, path)
            except AssertionError as error:
                assert str(error) == reason, (error, reason)
            else:
                raise AssertionError("Accepted incorrect " + reason)
    print("PASS output checker rejects foreign ink, marked neighbor and wrong color")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
