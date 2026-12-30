"""Run MipRelay's strict source checks with the same compiler locally and in CI."""

import argparse
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
BACKENDS = ("js", "wasm", "wasm-gc", "native")
COMPILER = "1.0.0-rc3+59b6157b9"


def moon(*args):
    print("+ moon", *args, flush=True)
    result = subprocess.run(
        ["moon", *args], cwd=ROOT, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        encoding="utf-8", errors="replace",
    )
    print(result.stdout, end="", flush=True)
    result.check_returncode()
    return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", choices=BACKENDS, action="append",
                        help="repeat to limit the run to specific supported backends")
    targets = parser.parse_args().target or BACKENDS
    tools = json.loads(moon("version", "--all", "--json"))["items"]
    actual = next(tool["version"] for tool in tools if tool["name"] == "moonc")
    if actual.split()[0] != "v" + COMPILER:
        raise SystemExit(f"Expected moonc {COMPILER}, found {actual}")
    moon("fmt", "--check")
    moon("info")
    for target in targets:
        moon("info", "--target", target)
        for mode in ("--debug", "--release"):
            flags = ("--target", target, mode, "--deny-warn")
            moon("check", *flags)
            moon("build", *flags)
            output = moon("test", *flags)
            counts = re.search(r"Total tests: (\d+), passed: (\d+), failed: (\d+)", output)
            if not counts:
                raise SystemExit(f"No test summary for {target} {mode}")
            total, passed, failed = map(int, counts.groups())
            if passed < 71 or passed != total or failed:
                raise SystemExit(f"Expected at least 71 passing tests for {target} {mode}")


if __name__ == "__main__":
    main()
