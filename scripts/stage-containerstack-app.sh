#!/usr/bin/env bash
set -euo pipefail

readonly ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly CONFIGURATION="${CONFIGURATION:-release}"
readonly APP_VERSION="${APP_VERSION:-0.1.0}"
readonly BUILD_NUMBER="${BUILD_NUMBER:-1}"
readonly SOCKTAINER_BINARY="${SOCKTAINER_BINARY:-${HOME}/.local/bin/socktainer}"
readonly SPARKLE_PUBLIC_ED_KEY="${SPARKLE_PUBLIC_ED_KEY:-}"

# Vendoring the Apple Container runtime into the bundle. Off by default: the
# Homebrew channel pins the version through a keg-only `container@1.7.1`
# formula, which costs ~30 MB instead of ~500 MB. Turn it on for a standalone
# .app handed out outside Homebrew, where nothing else can guarantee the
# version. See docs/apple-container-distribution.md.
readonly VENDOR_CONTAINER_RUNTIME="${VENDOR_CONTAINER_RUNTIME:-0}"
readonly CONTAINER_RUNTIME_ROOT="${CONTAINER_RUNTIME_ROOT:-}"

output_bundle="${1:-${ROOT}/build/ContainerStack.app}"
if [[ "$output_bundle" != /* ]]; then
    output_bundle="${ROOT}/${output_bundle}"
fi

require_command() {
    command -v "$1" >/dev/null 2>&1 || {
        printf 'Missing required command: %s\n' "$1" >&2
        exit 1
    }
}

require_command swift
require_command install
require_command perl
require_command plutil
[[ -x "$SOCKTAINER_BINARY" ]] || {
    printf 'Socktainer binary not found: %s\nRun prepare-v1-runtime.sh first.\n' "$SOCKTAINER_BINARY" >&2
    exit 1
}
container_runtime_root=""
if [[ "$VENDOR_CONTAINER_RUNTIME" != "0" ]]; then
    container_runtime_root="${CONTAINER_RUNTIME_ROOT:-$("${ROOT}/scripts/prepare-container-runtime.sh" --print)}"
    [[ -x "$container_runtime_root/bin/container" ]] || {
        printf 'Vendored Apple Container not found: %s\n' "$container_runtime_root" >&2
        printf 'Run scripts/prepare-container-runtime.sh first.\n' >&2
        exit 1
    }
fi

if [[ -e "$output_bundle" ]]; then
    mv "$output_bundle" "${output_bundle}.previous.$(date +%Y%m%d-%H%M%S)"
fi

mkdir -p \
    "$output_bundle/Contents/MacOS" \
    "$output_bundle/Contents/Helpers" \
    "$output_bundle/Contents/Frameworks" \
    "$output_bundle/Contents/Library/LaunchAgents" \
    "$output_bundle/Contents/Resources"

swift build --configuration "$CONFIGURATION" --product ContainerStack
swift build --configuration "$CONFIGURATION" --product cstack
swift build --configuration "$CONFIGURATION" --product ContainerStackRuntime
bin_path="$(swift build --configuration "$CONFIGURATION" --product ContainerStack --show-bin-path)"
runtime_bin_path="$(swift build --configuration "$CONFIGURATION" --product ContainerStackRuntime --show-bin-path)"
cli_bin_path="$(swift build --configuration "$CONFIGURATION" --product cstack --show-bin-path)"

install -m 0755 "$bin_path/ContainerStack" "$output_bundle/Contents/MacOS/ContainerStack"
install -m 0755 "$cli_bin_path/cstack" "$output_bundle/Contents/MacOS/cstack"
install -m 0755 "$runtime_bin_path/ContainerStackRuntime" "$output_bundle/Contents/Helpers/ContainerStackRuntime"
install -m 0755 "$SOCKTAINER_BINARY" "$output_bundle/Contents/Helpers/socktainer"
install -m 0644 "$ROOT/Packaging/ContainerStack.icns" "$output_bundle/Contents/Resources/ContainerStack.icns"
install -m 0644 "$ROOT/Packaging/socktainer.LICENSE" \
    "$output_bundle/Contents/Resources/socktainer.LICENSE"
# The coding-agent skill. The app links the agents' skill folders to this copy, so it must keep
# its layout: scripts/cstack finds Contents/MacOS/cstack four levels up. `ditto` keeps the mode.
ditto "$ROOT/Packaging/AgentSkills" "$output_bundle/Contents/Resources/AgentSkills"
[[ -x "$output_bundle/Contents/Resources/AgentSkills/containerstack/scripts/cstack" ]] || {
    printf 'error: the agent skill was not staged with an executable scripts/cstack\n' >&2
    exit 1
}

# SwiftPM emits a flat resource directory with a `.bundle` suffix. Re-house it
# as a valid macOS resource bundle so zamokctl/codesign can traverse it while
# Bundle.url(forResource:) keeps finding the same paths.
#
# swiftbuild already nests the resources under Contents/Resources, with an
# Info.plist whose identifier comes from the checkout's directory name. Take
# only its resources so the nesting is not doubled and our identifier stays.
swiftpm_bundle="$bin_path/ContainerStack_ContainerStackApp.bundle"
resource_bundle="$output_bundle/Contents/Resources/ContainerStack_ContainerStackApp.bundle"
swiftpm_resources="$swiftpm_bundle"
if [[ -d "$swiftpm_bundle/Contents/Resources" ]]; then
    swiftpm_resources="$swiftpm_bundle/Contents/Resources"
fi
if [[ -d "$swiftpm_bundle" ]]; then
    mkdir -p "$resource_bundle/Contents/Resources"
    ditto "$swiftpm_resources" "$resource_bundle/Contents/Resources"
    "$ROOT/scripts/stage-welcome-release-resources.sh" "$ROOT" "$resource_bundle/Contents/Resources"
    install -m 0644 "$ROOT/Packaging/ContainerStackResources-Info.plist" \
        "$resource_bundle/Contents/Info.plist"
    # A release build draws a placeholder for a missing icon instead of failing.
    [[ -d "$resource_bundle/Contents/Resources/Lucide" ]] || {
        printf 'error: Lucide icons missing from %s\n' "$resource_bundle" >&2
        exit 1
    }
else
    echo "error: missing ContainerStack_ContainerStackApp.bundle next to $bin_path/ContainerStack" >&2
    exit 1
fi

# Sparkle is linked from SwiftPM's artifact cache, which exists only on a build
# machine. The app binary is linked with an @executable_path/../Frameworks rpath
# (see Package.swift), so the framework has to arrive here or every update check
# dies at launch with a missing dylib.
#
# `ditto` keeps the framework's version symlinks intact; cp -R would flatten
# Versions/Current and codesign refuses to seal the result.
#
# The artifact cache sits at the scratch root, which is not a fixed distance
# from bin_path: .build/<triple>/release under the native build system,
# .build/out/Products/Release under swiftbuild, which Swift 6.4 uses unasked.
sparkle_framework="$(
    find "${bin_path%%/.build/*}/.build/artifacts" \
        -type d -name 'Sparkle.framework' -path '*macos*' -print -quit 2>/dev/null || true
)"
[[ -n "$sparkle_framework" ]] || {
    printf 'error: Sparkle.framework not found; run swift build first\n' >&2
    exit 1
}
rm -rf "$output_bundle/Contents/Frameworks/Sparkle.framework"
ditto "$sparkle_framework" "$output_bundle/Contents/Frameworks/Sparkle.framework"

# The rpath is what makes the embedded copy reachable. Assert it rather than
# trusting Package.swift, since a linker-setting edit is invisible until launch.
otool -l "$output_bundle/Contents/MacOS/ContainerStack" \
    | grep -q '@executable_path/../Frameworks' \
    || { printf 'error: app binary has no Frameworks rpath\n' >&2; exit 1; }


# Keep the plugin resources and their original signatures together until Zamok
# signs the bundle. Check the fork's entitlements before it can replace them.
if [[ -n "$container_runtime_root" ]]; then
    printf '== staging vendored Apple Container ==\n'
    ditto "$container_runtime_root" "$output_bundle/Contents/Resources/container"
    "$ROOT/scripts/check-staged-cluster-plugins.sh" "$output_bundle"
    python3 "$ROOT/scripts/runtime-entitlements.py" check "$output_bundle"
fi

# Assert the provenance of the sidecar that actually landed in the bundle.
#
# socktainer stamps BUILD_GIT_COMMIT into itself (its Package.swift reads it,
# and prepare-v1-runtime.sh passes it), so the staged binary can be asked what
# it is instead of inferring it from some checkout's HEAD. Inferring was the
# earlier mistake: SOCKTAINER_BINARY can point anywhere, so a nearby checkout
# says nothing about what got copied. A release built by hand with a bare
# `swift build` reports "unspecified" and is refused here.
staged_socktainer_version="$("$output_bundle/Contents/Helpers/socktainer" --version 2>/dev/null || true)"
pinned_rev="$(grep -oE 'SOCKTAINER_REV="[0-9a-f]+"' "$ROOT/scripts/prepare-v1-runtime.sh" | cut -d'"' -f2)"

if [[ "$staged_socktainer_version" == *"$pinned_rev"* ]]; then
    printf 'socktainer: %s\n' "$staged_socktainer_version"
else
    printf 'warning: staged socktainer does not report the pinned revision %s (reported: %s)\n' \
        "${pinned_rev:0:12}" "${staged_socktainer_version:-<none>}" >&2
fi

# `|` as the delimiter because the key is base64 and routinely contains `/`.
perl -pe "s/__APP_VERSION__/$APP_VERSION/g; s/__BUILD_NUMBER__/$BUILD_NUMBER/g; s|__SPARKLE_PUBLIC_ED_KEY__|$SPARKLE_PUBLIC_ED_KEY|g" \
    "$ROOT/Packaging/Info.plist" \
    > "$output_bundle/Contents/Info.plist"

install -m 0644 "$ROOT/Packaging/com.containerstack.runtime.plist.in" \
    "$output_bundle/Contents/Library/LaunchAgents/com.containerstack.runtime.plist"

plutil -lint "$output_bundle/Contents/Info.plist"
plutil -lint "$resource_bundle/Contents/Info.plist"
plutil -lint "$output_bundle/Contents/Library/LaunchAgents/com.containerstack.runtime.plist"

printf 'Staged unsigned app bundle: %s\n' "$output_bundle"
