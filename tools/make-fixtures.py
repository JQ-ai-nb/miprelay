#!/usr/bin/env python3
"""Build deterministic texture samples with Khronos KTX-Software 4.4.2."""

import argparse
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]


def preview_pixels(side):
    return bytes(
        channel
        for y in range(side)
        for x in range(side)
        for channel in (
            32 + (192 * x // side),
            48 + (128 * y // side),
            224 if (x * 16 // side + y * 16 // side) % 2 else 40,
            255,
        )
    )


def face_pixels(side, mip, layer, face):
    return bytes((32 + 96 * layer, 16 + 40 * face, 64 + 96 * mip, 255)) * (side * side)


def create(ktx, directory, out, images, width, height, format_name, flags=()):
    inputs = []
    for i, data in enumerate(images):
        path = directory / f"pixels-{i}.bin"
        path.write_bytes(data)
        inputs.append(path)
    subprocess.run(
        [ktx, "create", "--raw", "--format", format_name, "--width", str(width),
         "--height", str(height), *flags, *inputs, out],
        check=True,
    )
    subprocess.run([ktx, "validate", out], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ktx", default="ktx", help="Khronos ktx executable")
    parser.add_argument("--output", default=ROOT / "fixtures", type=Path)
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory() as temp:
        directory = Path(temp)
        pyramid = [preview_pixels(256 >> mip) for mip in range(9)]
        create(args.ktx, directory, output / "preview.ktx2", pyramid, 256, 256,
               "R8G8B8A8_UNORM", ("--levels", "9"))
        create(args.ktx, directory, output / "preview-zstd.ktx2", pyramid, 256, 256,
               "R8G8B8A8_UNORM", ("--levels", "9", "--zstd", "3"))
        faces = [
            face_pixels(4 >> mip, mip, layer, face)
            for mip in range(2)
            for layer in range(2)
            for face in range(6)
        ]
        create(args.ktx, directory, output / "array-cube.ktx2", faces, 4, 4,
               "R8G8B8A8_UNORM", ("--levels", "2", "--layers", "2", "--cubemap"))
        # Each BC3 block has constant opaque alpha and RGB565 red endpoints.
        red_bc3 = bytes.fromhex("ffff00000000000000f800f800000000")
        create(args.ktx, directory, output / "bc3.ktx2",
               [red_bc3 * 4, red_bc3, red_bc3, red_bc3], 8, 8,
               "BC3_UNORM_BLOCK", ("--levels", "4"))


if __name__ == "__main__":
    main()
