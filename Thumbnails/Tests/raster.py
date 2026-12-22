"""Linux only. Rasterize the stored RGB boxes and the actual synthetic PDF page."""
import base64
import json
import math
import sys

import pymupdf as pdf

data = json.load(sys.stdin)
width, height = [math.ceil(value) for value in data["extent"]]
assert 1 <= width <= 160 and 1 <= height <= 200
if "source" in data:
    with pdf.open(stream=base64.b64decode(data["source"]), filetype="pdf") as doc:
        page = doc[data["sheet"]]
        assert abs(page.rect.width * data["scale"] - width) < 1.01
        assert abs(page.rect.height * data["scale"] - height) < 1.01
        pixels = page.get_pixmap(matrix=pdf.Matrix(data["scale"], data["scale"]))
else:
    pixels = pdf.Pixmap(pdf.csRGB, (0, 0, width, height), False)
    pixels.clear_with(255)
for rgb, left, top, right, bottom in data["marks"]:
    pixels.set_rect((math.floor(left), math.floor(top), math.ceil(right), math.ceil(bottom)),
                    (rgb >> 16, (rgb >> 8) & 255, rgb & 255))
sys.stdout.buffer.write(pixels.tobytes("png"))
