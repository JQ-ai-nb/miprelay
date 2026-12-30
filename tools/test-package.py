"""Exercise the release in a separate MoonBit module, optionally via Mooncakes."""

import argparse
import json
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
MODULE = "JQ-ai-nb/miprelay"
EXPECTED = "MipRelay: read one ZLIB mip and verified the 1x1 Raw thumbnail (4 bytes)"
CHECK = "Consumer: 3x2 two-layer RGBA8 -> ZLIB -> cropped Zstd, both layers match"
SPARSE_CHECK = "Consumer: three selections, one raw file read, original layer order preserved"
ASSET_CHECK = "Consumer: generated two thumbnails, read one compressed frame, staged a 2x2 atlas tile"
TILE_CHECK = "Consumer: three overlapping tiles, one ZLIB frame, 24 ordered bytes"


def consumer_manifest(*, with_transform, with_mipmap=False):
    imports = [MODULE, f"{MODULE}/standard", "moonbitlang/core/debug"]
    if with_transform:
        imports.append(f"{MODULE}/transform")
    if with_mipmap:
        imports.append(f"{MODULE}/mipmap")
    return ('import {\n' + ''.join(f'  "{name}",\n' for name in imports)
            + '}\npkgtype(kind: "executable")\nsupported_targets = "wasm-gc"\n')


# A consumer's own two-layer, non-square image and fixed expected thumbnail pixels.
# It does not import MipRelay's tests, sample code or fixtures.
SOURCE = r"""
fn verify() -> Unit raise {
  let base = b"abcdefghijklmnopqrstuvwxABCDEFGHIJKLMNOPQRSTUVWX"
  let tail = b"abcdWXYZ"
  let input = @miprelay.write_rgba8(3, 2, [base, tail], array_layers=2)
  let compressed = @transform.rebuild(input, encoding=Zlib(6))
  let result = @transform.rebuild(compressed, first=1, count=1, encoding=Zstd(3))
  let image = @standard.open_bytes(result)
  assert_eq(image.header.width, 1U)
  assert_eq(image.header.height, 1U)
  assert_eq(image.header.layer_count, 2U)
  assert_eq(image.header.scheme, 2U)
  let level = image.level(0)
  let pos = level.span.offset.to_int()
  let packed = result[pos:pos + level.span.length.to_int()]
  let decoded = @transform.decode_mip(image, 0, packed, output_limit=8)
  assert_eq(decoded, tail)
  let slice = image.subresource_span(0, 1U, 0U, 0U)
  assert_eq(slice.offset, 4UL)
  assert_eq(slice.length, 4UL)
  let at = slice.offset.to_int()
  assert_eq(decoded[at:at + slice.length.to_int()].to_owned(), b"WXYZ")
}
fn main {
  verify() catch { err => abort(@debug.to_string(err)) }
  println("Consumer: 3x2 two-layer RGBA8 -> ZLIB -> cropped Zstd, both layers match")
}
"""


SPARSE_SOURCE = r"""
fn verify() -> Unit raise {
  let file = @miprelay.write_rgba8(1, 1, [b"ABCDwxyz"], array_layers=2)
  let image = @standard.open_bytes(file)
  let a : @standard.SubresourceKey = { mip: 0, layer: 0U, face: 0U, depth_block: 0U }
  let b : @standard.SubresourceKey = { mip: 0, layer: 1U, face: 0U, depth_block: 0U }
  let plan = image.plan_raw_reads([b, a, b], max_request_bytes=8UL)
  assert_eq(plan.requests.length(), 1)
  let read = plan.requests[0]
  assert_eq(read.length, 8UL)
  let start = read.offset.to_int()
  let payload = file[start:start + 8]
  assert_eq(plan.slices.length(), 3)
  let expected = [b"wxyz", b"ABCD", b"wxyz"]
  for i, slice in plan.slices {
    assert_eq(slice.request, 0)
    let at = slice.offset.to_int()
    assert_eq(slice.length, 4UL)
    assert_eq(payload[at:at + 4].to_owned(), expected[i])
  }
}
fn main {
  verify() catch { err => abort(@debug.to_string(err)) }
  println("Consumer: three selections, one raw file read, original layer order preserved")
}
"""


