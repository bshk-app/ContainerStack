# Shipping Apple Container with ContainerStack

Sparkle, GitHub Releases and the Homebrew cask distribute the same DMG. The app
contains the runtime, plugins, cluster shim, Docker bridge and `cstack`. The cask
links `cstack` and has no Apple Container formula dependency. Docker CLI and
Compose remain separate tools.

## Upgrading from a system runtime

The app, supervisor and `cstack` prefer `Contents/Resources/container/bin/container`
and pass the matching `--install-root` on `system start`. An explicit
`CONTAINERSTACK_CONTAINER_PATH` still takes precedence. Unbundled development
builds fall back to the system search paths. The bundled bridge runs with
`--no-auto-start` so it cannot start a second CLI from PATH.

An app update replaces files while the old service can still be running.
ContainerStack checks the live server version, build and install location.
When they differ, the sidebar offers **Restart**. Save work before accepting.
A runtime restart stops containers, removes those created with `--rm` and can
stop Kubernetes clusters. See the [cluster guide](kubernetes.md#restart-the-runtime).
From a terminal, use `cstack runtime restart`.

No system-wide installer runs during an app update. The runtime keeps its
default application data directory. Older Homebrew packages can stay installed.
A bare `container` in the shell can still refer to that older installation.
To check the runtime inside the app, use:

```sh
/Applications/ContainerStack.app/Contents/Resources/container/bin/container --version
/Applications/ContainerStack.app/Contents/Resources/container/bin/container system status
```

## Build and verification

1. Run `scripts/prepare-v1-runtime.sh build-socktainer` or set `SOCKTAINER_BINARY`
   to a bridge built at the pinned revision. The separate `prepare` command
   changes the machine's runtime and is unnecessary for packaging.
2. Run `task build:app`. Staging calls `scripts/prepare-container-runtime.sh`
   to download the fork installer, verify its SHA-256, expand the payload
   without installing it and add `LICENSE` and `NOTICE.md` from the same tag.
   The cache lives under `~/Library/Application Support/ContainerStack/container-runtime`.
   Use `CONTAINERSTACK_RUNTIME_CACHE` to select another cache.
3. Staging checks the packaged CLI version and commit, executables, Kubernetes
   plugin resources, shim architecture, entitlements and bridge revision.
   Both release scripts force bundling. Only local staging accepts
   `VENDOR_CONTAINER_RUNTIME=0` or a pre-expanded `CONTAINER_RUNTIME_ROOT`.

The payload lives in `Contents/Resources` because the plugin directories also
contain non-code files such as `config.toml`. Zamok signs the nested executables
before the app. `scripts/runtime-entitlements.py rules` supplies both packaging
commands with explicit paths for `container-runtime-linux` and
`container-network-vmnet`. Only those two need `com.apple.security.virtualization`.
Verify a signed copy with `python3 scripts/runtime-entitlements.py check /path/to/ContainerStack.app`.

## Updating the pins

- Set the runtime tag, package SHA-256 and CLI commit in
  `scripts/prepare-container-runtime.sh`. Current release:
  [1.8.0-bshk.1](https://github.com/beshkenadze/container/releases/tag/1.8.0-bshk.1).
- Update `RuntimeProcessConfiguration.pinnedContainerVersion`, the runtime and
  bridge pins in `scripts/prepare-v1-runtime.sh` and the benchmark host script
  together. Check the bridge's Apple Container and Containerization dependency
  versions against the release. The fork adds cluster start/stop and protections
  for names differing only in case.
- Review the runtime plugin list and entitlement rules. Run the staging checks
  and test an upgrade from the previous release before publishing.
