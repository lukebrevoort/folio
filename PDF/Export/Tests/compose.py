"""Linux substitute for drawing a captured PDFExport.Snapshot. No writer access."""
import io
import json
from pathlib import Path
import sys

from pypdf import PdfReader, PdfWriter
from reportlab.pdfgen.canvas import Canvas

source = PdfReader(io.BytesIO(sys.stdin.buffer.read()))
writer = PdfWriter()
for page, layer in zip(source.pages, json.loads(sys.argv[2]), strict=True):
    width, height = layer["size"]
    target = writer.add_blank_page(width, height)
    target.merge_transformed_page(page, layer["matrix"])
    if not layer["marks"]:
        continue
    stream = io.BytesIO()
    ink = Canvas(stream, pagesize=(width, height), invariant=True)
    for mark in layer["marks"]:
        (x, y), (w, h) = mark["box"]
        color = int(mark["ink"])
        ink.setFillColorRGB(*(((color >> shift) & 255) / 255 for shift in (16, 8, 0)))
        ink.rect(x, height - y - h, w, h, fill=1, stroke=0)
    ink.save()
    target.merge_page(PdfReader(stream).pages[0])
with Path(sys.argv[1]).open("xb") as output:
    writer.write(output)
