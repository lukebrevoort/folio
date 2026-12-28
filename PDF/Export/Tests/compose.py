"""Linux substitute for drawing a captured PDFExport.Snapshot. No writer access."""
import io
import json
from pathlib import Path
import sys

from pypdf import PdfReader, PdfWriter
from reportlab.pdfgen.canvas import Canvas

data = sys.stdin.buffer.read()
source = PdfReader(io.BytesIO(data)) if data else None
writer = PdfWriter()
for layer in json.loads(sys.argv[2]):
    index = layer["sourceIndex"]
    width, height = layer["size"]
    target = writer.add_blank_page(width, height)
    paper = layer.get("paper")
    if paper is None:
        if source is None or type(index) is not int or not 0 <= index < len(source.pages):
            raise ValueError("invalid source page")
        target.merge_transformed_page(source.pages[index], layer["matrix"])
    elif source or index != -1 or paper not in {"blank", "ruled", "grid", "dot"}:
        raise ValueError("invalid notebook paper")
    if not layer["marks"] and paper in {None, "blank"}:
        continue
    stream = io.BytesIO()
    ink = Canvas(stream, pagesize=(width, height), invariant=True)
    if paper:
        x0, y0 = layer["origin"]
        ink.translate(-x0, y0)
        ink.setLineWidth(0.7)
        ink.setStrokeGray(0.76)
        ink.setFillGray(0.76)
        if paper in {"ruled", "grid"}:
            for y in range(28, int(height + y0), 28):
                ink.line(0, height - y, width + x0, height - y)
        if paper == "grid":
            for x in range(28, int(width + x0), 28):
                ink.line(x, height, x, -y0)
        if paper == "dot":
            for y in range(28, int(height + y0), 28):
                for x in range(28, int(width + x0), 28):
                    ink.circle(x, height - y, 1, fill=1, stroke=0)
    for mark in layer["marks"]:
        (x, y), (w, h) = mark["box"]
        color = int(mark["ink"])
        ink.setFillColorRGB(*(((color >> shift) & 255) / 255 for shift in (16, 8, 0)))
        ink.rect(x, height - y - h, w, h, fill=1, stroke=0)
    ink.save()
    target.merge_page(PdfReader(stream).pages[0])
with Path(sys.argv[1]).open("xb") as output:
    writer.write(output)
