#!/usr/bin/env python3
"""Patch Android system build.prop files in the local work tree."""

from __future__ import annotations

import argparse
from pathlib import Path


PROPERTIES = {
    "ro.sf.lcd_density": "320",
    "ro.product.system.device": "onclite",
    "ro.product.system.model": "Redmi 7",
    "ro.product.system.name": "onclite",
    "ro.adb.secure": "0",
    "persist.sys.usb.config": "mtp,adb",
}


def patch_file(path: Path) -> None:
    lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    seen: set[str] = set()
    result: list[str] = []
    for line in lines:
        key, separator, _ = line.partition("=")
        if separator and key in PROPERTIES:
            if key not in seen:
                result.append(f"{key}={PROPERTIES[key]}")
                seen.add(key)
            continue
        result.append(line)
    for key, value in PROPERTIES.items():
        if key not in seen:
            result.append(f"{key}={value}")
    path.write_text("\n".join(result) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--system-dir",
        type=Path,
        default=Path(__file__).resolve().parents[1] / "work/out/system",
        help="extracted system directory (default: ./work/out/system)",
    )
    args = parser.parse_args()
    if not args.system_dir.is_dir():
        parser.error(f"system directory does not exist: {args.system_dir}")
    files = sorted(args.system_dir.rglob("build.prop"))
    if not files:
        parser.error(f"no build.prop files found under {args.system_dir}")
    for path in files:
        patch_file(path)
    print(f"Patched {len(files)} build.prop file(s).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
