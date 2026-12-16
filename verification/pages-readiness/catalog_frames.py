"""Offline test oracle for one synthetic catalog mark. Never a device attestation."""
from dataclasses import dataclass
from io import BytesIO
import plistlib

from PIL import Image, ImageChops, ImageDraw, ImageFilter

SIZE = (180, 160)


@dataclass(frozen=True)
class Visit:
    book: str
    page: str
    visit: str
    revision: int
    ink: bytes


@dataclass(frozen=True)
class Reading:
    writing: dict
    stored_page: bytes


@dataclass(frozen=True)
class Frame:
    number: int
    start: int
    end: int
    before: Reading
    png: bytes
    after: Reading


def identifier(value):
    return isinstance(value, str) and bool(value.strip()) and value == value.strip()


def check_reading(owner, reading):
    """Bind both sides of a capture to the planned owner and the seeded ink."""
    state = reading.writing
    c = state["catalog"]
    positions = [p for p in c["positions"] if p["notebookID"] == owner.book]
    books = [item for item in c["items"] if item["id"] == owner.book]
    pages = [card["id"] for card in state["pages"]]
    if not (len(books) == 1 and books[0]["kind"] == "notebook" and books[0]["pageIDs"] == pages
            and not any(owner.page in item["pageIDs"] for item in c["items"] if item["id"] != owner.book)
            and all(map(identifier, pages)) and len(set(pages)) == len(pages) and owner.page in pages):
        raise ValueError("inconsistent page membership")
    if not (c["protocol"] == "folio-catalog/1" and c["visit"] == owner.visit
            and c["recent"] == c["book"] == owner.book and state["active"] == owner.page
            and len(positions) == 1 and positions[0]["pageID"] == owner.page
            and positions[0]["reachable"] is True and c["revision"] == str(owner.revision)
            and c["edit"] == state["error"] == "" and state["ready"] is True
            and state["canvasMounted"] is True and state["dirty"] is False and state["failed"] is False
            and type(state["visibleStrokeCount"]) is int and state["visibleStrokeCount"] == 1):
        raise ValueError("unconfirmed writer")
    record = plistlib.loads(reading.stored_page)
    if not (record["id"] == owner.page and type(record["format"]) is int and record["format"] == 1
            and type(record["revision"]) is int and record["revision"] == owner.revision
            and record["ink"] == owner.ink):
        raise ValueError("wrong stored page or ink")


def pixels(png):
    """Check an opaque light paper crop. Allow small edge and antialias differences."""
    with Image.open(BytesIO(png), formats=["PNG"]) as image:
        if (image.size != SIZE or image.n_frames != 1
                or image.convert("RGBA").getchannel("A").getextrema() != (255, 255)):
            raise ValueError("expected one opaque still at the fixture crop size")
        red, green, blue = image.convert("RGB").split()
    darkest = ImageChops.darker(red, ImageChops.darker(green, blue))
    dark = darkest.point(lambda n: 255 if n < 210 else 0)
    if not dark.getbbox():
        return "blank"
    contrast = ImageChops.subtract(red, ImageChops.lighter(green, blue))
    # The fixture red has similar green and blue channels. Exclude orange and violet.
    balance = ImageChops.difference(green, blue).point(lambda n: 255 if n <= 24 else 0)
    red = ImageChops.darker(contrast.point(lambda n: 255 if n > 55 else 0), balance)
    # Require connected support. Isolated dots can cover a dilated template.
    if not red.getbbox():
        return "wrong-mark"
    top = red.getbbox()[1]
    left = next(x for x in range(SIZE[0]) if red.getpixel((x, top)))
    ImageDraw.floodfill(red, (left, top), 128)
    connected = red.point(lambda n: 255 if n == 128 else 0)
    template = Image.new("L", SIZE)
    ImageDraw.Draw(template).line([(22, 132), (90, 24), (158, 132), (22, 132)], 255, width=5)
    # Both directions matter: a clipped tip lacks support, a square or ghost adds ink.
    margin = ImageFilter.MaxFilter(7)
    if (ImageChops.subtract(template, connected.filter(margin)).getbbox()
            or ImageChops.subtract(dark, template.filter(margin)).getbbox()):
        return "wrong-mark"
    return "visible"


def classify(owner, frames):
    """Only 'visible-pair' supports a clean synthetic result. Never discard an earlier miss."""
    if not (all(map(identifier, (owner.book, owner.page, owner.visit)))
            and type(owner.revision) is int
            and 0 <= owner.revision < 2**64 and isinstance(owner.ink, bytes) and owner.ink):
        raise ValueError("invalid expected visit")
    end = -1
    observations = []
    for number, frame in enumerate(frames, 1):
        if (any(type(n) is not int for n in (frame.number, frame.start, frame.end))
                or frame.number != number or not end < frame.start < frame.end):
            raise ValueError("captures must be consecutive and non-overlapping")
        for reading in (frame.before, frame.after):
            check_reading(owner, reading)
        observations.append(pixels(frame.png))
        end = frame.end
    if not observations:
        raise ValueError("missing frames")
    if "wrong-mark" in observations:
        return "wrong-mark"
    if len(observations) == 1:
        return "single-" + observations[0]
    if all(x == "visible" for x in observations):
        return "visible-pair"
    if all(x == "blank" for x in observations):
        return "repeated-blank"
    first = observations.index("visible")
    tail = observations[first:]
    if first > 0 and len(tail) >= 2 and "blank" not in tail:
        return "late-visible"
    return "unstable"
