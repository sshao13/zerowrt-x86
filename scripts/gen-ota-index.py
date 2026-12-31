#!/usr/bin/env python3
"""Generate the schema-2 OTA update index for the x86_64 EFI firmware.

Consumed by luci-app-ota (/usr/bin/ota). The index is published as an asset of
the same GitHub Release as the image, so the firmware's fixed api_url
(...,/releases/latest/download/ota.json) always resolves to the newest build.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
import time
from pathlib import Path


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--dir", required=True, help="directory containing upload/ artifacts")
    ap.add_argument("--tag", required=True, help="release tag holding the image asset")
    ap.add_argument("--repo", required=True, help="owner/repo")
    ap.add_argument("--build-date", type=int, default=0, help="unix epoch (must match /etc/ota/build.json)")
    ap.add_argument("--version", default="", help="version string shown in LuCI")
    ap.add_argument("--out", required=True, help="output ota.json path")
    args = ap.parse_args()

    directory = Path(args.dir)
    matches = sorted(directory.glob("*-squashfs-combined-efi.img.gz"))
    if len(matches) != 1:
        print(f"[ota-index] error: expected 1 EFI image in {directory}, found {len(matches)}", file=sys.stderr)
        return 1

    image = matches[0]
    build_date = args.build_date or int(time.time())
    version = args.version or args.tag
    url = f"https://github.com/{args.repo}/releases/download/{args.tag}/{image.name}"

    entry = {
        "version": version,
        "build_date": build_date,
        "target": "x86/64",
        "device": "x86_64",
        "label": "x86_64 (EFI)",
        "variant": "efi",
        "file": image.name,
        "url": url,
        "sha256": sha256_of(image),
        "size": image.stat().st_size,
    }

    index = {
        "schema": 2,
        "generator": "zerowrt-x86-custom/gen-ota-index.py",
        "generated": build_date,
        "dist": "ZeroWrt",
        "devices": {
            "x86_64+efi": entry,
            "generic+efi": entry,
        },
    }

    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(index, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(f"[ota-index] wrote {out} for {image.name} (sha256={entry['sha256'][:12]}…, size={entry['size']})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
