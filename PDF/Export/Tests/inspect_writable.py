"""Inspect Linux Files outputs with independent PDF readers and Poppler pixels."""
import json
from pathlib import Path
import sys

from PIL import ImageChops
import pymupdf

from inspect_copy import render

# Expected document coordinates and RGB from the synthetic writer inputs.
MARKS = (
    ((65, 59, 107, 63), (30, 82, 173)),
    ((244, 227, 325, 231), (177, 40, 40)),
    ((377, 342, 435, 346), (21, 131, 78)),
)


def check(path, order, size):
    images = []
    with pymupdf.open(path) as doc:
        assert len(doc) == len(order), "page count"
        for position, index in enumerate(order):
            page = doc[position]
            assert page.rotation == 0 and tuple(page.rect) == (0, 0, *size), "closed-tray geometry"
            _, image = render(path, position + 1)
            assert image.size == size, "raster orientation"
            box, rgb = MARKS[index]
            red, green, blue = image.split()
            ink = ImageChops.lighter(ImageChops.difference(red, green), ImageChops.difference(red, blue))
            assert ink.getbbox() == box, "wrong page, shifted, clipped or extra ink"
            assert image.crop(box).getcolors() == [(4 * (box[2] - box[0]), rgb)], "ink fill"
            # Check every rule and column in two clear strips. Allow the
            # rasterizer to place a sub-point stroke on either adjacent pixel.
            for axis, patterned in enumerate((index == 1, index != 2)):
                for offset in range(28, size[axis], 28):
                    def at(t):
                        return image.getpixel((t, 12) if axis == 0 else (12, t))[0]
                    assert at(offset - 12) == 255, "paper background"
                    assert (min(at(offset - 1), at(offset)) < 250) == patterned, "paper style"
            images.append(image.tobytes())
    return images


def main(out):
    assert (out / 'store/.synthetic-test').is_file()
    size = tuple(json.loads((out / 'writable.json').read_text())['size'])
    assert size[0] == 1024 and size[0] > size[1] > 350
    full = check(out / 'writable-full.pdf', (0, 1, 2), size)
    subset = check(out / 'writable-selected.pdf', (0, 2), size)
    assert subset == [full[0], full[2]], "selected pages differ from whole-book pixels"
    print("PASS Linux PDF geometry, ordered marks, ruled/grid/blank paper and pixel-identical subset", size)


if __name__ == '__main__':
    main(Path(sys.argv[1]))