ASSET_SOURCE = r"""
fn verify() -> Unit raise {
  // Two 3x2 planes with hand-computed averages. Transparent blue contributes
  // zero color, while each of three fully opaque colors has equal weight.
  let a = b"\xff\x00\x00\xff\x00\x00\xff\x00\xff\x00\x00\xff"
  let b = b"\x00\xff\x00\xff\x00\x00\xff\xff\xff\xff\xff\xff"
  let chain = @mipmap.generate_rgba8(3, 2, a+a+b+b, planes=2, byte_limit=56)
  assert_eq(chain.length(), 2)
  assert_eq(chain[1], b"\xff\x00\x00\xaa\x55\xaa\xaa\xff")
  // Consumers must be able to name the stream and advance it using only its API.
  let stream : @mipmap.RgbaMipStream =
    @mipmap.stream_rgba8(3, 2, a+a+b+b, planes=2, byte_limit=56)
  for i, expected in chain {
    guard stream.next() is Some((level, data)) else { abort("missing level") }
    assert_eq(level.mip, i)
    assert_eq(data, expected)
  }
  assert_true(stream.next() is None)
  let raw = @miprelay.write_rgba8(3, 2, chain, array_layers=2)
  let atlas = @standard.open_bytes(raw)
  let tile = atlas.plan_raw_region(
    { mip: 0, layer: 1U, face: 0U, depth_block: 0U },
    { x: 1U, y: 0U, width: 2U, height: 2U },
  )
  assert_eq(tile.requests.length(), 2)
  assert_eq(tile.output_bytes, 16UL)
  let mut pixels = b""
  for span in tile.requests {
    let at = span.offset.to_int()
    pixels = pixels + raw[at:at + span.length.to_int()].to_owned()
  }
  let row = b"\x00\x00\xff\xff\xff\xff\xff\xff"
  assert_eq(pixels, row + row)
  let layout = @miprelay.lookup_format(37).staging_layout(2, 2)
  let mapped = layout.pack(pixels)
  assert_eq(layout.bytes_per_row, 256)
  assert_eq(mapped[256:264].to_owned(), row)
  assert_eq(layout.unpack(mapped), pixels)
  let encoded = @transform.rebuild(raw, encoding=Zlib(6))
  let archive = @standard.open_bytes(encoded)
  let left : @standard.SubresourceKey = { mip: 1, layer: 0U, face: 0U, depth_block: 0U }
  let right : @standard.SubresourceKey = { mip: 1, layer: 1U, face: 0U, depth_block: 0U }
  let selection = @transform.plan_selections(archive, [right, left, right], decoded_limit=8, output_limit=12)
  let mut reads = 0
  let result = selection.execute(span => {
    reads += 1
    assert_eq(span, archive.level(1).span)
    let at = span.offset.to_int()
    encoded[at:at + span.length.to_int()].to_owned()
  })
  assert_eq(reads, 1)
  assert_eq(result, b"\x55\xaa\xaa\xff\xff\x00\x00\xaa\x55\xaa\xaa\xff")
}
fn main {
  verify() catch { err => abort(@debug.to_string(err)) }
  println("Consumer: generated two thumbnails, read one compressed frame, staged a 2x2 atlas tile")
}
"""


