#!/usr/bin/env python3
"""Cross-check KTX2 envelopes and payloads with Khronos KTX-Software."""

import argparse
from dataclasses import dataclass
import json
import os
from pathlib import Path
import struct
import subprocess
from tempfile import TemporaryDirectory
import zlib


ROOT = Path(__file__).resolve().parents[1]
SCHEMES = {
    "KTX_SS_NONE": 0,
    "KTX_SS_BASIS_LZ": 1,
    "KTX_SS_BASIS_LZ_ETC1S": 1,
    "KTX_SS_ZSTD": 2,
    "KTX_SS_ZLIB": 3,
}
SECTIONS = ("dataFormatDescriptor", "keyValueData", "supercompressionGlobalData")


@dataclass(frozen=True)
class Fixture:
    name: str
    width: int
    height: int
    levels: int
    depth: int = 0
    layers: int = 0
    faces: int = 1
    format: str = "R8G8B8A8_UNORM"
    bytes_per_texel: int = 4
    options: tuple = ()


CASES = (
    Fixture("1d-r16", 9, 0, 3, format="R16_UNORM", bytes_per_texel=2),
    Fixture("1d-array-r8", 9, 0, 3, layers=2, format="R8_UNORM", bytes_per_texel=1),
    Fixture("rgb8-npot", 13, 7, 3, format="R8G8B8_UNORM", bytes_per_texel=3),
    Fixture("d16s8", 8, 4, 3, format="D16_UNORM_S8_UINT", bytes_per_texel=4),
    Fixture("d32s8", 8, 4, 3, format="D32_SFLOAT_S8_UINT", bytes_per_texel=8),
    Fixture("rgb64", 8, 4, 3, format="R64G64B64_SFLOAT", bytes_per_texel=24),
    Fixture(
        "srgb-metadata", 9, 7, 3, format="R8G8B8A8_SRGB",
        options=("--assign-texcoord-origin", "bottom-left", "--swizzle", "bgra"),
    ),
    Fixture("volume-zlib", 9, 7, 3, depth=5, options=("--zlib", "6")),
    Fixture("array-zstd", 13, 7, 3, layers=3, options=("--zstd", "3")),
    Fixture("cube", 8, 8, 3, faces=6),
    Fixture("cube-array", 8, 8, 3, layers=2, faces=6),
    Fixture("basis-etc1s", 16, 8, 3, layers=2, options=("--encode", "basis-lz", "--threads", "1")),
    Fixture("basis-uastc-raw", 16, 8, 3, options=("--encode", "uastc", "--threads", "1")),
    Fixture(
        "basis-uastc-zstd", 16, 8, 3,
        options=("--encode", "uastc", "--threads", "1", "--zstd", "3"),
    ),
    Fixture(
        "basis-uastc-zlib", 16, 8, 3,
        options=("--encode", "uastc", "--threads", "1", "--zlib", "6"),
    ),
    Fixture("runtime-mips", 8, 4, 0, options=("--runtime-mipmap",)),
)
VOLUME_ARRAY = Fixture("volume-array", 6, 5, 3, depth=4, layers=2)


def invoke(*args, environment=None):
    return subprocess.run(
        [str(arg) for arg in args],
        cwd=ROOT, capture_output=True, text=True, encoding="utf-8",
        errors="replace", env=environment, timeout=60,
    )


def command(*args, environment=None):
    result = invoke(*args, environment=environment)
    if result.returncode:
        raise RuntimeError(f"{args[0]} {args[1]} exited {result.returncode}\n"
                           f"{result.stdout}{result.stderr}")
    return result.stdout


def cli(*args, ktx):
    environment = dict(os.environ, MIPRELAY_KTX=ktx)
    return json.loads(command("node", ROOT / "tools/miprelay.mjs", *args,
                              environment=environment))


def pattern(width, height, bytes_per_texel, seed):
    return bytes(
        (x * (19 + channel * 5) + y * (13 + channel * 7) +
         seed * (37 - channel * 6) + (x * y % 17) * 3) % 256
        for y in range(height)
        for x in range(width)
        for channel in range(bytes_per_texel)
    )


