#!/usr/bin/env python3
"""Check the pinned runtime entitlements and emit the same rules for Zamok."""

import argparse
from pathlib import Path
import plistlib
import subprocess
import sys


PACKAGING = Path(__file__).resolve().parents[1] / "Packaging"
RUNTIME = Path("Contents/Resources/container")
# Runtime 1.8.0-bshk.1 gives every other Mach-O an empty entitlement set.
RULES = {
    Path("libexec/container/plugins/container-network-vmnet/bin/container-network-vmnet"):
        "container-runtime.entitlements",
    Path("libexec/container/plugins/container-runtime-linux/bin/container-runtime-linux"):
        "container-runtime.entitlements",
}


def check(bundle):
    runtime = bundle / RUNTIME
    if not runtime.is_dir():
        raise ValueError(f"Missing vendored runtime: {runtime}")
    missing = set(RULES)
    for path in sorted(runtime.rglob("*")):
        if path.is_symlink() or not path.is_file():
            continue
        if not subprocess.check_output(["file", "-b", path]).startswith(b"Mach-O"):
            continue

        relative = path.relative_to(runtime)
        expected = {}
        if relative in RULES:
            expected = plistlib.loads((PACKAGING / RULES[relative]).read_bytes())
            missing.remove(relative)

        slices = subprocess.check_output(["lipo", "-archs", path], text=True).split()
        for arch in slices:
            result = subprocess.run(
                ["codesign", "-d", "--arch", arch, "--entitlements", "-", "--xml", path],
                capture_output=True,
            )
            if result.returncode:
                raise ValueError(f"{relative} ({arch}): {result.stderr.decode().strip()}")
            actual = plistlib.loads(result.stdout) if result.stdout else {}
            if plistlib.dumps(actual) != plistlib.dumps(expected):
                raise ValueError(
                    f"{relative} ({arch}): expected entitlements {expected}, found {actual}"
                )
    if missing:
        raise ValueError(f"Missing Mach-O for entitlement rule: {min(missing)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("rules")
    commands.add_parser("check").add_argument("bundle", type=Path)
    args = parser.parse_args()
    if args.command == "rules":
        for relative, entitlements in RULES.items():
            print(f"{RUNTIME / relative}={PACKAGING / entitlements}")
    else:
        check(args.bundle)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f"Runtime entitlements: {error}")
