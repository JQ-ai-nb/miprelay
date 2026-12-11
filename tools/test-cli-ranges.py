"""Exercise the public CLI with independent RGBA8 arrays and real 64-bit file positions."""

import argparse
import json
import os
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "tools" / "miprelay.mjs"
STRIDE = 8  # 2 x 1 RGBA8 texels per layer
UINT31 = 1 << 31
UINT32 = 1 << 32


def prefix(layers, width=2, depth=0):
    # KTX 2.0 basic descriptor, RGBSDA/BT.709/linear, four 8-bit samples.
    samples = b"".join(struct.pack("<HBBIII", 8 * i, 7, channel, 0, 0, 255)
                       for i, channel in enumerate((0, 1, 2, 15)))
    dfd = struct.pack("<IIHH4B4B8B", 92, 0, 2, 88, 1, 1, 1, 0,
                      0, 0, 0, 0, 4, 0, 0, 0, 0, 0, 0, 0) + samples
    start = 80 + 24 + len(dfd)
    header = (b"\xabKTX 20\xbb\r\n\x1a\n" +
              struct.pack("<13I2Q", 37, 1, width, 1, depth, layers, 1, 1, 0,
                          104, len(dfd), 0, 0, 0, 0))
    length = max(1, layers) * max(1, depth) * width * 4
    return header + struct.pack("<3Q", start, length, length) + dfd


def enable_sparse(file):
    if os.name == "nt":
        import ctypes
        import msvcrt
        kernel = ctypes.WinDLL("kernel32", use_last_error=True)
        done = ctypes.c_uint32()
        handle = ctypes.c_void_p(msvcrt.get_osfhandle(file.fileno()))
        if not kernel.DeviceIoControl(handle, 0x900C4, None, 0, None, 0,
                                      ctypes.byref(done), None):  # FSCTL_SET_SPARSE
            raise OSError("This test requires a volume supporting sparse files")
    else:
        # Verify hole support cheaply before writing at a multi-GiB position.
        file.seek(1024 * 1024)
        file.write(b"x")
        file.flush()
        if os.fstat(file.fileno()).st_blocks * 512 >= 512 * 1024:
            raise OSError("This test requires a volume supporting sparse files")
        file.seek(0)
        file.truncate()


def invoke(*args, preload=None):
    flags = ["--import", preload.as_uri()] if preload else []
    return subprocess.run(["node", *flags, str(CLI), *map(str, args)], cwd=ROOT,
                          capture_output=True, text=True, timeout=20)