def fixture_texels(case, width, height, seed):
    if case.format == "D16_UNORM_S8_UINT":
        return b"".join(struct.pack("<HBx", (i * 1439 + seed) % 65536, (i * 5 + seed) % 256)
                        for i in range(width * height))
    if case.format == "D32_SFLOAT_S8_UINT":
        return b"".join(struct.pack("<fBxxx", ((i + seed) % 32) / 31, (i * 5 + seed) % 256)
                        for i in range(width * height))
    if case.format == "R64G64B64_SFLOAT":
        return b"".join(struct.pack("<ddd", i / 17, seed / 19, (i + seed) / 23)
                        for i in range(width * height))
    return pattern(width, height, case.bytes_per_texel, seed)


def create(ktx, directory, case):
    out = directory / f"{case.name}.ktx2"
    inputs = []
    for mip in range(max(1, case.levels)):
        width = max(1, case.width >> mip)
        height = max(1, case.height >> mip)
        depth = max(1, case.depth >> mip)
        for _ in range(max(1, case.layers) * case.faces * depth):
            path = directory / f"pixels-{len(inputs)}.raw"
            path.write_bytes(fixture_texels(case, width, height, len(inputs) + mip))
            inputs.append(path)

    flags = ["--raw", "--format", case.format, "--width", case.width,
             "--height", max(1, case.height)]
    if case.levels:
        flags.extend(["--levels", case.levels])
    if not case.height:
        flags.append("--1d")
    if case.depth:
        flags.extend(["--depth", case.depth])
    if case.layers:
        flags.extend(["--layers", case.layers])
    if case.faces == 6:
        flags.append("--cubemap")
    command(ktx, "create", *flags, *case.options, *inputs, out)
    return out


def ktx_info(ktx, path, allowed_warnings=()):
    flags = ["--format", "json"]
    if not allowed_warnings:
        flags.append("--warnings-as-errors")
    report = json.loads(command(ktx, "validate", *flags, path))
    warnings = {message["id"] for message in report["messages"] if message["type"] == "warning"}
    assert report["valid"] and warnings <= set(allowed_warnings), path.name
    info = json.loads(command(ktx, "info", "--format", "json", path))
    assert info["valid"], f"Invalid output in Khronos validator: {path.name}"
    return info


def reference(case, info):
    header = info["header"]
    actual = tuple(header[key] for key in (
        "pixelWidth", "pixelHeight", "pixelDepth", "layerCount", "faceCount", "levelCount",
    ))
    assert actual == (case.width, case.height, case.depth, case.layers, case.faces, case.levels), actual


def assert_manifest(actual, source, khronos):
    header = khronos["header"]
    fields = {
        "width": header["pixelWidth"],
        "height": header["pixelHeight"],
        "depth": header["pixelDepth"],
        "layers": header["layerCount"],
        "faces": header["faceCount"],
        "levelCount": header["levelCount"],
        "vkFormat": struct.unpack_from("<I", source, 12)[0],
        "typeSize": header["typeSize"],
        "supercompressionScheme": SCHEMES[header["supercompressionScheme"]],
    }
    for key, value in fields.items():
        assert actual[key] == value, (key, actual[key], value)
    expected = khronos["index"]["levels"]
    assert len(actual["levels"]) == len(expected)
    for index, (found, wanted) in enumerate(zip(actual["levels"], expected)):
        for field in ("byteOffset", "byteLength", "uncompressedByteLength"):
            assert found[field] == str(wanted[field]), (index, field, found[field], wanted[field])


def span(source, entry):
    start = entry["byteOffset"]
    end = start + entry["byteLength"]
    return source[start:end]


