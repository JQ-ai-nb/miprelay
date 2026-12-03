#!/usr/bin/env python3
"""Exercise the MipRelay CLI against Khronos' independent KTX2 implementation."""

import argparse
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "fixtures"


def command(*args):
    return subprocess.run(args, cwd=ROOT, check=True, capture_output=True, text=True).stdout


def cli(*args):
    return json.loads(command("node", "tools/miprelay.mjs", *args))


def extract(ktx, source, output, level, layer=None, face=None):
    flags = ["--level", str(level)]
    if layer is not None:
        flags += ["--layer", str(layer)]
    if face is not None:
        flags += ["--face", str(face)]
    command(ktx, "extract", "--raw", *flags, source, output)
    return output.read_bytes()


def same_bytes(a, b):
    assert a == b, f"Texel payloads differ ({len(a)} bytes versus {len(b)} bytes)"


def verify(ktx, directory):
    for name in ("preview", "preview-zstd", "array-cube", "bc3"):
        command(ktx, "validate", FIXTURES / f"{name}.ktx2")

    cube = FIXTURES / "array-cube.ktx2"
    info = cli("inspect", cube)
    assert (info["width"], info["height"], info["layers"], info["faces"]) == (4, 4, 2, 6)
    image = directory / "face.bin"
    stats = cli("face", cube, "1", "1", "4", image)
    expected = extract(ktx, cube, directory / "oracle-face.bin", 1, 1, 4)
    same_bytes(image.read_bytes(), expected)
    assert stats["fetchedBytes"] == stats["bytes"] == 16
    assert stats["prefixBytes"] + stats["fetchedBytes"] < int(info["size"])
    print(f"Cubemap array: layer 1, face +Z, mip 1 matched {len(expected)} bytes")

    zstd = FIXTURES / "preview-zstd.ktx2"
    direct = directory / "zstd-base.bin"
    stats = cli("face", zstd, "0", "0", "0", direct)
    expected = extract(ktx, zstd, directory / "oracle-zstd.bin", 0)
    same_bytes(direct.read_bytes(), expected)
    assert stats["bytes"] == 256 * 256 * 4
    print(f"Zstd: Khronos decode matched {len(expected)} base-level texel bytes")

    raw = FIXTURES / "preview.ktx2"
    output = directory / "mip-band.ktx2"
    cli("repack", raw, "2", "3", "zstd", output)
    command(ktx, "validate", output)
    desc = cli("inspect", output)
    assert desc["compression"] == "zstd" and desc["width"] == 64 and len(desc["levels"]) == 3
    for level in range(3):
        before = extract(ktx, raw, directory / f"source-{level}.bin", level + 2)
        after = extract(ktx, output, directory / f"band-{level}.bin", level)
        same_bytes(before, after)
    print("Repack: Khronos validated and decoded all three retained levels (64x64 to 16x16)")

    bc3 = FIXTURES / "bc3.ktx2"
    output = directory / "bc3-band.ktx2"
    cli("repack", bc3, "1", "3", "raw", output)
    command(ktx, "validate", output)
    for level in range(3):
        before = extract(ktx, bc3, directory / f"bc3-source-{level}.bin", level + 1)
        after = extract(ktx, output, directory / f"bc3-band-{level}.bin", level)
        same_bytes(before, after)
    print("BC3: retained compressed blocks without changing their bytes")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ktx", default="ktx", help="Khronos ktx executable")
    args = parser.parse_args()
    try:
        with TemporaryDirectory() as temp:
            verify(args.ktx, Path(temp))
    except subprocess.CalledProcessError as error:
        raise SystemExit(error.stderr or error.stdout or str(error)) from error


if __name__ == "__main__":
    main()