def verify_batch(temp, ktx, source, trace, start, probes, edge, count):
    # The order crosses a 4 GiB boundary, reverses two neighboring images,
    # then repeats the very last image. Read traffic is observed on the input fd.
    order = [count - 1, edge, count - 2, 0, count - 1]
    keys = [f"0:{layer}:0:0" for layer in order]
    dest = temp / "sparse-batch.bin"
    run = invoke("batch-standard", source, dest, *keys, preload=trace)
    assert run.returncode == 0, run.stderr
    assert dest.read_bytes() == b"".join(probes[i] for i in order)
    summary = json.loads(run.stdout)
    assert (summary["bytes"], summary["fetchedBytes"], summary["requests"]) == (40, 32, 3)
    assert summary["slices"] == [
        {"key": key, "offset": i * STRIDE, "length": STRIDE} for i, key in enumerate(keys)]
    reads = json.loads(run.stderr.strip())
    assert reads == [["0", 80], ["80", start - 80], [str(start), STRIDE],
                     [str(start + edge * STRIDE), STRIDE],
                     [str(start + (count - 2) * STRIDE), STRIDE * 2]], reads
    before = dest.read_bytes()
    failed = invoke("batch-standard", source, dest, keys[0])
    assert failed.returncode != 0 and dest.read_bytes() == before

    absent = temp / "absent-batch.bin"
    for bad in ("0:0:0", "0:0:x:0", "0:-1:0:0", "0:0:0:1", f"0:{count}:0:0"):
        failed = invoke("batch-standard", source, absent, keys[0], bad, preload=trace)
        assert failed.returncode != 0 and not absent.exists(), bad
        assert json.loads(failed.stderr.strip().splitlines()[-1]) == [["0", 80], ["80", start - 80]]

    # Two copies of the same 32 MiB + 4 byte image overflow the CLI's 64 MiB
    # output cap. This must be refused even though only one range is needed.
    wide = temp / "wide-image.ktx2"
    width = (8 << 20) + 1
    with wide.open("wb") as file:
        enable_sparse(file)
        header = prefix(1, width=width)
        file.write(header)
        file.truncate(len(header) + width * 4)
    failed = invoke("batch-standard", wide, absent, "0:0:0:0", "0:0:0:0", preload=trace)
    assert failed.returncode != 0 and "output budget" in failed.stderr, failed.stderr
    assert not absent.exists()
    assert json.loads(failed.stderr.strip().splitlines()[-1]) == [["0", 80], ["80", len(header) - 80]]

    compressed = ROOT / "fixtures/preview-zstd.ktx2"
    repeated = temp / "two-tail-images.bin"
    twice = invoke("batch-standard", compressed, repeated, "8:0:0:0", "8:0:0:0")
    assert twice.returncode == 0, twice.stderr
    summary = json.loads(twice.stdout)
    assert (summary["bytes"], summary["requests"], summary["decodedBytes"]) == (8, 1, 4)
    assert repeated.read_bytes() == bytes([32, 48, 40, 255]) * 2
    print("Sparse batch: five requested images, 40 output bytes, exactly three payload reads / "
          "32 bytes; invalid selections, duplicate-amplified byte cap and overwrite checked")

    volume = temp / "volume.ktx2"
    slices = [bytes([z + 21]) * STRIDE for z in range(5)]
    volume.write_bytes(prefix(0, depth=len(slices)) + b"".join(slices))
    if ktx:
        subprocess.run([ktx, "validate", volume], check=True)
    volume_output = temp / "picked-slabs.raw"
    run = invoke("batch-standard", volume, volume_output, "0:0:0:4", "0:0:0:2", "0:0:0:3")
    assert run.returncode == 0 and volume_output.read_bytes() == slices[4] + slices[2] + slices[3]
    stats = json.loads(run.stdout)
    assert (stats["bytes"], stats["fetchedBytes"], stats["requests"]) == (24, 24, 1)
    print("2x1x5 volume: three selected depth slices match independent pixels in one request")

    if ktx:
        cube = ROOT / "fixtures/array-cube.ktx2"
        coords = [(1, 1, 4), (0, 0, 5), (1, 1, 3), (1, 1, 4)]
        expected = []
        for i, (level, layer, face) in enumerate(coords):
            oracle = temp / f"cube-oracle-{i}.raw"
            subprocess.run([ktx, "extract", "--raw", "--level", str(level), "--layer", str(layer),
                            "--face", str(face), cube, oracle], check=True)
            expected.append(oracle.read_bytes())
        run = invoke("batch-standard", cube, absent, *[f"{m}:{l}:{f}:0" for m, l, f in coords])
        assert run.returncode == 0 and absent.read_bytes() == b"".join(expected), run.stderr
        entries = json.loads(run.stdout)["slices"]
        assert [(part["offset"], part["length"]) for part in entries] == [(0, 16), (16, 64),
                                                                           (80, 16), (96, 16)]
        print("Cross-mip cubemap batch: four slices in input order match four Khronos extracts")