def assert_rewrite(source, source_info, rewritten, rewritten_info, first_mip=0, count=None):
    expected_header = dict(source_info["header"])
    if count is not None:
        expected_header["levelCount"] = count
        for key in ("pixelWidth", "pixelHeight", "pixelDepth"):
            if expected_header[key]:
                expected_header[key] = max(1, expected_header[key] >> first_mip)
    assert expected_header == rewritten_info["header"]
    first = source.read_bytes()
    second = rewritten.read_bytes()
    old = source_info["index"]
    new = rewritten_info["index"]
    dfd, _, sgd = SECTIONS
    assert span(first, old[dfd]) == span(second, new[dfd]), "Changed DFD"
    if count is None or not old[sgd]["byteLength"]:
        assert span(first, old[sgd]) == span(second, new[sgd]), "Changed SGD"
    else:
        # This crop case is a 2D ETC1S array. ImageDesc is one 20-byte
        # record per level, layer, and face, following the 20-byte SGD header.
        header = source_info["header"]
        assert header["pixelDepth"] == 0 and SCHEMES[header["supercompressionScheme"]] == 1
        per_level = 20 * max(1, header["layerCount"]) * header["faceCount"]
        old_sgd = span(first, old[sgd])
        expected_sgd = (old_sgd[:20] +
                        old_sgd[20 + first_mip * per_level : 20 + (first_mip + count) * per_level] +
                        old_sgd[20 + len(old["levels"]) * per_level :])
        assert expected_sgd == span(second, new[sgd]), "Incorrect ETC1S ImageDesc crop"

    old_keys = {k: v for k, v in source_info.get("keyValueData", {}).items() if k != "KTXwriter"}
    new_keys = dict(rewritten_info.get("keyValueData", {}))
    assert new_keys.pop("KTXwriter", "").startswith("MipRelay"), "KTXwriter was not updated"
    assert old_keys == new_keys, "Changed metadata other than KTXwriter"

    levels = old["levels"][first_mip:] if count is None else old["levels"][first_mip : first_mip + count]
    assert len(levels) == len(new["levels"])
    for index, (before, after) in enumerate(zip(levels, new["levels"])):
        assert before["uncompressedByteLength"] == after["uncompressedByteLength"], index
        assert span(first, before) == span(second, after), f"Changed level {index} payload"


def extract_reference(ktx, source, output, mip, layer, face, depth, case, target=None):
    flags = ["--raw", "--level", mip]
    if case.layers:
        flags.extend(["--layer", layer])
    if case.faces == 6:
        flags.extend(["--face", face])
    if case.depth:
        flags.extend(["--depth", depth])
    if target:
        flags.extend(["--transcode", target])
    command(ktx, "extract", *flags, source, output)
    return output.read_bytes()


def verify_payload(ktx, directory, case, source):
    # Pick a nonzero subresource where available; the dimensions of later mips
    # differ from level zero, and the last slice/layer/face has different bytes.
    mip = min(1, max(0, case.levels - 1))
    layer = max(0, case.layers - 1)
    face = case.faces - 1
    depth = max(0, (case.depth >> mip) - 1)
    target = "rgba8" if case.name.startswith("basis-") else None
    expected = extract_reference(ktx, source, directory / f"{case.name}-ref.bin",
                                 mip, layer, face, depth, case, target=target)
    written = directory / f"{case.name}-actual.bin"
    flags = ["--target", target] if target else []
    cli("extract-standard", source, mip, layer, face, depth, written, *flags, ktx=ktx)
    assert written.read_bytes() == expected, f"{case.name}: subresource differs"

    if target:
        transformed = directory / f"{case.name}-transcoded.ktx2"
        cli("transcode-standard", source, target, transformed, ktx=ktx)
        validated = ktx_info(ktx, transformed)
        assert validated["header"]["vkFormat"] == "VK_FORMAT_R8G8B8A8_UNORM"
        oracle = extract_reference(ktx, transformed, directory / f"{case.name}-transcoded.bin",
                                   mip, layer, face, depth, case)
        assert oracle == expected, f"{case.name}: transcoded subresource differs"


def verify_zlib(ktx, directory, case, source, info):
    raw = source.read_bytes()
    for mip, index in enumerate(info["index"]["levels"]):
        expected = zlib.decompress(span(raw, index))
        assert len(expected) == index["uncompressedByteLength"]
        output = directory / f"{case.name}-level-{mip}.bin"
        cli("level-standard", source, mip, output, ktx=ktx)
        assert output.read_bytes() == expected, f"{case.name}: level {mip} ZLIB output differs"