TILE_SOURCE = r"""
fn verify() -> Unit raise {
  let raw = @miprelay.write_rgba8(3, 1, [b"abcdefghijkl"])
  let file = @transform.rebuild(raw, encoding=Zlib(6))
  let image = @standard.open_bytes(file)
  let key : @standard.SubresourceKey = { mip: 0, layer: 0U, face: 0U, depth_block: 0U }
  let left : @transform.RegionSelection = {
    key, rect: { x: 0U, y: 0U, width: 2U, height: 1U },
  }
  let right : @transform.RegionSelection = {
    key, rect: { x: 1U, y: 0U, width: 2U, height: 1U },
  }
  let plan = @transform.plan_regions(
    image, [right, left, right], decoded_limit=12, output_limit=24, max_requests=1,
  )
  assert_eq(plan.read_count(), 1)
  let reader : @transform.SelectionReader = plan.reader()
  let span = reader.next_request().unwrap()
  assert_eq(span, image.level(0).span)
  let at = span.offset.to_int()
  reader.accept(file[at:at + span.length.to_int()].to_owned(), range=span)
  assert_true(reader.next_request() is None)
  let result = reader.finish()
  assert_eq(plan.decoded_bytes, 12)
  assert_eq(result.length(), 24)
  assert_eq(result, b"efghijklabcdefghefghijkl")
  assert_eq(reader.finish(), result)
  // The synchronous path must consume the same single frame.
  let mut reads = 0
  let repeated = plan.execute(request => {
    reads += 1
    assert_eq(request, span)
    file[at:at + request.length.to_int()].to_owned()
  })
  assert_eq(reads, 1)
  assert_eq(repeated, result)
}
fn main {
  verify() catch { err => abort(@debug.to_string(err)) }
  println("Consumer: three overlapping tiles, one ZLIB frame, 24 ordered bytes")
}
"""


def run_consumer(consumer, expected):
    result = subprocess.run(["moon", "run", ".", "--target", "wasm-gc", "--deny-warn"],
                            cwd=consumer, capture_output=True, encoding="utf-8", errors="replace")
    # Moon may report manifest warnings on stderr even with --deny-warn and exit 0.
    if (result.returncode or expected not in result.stdout.splitlines()
            or re.search(r"^Warning:", result.stderr, re.MULTILINE)):
        raise RuntimeError(result.stdout + result.stderr)
    print(result.stdout.strip())


def check_archive(release, package):
    with ZipFile(release) as archive:
        if archive.testzip() is not None:
            raise RuntimeError("corrupt Mooncakes archive")
        entries = {name.replace("\\", "/") for name in archive.namelist()}
        expected = {"moon.mod", "README.md", "LICENSE", "THIRD_PARTY_NOTICES.md",
                    "third_party/gaato-zstd-0.6.1/NOTICE.txt",
                    "third_party/gaato-zstd-0.6.1/Zstandard-BSD.txt", "src/moon.pkg",
                    "src/standard/moon.pkg", "src/transform/moon.pkg",
                    "src/asset-demo/moon.pkg", "src/asset-demo/main.mbt"}
        private = {".git", ".mooncakes", "_build", "work", "deliverables", "node_modules"}
        if not expected.issubset(entries) or any(
            private.intersection(n.split("/")) or n.endswith("/pkg.generated.mbti") for n in entries
        ):
            raise RuntimeError(f"unexpected archive contents; missing {sorted(expected - entries)}")
        for member in archive.infolist():
            name = member.filename.replace("\\", "/")
            parts = name.split("/")
            if name.startswith("/") or ":" in name or ".." in parts:
                raise RuntimeError("unexpected archive path")
            dest = package.joinpath(*parts)
            if member.is_dir():
                dest.mkdir(parents=True, exist_ok=True)
            else:
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(archive.read(member))


