"""Verify PVRTC word counts and lossless interchange, without a GPU or pixel decoder."""

import argparse
import json
import os
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory
import zlib


ROOT = Path(__file__).resolve().parents[1]
CLI = ("node", str(ROOT / "tools/miprelay.mjs"))


def run(*args, check=True, validator=None):
    env = dict(os.environ, MIPRELAY_KTX=str(validator)) if validator is not None else None
    return subprocess.run([str(arg) for arg in args], cwd=ROOT, check=check, timeout=30,
                          capture_output=True, text=True, encoding="utf-8", errors="replace", env=env)


def validate_reference(tool, version, file, generation):
    """Only for the exact single-level 4x4 Raw reference produced below."""
    result = run(tool, "validate", "--format", "json", file, check=False)
    report = json.loads(result.stdout)
    strict = run(*CLI, "validate-standard", file, validator=tool, check=False)
    if report["valid"] and result.returncode == 0:
        assert strict.returncode == 0 and json.loads(strict.stdout)["valid"]
        return True
    errors = [item for item in report["messages"] if item["type"] == "error"]
    warnings = {item["id"] for item in report["messages"] if item["type"] == "warning"}
    # Never extend this diagnostic to arbitrary user input or to generated outputs.
    if (generation == 1 and version.split()[-1] == "v4.4.2" and not report["valid"]
            and result.returncode == 3 and sorted(e["id"] for e in errors) == [4005, 4006]
            and all("is 32 " in e["details"] and "expected value is 8." in e["details"] for e in errors)
            and warnings <= {5004}):
        assert strict.returncode != 0 and not strict.stdout
        assert all(t in strict.stderr for t in ("4005", "4006", "--verify")), strict.stderr
        return False
    raise RuntimeError(result.stdout + result.stderr)


def verify_copy(tool, raw, levels, codec):
    dest = raw.with_name(f"{raw.stem}-{codec}.ktx2")
    summary = json.loads(run(*CLI, "compress-standard", raw, codec, 3, dest,
                             "--verify", validator=tool).stdout)
    assert summary["verifiedLevels"] == len(levels) and summary["bytes"] == dest.stat().st_size
    # Independently validate the saved copy and decode each indexed level via libktx.
    assert json.loads(run(tool, "validate", "--format", "json", dest).stdout)["valid"]
    data = dest.read_bytes()
    assert data[12:44] == raw.read_bytes()[12:44]
    assert struct.unpack_from("<I", data, 44)[0] == {"zlib": 3, "zstd": 2}[codec]
    for mip, expected in enumerate(levels):
        off, length, decoded = struct.unpack_from("<3Q", data, 80 + mip * 24)
        assert decoded == len(expected)
        if codec == "zlib":
            assert zlib.decompress(data[off:off + length]) == expected
        actual = dest.with_suffix(f".level-{mip}.bin")
        run(tool, "extract", "--raw", "--level", mip, dest, actual)
        assert actual.read_bytes() == expected
    return dest


def verify_chain(directory, tool, fmt, bpp):
    # The 16x8 base needs no minimum-size adjustment. Each smaller mip,
    # including the 1x1 tail, still needs four 64-bit words.
    lengths = [32 if bpp == 2 else 64, 32, 32, 32, 32]
    levels = [bytes((mip * 37 + i) % 256 for i in range(n)) for mip, n in enumerate(lengths)]
    inputs = []
    for index, blocks in enumerate(levels):
        image = directory / f"{fmt}-{index}.bin"
        image.write_bytes(blocks)
        inputs.append(image)
    create = [tool, "create", "--raw", "--format", fmt, "--width", 16, "--height", 8]
    control = directory / f"{fmt}-base.ktx2"
    run(*create, inputs[0], control)
    assert json.loads(run(*CLI, "validate-standard", control, validator=tool).stdout)["valid"]
    raw = directory / f"{fmt}-chain.ktx2"
    run(*create, "--levels", 5, *inputs, raw)
    original = raw.read_bytes()
    for codec in ("zlib", "zstd"):
        verify_copy(tool, raw, levels, codec)
    assert raw.read_bytes() == original
    print(f"{fmt}: Raw control passed; 5 mips through 1x1 extracted byte-for-byte by Khronos in both codecs")


def verify_failure_paths(directory, tool, raw):
    protected = directory / "existing.ktx2"
    protected.write_bytes(b"keep")
    result = run(*CLI, "compress-standard", raw, "zstd", 3, protected, "--verify",
                 check=False, validator=tool)
    assert result.returncode != 0 and protected.read_bytes() == b"keep"
    absent = directory / "not-created.ktx2"
    result = run(*CLI, "compress-standard", raw, "zstd", 3, absent, "--verify",
                 check=False, validator=directory / "no-ktx")
    assert result.returncode != 0 and "MIPRELAY_KTX" in result.stderr and not absent.exists()
    # Same physical word count as 4x4, but the logical PVRTC1 width is invalid.
    malformed = bytearray(raw.read_bytes())
    struct.pack_into("<I", malformed, 20, 3)
    invalid = directory / "non-power-of-two.ktx2"
    invalid.write_bytes(malformed)
    result = run(*CLI, "compress-standard", invalid, "zlib", 6, absent, "--verify",
                 check=False, validator=tool)
    assert result.returncode != 0 and "powers of two" in result.stderr and not absent.exists()
    print("Checked output protection, missing validator and invalid PVRTC1 dimensions")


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
            raw_valid = validate_reference(tool, version, raw, generation)
            data = raw.read_bytes()
            off, length, decoded = struct.unpack_from("<3Q", data, 80)
            assert (length, decoded) == (size, size) and data[off:off + length] == blocks
            zlib_copy = verify_copy(tool, raw, [blocks], "zlib")
            zstd_copy = verify_copy(tool, raw, [blocks], "zstd")
            for file in (raw, zlib_copy, zstd_copy):
                actual = file.with_suffix(".extract")
                run(*CLI, "extract-standard", file, 0, 0, 0, 0, actual)
                assert actual.read_bytes() == blocks
            if generation == 1:
                if bpp == 2:
                    verify_failure_paths(directory, tool, raw)
                if not raw_valid:
                    rejected = directory / f"{fmt}-rejected.ktx2"
                    result = run(*CLI, "compress-standard", raw, "raw", 0, rejected, "--verify",
                                 check=False, validator=tool)
                    assert result.returncode != 0 and "4005" in result.stderr and not rejected.exists()
                verify_chain(directory, tool, fmt, bpp)
                verify_chain(directory, tool, fmt.replace("UNORM", "SRGB"), bpp)

            # Update both the level index and actual file length. Only the
            # format footprint distinguishes this input from the valid one.
            wrong_size = 8 if generation == 1 else 32
            wrong = bytearray(data[:off]) + bytearray(wrong_size)
            struct.pack_into("<2Q", wrong, 88, wrong_size, wrong_size)
            invalid = directory / f"{fmt}-wrong.ktx2"
            invalid.write_bytes(wrong)
            result = run(*CLI, "inspect-standard", invalid, check=False)
            assert result.returncode != 0 and "size disagrees" in result.stderr, result
            verdict = "ktx validate passed" if raw_valid else "strict Raw rejection reproduced (4005/4006, 32 vs 8 bytes)"
            print(f"{fmt}: Raw, ZLIB and Zstd matched {size} bytes; {wrong_size} rejected; {verdict}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ktx", default="ktx")
    args = parser.parse_args()
    with TemporaryDirectory(prefix="miprelay-pvrtc-") as temp:
        verify(Path(temp), args.ktx)
