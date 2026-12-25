#!/usr/bin/env bash
set -euo pipefail

scripts="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
runtime="$work/Container Stack.app/Contents/Resources/container"
mkdir -p "$runtime/bin"
for file in LICENSE NOTICE.md; do
    printf 'fixture\n' > "$runtime/$file"
done
for plugin in container-runtime-linux container-network-vmnet container-core-images machine-apiserver build builder; do
    path="$runtime/libexec/container/plugins/$plugin/bin"
    mkdir -p "$path"
    cp /usr/bin/true "$path/$plugin"
done
cp /usr/bin/true "$runtime/bin/container-apiserver"

# Use the independent benchmark pin so changing only the packaged build fails CI.
pin() {
    sed -n "s/^readonly $1=\"\\([^\"]*\\)\"$/\\1/p" "$scripts/prepare-benchmark-host.sh"
}
export EXPECTED_VERSION="$(pin CONTAINER_VERSION)"
export EXPECTED_COMMIT="$(pin CONTAINER_COMMIT)"
cat > "$runtime/bin/container" <<'CLI'
#!/bin/sh
test "$1" = --version || exit 1
echo "container CLI version $EXPECTED_VERSION (build: release, commit: $EXPECTED_COMMIT)"
CLI
chmod +x "$runtime/bin/container"
check() { "$scripts/prepare-container-runtime.sh" --check "$runtime"; }
reject() {
    local output
    if output="$(check 2>&1)" || [[ "$output" != *"$1"* ]]; then
        printf 'Expected rejection naming %s, got %s\n' "$1" "$output" >&2
        exit 1
    fi
}
check
EXPECTED_COMMIT=wrong-build reject wrong-build
for file in LICENSE NOTICE.md bin/container-apiserver; do
    mv "$runtime/$file" "$work/removed"
    reject "$file"
    mv "$work/removed" "$runtime/$file"
done
chmod a-x "$runtime/bin/container"
reject bin/container

# Intercept the publisher locally. No credentials, Homebrew or network access required.
cat > "$work/zamokctl" <<'STUB'
#!/usr/bin/env bash
set -eu
if [[ "$1" == --version ]]; then echo 1.11.0; exit 0; fi
[[ "$1" == cask ]]
shift
while [[ $# -gt 0 ]]; do
    case "$1" in
        --metadata) metadata="$2" ;;
        --set) exit 1 ;;
    esac
    shift 2
done
python3 - "$metadata" <<'CHECK'
import json, sys
with open(sys.argv[1]) as source:
    metadata = json.load(source)
assert not metadata.get("dependsOnFormulae")
assert {"inApp": "Contents/MacOS/cstack"} in metadata["binary"]
CHECK
STUB
chmod +x "$work/zamokctl"
touch "$work/manifest.json" "$work/test.dmg"
PATH="$work:/usr/bin:/bin" TAP_GITHUB_TOKEN=fixture CASK_METADATA="" \
    "$scripts/publish-cask.sh" "$work/test.dmg" 0.0.0 v0.0.0
printf 'Passed bundled runtime and cask checks.\n'
