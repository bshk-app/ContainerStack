# Shipping Apple Container with ContainerStack

ContainerStack supervises Apple Container; it does not install it. That leaves a
question every distribution channel has to answer separately: **how does the
user end up with the version this build was tested against?**

The pin lives in these places, and they must agree:

| | |
|---|---|
| `scripts/prepare-v1-runtime.sh` | `SOCKTAINER_REV` — the bridge |
| `RuntimeProcessConfiguration.pinnedContainerVersion` | Apple Container, currently `1.8.0` |
| `scripts/prepare-container-runtime.sh`, `scripts/prepare-v1-runtime.sh`, `scripts/prepare-benchmark-host.sh`, the `container@1.8.0` formula | the fork release tag, currently `1.8.0-bshk.1` |

Each fork build reports `1.8.0`, so `pinnedContainerVersion` cannot tell two of
them apart. Change the tag in all four files together, with the sha256 in
`prepare-container-runtime.sh` and in the formula, and the commit in
`prepare-benchmark-host.sh`. Before merging the release PR, compare the installer
URL, version and SHA-256 in the [public tap](https://github.com/bshk-app/homebrew-tap/blob/main/Formula/container%401.8.0.rb)
with the package in `prepare-container-runtime.sh`. The cask resolves its dependency
from `bshk-app/tap` even if a personal tap has a newer formula with the same name.

## Why a plain Homebrew dependency is not enough

Homebrew has no way to express a version constraint. `depends_on formula:
"container"` installs whatever homebrew-core holds that day. When Apple
Container's API moves, an unrelated `brew upgrade` breaks ContainerStack on a
machine nobody touched — and it breaks *silently*, because the cask cannot state
a version and Homebrew believes it did its job.

There are exactly two ways to make the pin reach a user.

---

## Channel 1 — Homebrew, via a versioned formula (current default)

Homebrew's own answer to pinning is to put the version in the formula's **name**:
`node@20`, `postgresql@16`. So the tap carries `container@1.8.0`.

The formula installs a fork build, not Apple's release: `beshkenadze/container`,
release `1.8.0-bshk.1`. The fork adds cluster start and stop commands and
protects stored data when names differ only in case. It also uses containerization
0.60.1 with a ReadStream fix and a bearer token reuse fix, and async-http-client
with four early-response fixes. Without the dependency fixes, the memory of
`container-core-images` grows with each image push, and each blob upload sends
its body two times. The fork has the same XPC API as Apple's 1.8.0. Move back to
Apple's release when an Apple Container release contains these fixes.

The formula lives in `bshk-app/homebrew-tap` as `Formula/container@1.8.0.rb` and
**only** there — a second copy in this repo would be one more pin to drift out of
sync, which is the failure this whole page exists to prevent. The link back to
the source is `RuntimeProcessConfiguration.pinnedContainerVersion`, which must
name the same version. The cask depends on `bshk-app/tap/container@1.8.0`; the
package that the formula downloads comes from `beshkenadze/container`.

Note what is and is not generated. `zamokctl cask` renders and pushes the **cask**
from `Packaging/Homebrew/cask-containerstack.json`, which `scripts/publish-cask.sh`
hands it — so the cask's inputs live here even though the cask itself does not. The
formula is a third-party dependency Zamok knows nothing about, so it is written
by hand. Two properties of it matter:

- **`keg_only :versioned_formula`** keeps it out of `PATH`, so it never shadows
  or conflicts with a homebrew-core `container`. Both can be installed at once.
- It installs the **signed and notarized release package** of the fork, not a
  source build.
  homebrew-core's formula runs `swift build` with Xcode 26 as a build
  dependency — minutes on a user's machine, and a toolchain most users of a GUI
  app do not have.

The dependency is declared on the Zamok product, not in a file here: set
`dependsOnFormulae` in `Packaging/Homebrew/cask-containerstack.json` to
`["bshk-app/tap/container@#{container}"]` and the
generated cask carries `depends_on formula:` on the next regeneration. The app
finds the formula at the stable
`/opt/homebrew/opt/container@1.8.0/bin/container`, which is first in
`RuntimeProcessConfiguration.containerSearchPaths`.

Bumping the version means a new formula file, a new `pinnedContainerVersion`, and
one line in the cask. Users who have not upgraded keep the old formula.

Cost: ~30 MB DMG, one artifact, one notarization.

---

## Channel 2 — a standalone `.app`, via vendoring

Outside Homebrew nothing can guarantee the version, so the app carries its own
copy. Turn it on with an environment variable:

```bash
./scripts/prepare-container-runtime.sh          # fetch + verify + unpack, once
VENDOR_CONTAINER_RUNTIME=1 task build:app       # stage an unsigned bundle
```

`prepare-container-runtime.sh` downloads the signed pkg of the fork, checks it against a
pinned sha256, expands it into a cache, and adds `LICENSE` and `NOTICE.md`.
`stage-containerstack-app.sh` copies the tree into the bundle and checks each
Mach-O's entitlements against the fork's pinned entitlements. Zamok signs the
bundle in both release flows. Use zamokctl 1.10.1 or later for the
`--nested-entitlements` flag on `package`.

Zamokctl 1.10.1 requires notarization for `package` and `release`. A local signing
trial without an Apple upload requires a Zamok signing-only command.

Cost: the bundle goes from ~30 MB to **~494 MB**, and notarization takes
proportionally longer.

### Four things that are not obvious

**It goes in `Contents/Resources`, not `Contents/Helpers`.** Under `Helpers`,
codesign walks the plugin tree as nested code, reaches a `config.toml` sitting
beside `bin/<plugin>`, and **refuses to sign the bundle at all** — leaving the
linker's ad-hoc signature in place. Verification then fails pointing at
`config.toml`, which is not the problem. Under `Resources` the same tree is
sealed as resources while its Mach-O keep their own signatures.

**Apple's pkg contains no licence.** Neither `LICENSE` nor `NOTICE.md` ships in
the installer, and Apache-2.0 §4a and §4d require both to accompany a
redistributed binary. They are fetched from the source tree at the same tag —
pinned to the tag, not a branch, so the text matches the binaries beside it.
`prepare-container-runtime.sh` refuses to produce a tree without them, and its
"already prepared" check requires them too: an earlier run that died between
unpacking and the licence fetch leaves a tree that runs fine and cannot legally
ship.

**Two binaries need the virtualization entitlement.** The fork signs
`container-runtime-linux` and `container-network-vmnet` with
`com.apple.security.virtualization` set to true. The other runtime Mach-O
files have no entitlements. Both release scripts use the rules in
`scripts/runtime-entitlements.py`, which also checks the staged signatures.
Run `python3 scripts/runtime-entitlements.py check path/to/ContainerStack.app`
to compare the entitlements after signing.

**Zamok signs deepest-first.** It discovers loose Mach-O files under
`Contents/Resources/container` and signs them before sealing the app.
`--nested-entitlements` uses `fnmatch(3)` on the bundle-relative path. The
first matching rule wins and `*` can cross directory separators. The rules
use exact paths so an unrelated file with the same name receives no
entitlement.

### Relocation is supported, not a trick

`container system start` takes `--install-root`, `--app-root` and `--log-root`;
Homebrew's own package relocates the runtime the same way. When the vendored copy
is present, `RuntimeProcessConfiguration.containerInstallRoot` is set and the flag
is passed. For a system install the flag is **omitted rather than emptied** — that
copy already knows its own root, and naming a wrong one sends the daemon looking
for plugins that are not there.

---

## Choosing

| | Homebrew | Standalone |
|---|---|---|
| Artifact | ~30 MB | ~494 MB |
| Version pinned by | formula name | the build itself |
| Extra machinery | a formula in the tap | none |

The two are not exclusive: the same source builds both, and
`resolvedContainerPath` prefers a vendored copy when one is present and falls
back to the search paths when it is not. What they cannot share is one DMG — a
vendored build is the fat one by definition.
