"""Verify Linux mixed copies against synthetic originals, independently of app packets."""
import json
from pathlib import Path
import sys

from PIL import ImageChops
import pymupdf

from inspect_copy import render


# Each sheet is checked against its own source, including the two overlays
# over Reference pages / 2. Coordinates are in visible, rotated page points.
RED = ((244, 227, 325, 231), (177, 40, 40))
EXTRA = ((85, 180, 138, 184), (83, 36, 140))
GOLD = ((90, 204, 152, 208), (191, 113, 4))
LEFT = ((65, 59, 107, 63), (30, 82, 173))
RIGHT = ((377, 342, 435, 346), (21, 131, 78))


def ordinary(image, grid):
    box, rgb = LEFT if grid else RIGHT
    red, green, blue = image.split()
    ink = ImageChops.lighter(ImageChops.difference(red, green), ImageChops.difference(red, blue))
    assert ink.getbbox() == box and image.crop(box).getcolors() == [(4 * (box[2] - box[0]), rgb)]
    for x, y in [(28, 12), (12, 28), (56, 12), (12, 56)]:
        assert (min(image.crop((x-1, y-1, x+1, y+1)).getextrema()[0]) < 250) == grid
    assert image.getpixel((12, 12)) == (255, 255, 255)


def check(out, name, order, size):
    reference, second = out / 'store/Lecture.pdf', out / 'mixed-B.pdf'
    sources = {
        1: (reference, 'Reference pages', 2, (RED, EXTRA)),
        2: (reference, 'Reference pages', 1, ()),
        3: (reference, 'Reference pages', 2, (RED,)),
        5: (second, 'Second lecture', 1, (GOLD,)),
        6: (second, 'Second lecture', 2, ()),
    }
    path = out / f'mixed-{name}.pdf'
    images = []
    with pymupdf.open(path) as doc:
        assert len(doc) == len(order), 'unexpected sheet count'
        for i, slot in enumerate(order):
            page = doc[i]
            _, image = render(path, i+1)
            assert page.rotation == 0 and tuple(page.rect) == (0, 0, *image.size)
            if slot in sources:
                source, title, number, marks = sources[slot]
                assert page.get_text().strip() == f'{title} / {number}', (name, slot, 'source')
                _, expected = render(source, number)
                assert image.size == expected.size == ((280, 380), (420, 310))[number-1]
                for box, color in marks:
                    assert expected.crop(box).getextrema() == ((255, 255),) * 3
                    expected.paste(color, box)
                delta = ImageChops.difference(expected, image).getbbox()
                assert delta is None, (name, slot, 'source or overlay pixels', delta)
            else:
                assert not page.get_text().strip() and image.size == size
                ordinary(image, slot == 0)
            images.append(image.tobytes())
    return images


def main(out):
    assert (out / 'store/.synthetic-test').is_file()
    size = tuple(json.loads((out / 'mixed.json').read_text())['size'])
    assert size[0] == 1024 and size[0] > size[1] > 350
    full = check(out, 'full', range(7), size)
    subset = check(out, 'selected', [1, 4, 5], size)
    assert subset == [full[1], full[4], full[5]]
    print('PASS seven sheets, two original documents, rotated duplicate and original overlays, grid/blank and exact subset pixels')


if __name__ == '__main__':
    main(Path(sys.argv[1]))
