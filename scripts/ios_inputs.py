"""The shared Exact source manifest. No host, device or toolchain commands."""
from pathlib import Path
import hashlib
import json
import os
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
INPUTS = (
    "app.contract", "library.contract", "toolbar.contract", "pages-organizer.contract", "app.ts", "app.json",
    "assets/folio-app-icon.png",
    "modules/apple/FolioInk.swift", "modules/apple/InkNotebook.swift",
    "modules/apple/InkPages.swift", "modules/apple/PageThumbnails.swift",
    "modules/apple/NotebookActivation.swift", "modules/apple/CatalogBook.swift",
    "Storage/Sources/FolioStorage/PageStore.swift",
    "FolioLibrary/Sources/FolioLibrary/LibraryStore.swift",
    "FolioLibrary/Sources/FolioLibrary/LibraryPlacement.swift",
    "NotebookPages/Sources/NotebookPages/NotebookPages.swift",
    "NotebookPages/Sources/NotebookPages/CatalogCreation.swift",
    "Viewport/PaperViewport.swift", "Viewport/PageSwipe.swift",
    "Viewport/Navigation/NotebookNavigation.swift",
)


def relative(source):
    return Path("modules/apple", Path(source).name) if source.endswith(".swift") else Path(source)


def read_inputs():
    files = {}
    for name in INPUTS:
        src = ROOT / name
        if src.resolve() != src or not src.is_file() or not src.stat().st_size:
            raise SystemExit(f"Required Folio input missing, empty or linked: {name}")
        dest = relative(name)
        if dest in files:
            raise SystemExit(f"Conflicting Folio input: {name}")
        files[dest] = src.read_bytes()
    return files


def stage(directory, files):
    # The Simulator stage can be reused. Never compile stale or linked Swift.
    directory = directory.parent.resolve() / directory.name
    if directory.resolve() != directory:
        raise SystemExit("Refusing linked Folio stage")
    for rel in files:
        target = directory / rel
        if target.resolve() != target or (target.exists() and not target.is_file()):
            raise SystemExit(f"Invalid Folio stage entry: {rel}")
    for path in (directory / "modules/apple").rglob("*"):
        if path.is_symlink() or (path.is_file() and path.relative_to(directory) not in files):
            raise SystemExit("Unlisted file in staged Apple module. Use a fresh stage.")
    for rel, data in files.items():
        target = directory / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as temp:
            temp.write(data)
        os.replace(temp.name, target)
        if target.read_bytes() != data:
            raise SystemExit(f"Folio stage byte mismatch: {rel}")


if __name__ == "__main__":
    inputs = read_inputs()
    if sys.argv[1:] == ["--manifest"]:
        print(json.dumps([dict(source=name, staged=str(relative(name)),
                               sha256=hashlib.sha256(inputs[relative(name)]).hexdigest())
                          for name in INPUTS], indent=2))
    elif len(sys.argv) == 3 and sys.argv[1] == "--stage":
        stage(Path(sys.argv[2]), inputs)
    elif sys.argv[1:] != ["--check"]:
        raise SystemExit("Use --check, --manifest or --stage <directory>")
