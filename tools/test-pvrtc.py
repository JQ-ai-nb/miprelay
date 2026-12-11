"""Check storage of independent 4x4 PVRTC blocks. No GPU or pixel decoder is involved."""

import argparse
import json
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory
import zlib


ROOT = Path(__file__).resolve().parents[1]
CLI = ("node", str(ROOT / "tools/miprelay.mjs"))


def run(*args, check=True):
    return subprocess.run([str(arg) for arg in args], cwd=ROOT, check=check, timeout=30,
                          capture_output=True, text=True, encoding="utf-8", errors="replace")


def validate_reference(tool, version, file, generation):
    result = run(tool, "validate", "--format", "json", file, check=False)
    report = json.loads(result.stdout)
    if report["valid"] and result.returncode == 0:
        return "ktx validate passed"
    errors = {item["id"] for item in report["messages"] if item["type"] == "error"}
    warnings = {item["id"] for item in report["messages"] if item["type"] == "warning"}
    # v4.4.2 creates a 32-byte PVRTC1 level and its validator expects 8.
    if (generation == 1 and version.split()[-1] == "v4.4.2" and not report["valid"]
            and result.returncode != 0 and errors == {4005, 4006} and warnings <= {5004}):
        return f"ktx validate disagrees: errors {sorted(errors)}, warnings {sorted(warnings)}"
    raise RuntimeError(result.stdout + result.stderr)


def verify(directory, tool):
    version = run(tool, "--version").stdout.strip()
    print(version)
    for generation in (1, 2):
        for bpp in (2, 4):
            fmt = f"PVRTC{generation}_{bpp}BPP_UNORM_BLOCK_IMG"
            # KDF 1.4 chapter 24: at 4x4, PVRTC1 uses 2x2 64-bit words;
            # PVRTC2 uses one word. Keep each block distinguishable.
            size = 32 if generation == 1 else 8
            blocks = bytes((i * 73 + bpp * 17 + generation) % 256 for i in range(size))
            image = directory / f"{fmt}.bin"
            raw = directory / f"{fmt}.ktx2"
            image.write_bytes(blocks)
            run(tool, "create", "--raw", "--format", fmt, "--width", 4, "--height", 4, image, raw)
            verdict = validate_reference(tool, version, raw, generation)
            data = raw.read_bytes()
            off, length, decoded = struct.unpack_from("<3Q", data, 80)
            assert (length, decoded) == (size, size) and data[off:off + length] == blocks
            compressed = directory / f"{fmt}-zlib.ktx2"
            run(*CLI, "compress-standard", raw, "zlib", 6, compressed)
            z = compressed.read_bytes()
            pos, n, decoded = struct.unpack_from("<3Q", z, 80)
            assert struct.unpack_from("<I", z, 44)[0] == 3 and decoded == size
            assert zlib.decompress(z[pos:pos + n]) == blocks
            for file in (raw, compressed):
                actual = file.with_suffix(".extract")
                run(*CLI, "extract-standard", file, 0, 0, 0, 0, actual)
                assert actual.read_bytes() == blocks

            # Update both the level index and actual file length. Only the
            # format footprint distinguishes this input from the valid one.
            wrong_size = 8 if generation == 1 else 32
            wrong = bytearray(data[:off]) + bytearray(wrong_size)
            struct.pack_into("<2Q", wrong, 88, wrong_size, wrong_size)
            invalid = directory / f"{fmt}-wrong.ktx2"
            invalid.write_bytes(wrong)
            result = run(*CLI, "inspect-standard", invalid, check=False)
            assert result.returncode != 0 and "size disagrees" in result.stderr, result
            print(f"{fmt}: Raw and ZLIB matched {size} bytes; {wrong_size} rejected; {verdict}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ktx", default="ktx")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="miprelay-pvrtc-") as temp:
        verify(Path(temp), args.ktx)