def verify(temp, ktx):
    small = temp / "three-layers.ktx2"
    body = [b"orange!!", b"purple!!", b"yellow!!"]
    small.write_bytes(prefix(3) + b"".join(body))
    if ktx:
        subprocess.run([ktx, "validate", small], check=True)
    saved = temp / "saved.raw"
    for index, expected in enumerate(body):
        output = temp / f"layer{index}.raw"
        run = invoke("extract-standard", small, 0, index, 0, 0, output)
        assert run.returncode == 0 and output.read_bytes() == expected, run.stderr
    saved.write_bytes(b"existing user data")
    failed = invoke("extract-standard", small, 0, 1, 0, 0, saved)
    assert failed.returncode != 0 and saved.read_bytes() == b"existing user data"
    print("Independent 2x1 array: three layers match, existing output preserved")

    count = UINT31 + 1
    info = prefix(count)
    start = len(info)
    edge = (UINT32 - start) // STRIDE
    assert start + edge * STRIDE < UINT32 < start + (edge + 1) * STRIDE
    probes = {0: b"first000", edge: b"cross4GB", count - 2: b"near-end", count - 1: b"last-u32"}
    source = temp / "wide-layer-index.ktx2"
    with source.open("wb") as file:
        enable_sparse(file)
        file.write(info)
        for index, data in probes.items():
            file.seek(start + index * STRIDE)
            file.write(data)
    manifest = invoke("inspect-standard", source)
    assert manifest.returncode == 0, manifest.stderr
    parsed = json.loads(manifest.stdout)
    assert parsed["layers"] == count
    assert int(parsed["levels"][0]["byteLength"]) == count * STRIDE
    assert source.stat().st_size == start + count * STRIDE

    # Trace actual reads of the input fd by the unmodified public command.
    trace = temp / "observe-reads.mjs"
    trace.write_text("""
import fs from "node:fs";
import { syncBuiltinESMExports } from "node:module";
let inputFd;
const reads = [];
const open = fs.openSync, read = fs.readSync;
fs.openSync = function (path, ...args) {
  const fd = open.call(this, path, ...args);
  if (String(path) === process.argv[3]) inputFd = fd;
  return fd;
};
fs.readSync = function (fd, buffer, offset, length, position) {
  const n = read.apply(this, arguments);
  if (fd === inputFd) reads.push([String(position), n]);
  return n;
};
syncBuiltinESMExports();
process.on("exit", () => console.error(JSON.stringify(reads)));
""", encoding="utf-8")
    for index, texels in probes.items():
        path = temp / f"sparse-{index}.raw"
        result = invoke("extract-standard", source, 0, index, 0, 0, path, preload=trace)
        assert result.returncode == 0, result.stderr
        assert path.read_bytes() == texels
        reads = json.loads(result.stderr.strip())
        expected = [["0", 80], ["80", start - 80], [str(start + index * STRIDE), STRIDE]]
        assert reads == expected, (reads, expected)
    print(f"Sparse {source.stat().st_size}-byte KTX2: read {start} metadata bytes + "
          f"{STRIDE} texel bytes for each of four layer IDs, including a 4 GiB crossing "
          f"and UInt32 layer {count - 1}")
    verify_batch(temp, ktx, source, trace, start, probes, edge, count)

    absent = temp / "absent.raw"
    for bad in ("-1", "0.5", "1e0", str(count), str(UINT32), str(UINT32 + 1)):
        failed = invoke("extract-standard", source, 0, bad, 0, 0, absent)
        assert failed.returncode != 0 and not absent.exists(), bad
    assert saved.read_bytes() == b"existing user data"
    again = invoke("extract-standard", source, 0, count - 1, 0, 0, absent)
    assert again.returncode == 0 and absent.read_bytes() == probes[count - 1], again.stderr
    print("Six invalid layer values refused without creating output; valid retry matched")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ktx", help="also check the small synthetic array using Khronos ktx")
    opt = parser.parse_args()
    work = ROOT / "work"
    work.mkdir(exist_ok=True)
    with TemporaryDirectory(prefix="cli-file-ranges-", dir=work) as temp:
        verify(Path(temp), opt.ktx)


if __name__ == "__main__":
    main()