def verify_crop(ktx, directory, case, source, info):
    cropped = directory / f"{case.name}-crop.ktx2"
    cli("rewrite-standard", source, cropped, 1, 2, ktx=ktx)
    assert_rewrite(source, info, cropped, ktx_info(ktx, cropped), first_mip=1, count=2)
    layer = max(0, case.layers - 1)
    target = "rgba8" if case.name.startswith("basis-") else None
    for mip in range(2):
        depth = max(0, (case.depth >> (mip + 1)) - 1)
        before = extract_reference(ktx, source, directory / f"{case.name}-before-{mip}.bin",
                                   mip + 1, layer, 0, depth, case, target=target)
        after = extract_reference(ktx, cropped, directory / f"{case.name}-after-{mip}.bin",
                                  mip, layer, 0, depth, case, target=target)
        assert before == after, f"{case.name}: crop changed texel payload at mip {mip}"


def verify_invalid(ktx, directory, fixtures_only):
    ordinary = (directory / "rgb8-npot.ktx2").read_bytes()
    overlap = bytearray(ordinary)
    overlap[80:88] = ordinary[104:112]  # point base mip at the second mip
    basis = bytearray((directory / "basis-etc1s.ktx2").read_bytes())
    struct.pack_into("<QQ", basis, 64, 0, 0)  # clear the required BasisLZ SGD
    invalid = {"truncated-level": ordinary[:-1], "overlapping-levels": overlap, "missing-sgd": basis}
    environment = dict(os.environ, MIPRELAY_KTX=ktx)
    for name, data in invalid.items():
        file = directory / f"invalid-{name}.ktx2"
        file.write_bytes(data)
        assert invoke(ktx, "validate", "--warnings-as-errors", file).returncode != 0, name
        if not fixtures_only:
            result = invoke("node", ROOT / "tools/miprelay.mjs", "inspect-standard", file,
                            environment=environment)
            assert result.returncode != 0, f"Malformed input accepted: {name}"
    print(f"Malformed container checks: {len(invalid)} cases")


def verify_invalid_format(ktx, directory, fixtures_only):
    data = bytearray((directory / "srgb-metadata.ktx2").read_bytes())
    # typeSize=2 is a legal scalar size in general, but conflicts with RGBA8.
    struct.pack_into("<I", data, 16, 2)
    file = directory / "invalid-format-type-size.ktx2"
    file.write_bytes(data)
    assert invoke(ktx, "validate", file).returncode != 0
    if not fixtures_only:
        environment = dict(os.environ, MIPRELAY_KTX=ktx)
        result = invoke("node", ROOT / "tools/miprelay.mjs", "validate-standard", file,
                        environment=environment)
        assert result.returncode != 0 and "typeSize" in result.stderr, result.stderr
    print("Semantic VkFormat/typeSize checks: 1 case")


def make_volume_array(ktx, directory):
    # KTX 2.0.4 allows 3D arrays, which KTX-Software cannot create or load into a GPU.
    # Use one Khronos-authored volume and invert its texels for the second layer.
    case = VOLUME_ARRAY
    single = Fixture("volume-array-base", case.width, case.height, case.levels, depth=case.depth)
    base = create(ktx, directory, single)
    original = base.read_bytes()
    index = ktx_info(ktx, base)["index"]
    kvd_offset = index["keyValueData"]["byteOffset"]
    data = bytearray(original[:kvd_offset])
    writer = b"KTXwriter\0MipRelay test fixture\0"
    kvd = struct.pack("<I", len(writer)) + writer + bytes(-len(writer) % 4)
    data.extend(kvd)
    struct.pack_into("<I", data, 32, case.layers)
    struct.pack_into("<I", data, 60, len(kvd))
    for mip in reversed(range(case.levels)):
        texels = span(original, index["levels"][mip])
        size = len(texels) * case.layers
        struct.pack_into("<QQQ", data, 80 + 24 * mip, len(data), size, size)
        data.extend(texels)
        data.extend(bytes(255 - value for value in texels))

    source = directory / f"{case.name}.ktx2"
    source.write_bytes(data)
    mip = 1
    depth = max(0, (case.depth >> mip) - 1)
    seed = case.depth + depth + mip
    expected = bytes(255 - value for value in pattern(case.width >> mip, case.height >> mip,
                                                     case.bytes_per_texel, seed))
    return source, expected, mip, depth


