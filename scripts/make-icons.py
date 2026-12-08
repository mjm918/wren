#!/usr/bin/env python3
"""Make the Windows and Linux app icons from the Mac app icon.

The Mac icon set (app/macos/Runner/Assets.xcassets/AppIcon.appiconset) is the
one source. Change the picture there, run this, and every system follows.
Only the Python standard library is used, so it runs on any build machine.

    python3 scripts/make-icons.py windows            # app/windows/runner/resources/app_icon.ico
    python3 scripts/make-icons.py linux <out dir>    # <out dir>/hicolor/<size>x<size>/apps/<name>.png
    python3 scripts/make-icons.py all <out dir>

The Windows .ico holds the PNG pictures as they are (Windows Vista and newer
read PNG inside .ico files), so nothing is redrawn and nothing gets blurry.
"""

import shutil
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ICON_SET = ROOT / "app/macos/Runner/Assets.xcassets/AppIcon.appiconset"
ICO_OUT = ROOT / "app/windows/runner/resources/app_icon.ico"
# The Linux app id (APPLICATION_ID in app/linux/CMakeLists.txt). Desktops
# match the window, the .desktop file and the icon by this name.
LINUX_ICON_NAME = "com.wren.wren"

PNG_MAGIC = b"\x89PNG\r\n\x1a\n"


def png_size(path: Path) -> tuple[int, int]:
    """Width and height from a PNG file's header."""
    data = path.read_bytes()[:24]
    if not data.startswith(PNG_MAGIC) or data[12:16] != b"IHDR":
        raise SystemExit(f"{path} is not a PNG file")
    return struct.unpack(">II", data[16:24])


def icon_pngs() -> dict[int, Path]:
    """All square PNGs in the Mac icon set, by size (one file per size)."""
    found: dict[int, Path] = {}
    for path in sorted(ICON_SET.glob("*.png")):
        w, h = png_size(path)
        if w == h:
            found.setdefault(w, path)
    if not found:
        raise SystemExit(f"No icon pictures found in {ICON_SET}")
    return found


def make_ico(out: Path) -> None:
    sizes = [s for s in sorted(icon_pngs()) if s <= 256]
    pngs = icon_pngs()
    images = [pngs[s].read_bytes() for s in sizes]
    # ICONDIR, then one ICONDIRENTRY per picture, then the pictures.
    header = struct.pack("<HHH", 0, 1, len(images))
    offset = 6 + 16 * len(images)
    entries = b""
    for size, data in zip(sizes, images):
        side = 0 if size >= 256 else size  # 0 means 256 in an .ico
        entries += struct.pack("<BBBBHHII", side, side, 0, 0, 1, 32, len(data), offset)
        offset += len(data)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(header + entries + b"".join(images))
    print(f"wrote {out} ({', '.join(str(s) for s in sizes)} px)")


def make_linux(out_dir: Path) -> None:
    for size, path in sorted(icon_pngs().items()):
        if size > 512:
            continue
        dest = out_dir / "hicolor" / f"{size}x{size}" / "apps" / f"{LINUX_ICON_NAME}.png"
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, dest)
        print(f"wrote {dest}")


def main(argv: list[str]) -> None:
    if not argv or argv[0] not in ("windows", "linux", "all"):
        raise SystemExit(__doc__)
    what = argv[0]
    if what in ("windows", "all"):
        make_ico(ICO_OUT)
    if what in ("linux", "all"):
        if len(argv) < 2:
            raise SystemExit("Say where the Linux icons go: make-icons.py linux <out dir>")
        make_linux(Path(argv[1]))


if __name__ == "__main__":
    main(sys.argv[1:])
