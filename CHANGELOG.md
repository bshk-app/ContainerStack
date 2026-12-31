# Changelog

All notable changes to ContainerStack are recorded here, following
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

This file is the single source of truth for release notes: the section matching
`VERSION` becomes both the Sparkle update description and the GitHub release
body. A publish with no matching section is refused.

release-please drafts each section from conventional commits and opens a release
PR. Those lines are commit subjects; rewrite them in the PR into what a user
should read in an update panel. Notes jotted under `## [Unreleased]` between
releases belong in that section — move them there while reviewing.

## [0.16.0](https://github.com/bshk-app/ContainerStack/compare/v0.15.0...v0.16.0) (2026-12-31)


### Added

* add resource dashboard presentation ([7792c21](https://github.com/bshk-app/ContainerStack/commit/7792c21263ed3af36e8c5fcff33e4ab579a9972e))
* add the dashboard metrics model ([f064f4a](https://github.com/bshk-app/ContainerStack/commit/f064f4a2aab16c7ff346d537edc29a65b08d5e97))
* **app:** add engine settings and action results ([a66b716](https://github.com/bshk-app/ContainerStack/commit/a66b716bf416f3851ad8fc392bda49aab8f1059d))
* connect Overview to live dashboard metrics ([c8b64c8](https://github.com/bshk-app/ContainerStack/commit/c8b64c8385da42957878a4ef0cfcc5827b7a384d))
* **dashboard:** add disk accounting and consumer inventory ([d5ffb58](https://github.com/bshk-app/ContainerStack/commit/d5ffb58463914e6b5b44e96a08977e3e137b744c))
* **dashboard:** replace Overview with the resource Dashboard ([541aaf7](https://github.com/bshk-app/ContainerStack/commit/541aaf763a955170c17f8578cd536ea635e1260f))
* make Dashboard the default and route resource rows ([a5fe2f1](https://github.com/bshk-app/ContainerStack/commit/a5fe2f1b86cd458619d35deea57a4b2de69e0769))
* **welcome:** introduce the Dashboard step ([42af98f](https://github.com/bshk-app/ContainerStack/commit/42af98fcd6406d3d51d26ac5cea6dbaefb42333a))
* **welcome:** introduce the Dashboard step ([bc7c2cb](https://github.com/bshk-app/ContainerStack/commit/bc7c2cbd53f5b15903a571c66ca56fb738d4e422))


### Fixed

* align dashboard labels, bar scales, and resource names ([f06aa59](https://github.com/bshk-app/ContainerStack/commit/f06aa5902d998abf8e64f6d03cda3141d931cf2d))
* align dashboard rows and keep labels readable ([2504c1d](https://github.com/bshk-app/ContainerStack/commit/2504c1dfb39b5c0a0829de67e08015c7b0ab07a8))
* bound and coalesce Compose stack reads ([b8eb498](https://github.com/bshk-app/ContainerStack/commit/b8eb49860b0bf6487382732afaa2f028d40b11fc))
* clarify dashboard helper count and root retention ([33b5479](https://github.com/bshk-app/ContainerStack/commit/33b5479ea2ef406ebb112b44ae93d5a812eb0fc5))
* clarify dashboard rate and helper text ([aa8b2d4](https://github.com/bshk-app/ContainerStack/commit/aa8b2d44ad0cdaf76b2ae524397677f5e38f736a))
* clarify dashboard rows and helper status ([afc7f0c](https://github.com/bshk-app/ContainerStack/commit/afc7f0c7707cb1db90b834b7d36231b0498506dd))
* clarify single-VM offline status ([15d5f43](https://github.com/bshk-app/ContainerStack/commit/15d5f4307740d87595576b45c4ce30bfa57bd057))
* **cli:** use binary units for doctor memory limits ([2bc66ae](https://github.com/bshk-app/ContainerStack/commit/2bc66aee2e34c64a1c89bb290dd5b65a8e33a2a4))
* coalesce stack reloads and stabilize discovered IDs ([fa57194](https://github.com/bshk-app/ContainerStack/commit/fa571949fcd5c741480a22f2b4382cf03b7638cc))
* consume dashboard focus once and refresh stacks after recovery ([64ba0b4](https://github.com/bshk-app/ContainerStack/commit/64ba0b4c34a93fb60927aefbc009e142978c65d9))
* **core:** format binary memory sizes with macOS labels ([f277529](https://github.com/bshk-app/ContainerStack/commit/f2775298b7581758fbef6152f212030c2c15d025))
* **core:** promote rounded decimal byte sizes ([c88005d](https://github.com/bshk-app/ContainerStack/commit/c88005d877da0a48b4c28a42b4539db6172dd7ce))
* count each unmatched VM in dashboard CPU coverage ([fc5f2f7](https://github.com/bshk-app/ContainerStack/commit/fc5f2f724139e55e4d630fbfa9c4fc1ee9c6eb93))
* **dashboard:** correct capacity and disk refresh state ([7c0a2ee](https://github.com/bshk-app/ContainerStack/commit/7c0a2ee6190f7089cf05ecad0021cc888aeea0f1))
* **dashboard:** keep VMs with unreadable paths unverified ([760299f](https://github.com/bshk-app/ContainerStack/commit/760299fa1dd22aa0e95c1d7892021f0e1e308531))
* **dashboard:** use typed capacity and keep the recovery timer ([b38d96e](https://github.com/bshk-app/ContainerStack/commit/b38d96ebc62a4ca77863915f7597000005dc53ab))
* distinguish a failed CPU sample from the initial wait ([3a0a8a5](https://github.com/bshk-app/ContainerStack/commit/3a0a8a5c39bdd20600a71cf4e9f32c399abaaf6f))
* end timed-out Compose read trees ([0524927](https://github.com/bshk-app/ContainerStack/commit/05249271c79ed1e1478b4ec5305bfdff0836989a))
* enforce dashboard measurement coverage in the views ([5b6a3c0](https://github.com/bshk-app/ContainerStack/commit/5b6a3c079b60f065948cfcd0d5974e47bac810b1))
* expose whole-second CPU chart values to VoiceOver ([a9e08f5](https://github.com/bshk-app/ContainerStack/commit/a9e08f5bac53a9a81e0bfea8f52904ba5a508af8))
* fit unmeasured dashboard network labels ([5f4a121](https://github.com/bshk-app/ContainerStack/commit/5f4a121446d13a15b2d9998a32114dfce9dc5935))
* give positive dashboard fills a minimum width ([643db2e](https://github.com/bshk-app/ContainerStack/commit/643db2ededa630ee6010d1d37ba1607bee77fc77))
* guard inventory publication and retry dashboard inspects ([fa40482](https://github.com/bshk-app/ContainerStack/commit/fa404823cf60df9cb2cb53863278cfcfc4fb5413))
* hide CPU chart points when stats are unavailable ([7970089](https://github.com/bshk-app/ContainerStack/commit/7970089bc96039ddbf17ab0d17954d54c7ec8aea))
* identify dashboard disk rows by resource ([256b006](https://github.com/bshk-app/ContainerStack/commit/256b0065212bc94508976e48c503ba90daf6a7cd))
* keep dashboard chart history when clearing measurements ([4603c9e](https://github.com/bshk-app/ContainerStack/commit/4603c9ea0ce827e4be413157753c97f8cd641e6b))
* keep dashboard disk text and omit empty stopped tables ([db469d8](https://github.com/bshk-app/ContainerStack/commit/db469d8a75db665559e70a6420896d5764b96a0a))
* keep dashboard row names and details visible ([77efd7f](https://github.com/bshk-app/ContainerStack/commit/77efd7fd7171774e830630fd389de9cce5f073b3))
* leave dashboard rates blank on the first reply ([c86ad39](https://github.com/bshk-app/ContainerStack/commit/c86ad39d7e06904af94a5238ca965ef375c1fa78))
* limit dashboard cluster warnings to the current runtime epoch ([53b8c46](https://github.com/bshk-app/ContainerStack/commit/53b8c4612c575d689030a8178b22cb92360f8f5e))
* match dashboard row order and subtitle rules ([654db7e](https://github.com/bshk-app/ContainerStack/commit/654db7ebe43b19ad2f6d936d1258401139ea08fb))
* match dashboard rows and threshold warnings to their counts ([8aa5925](https://github.com/bshk-app/ContainerStack/commit/8aa5925a0aa8c3febd5ea4508b244b3520acf19f))
* match stopped groups by member image ([f4c8158](https://github.com/bshk-app/ContainerStack/commit/f4c81583b9274856de9c90ba372799d0ed6383d3))
* match the approved dashboard percentage format ([04bf26c](https://github.com/bshk-app/ContainerStack/commit/04bf26caaa01e7d7732d364e7abaf62340fc42d2))
* preserve dashboard chart history across hidden runtime changes ([ca59b1a](https://github.com/bshk-app/ContainerStack/commit/ca59b1adb9bb6bd40585c84bc6b44e899991b3ca))
* preserve dashboard disclosure during search ([d7a71ed](https://github.com/bshk-app/ContainerStack/commit/d7a71ede7c0a585fd764166ada0b8cbcc43d5c05))
* preserve dashboard empty-search text and reset disclosure ([f139dcf](https://github.com/bshk-app/ContainerStack/commit/f139dcfa341f0c66a064c8fae358e2a912822634))
* preserve dashboard metrics and reload stacks after inventory ([29f736e](https://github.com/bshk-app/ContainerStack/commit/29f736e8c0cf7dc9c7896e7ca7fcecab6988abd1))
* preserve dashboard samples as VM identity becomes known ([351453c](https://github.com/bshk-app/ContainerStack/commit/351453c20db3f67dab35ebd1de54f5ddcac50c93))
* preserve dashboard sampling identity and measurement coverage ([2356f5e](https://github.com/bshk-app/ContainerStack/commit/2356f5e7cc8ea9edc34dbcb52b1c4ceb517637a8))
* preserve measured dashboard CPU history during target changes ([514fe91](https://github.com/bshk-app/ContainerStack/commit/514fe9197ef7136cc662c2605a16f5a7b8bd4d61))
* preserve subsecond gaps in the CPU chart ([14bad7e](https://github.com/bshk-app/ContainerStack/commit/14bad7ee9cc1028dabd9d18365086515e67580df))
* preserve verified memory when the foreign bridge clears ([916397c](https://github.com/bshk-app/ContainerStack/commit/916397cff815610f4a8b28646222718319b51cff))
* publish cluster inventory to the dashboard by runtime epoch ([3222615](https://github.com/bshk-app/ContainerStack/commit/3222615e224adbdf02b63d5160af108bfc2ba6fa))
* publish dashboard status and inventory in request order ([2fcf04d](https://github.com/bshk-app/ContainerStack/commit/2fcf04d175af3bb92e3dfe097aeb1eab4c62b4a7))
* read dashboard disk capacity from a fresh file URL ([a21f9d0](https://github.com/bshk-app/ContainerStack/commit/a21f9d04f9b7386995e599559e01ff8b30ceef6e))
* record every published dashboard inventory list ([e891430](https://github.com/bshk-app/ContainerStack/commit/e8914302af8b03d8a0bbeec2ec563fa4c02986f4))
* refresh stack status and start dashboard samples on inventory ([a5dba24](https://github.com/bshk-app/ContainerStack/commit/a5dba240a562ff5053fbed59ebf41a4a13a18e37))
* render unknown dashboard amounts without qualifiers ([1025803](https://github.com/bshk-app/ContainerStack/commit/10258034c58b218698bfe37934ebfc6994684956))
* replace host scans when the dashboard bridge changes ([5a34214](https://github.com/bshk-app/ContainerStack/commit/5a34214722e1ca77277edb30655b2241f5dcb524))
* reserve time to reap children before the deadline ([080cc1d](https://github.com/bshk-app/ContainerStack/commit/080cc1d5c5674ac1f5c61e60a5af8d1066f8ba32))
* restore dashboard chart history without targets ([6a3ed5c](https://github.com/bshk-app/ContainerStack/commit/6a3ed5c7dd7fb1b83b8a91e738047c7c41434daf))
* restore dashboard CPU history on the first frame back ([f1ac9a4](https://github.com/bshk-app/ContainerStack/commit/f1ac9a4f9d259724a1de02b99f4faa5f5c1d7cd8))
* restore dashboard state on the first frame back ([4550542](https://github.com/bshk-app/ContainerStack/commit/45505423b769df10bdbf2eea31cb6cc7b25ef0d3))
* share dashboard status copy with fixtures ([ed7f8e6](https://github.com/bshk-app/ContainerStack/commit/ed7f8e66059c4fba131c28e3e768c70bcde7c523))
* show accurate disk coverage and reclaim actions ([d4a5642](https://github.com/bshk-app/ContainerStack/commit/d4a564216324bdb6b3a61550a0bac481ae388669))
* show chart gaps at the hover position ([50a3151](https://github.com/bshk-app/ContainerStack/commit/50a31516348d015ed423c5cb9290d7541ca75f29))
* show measuring while the first container list is pending ([dc84927](https://github.com/bshk-app/ContainerStack/commit/dc849279e31917ffaf7ebe5dca76de14ea86a7ad))
* show one decimal for gigabytes in the memory headline ([33e6a95](https://github.com/bshk-app/ContainerStack/commit/33e6a95ebd3daf29c01fcee213656373a286f344))
* show unavailable dashboard stats without measuring ([5569350](https://github.com/bshk-app/ContainerStack/commit/55693509e86af0130a758c21aaa53760e8b1b713))
* show unreadable VM help only after scan evidence ([f05603d](https://github.com/bshk-app/ContainerStack/commit/f05603d16da0ffe9772e55a66d793df1073370fc))
* start dashboard sampling after container inventory settles ([9dd647c](https://github.com/bshk-app/ContainerStack/commit/9dd647caad4e7587ee7857a0c268859403d79fd4))
* track dashboard VM departures from known lists ([1288cf4](https://github.com/bshk-app/ContainerStack/commit/1288cf4f9f134227df2b6f7d376c2594c9c88e8a))
* use model-resolved identities for dashboard stats ([5cb0f79](https://github.com/bshk-app/ContainerStack/commit/5cb0f79e222938e2ad2fe4f450d3d74be8d3041d))
* use retained dashboard scans without stale VM rows ([92be583](https://github.com/bshk-app/ContainerStack/commit/92be58342b6694a4f076242f51e764dbeabc1c3b))
* use the Core memory formatter in the dashboard ([6da3fe6](https://github.com/bshk-app/ContainerStack/commit/6da3fe6121dfa80beb2528c9917c80ad7aa8bf27))
* **welcome:** match the Dashboard readout to what is on screen ([fc1dfe2](https://github.com/bshk-app/ContainerStack/commit/fc1dfe2ac7ab41fc95b74f088d1c97927365b8ca))
* wrap dashboard copy at its design size ([f3b53ad](https://github.com/bshk-app/ContainerStack/commit/f3b53adfe05a18f7df222220fac7b15aa4391c02))


### Changed

* **dashboard:** use one vnode path boundary method ([5f2fecd](https://github.com/bshk-app/ContainerStack/commit/5f2fecd8065662e560167b0dd1352a9d72fc469e))
* name the uncached capacity URL ([d1ceb83](https://github.com/bshk-app/ContainerStack/commit/d1ceb835717937feaf5d10231111aaae668a158f))

## [0.15.0](https://github.com/bshk-app/ContainerStack/compare/v0.14.0...v0.15.0) (2026-12-30)

This release has no visible changes. The app and the `cstack` command work the same as in 0.14.0.

### Internal changes

This release adds code that a later release will use for a resource dashboard:

- The code reads the CPU, memory, network and disk counters of each container.
- The code reads the host memory that each container VM holds.

The app does not show this data yet.

## [0.14.0](https://github.com/bshk-app/ContainerStack/compare/v0.13.0...v0.14.0) (2026-12-25)

ContainerStack now ships with **Apple Container 1.8.0-bshk.1** and the Docker bridge. The in-app updater and Homebrew cask update them together. You can keep an existing Homebrew installation of Apple Container.

### Before you restart

If the sidebar shows **Update ready**, save your work before choosing **Restart**. Switching to the bundled runtime stops running containers and removes containers created with `--rm`, including their writable layers. A cluster created with `--rm` loses its nodes and their data.

### Kubernetes

- After a runtime restart, choose which eligible clusters to start again. By default they stay stopped. In a terminal, `cstack runtime restart` asks about each cluster. The `--yes` option leaves clusters stopped.
- The app and CLI check the restored clusters' APIs in parallel and report incomplete recovery. Doctor gives more detail about connection, certificate and kubeconfig problems.
- ContainerStack blocks concurrent cluster changes during a restart. If the active cluster list changes while you confirm, review it and retry.

### Runtime updates

Changing the app version alone no longer triggers a full runtime restart. When only the Docker bridge needs an update, containers and clusters keep running. ContainerStack checks the active server before replacing the bridge.

See the [Kubernetes guide](https://github.com/bshk-app/ContainerStack/blob/v0.14.0/docs/kubernetes.md) for recovery options and troubleshooting.

## [0.13.0](https://github.com/bshk-app/ContainerStack/compare/v0.12.0...v0.13.0) (2026-12-19)

Run local Kubernetes clusters from the new **Kubernetes** section or from the terminal with `cstack cluster`.

### Before you update

Kubernetes needs Apple Container **1.7.1-bshk.3**. The in-app updater updates only ContainerStack. If you use Homebrew, run `brew update` and `brew upgrade bshk-app/tap/container@1.7.1`. Save your work before restarting the runtime. A restart interrupts running containers and removes containers created with `--rm`, including data in their writable layers.

### Added

- **Kubernetes** creates, starts, stops and deletes clusters. Select a cluster to see its nodes, check API readiness and copy the command for `kubectl`. ContainerStack keeps its contexts in `~/.containerstack/kubeconfig` by default.
- **Overview** shows how many clusters are running. **Doctor** and `cstack doctor` flag missing nodes, unavailable APIs and unexpected stops. If you stop a cluster in the app or with `cstack cluster stop`, Doctor remembers your choice.
- **Restart Runtime** shows which clusters will be affected. Clusters stay stopped afterwards. Start them from Kubernetes or with `cstack cluster start NAME`.
- The Docker bridge protects cluster nodes from ordinary Docker stop and removal commands.

### Fixed

- Runtime checks keep the window responsive while waiting for system commands. Overlapping checks share the decision about which bridge owns the Docker socket.

See the [Kubernetes guide](https://github.com/bshk-app/ContainerStack/blob/v0.13.0/docs/kubernetes.md) for local images, networking and troubleshooting.

## [0.12.0](https://github.com/bshk-app/ContainerStack/compare/v0.11.0...v0.12.0) (2026-11-23)

Fixes for data loss in named volumes, in names that differ only in upper and lower case, and in `docker rename`. Update the app and the container runtime: `brew upgrade --cask containerstack` and `brew upgrade bshk-app/tap/container@1.7.1` (Apple Container 1.7.1-bshk.2). An app update through the app itself does not update the runtime.

### Added

- **Welcome window.** It opens after the first install, after an update to a new major version, and after an update that adds a step to it. It shows what ContainerStack adds to Apple Container. One step installs the `cstack` command in your `PATH` and, after you agree, the agent skill. Open it again from Help › Welcome to ContainerStack; Help › What's New in ContainerStack shows these notes.
- **Settings in panes.** Settings are grouped in a sidebar.
- **Window look.** One surface color with thin lines between areas.

### Fixed

- **Postgres volumes (0.1.0 to 0.11.0).** Creating a container whose environment sets `PGDATA` (every official `postgres` image does) on a named volume that held data and still had `lost+found` replaced the volume with an empty file system. The usual trigger was `docker compose up` recreating a Postgres service on a volume that another container, the `container` CLI, or ContainerStack before 0.9.0 had filled. If a database went missing after a `compose up`, restore it from a backup: the volume no longer holds it.
- **Shared volumes (0.9.0 to 0.11.0).** Creating a container on an empty named volume while another container ran on it replaced the volume under the running container, and that container's later writes were lost.
- **Names that differ only in case (all versions).** On the macOS default file system, `web` and `Web` share one storage folder in Apple Container. A volume create under the second spelling erased the first volume's data; a container create under it, and a later delete, removed the first container's files; a machine create overwrote the first machine's configuration. Apple Container 1.7.1-bshk.2 refuses such a name, and Docker answers 409 "Conflict. The container name … is already in use by container …".
- **`docker rename` (all versions).** Apple Container cannot rename, so ContainerStack deleted the container and created it again: a container that had run lost every file that it wrote outside its volumes and bind mounts, and its logs.
- **A container whose stored state fails to load** is kept at the next start of the runtime, not deleted.
- `-v name:/path:nocopy` works; before, the container failed to start.
- `cstack <command> --help` prints the usage instead of running the command, also when the help flag comes before `compose`.
- Container group dividers and the list rows have one style in every resource list.

### Changed: what is now refused or only warned

- A new volume is filled from the image (which also removes `lost+found`) only after the container was created, only when the volume is empty and clean, and only when no other container uses it, running or not. Otherwise the volume stays as it is, and `docker create`, `docker run` and `docker compose` print a warning that names the volume, says why, and says how to fix it.
- `nocopy` (also `volume-nocopy=true`) is honoured as in Docker: the volume is not filled from that mount.
- `docker rename` of a container that has run is refused with an error that says why. Create a new container under the new name from the same image instead, and copy data out of the old one first with `docker cp`. A container that was created and never started still renames, so `docker compose up` keeps re-creating services. A container that never ran can still be refused when ContainerStack cannot tell that it never ran: remove it and create it again.
- A rename to a name that differs from another container's name only in case is refused before anything changes, also when the runtime keeps its data on a case-sensitive volume, where it would have worked.
- A create that finds a folder left by an interrupted earlier create, with files in it, is refused with the folder's path and how to keep the files (`mv` it away). An empty folder is reused.

### What to do when a volume was not prepared

When another container already uses a new volume, when two services that share one new volume are created at the same time, or when `nocopy` is set, ContainerStack does not prepare the volume. When the container needs the image's files there, or Postgres refuses to start because of `lost+found`:

1. Stop every container that uses the volume.
2. Copy the files in, or run `docker run --rm -v <volume>:/v busybox rmdir /v/lost+found`.
3. Start the container again.

Or start the container that fills the volume first, or point `PGDATA` at a subdirectory.

### Known limitations

- The rename check runs before the delete. A container started with the `container` CLI at that moment is not seen and loses its files, as before.
- A volume is filled from the image only when Apple Container keeps its data in its default folder.
- When a create is refused because a storage folder that belongs to no container, volume or machine holds files, the message suggests an `mv` command. That command fails when the folder's path contains an apostrophe or when the name is about 250 characters long. Move the folder away by hand.
- When a container that has no network exists under a name that differs only in case from `buildkit`, `container build` fails with a misleading message. The same is true for `container cluster create` and a container under the cluster's name in another case. No data is changed.

## [0.11.0](https://github.com/bshk-app/ContainerStack/compare/v0.10.0...v0.11.0) (2026-11-17)

Shared runtimes: several `docker run -i --rm` sessions of one group can run in one VM, not one VM for each run. Both groups are off by default.

### Added

- **Shared runtimes.** Settings > Shared Runtimes has two groups: `mcp-catalog` (images `mcp/*`) and `stdio-sessions` (any plain `docker run -i --rm`). Turn on a group, then restart the Docker bridge once. Matching runs then start as sessions in one shared VM. See the [guide](https://github.com/bshk-app/ContainerStack/blob/main/docs/shared-runtimes.md).
- Containers shows a shared VM as a group with its sessions below it. A session has Stop and Logs. The group has Stop, with a confirmation that shows how many sessions end.
- The inspector tells why a run did not join a group, for example a TTY, a mount or a published port.
- Doctor shows whether shared runtimes are on. `cstack doctor` counts the sessions and counts the memory of each shared VM once.
- When the bridge runs without shared runtimes, ContainerStack removes the shared containers that an earlier bridge left.

### Fixed

- `docker events --until` no longer drops events that arrive shortly before the deadline.
- The DNS server for containers reports the port that it uses. Before, it reported the requested port also when that port was in use.

### Known limitations

- The sessions of one shared container are one trust domain: they run as one user on one writable file system. To keep a run separate, add `--label containerstack.group=none`.
- Sessions do not support `docker exec` or `docker cp`.

## [0.10.0](https://github.com/bshk-app/ContainerStack/compare/v0.9.0...v0.10.0) (2026-11-17)

The Docker bridge no longer stops when a client writes input to a container whose program has ended. Stop on a stack keeps its containers. A Homebrew install puts `cstack` in your PATH.

### Added

- **`cstack` in PATH.** The Homebrew cask links the `cstack` command into the Homebrew prefix.

### Fixed

- The Docker bridge no longer stops when a client writes input to a container whose program has ended, for example `yes | docker run -i --rm busybox head -1`. Before, this also ended the output of all other containers.
- Stop on a stack no longer removes its containers and network, so the stack can start again. Remove is a separate action. It removes the containers and the network and keeps the volumes.
- `docker ps -a` shows the exit code of a container that was stopped through the Docker API. Before, it showed `Exited (-1)`.
- `docker cp` into a container accepts a tar archive whose last file has no padding. Before, the request failed with HTTP 500.
- Kill events in `docker events` show Linux signal numbers, as Docker does.
- When the runtime helper stops, it also stops the Docker bridge. Before, the bridge continued to run.
- Images and volumes refresh every 60 seconds, so changes made outside the app appear in the lists and on the Overview.
- Images and Run no longer show the images of the runtime.
- After Stop, Start, Restart or Remove, the status message names the action. Before, it said "\<name\> is ready."
- The inspector keeps your choice after a quick switch between sections.
- The sidebar no longer moves while the inspector opens in a narrow window.
- The note under the default container size names `cstack doctor` as the place of the memory check.

## [0.9.0](https://github.com/bshk-app/ContainerStack/compare/v0.8.2...v0.9.0) (2026-11-15)

ContainerStack now runs on Apple Container 1.7.1. Settings has the default CPUs and memory of containers and of the image builder, and builders stop when they are idle.

### Added

- **Default container resources.** Settings has a new section, Default Container Resources. It sets the CPUs and memory of each container that is started with no limit: from Run Container, from Docker API clients such as `docker` and `docker compose`, and from the `container` CLI. The values are saved in Apple Container's `config.toml` (`[container]` table), so all three use the same numbers. A change applies to new containers after a restart of the Docker bridge. Before, such a container got 4 CPUs and 1024 MB.
- **Image builder size.** Settings > Image Builder sets the CPUs and memory of the image builder (`[build]` table of the same file). A running builder keeps its size; the new values apply the next time it starts.
- **Builders stop when idle.** A builder VM keeps the memory it has used until it stops. ContainerStack now stops a builder that has done no work for the time set in Settings > Image Builder > Stop when idle for: Never, 5, 10, 30 or 60 minutes. The default is 10 minutes. This applies to the Apple image builder and to buildx builder containers. A builder with a running build is not stopped. The build cache stays; the next build starts the builder again.
- **Restart of the Docker bridge only.** Restart Docker Bridge in Settings restarts only the Docker API bridge. Apple Container and the running containers stay up.
- **Skill for coding agents.** ContainerStack links a `containerstack` skill into the skill folders of Codex and Claude Code. The skill tells an agent to use `docker` and `docker compose` through ContainerStack. Settings > Coding Agents has the switch.

### Changed

- **Apple Container 1.7.1.** The runtime moves from 1.3.1 to 1.7.1. Existing images, volumes and containers stay. The first container after the update can take about 10 seconds to start.
- The Doctor's memory check now counts the image builder VM and names its part of the total.

### Fixed

- After an update of the app, the runtime starts when you open ContainerStack. Before, the Docker socket stayed dead until you pressed Start.
- The first start on a Mac with no default kernel now installs the kernel. Before, the start failed.
- `docker cp` into a volume or bind mount of a running container now writes the file where the container sees it. Before, the command returned success and the file was not there.
- An image push no longer leaves image data in the memory of the runtime.

### Known limitations

- A buildx builder container takes the Default Container Resources when buildx creates it, and keeps that size until it is removed.
- The idle check runs one time each minute, so a builder stops up to 1 minute after the limit.
- `act --use-new-action-cache` gets a 500 error.

## [0.8.2](https://github.com/bshk-app/ContainerStack/compare/v0.8.1...v0.8.2) (2026-11-14)

The Docker bridge no longer uses CPU all the time while a client waits for a container.

### Fixed

- For each `docker run --rm`, and for each other client that waits for a container to exit, the bridge read the full container list every 100 ms. It did this for as long as the container ran, also after the client was gone. The bridge now checks one container once per second as a fallback, and stops when the client disconnects.
- Measured with one waiting client for 30 s: the bridge used 0.30 s of CPU before and 0.04 s after.

## [0.8.1](https://github.com/bshk-app/ContainerStack/compare/v0.8.0...v0.8.1) (2026-10-28)

Runtime restarts now wait for the previous Docker bridge to exit before continuing.
Doctor shows which restart step is running and clears an old repair warning after a
fresh report confirms that every check passed.

### Fixed

- Stop and Restart wait for the Docker bridge to exit. If it ignores the stop signal,
  ContainerStack ends it after a short grace period. A failed stop is reported instead
  of being treated as successful. The app and `cstack` use the same behavior.
- Doctor shows the current restart step and the runtime's error message when available.
- A fully healthy Doctor report clears a warning from an earlier failed repair, including
  after the runtime was restored outside the app. Incomplete checks and timeouts keep the
  warning visible.

## [0.8.0](https://github.com/bshk-app/ContainerStack/compare/v0.7.0...v0.8.0) (2026-10-26)

ContainerStack now uses native macOS lists and a separate inspector column. You can move
through the lists with the keyboard. The runtime now runs Start, Stop and Restart one at a
time, in the order of your clicks.

### Added

- Native lists for the sidebar, Containers, Images, Volumes, Networks and Stacks, with the
  system selection color and VoiceOver support. A click on a row gives that list keyboard
  focus, and the arrow keys move the selection.
- The inspector is a column of its own, with a Hide Inspector button in the toolbar. The
  toolbar buttons of a screen stay over its list.
- Run… in the toolbar opens the Run Container sheet with a picker of local images. Pull
  stays in Images.
- Edit in the context menu of a stack row opens the stack editor, also when the inspector
  is hidden.

### Fixed

- Start, Stop and Restart of the runtime run through one queue. The app does the last action
  that you click. A Stop during a Restart now ends the restart. Before, the app lost that Stop.
- When the app stops the runtime helper, the helper also stops the `container system start`
  that it began. Before, that start could overlap the next Stop.
- Stop and Restart of a stack now have a 120-second deadline. Before, a runtime that did not
  answer kept the stack busy and disabled every stack action.
- A status check on a busy Mac no longer loses the output of the command.
- In light mode, the inspector buttons and the status pills are readable.
- Start in the stack inspector is the prominent button only while a service is stopped.
- Image avatars take their initials from the repository name, not from `docker.io`. A
  container keeps its avatar color across launches.
- The port column shows the first mapping and a count, for example `8080→80 +1`.
- A click anywhere on a group header expands or collapses the group.
- Return in the New Stack sheet creates the stack.
- Logs open at the newest line. A recent container in Overview opens in Containers.
- The sidebar says Overview, and the first inspector tab is Info. The menu bar Quit item has
  Command-Q. The volume inspector no longer shows a Used by row that always read "—".

### Known limitations

- Images and volumes that you create outside the app show only after Refresh or a relaunch.
- Stop on a stack runs `docker compose down`. It removes the containers and the network of
  the stack. A stack that the app found only from container labels then leaves the list.
- A second pull of an image whose layers are already on disk can stay at "Pulling…".
- The inspector has a fixed width of 404 pt. The search field stays over the inspector.

## [0.7.0](https://github.com/bshk-app/ContainerStack/compare/v0.6.1...v0.7.0) (2026-10-06)

ContainerStack gets a Doctor: the checks `cstack doctor` runs, now in the sidebar, with a button
for each problem the app can fix itself. Around it, a round of fixes to how the app starts, stops
and watches the runtime.

### Added

- **Doctor** in the sidebar. It runs when you open it, at most once every 30 seconds, and again
  whenever you ask. Each check shows its verdict, and one with a known fix gets a button: Restart
  Runtime or Repair Docker Context. The window and `cstack doctor` share one report, so they
  cannot disagree; the CLI's text, flags and exit codes are unchanged.
- A stopped runtime shows which checks were skipped and why, instead of nothing or a false pass.
- When another ContainerStack copy's bridge holds the Docker socket — `/Applications` beside a
  development build, say — Doctor names its path and process, and Restart Runtime replaces it.
  A bridge from any other program is named, never stopped.

### Fixed

- The menu bar keeps tracking the runtime after you close the window. Closing it used to stop
  the 3-second monitor, which froze the status and turned off automatic recovery for as long as
  the app lived in the menu bar alone.
- Stop stays stopped. A start still under way no longer launches the runtime after you stop it,
  and nothing begun before or during the Stop — a status check, a container stop that fails
  afterwards — restarts it once the Stop is done. A deliberate stop is no longer reported as
  "Runtime helper exited".
- Start works after a start got stuck. It used to do nothing, without a word, while the helper
  the app had given up on was still running; Start and Restart now end that helper and launch a
  fresh one.
- Stopping a group of containers or taking a stack down hands a lost runtime connection to
  automatic recovery, as stopping a single container already did. "Checking the runtime…" no
  longer stays on screen once the check is over, and a message on one screen no longer replaces
  another screen's.
- A runtime that has just recovered no longer goes blank because a check started before the
  recovery came back late.
- Uninstalling with Homebrew boots out the runtime LaunchAgent, which otherwise kept relaunching
  a helper that was no longer there.
- Adding a volume onto a container path that already has one from a different source is refused,
  instead of reporting success and changing nothing.

### Known limitations

- Published ports still need a runtime restart if a bridge-created network's vmnet helper dies;
  restarting only the containers does not repair the host route. Doctor now spots it and offers
  the restart.
- Running an image from the Images screen still waits for the container to exit before it
  returns.
- A Stop clicked while a restart is in progress, including one the app started on its own, is
  lost.

## [0.6.1](https://github.com/bshk-app/ContainerStack/compare/v0.6.0...v0.6.1) (2026-09-06)


### Fixed

* **runtime:** repair a dead docker context record without activating it ([737807f](https://github.com/bshk-app/ContainerStack/commit/737807f192c9f355c0d90362063e059d9761779e))
* **runtime:** repair a dead docker context record without activating it ([36659bf](https://github.com/bshk-app/ContainerStack/commit/36659bfe31b7967cad4e77b6bcb468e69bd72ccf))
* **runtime:** replace the mutation-slot poll with a continuation queue ([c8186ba](https://github.com/bshk-app/ContainerStack/commit/c8186bae3dca7ae0d134a962359f055bd3cbe14b))

## [0.6.0](https://github.com/bshk-app/ContainerStack/compare/v0.5.1...v0.6.0) (2026-09-03)

Apple Container moves to 1.3.1, which closes six security advisories in the layer
that pulls and unpacks images. Updating the app updates the runtime with it:
`brew upgrade --cask containerstack` pulls both.

### Security

- The pinned runtime moves from Apple Container 1.2.2 to 1.3.1. All six advisories
  fixed in containerization 0.42.0 covered the 0.40.1 that 1.2.2 carried. Four are
  reached by pulling an image from a registry you do not control; one of those,
  CVE-2026-65388, could hand your registry credentials to whatever host the
  registry names in its authentication challenge — over plain HTTP if it asks, and
  on a login that fails, because the client sends them before it stores them.
  The other two are reached by creating a container and by loading an image layout.
- The Docker bridge was ported to that runtime. A tarball whose index carries one
  entry the runtime now refuses to read still loads the images beside it, rather
  than failing whole.

### Added

- A runtime this build was not tested against is now stated plainly, naming the
  version found, the version required, and the command that fixes it. Until now the
  helper exited, launchd restarted it every ten seconds, and the app could only say
  the helper had exited — the same sentence it shows when a socket never opens.

### Changed

- Image pushes and registry inspection now always use `https`. Apple Container 1.3.0
  removed the scheme detection that downgraded internal hosts to plain HTTP, and
  Docker's own default is the same. A registry served over plain HTTP is no longer
  reachable through those two paths.

### Known limitations

Published ports still require a runtime restart if a bridge-created network's vmnet
helper dies; restarting only the containers does not repair the host route. Running
an image from the Images screen still waits for the container to exit before it
returns.

## [0.5.1](https://github.com/bshk-app/ContainerStack/compare/v0.5.0...v0.5.1) (2026-08-30)

A maintenance release about one thing: the app telling the truth about the runtime.
A single dropped connection no longer blanks every list, a runtime that died no longer
leaves its containers on screen, and `cstack doctor` stops calling a network unroutable
when it simply could not be checked.

### Fixed

- One unanswered probe no longer empties the app. The 3-second monitor needs two
  consecutive silences before it calls a healthy runtime offline, and the ping it asks
  now retries a dropped connection the way every other read already did. Declaring the
  runtime dead clears containers, images, volumes and networks and throws away a refresh
  in flight, so being wrong once was expensive. Stop still shows its effect immediately:
  silence with a known cause does not wait for a second opinion.
- The dashboard no longer keeps showing a dead runtime's containers. A runtime that
  fails clears the inventory it described, an explicit failure outranks a lingering
  "Starting", and a refresh still in flight when the runtime was declared dead can no
  longer resurrect what it published.
- `cstack doctor` tells "nothing publishes a port" apart from "nothing could be
  checked". A missing routing table, or a network whose subnet is empty, is reported as
  uncheckable rather than NO ROUTE, and only the networks a published port actually
  depends on are judged.
- Stopping the runtime asks the containers to exit before the service goes down.
- Images Run and `cstack run` no longer give up after five seconds while a micro-VM
  boots: starting and cleaning up a container get the same 120-second window as every
  other VM operation. Run still waits for the container to exit before returning.
- The runtime helper no longer runs blind. When it cannot open
  `~/Library/Logs/ContainerStack/runtime.log` it falls back to a temporary file and
  records why the first destination failed, instead of returning silently — which left
  a crash-looping helper indistinguishable from one that never started.
- Editing a Compose file validates through a uniquely named temporary file, so two
  saves of the same stack can no longer collide next to your compose file.
- An icon that fails to load is now visibly wrong rather than invisible: release builds
  draw a placeholder where a missing asset used to render as a control with no icon.

### Known limitations

Published ports still require a runtime restart if a bridge-created network's vmnet
helper dies; restarting only the containers does not repair the host route.

### Internal

Style gates — swift-format, SwiftLint and the comment-length hook — and the CI wiring
that runs them on every pull request. No user-visible change.

## [0.5.0](https://github.com/bshk-app/ContainerStack/compare/v0.4.2...v0.5.0) (2026-08-27)

Containers can be sized now, and a stop that loses the runtime's XPC service no
longer hangs the app with no way out.

### Added

- Global CPU and memory defaults in Settings, clamped to this Mac's capacity,
  and per-container overrides in the image Run dialog. Apple Container gives
  every container its own VM, and until now each one got the runtime's built-in
  4 CPUs and 1 GiB. The values travel as Docker's `HostConfig.Memory` and
  `HostConfig.NanoCpus`. Fractional CPUs are deliberately not offered: the
  bridge floors them to whole vCPUs, so 0.5 would silently become 1. `cstack`
  keeps its previous behaviour and passes no limits.

### Fixed

- Stopping a container no longer hangs on "Stopping…" indefinitely. Measured
  cause: Apple Container's API server had lost its XPC service, so both stop and
  kill answered HTTP 500 "XPC connection error: Connection interrupted" and
  every later ping answered "Connection invalid", while the app waited out the
  full lifecycle timeout. Stop now pins the daemon's grace window at five
  seconds, bounds its own wait, and treats 304 and 404 as the requested end
  state rather than a failure.
- A lost connection is repaired once instead of repeatedly. The health monitor
  is the only owner of restarts and first proves the API server is really gone
  with `container system status`, so a single transient ping timeout can no
  longer cycle a stack that is serving traffic. A recovery that fails ends the
  startup window, so the manual restart stays available instead of the sidebar
  sitting in a starting state with nothing to click.

### Known limitations

Published ports still require a runtime restart if a bridge-created network's
vmnet helper dies; restarting only the containers does not repair the host route.
The per-container micro-VM architecture also remains slower than OrbStack on the
measured M1 system (4.6x container round trip, 3.6x bind-mount writes).

## [0.4.2](https://github.com/bshk-app/ContainerStack/compare/v0.4.1...v0.4.2) (2026-08-26)

ContainerStack now owns a Docker socket separate from a standalone Socktainer
installation. Upgrading moves the app and its Docker context without stopping or
removing a bridge you run yourself.

### Changed

- The app, `cstack`, Docker context, and verification tools now use
  `~/.containerstack/docker.sock` instead of `~/.socktainer/container.sock`.
  An active `containerstack` Docker context is refreshed during the upgrade. If
  you set `DOCKER_HOST` yourself, update it to the new path.
- The bundled bridge explicitly owns startup housekeeping for the shared Apple
  Container runtime. Homebrew cleanup removes only ContainerStack's state and
  no longer treats `~/.socktainer` as app-owned data.

### Fixed

- Upgrading retires the old bundled bridge before starting its replacement. The
  migration matches both the exact helper path inside ContainerStack.app and the
  old argument list, waits for that process to exit, and aborts safely if it
  cannot confirm retirement. A standalone Socktainer process is left running.

### Known limitations

Published ports still require a runtime restart if a bridge-created network's
vmnet helper dies; restarting only the containers does not repair the host route.
The per-container micro-VM architecture also remains slower than OrbStack on the
measured M1 system (4.6x container round trip, 3.6x bind-mount writes).

## [0.4.1](https://github.com/bshk-app/ContainerStack/compare/v0.4.0...v0.4.1) (2026-08-25)

Starting and stopping containers works again on a machine where another Docker
bridge got there first, and one slow container no longer freezes the rest.

### Fixed

- Another program listening on the Docker socket is now named instead of adopted.
  A bridge from a different build answers every status check while start and stop
  hang - measured past 150 seconds against a container the bundled bridge started
  in 2 - so the app reported a healthy engine while nothing could be controlled.
  It now says which socket is held and what to do, keeps saying it while it is
  true, and stops offering the actions that cannot succeed. Listing containers and
  reading their logs keep working, since that is what you need at that point.
- Acting on one container no longer disables every other one. Stopping can take
  the full two-minute timeout, and for that whole time no other container could be
  started, stopped, deleted or have its logs opened - and a click on a different
  container did nothing at all, without a word.
- Quitting no longer leaves runtime commands running. A command the app was
  waiting on used to survive the app that started it: eight of them were found on
  one machine, the oldest four days old, each wedged and invisible. The Docker
  bridge is unaffected and still outlives the app on purpose.

## [0.4.0](https://github.com/bshk-app/ContainerStack/compare/v0.2.0...v0.4.0) (2026-08-24)

The app can finally update itself. Beyond that: runtime control is harder to
wedge, destructive actions are harder to trigger by accident, and diagnostics
are more honest.

### Added

- In-app updates. Every build since 0.1.0 advertised an update feed and the
  signed feed has been live the whole time, but nothing read it: there was no
  Sparkle, no menu item, and no way to learn a new version existed. "Check for
  Updates…" now sits in the app menu and the menu bar. Checking happens on its
  own; installing waits for you, because replacing the app while containers run
  is not a decision to make on your behalf.
- Docker sections can be hidden from the sidebar through its context menu. Even
  with every Docker item hidden, the same menu remains available to restore them.
- `cstack doctor` reports the configured memory limits of running containers
  against host memory. Unlimited containers and failed inspections are named
  separately instead of being counted as zero.
- Every icon-only action has a descriptive, resource-specific VoiceOver name.

### Fixed

- Releases carry their download again. 0.3.0 was published before its DMG was
  built, and GitHub freezes a release's files the moment it is published, so
  that version shipped empty and could not be repaired. The installer is now
  attached while the release is still a draft, and publishing is the last step.
- Every subprocess wait now has an explicit deadline, except the deliberately
  supervised socktainer process. A child that hangs — or exits while a descendant
  keeps its output pipe open — can no longer wedge monitoring and runtime controls
  forever.
- `cstack runtime restart` continues best-effort recovery after a failed step,
  names each failure, and exits non-zero instead of claiming success.
- GUI, helper, `cstack runtime`, and `cstack doctor` resolve the Apple Container
  binary and its install root through one owner. Environment overrides and the
  vendored runtime no longer apply to only part of the system.
- The bridge no longer writes an INFO request line for every 3-second poll into
  `runtime.log`; warnings, errors, startup and DNS fallback messages remain.
- Deleting a container, image, volume, or network now requires confirmation.
  In-use volumes are not force-deleted.
- Malformed chunked HTTP sizes return a parse error instead of trapping on
  integer overflow or a reversed range.
- Image creation time reports unknown when the runtime returns zero, rather than
  “56 years ago”. Architecture and OS now come from image inspect, the endpoint
  that actually provides them.

### Changed

- The expensive missing-app-root diagnostic runs at most every 30 seconds
  instead of spawning the `container` CLI on every 3-second monitor tick. Manual
  refresh still probes immediately.

### Known limitations

Published ports still require a runtime restart if a bridge-created network's
vmnet helper dies; restarting only the containers does not repair the host route.
The per-container micro-VM architecture also remains slower than OrbStack on the
measured M1 system (4.6x container round trip, 3.6x bind-mount writes).

## 0.3.0

Never released: it was published without its installer and cannot be rebuilt
under that tag. Everything intended for it ships in 0.4.0 above.

## [0.2.0](https://github.com/bshk-app/ContainerStack/compare/v0.1.0...v0.2.0) (2026-08-23)

Updates now come from GitHub. Nothing in the app itself changed: no file under
`Sources/` differs from 0.1.0, and the only edit to the shipped bundle is the
update feed it points at.

### Changed

- Updates are served from a signed feed on GitHub Pages, and the DMG is a GitHub
  Release asset. Both used to come from a server that had to be reachable for an
  update to be found at all; now the artifact lives where the source does.
- The update signing key was rotated as part of the move, so this build trusts a
  different key than 0.1.0 did.

### Known limitations

Unchanged from 0.1.0, and still the two worth knowing before installing:
published ports stop working until the runtime is restarted when a
bridge-created network's vmnet helper dies, and ContainerStack is slower than
OrbStack on an idle M1/16 GiB — container round trip 4.6x, bind mount writes
3.6x, because Apple Container boots one micro-VM per container.

## [Unreleased]

## [0.1.0] - 2026-08-20

First distributed build. Everything below is verified end to end on Apple
Silicon; see `docs/ROADMAP.md` for what is deliberately not here yet.

### Added

- Apple Container 1.2.2 supervised by a bundled runtime helper, with socktainer
  shipped as a sidecar in `Contents/Helpers`.
- A Docker-compatible socket at `~/.socktainer/container.sock`; the app can
  register it as the `containerstack` Docker context when the user opts in.
- `docker` and `docker compose` work unmodified: networks, volumes, published
  ports, `exec`, and `down -v`.
- `cstack`, covering ps, inspect, logs, start/stop/restart/rm, run, images,
  pull, rmi, volumes, networks, df, prune, context, and compose.
- App surfaces for overview, containers grouped by Compose project, images with
  pull/run/delete, volumes, networks, and a runtime panel with polled state.
- A LaunchAgent that keeps the runtime alive without the GUI running.

### Known limitations

- Published ports stop working until the runtime is restarted, when a
  bridge-created network's vmnet helper dies. Restarting the *containers* does
  not help and loses their addresses; the app and `cstack doctor` both say so.
  The root cause sits in Apple's daemon, which owns the re-attach.
- Slower than OrbStack on an idle M1/16 GiB: container round trip 4.6x, bind
  mount writes 3.6x. The gap is architectural — Apple Container boots one
  micro-VM per container.

[Unreleased]: https://github.com/bshk-app/ContainerStack/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/bshk-app/ContainerStack/releases/tag/v0.1.0