def verify_volume_array(ktx, directory, fixtures_only):
    source, expected, mip, depth = make_volume_array(ktx, directory)
    # 3014 documents missing GPU API support for a legal container.
    allowed = (3014,)
    info = ktx_info(ktx, source, allowed)
    reference(VOLUME_ARRAY, info)
    if not fixtures_only:
        assert_manifest(cli("inspect-standard", source, ktx=ktx), source.read_bytes(), info)
        rewritten = directory / "volume-array-rewritten.ktx2"
        cli("rewrite-standard", source, rewritten, ktx=ktx)
        assert_rewrite(source, info, rewritten, ktx_info(ktx, rewritten, allowed))
        texels = directory / "volume-array-slice.bin"
        cli("extract-standard", rewritten, mip, 1, 0, depth, texels, ktx=ktx)
        assert texels.read_bytes() == expected, "3D array layer/slice order differs"
    print("volume-array: KTX structural validation (GPU-support warning allowed)"
          + (" and independently checked layer/slice bytes" if not fixtures_only else ""))


def verify_lossless_writes(ktx, directory):
    # A missing external executable proves that production lossless routes use
    # the MoonBit implementation. Khronos is used separately as the oracle.
    no_backend = str(directory / "absent-ktx")
    cases = {case.name: case for case in CASES}
    sources = (
        ("rgb8-npot", "zstd", 3, "KTX_SS_ZSTD"),
        ("rgb8-npot", "zlib", 6, "KTX_SS_ZLIB"),
        ("volume-zlib", "raw", 0, "KTX_SS_NONE"),
        ("array-zstd", "zlib", 6, "KTX_SS_ZLIB"),
        ("basis-uastc-zstd", "raw", 0, "KTX_SS_NONE"),
    )
    for name, codec, quality, scheme in sources:
        case = cases[name]
        source = directory / f"{name}.ktx2"
        output = directory / f"{name}-native-{codec}.ktx2"
        cli("compress-standard", source, codec, quality, output, ktx=no_backend)
        actual = ktx_info(ktx, output)
        original = ktx_info(ktx, source)
        reference(case, actual)
        assert actual["header"]["supercompressionScheme"] == scheme
        raw_source = source.read_bytes()
        raw_output = output.read_bytes()
        dfd, _, _ = SECTIONS
        assert span(raw_source, original["index"][dfd]) == span(raw_output, actual["index"][dfd])
        assert actual["keyValueData"]["KTXwriter"] == "MipRelay"
        options = actual["keyValueData"].get("KTXwriterScParams")
        assert options == (None if codec == "raw" else f"--{codec} {quality}")
        layer = max(0, case.layers - 1)
        for i in range(case.levels):
            depth = max(0, (case.depth >> i) - 1)
            target = "rgba8" if name.startswith("basis-") else None
            before = extract_reference(ktx, source, directory / f"{name}-{codec}-{i}-ref.bin",
                                       i, layer, 0, depth, case, target=target)
            after = extract_reference(ktx, output, directory / f"{name}-{codec}-{i}-out.bin",
                                      i, layer, 0, depth, case, target=target)
            assert before == after, f"{codec}: {name} changed mip {i}"
        print(f"MoonBit {name} -> {codec}: Khronos verified format and texels")

    for name in ("volume-zlib", "basis-uastc-zstd"):
        case = cases[name]
        source = directory / f"{name}.ktx2"
        legacy = directory / f"{name}-legacy.ktx2"
        unsized = bytearray(source.read_bytes())
        (dfd_offset,) = struct.unpack_from("<I", unsized, 48)
        unsized[dfd_offset + 20:dfd_offset + 28] = bytes(8)
        legacy.write_bytes(unsized)
        output = directory / f"{name}-restored.ktx2"
        cli("compress-standard", legacy, "raw", 0, output, ktx=no_backend)
        restored = ktx_info(ktx, output)
        reference(case, restored)
        (actual_offset,) = struct.unpack_from("<I", output.read_bytes(), 48)
        assert output.read_bytes()[actual_offset + 20:actual_offset + 28] == source.read_bytes()[
            dfd_offset + 20:dfd_offset + 28]
        data = directory / f"{name}-legacy-level.bin"
        cli("level-standard", source, 0, data, ktx=no_backend)
        assert span(output.read_bytes(), restored["index"]["levels"][0]) == data.read_bytes()
        print(f"Legacy {name}: restored DFD storage size and kept level bytes")

    basis = directory / "basis-etc1s.ktx2"
    invalid = directory / "basis-invalid-recompress.ktx2"
    result = invoke("node", ROOT / "tools/miprelay.mjs", "compress-standard",
                    basis, "zlib", 3, invalid, environment=dict(os.environ, MIPRELAY_KTX=no_backend))
    assert result.returncode and "transcode ETC1S" in result.stderr and not invalid.exists()


