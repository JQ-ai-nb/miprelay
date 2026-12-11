"""Build a release archive and run a separate module against its public API."""

from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory
from zipfile import ZipFile


ROOT = Path(__file__).resolve().parents[1]
MODULE = "JQ-ai-nb/miprelay"
EXPECTED = "MipRelay: read one ZLIB mip and verified the 1x1 Raw thumbnail (4 bytes)"


def main():
    manifest = (ROOT / "moon.mod").read_text(encoding="utf-8")
    version = re.search(r'^version\s*=\s*"([^"]+)"', manifest, re.MULTILINE)
    if not version:
        raise RuntimeError("moon.mod is missing a release version")
    version = version.group(1)
    subprocess.run(["moon", "package"], cwd=ROOT, check=True)
    release = ROOT / "_build" / "publish" / f"JQ-ai-nb-miprelay-{version}.zip"

    with TemporaryDirectory(prefix="miprelay-consumer-") as temp:
        working = Path(temp)
        package = working / "release"
        consumer = working / "consumer"
        consumer.mkdir()
        with ZipFile(release) as archive:
            if archive.testzip() is not None:
                raise RuntimeError("corrupt Mooncakes archive")
            entries = {name.replace("\\", "/") for name in archive.namelist()}
            expected = {"moon.mod", "README.md", "LICENSE", "src/moon.pkg",
                        "src/standard/moon.pkg", "src/transform/moon.pkg",
                        "src/asset-demo/moon.pkg", "src/asset-demo/main.mbt"}
            private = {".git", ".mooncakes", "_build", "work", "deliverables"}
            if not expected.issubset(entries) or any(
                private.intersection(name.split("/")) for name in entries
            ):
                raise RuntimeError("unexpected package contents")
            # moon package on Windows can emit backslashes in member names.
            for member in archive.infolist():
                name = member.filename.replace("\\", "/")
                parts = name.split("/")
                if name.startswith("/") or ":" in name or ".." in parts:
                    raise RuntimeError("unexpected archive path")
                destination = package.joinpath(*parts)
                if member.is_dir():
                    destination.mkdir(parents=True, exist_ok=True)
                else:
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    destination.write_bytes(archive.read(member))

        sample = package / "src" / "asset-demo"
        for name in ("main.mbt", "moon.pkg"):
            (consumer / name).write_bytes((sample / name).read_bytes())
        (consumer / "moon.mod").write_text(
            f'name = "miprelay-check/consumer"\nimport {{ "{MODULE}@{version}", }}\n',
            encoding="utf-8",
        )
        (working / "moon.work").write_text(
            'members = ["release", "consumer"]\n', encoding="utf-8",
        )
        run = subprocess.run(
            ["moon", "run", ".", "--target", "wasm-gc", "--deny-warn"],
            cwd=consumer, capture_output=True, text=True,
        )
        if run.returncode or EXPECTED not in run.stdout:
            raise RuntimeError(run.stdout + run.stderr)
        print(f"Packaged {MODULE}@{version}, imported into a fresh MoonBit consumer")
        print(run.stdout.strip())


if __name__ == "__main__":
    main()
