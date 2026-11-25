#!/usr/bin/env python3
"""Pack module/ + sing-box binary into a KernelSU/Magisk module zip.

Usage: python tools/build.py [--singbox PATH] [--out DIR]
Default sing-box binary: third_party/sing-box/sing-box (android-arm64 release build).
"""
import argparse
import pathlib
import re
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
MODULE = ROOT / "module"
TEXT_SUFFIXES = {".sh", ".prop", ".html", ".js", ".css", ".json", ".conf", ".txt", ""}


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--singbox", default=str(ROOT / "third_party" / "sing-box" / "sing-box"))
    ap.add_argument("--out", default=str(ROOT / "dist"))
    args = ap.parse_args()

    singbox = pathlib.Path(args.singbox)
    if not singbox.is_file():
        print(f"sing-box binary not found: {singbox}\n"
              "Download sing-box-<ver>-android-arm64.tar.gz from "
              "https://github.com/SagerNet/sing-box/releases and extract the 'sing-box' file there.",
              file=sys.stderr)
        return 1
    if singbox.read_bytes()[:4] != b"\x7fELF":
        print(f"{singbox} is not an ELF binary", file=sys.stderr)
        return 1

    prop = (MODULE / "module.prop").read_text(encoding="utf-8")
    version = re.search(r"^version=(.+)$", prop, re.M).group(1).strip()
    out_dir = pathlib.Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    out = out_dir / f"app_proxy-{version}.zip"

    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
        for path in sorted(MODULE.rglob("*")):
            if path.is_dir():
                continue
            rel = path.relative_to(MODULE).as_posix()
            data = path.read_bytes()
            if path.suffix in TEXT_SUFFIXES:
                data = data.replace(b"\r\n", b"\n")  # shell scripts must be LF
            info = zipfile.ZipInfo(rel)
            info.external_attr = (0o755 if path.suffix == ".sh" else 0o644) << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            zf.writestr(info, data)
        info = zipfile.ZipInfo("bin/sing-box")
        info.external_attr = 0o755 << 16
        info.compress_type = zipfile.ZIP_DEFLATED
        zf.writestr(info, singbox.read_bytes())

    print(out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