def verify_backend_writes(ktx, directory):
    cube = next(case for case in CASES if case.name == "cube")
    source = directory / f"{cube.name}.ktx2"
    for codec, model, scheme in (("basis-lz", "KHR_DF_MODEL_ETC1S", "KTX_SS_BASIS_LZ"),
                                 ("uastc", "KHR_DF_MODEL_UASTC", "KTX_SS_NONE")):
        output = directory / f"encoded-{codec}.ktx2"
        cli("encode-standard", source, codec, output, ktx=ktx)
        info = ktx_info(ktx, output)
        reference(cube, info)
        assert info["header"]["vkFormat"] == "VK_FORMAT_UNDEFINED"
        assert info["header"]["supercompressionScheme"] == scheme
        assert info["dataFormatDescriptor"]["blocks"][0]["colorModel"] == model
        assert cli("validate-standard", output, ktx=ktx)["valid"]
        expected = extract_reference(ktx, output, directory / f"encoded-{codec}-oracle.bin",
                                     1, 0, 5, 0, cube, target="rgba8")
        actual = directory / f"encoded-{codec}-actual.bin"
        cli("extract-standard", output, 1, 0, 5, 0, actual, "--target", "rgba8", ktx=ktx)
        assert actual.read_bytes() == expected and len(expected) == 64
    print("Khronos adapter writes: ETC1S and UASTC with validation and texel checks")


def verify(ktx, directory, fixtures_only):
    print(command(ktx, "--version").strip())
    for case in CASES:
        source = create(ktx, directory, case)
        info = ktx_info(ktx, source)
        reference(case, info)
        scheme = info["header"]["supercompressionScheme"]
        if not fixtures_only:
            assert_manifest(cli("inspect-standard", source, ktx=ktx), source.read_bytes(), info)
            rewritten = directory / f"{case.name}-rewritten.ktx2"
            cli("rewrite-standard", source, rewritten, ktx=ktx)
            assert_rewrite(source, info, rewritten, ktx_info(ktx, rewritten))
            verify_payload(ktx, directory, case, source)
            if scheme == "KTX_SS_ZLIB":
                verify_zlib(ktx, directory, case, source, info)
            if case.name in ("basis-etc1s", "volume-zlib", "rgb8-npot"):
                verify_crop(ktx, directory, case, source, info)
        scope = "Khronos fixture validated" if fixtures_only else "manifest, rewrite, and texels checked"
        print(f"{case.name}: {scheme}, {scope}")
    verify_volume_array(ktx, directory, fixtures_only)
    verify_invalid(ktx, directory, fixtures_only)
    verify_invalid_format(ktx, directory, fixtures_only)
    if not fixtures_only:
        verify_lossless_writes(ktx, directory)
        verify_backend_writes(ktx, directory)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ktx", default="ktx", help="Khronos ktx executable")
    parser.add_argument("--fixtures-only", action="store_true",
                        help="generate and validate the inputs before the JS bridge is built")
    parser.add_argument("--output", type=Path, help="keep generated samples in this directory")
    args = parser.parse_args()
    ktx = str(Path(args.ktx).resolve()) if Path(args.ktx).is_file() else args.ktx
    try:
        if args.output:
            args.output.mkdir(parents=True, exist_ok=True)
            verify(ktx, args.output.resolve(), args.fixtures_only)
        else:
            with TemporaryDirectory(prefix="miprelay-standard-") as temp:
                verify(ktx, Path(temp), args.fixtures_only)
    except (AssertionError, RuntimeError) as error:
        raise SystemExit(str(error)) from error


if __name__ == "__main__":
    main()