def version_of(manifest):
    text = manifest.read_text(encoding="utf-8")
    if not re.search(r'^name\s*=\s*"JQ-ai-nb/miprelay"\s*$', text, re.MULTILINE):
        raise RuntimeError("unexpected release namespace")
    return re.search(r'^version\s*=\s*"([^"]+)"', text, re.MULTILINE).group(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--registry", action="store_true",
                        help="require the exact public release; do not use a local archive or workspace")
    parser.add_argument("--registry-version", metavar="X.Y.Z",
                        help="verify this published version even when the checkout is newer")
    args = parser.parse_args()
    registry = args.registry
    if args.registry_version and (not registry or not re.fullmatch(
            r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)", args.registry_version)):
        parser.error("--registry-version requires --registry and a numeric X.Y.Z version")
    version = args.registry_version or version_of(ROOT / "moon.mod")
    spec = f"{MODULE}@{version}"
    with TemporaryDirectory(prefix="miprelay-consumer-") as temp:
        working = Path(temp).resolve()
        if any((base / file).exists() for base in (working, *working.parents)
               for file in ("moon.work", "moon.work.json", "moon.mod", "moon.mod.json")):
            raise RuntimeError("temporary directory must be outside all modules/workspaces")
        consumer = working / "consumer"
        consumer.mkdir()
        (consumer / "moon.mod").write_text(
            f'name = "miprelay-check/consumer"\nimport {{ "{spec}", }}\n', encoding="utf-8")
        if registry:
            # A successful local compilation alone could have used a workspace override.
            response = subprocess.run(["moon", "view", spec, "--json"], cwd=consumer,
                                      capture_output=True, encoding="utf-8", errors="replace")
            if response.returncode or json.loads(response.stdout).get("status") != "success":
                raise SystemExit(f"Public registry did not confirm {spec}:\n" + response.stdout + response.stderr)
            record = json.loads(response.stdout)["result"]
            if (record.get("module"), record.get("version"), record.get("yanked")) != (MODULE, version, False):
                raise RuntimeError("registry returned a different or deprecated release")
            subprocess.run(["moon", "update"], cwd=consumer, check=True)
        else:
            subprocess.run(["moon", "package"], cwd=ROOT, check=True)
            release = ROOT / "_build" / "publish" / f"JQ-ai-nb-miprelay-{version}.zip"
            package = working / "release"
            check_archive(release, package)
            (working / "moon.work").write_text('members = ["release", "consumer"]\n', encoding="utf-8")
            for name in ("main.mbt", "moon.pkg"):
                (consumer / name).write_bytes((package / "src" / "asset-demo" / name).read_bytes())
            run_consumer(consumer, EXPECTED)
        (consumer / "moon.pkg").write_text(consumer_manifest(with_transform=True), encoding="utf-8")
        (consumer / "main.mbt").write_text(SOURCE, encoding="utf-8")
        run_consumer(consumer, CHECK)
        version_tuple = tuple(int(part) for part in version.split("."))
        if version_tuple >= (0, 4, 0):
            (consumer / "moon.pkg").write_text(consumer_manifest(with_transform=False), encoding="utf-8")
            (consumer / "main.mbt").write_text(SPARSE_SOURCE, encoding="utf-8")
            run_consumer(consumer, SPARSE_CHECK)
        if version_tuple >= (0, 5, 0):
            (consumer / "moon.pkg").write_text(
                consumer_manifest(with_transform=True, with_mipmap=True), encoding="utf-8")
            (consumer / "main.mbt").write_text(ASSET_SOURCE, encoding="utf-8")
            run_consumer(consumer, ASSET_CHECK)
        if version_tuple >= (0, 6, 0):
            (consumer / "moon.pkg").write_text(consumer_manifest(with_transform=True), encoding="utf-8")
            (consumer / "main.mbt").write_text(TILE_SOURCE, encoding="utf-8")
            run_consumer(consumer, TILE_CHECK)
        if registry:
            path = consumer / ".mooncakes" / "JQ-ai-nb" / "miprelay" / "moon.mod"
            if not path.is_file() or version_of(path) != version:
                raise RuntimeError("the exact registry version could not be confirmed in the consumer")
        print(f"Verified {spec} from " + ("the public registry" if registry else "the local release archive"))


if __name__ == "__main__":
    main()
