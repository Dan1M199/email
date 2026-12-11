#!/usr/bin/env python3
"""Generate the Paper Mail icon image sets from Design/Paper-Mail-Icons.

For every <key>.svg in line/:
  Icons/pm.<key>.imageset      line/<key>.svg            template, vector, single scale
  Icons/pm.<key>.duo.imageset  duotone-day/<key>.svg     original, vector, single scale
                               duotone-night/<key>.svg   (Dark appearance)

Re-run after adding or changing icons: image sets are rewritten, and sets whose SVG is gone are removed.
Usage: python3 Scripts/import_icons.py
"""
import json
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "Design" / "Paper-Mail-Icons"
DEST = ROOT / "email" / "Assets.xcassets" / "Icons"
INFO = {"author": "xcode", "version": 1}


def write_json(path: Path, data: dict) -> None:
    path.write_text(json.dumps(data, indent=2) + "\n")


def image_set(name: str, files: list[tuple[Path, bool]], template: bool) -> None:
    """files: (svg, is_dark) pairs."""
    folder = DEST / f"{name}.imageset"
    if folder.exists():
        shutil.rmtree(folder)
    folder.mkdir(parents=True)
    images = []
    for svg, dark in files:
        filename = f"{name}{'-dark' if dark else ''}.svg"
        shutil.copyfile(svg, folder / filename)
        entry = {"filename": filename, "idiom": "universal"}
        if dark:
            entry["appearances"] = [{"appearance": "luminosity", "value": "dark"}]
        images.append(entry)
    write_json(folder / "Contents.json", {
        "images": images,
        "info": INFO,
        "properties": {
            "preserves-vector-representation": True,
            "template-rendering-intent": "template" if template else "original",
        },
    })


def main() -> None:
    DEST.mkdir(parents=True, exist_ok=True)
    write_json(DEST / "Contents.json", {"info": INFO, "properties": {"provides-namespace": False}})

    keys = sorted(p.stem for p in (SRC / "line").glob("*.svg"))
    expected = set()
    for key in keys:
        day, night = SRC / "duotone-day" / f"{key}.svg", SRC / "duotone-night" / f"{key}.svg"
        image_set(f"pm.{key}", [(SRC / "line" / f"{key}.svg", False)], template=True)
        expected.add(f"pm.{key}.imageset")
        if day.exists() and night.exists():
            image_set(f"pm.{key}.duo", [(day, False), (night, True)], template=False)
            expected.add(f"pm.{key}.duo.imageset")
        else:
            print(f"warning: {key} has no duotone-day/night pair")

    for stale in DEST.glob("pm.*.imageset"):
        if stale.name not in expected:
            shutil.rmtree(stale)
            print(f"removed {stale.name}")
    print(f"{len(keys)} icons → {DEST.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
