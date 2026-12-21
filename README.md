# ContainerStack

[![CI](https://github.com/bshk-app/ContainerStack/actions/workflows/ci.yml/badge.svg)](https://github.com/bshk-app/ContainerStack/actions/workflows/ci.yml)

A native macOS app and `cstack` CLI for Apple Container, with a Docker-compatible
socket via [socktainer](https://github.com/beshkenadze/socktainer).

The GUI never replaces `/var/run/docker.sock`. The Docker CLI context
`containerstack` is created only when you turn **Use as Docker Context** on.

## Interface

[Shared runtimes](docs/shared-runtimes.md) let matching `docker run -i --rm` sessions
share one VM. Turn on a group in Settings > Shared Runtimes. Each shared container
is one trust domain.

[Kubernetes clusters](docs/kubernetes.md) run locally. Manage them from the
Kubernetes sidebar or with `cstack cluster`.

[![Container list with runtime actions and inspector](docs/images/containers.png)](docs/images/containers.png)

<p align="center"><sub>Compose-aware container groups, lifecycle actions, logs, ports, and runtime state.</sub></p>

[![Image browser with search and inspector](docs/images/images.png)](docs/images/images.png)

<p align="center"><sub>Searchable image inventory with run, delete, size, architecture, and usage details.</sub></p>


## Install and update

Download [ContainerStack](https://github.com/bshk-app/ContainerStack/releases/latest)
or install the Homebrew cask. Bundled builds carry Apple Container and the Docker
bridge together. Sparkle updates both with the app. You can keep an existing
Homebrew runtime installed.

If the sidebar says **Update ready**, save your work and choose **Restart**.
This switches the running services to the bundled runtime. Stopping disposable
containers (`--rm`) deletes their writable layers. The app keeps the existing data
directory. See [runtime distribution](docs/apple-container-distribution.md).

## Build

Requires macOS 26 on Apple Silicon and Swift 6.2+.

```sh
scripts/prepare-v1-runtime.sh build-socktainer
scripts/stage-containerstack-app.sh build/ContainerStack.app
open build/ContainerStack.app
```

The staging script downloads and verifies the pinned runtime on the first build.
Set `SOCKTAINER_BINARY` to reuse a matching bridge build. Docker CLI and Compose
are separate tools.

## Socket

Default: `unix://$HOME/.containerstack/docker.sock`.

```sh
export DOCKER_HOST="unix://$HOME/.containerstack/docker.sock"
docker info
```

## Release

`zamokctl` owns the release signature: codesign, notarization, stapling, and DMG
packaging all happen inside the CLI. GitHub Releases stores the DMG and GitHub
Pages serves the EdDSA-signed Sparkle feed, so no server sits between a release
and its users.

Releases run themselves: release-please keeps one open PR that bumps `VERSION`
and drafts a `CHANGELOG.md` section from conventional commits. Rewrite that
section into prose a user would want in an update panel, merge, and CI tags the
commit, publishes the asset, signs the feed and updates the cask.

```sh
task signing:notary-profile   # once per Mac, through AgentVault
task release PUBLISH=0        # local dry run: no feed, no cask
task release                  # local release, if you need one without the PR
```

Copy `agentvault.yaml.example` to the gitignored `agentvault.yaml` and point its
three logical fields at the 1Password notarization item before the one-time setup.

`CHANGELOG.md` is the release-notes SSOT. The section matching `VERSION` becomes
both the Sparkle update description and the GitHub Release body, byte-for-byte
from the same extracted Markdown file.

## License

MIT. Lucide icons are ISC (`Sources/ContainerStackApp/Resources/Lucide/LICENSE`).
The app includes the Apache-2.0 licenses for socktainer and Apple Container,
along with the runtime's notice file.
