"""Run the installed CLI on independent pixels; optionally validate with Khronos."""
import argparse
import json
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "tools/miprelay.mjs"


def call(*args, ok=True):
    result = subprocess.run(["node", str(CLI), *map(str, args)], capture_output=True,
                            encoding="utf-8", errors="replace", timeout=30)
    if (result.returncode == 0) != ok:
        raise AssertionError(f"{args[0]}: {result.stdout} {result.stderr}")
    return json.loads(result.stdout) if ok else result.stderr


def verify_tiles(folder, texture, zlib, px):
    zstd = folder / "atlas-zstd.ktx2"
    call("compress-standard", texture, "zstd", 3, zstd)
    # Two overlapping 2x2 tiles, a different mip between them, then a repeat.
    keys = ["0:0:0:0:2:1:2:2", "2:0:0:0:0:0:1:1", "0:0:0:0:1:1:2:2"]
    keys.append(keys[0])
    raw = texture.read_bytes()
    tail_at, = struct.unpack_from("<Q", raw, 80 + 2 * 24)
    right = b"".join(px(x, y) for y in (1, 2) for x in (2, 3))
    left = b"".join(px(x, y) for y in (1, 2) for x in (1, 2))
    expected = right + raw[tail_at:tail_at + 4] + left + right
    slices = [{"key": key, "offset": offset, "length": length}
              for key, (offset, length) in zip(keys, [(0, 16), (16, 4), (20, 16), (36, 16)])]
    for source in (texture, zlib, zstd):
        output = folder / (source.stem + "-tiles.bin")
        summary = call("tiles-standard", source, output, *keys)
        assert output.read_bytes() == expected
        assert summary["slices"] == slices and summary["bytes"] == len(expected)
        if source == texture:
            # Each base row contributes three distinct RGBA texels, plus one tail pixel.
            requests, fetched, decoded = 3, 28, 0
        else:
            data = source.read_bytes()
            fetched = sum(struct.unpack_from("<Q", data, 88 + 24 * i)[0] for i in (0, 2))
            requests, decoded = 2, 64
        assert (summary["requests"], summary["fetchedBytes"], summary["decodedBytes"]) == (
            requests, fetched, decoded)
        call("tiles-standard", source, output, keys[1], ok=False)
        assert output.read_bytes() == expected

    absent = folder / "rejected-tiles.bin"
    for bad in ("0:0:0:0", "0:0:0:0:1:1:0:1", "0:0:0:0:4:2:2:1",
                "0:0:0:0:4294967296:0:1:1", "0:0:0:0:-1:0:1:1"):
        call("tiles-standard", zlib, absent, keys[0], bad, ok=False)
        assert not absent.exists()
    print("Four tiles: 52 output bytes from 28 raw bytes or two independently indexed ZLIB/Zstd frames")


def verify(folder, ktx):
    raw, texture, tile = (folder / name for name in ("input.bin", "atlas.ktx2", "tile.bin"))
    width, height = 5, 3
    # Each coordinate has its own colour, so a row/column mix-up changes the answer.
    px = lambda x, y: bytes((x * 37, y * 81, x + 10 * y, 255))
    base = b"".join(px(x, y) for y in range(height) for x in range(width))
    raw.write_bytes(base)
    call("make-mips", raw, width, height, "srgb", texture)
    content = texture.read_bytes()
    assert struct.unpack_from("<I", content, 12)[0] == 43  # VK_FORMAT_R8G8B8A8_SRGB
    assert struct.unpack_from("<I", content, 40)[0] == 3
    if ktx:
        subprocess.run([ktx, "validate", texture], check=True)
        reference = folder / "khronos-base.bin"
        subprocess.run([ktx, "extract", "--raw", "--level", "0", texture, reference], check=True)
        assert reference.read_bytes() == base
    result = call("region-standard", texture, 0, 0, 0, 0, 1, 1, 2, 2, tile)
    expected_tile = b"".join(px(x, y) for y in (1, 2) for x in (1, 2))
    assert tile.read_bytes() == expected_tile
    assert (result["requests"], result["rowBytes"], result["bytes"]) == (2, 8, 16)
    untouched = tile.read_bytes()
    call("region-standard", texture, 0, 0, 0, 0, 1, 1, 2, 2, tile, ok=False)
    assert tile.read_bytes() == untouched

    tail, zlib, out = (folder / n for n in ("tail.bin", "deflated.ktx2", "both.bin"))
    call("level-standard", texture, 2, tail)
    call("compress-standard", texture, "zlib", 6, zlib)
    verify_tiles(folder, texture, zlib, px)
    result = call("batch-standard", zlib, out, "2:0:0:0", "0:0:0:0", "2:0:0:0")
    assert result["requests"] == 2 and result["decodedBytes"] == 64
    assert out.read_bytes() == tail.read_bytes() + base + tail.read_bytes()
    refused = folder / "invalid.bin"
    call("region-standard", zlib, 0, 0, 0, 0, 1, 1, 2, 2, refused, ok=False)
    call("region-standard", texture, 0, 0, 0, 0, 4, 2, 2, 1, refused, ok=False)
    assert not refused.exists()

    # W3C sRGB conversion of an equal mixture of linear zero and one is 188.
    for space, expected in [("srgb", 188), ("linear", 128)]:
        black_white = folder / "bw.rgba"
        black_white.write_bytes(bytes([0, 0, 0, 255, 255, 255, 255, 255]))
        output = folder / f"{space}.ktx2"
        call("make-mips", black_white, 2, 1, space, output)
        thumb = folder / f"{space}.rgba"
        call("level-standard", output, 1, thumb)
        assert thumb.read_bytes() == bytes([expected] * 3 + [255])
    call("make-mips", raw, 6, 3, "srgb", refused, ok=False)
    assert not refused.exists()
    print("5x3 sRGB atlas: three mips, a 2x2 tile in two exact reads, "
          "three selections from two ZLIB frames; black/white thumbnails = 188 vs 128")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ktx", help="optional Khronos ktx executable")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="miprelay-asset-") as temp:
        verify(Path(temp), args.ktx)
