# Spec — Resource Dashboard

Date 2026-12-28. App base is `main` at `8516518`.
Design sources are the design notes (with Decision 9) and the HTML prototype with its busy,
idle and idle-helper frames. They are kept with the project's design files, not in this
repository. The owner decisions dated 2026-12-28 take precedence over the prototype.

## 1. Overview

Dashboard replaces Overview and opens by default. It shows the CPU used by VMs, memory held
on the Mac, use and size inside the VMs, and disk use. It shows which consumers account for
these totals. When no VM runs, a short status line and the disk section take the top of the page.

## 2. Facts

- ContainerStack pins runtime `beshkenadze/container` tag `1.8.0-bshk.1` (`5b01c01`) and
  `beshkenadze/socktainer` commit `5c2ca40de2996c0fc4adfe10771af589bd4c3e6a`.
  The runtime uses `beshkenadze/containerization` at `34b085e4`. The bridge builds against
  Apple Container 1.8.0 and Containerization 0.60.1 today.
- At the bridge pin, `ContainerStatsRoute` reads only the `stream` query flag. It takes two
  samples about 1 s apart for `stream=false`. A failed sample can produce an empty HTTP 200.
  `RESTContainerStats` maps CPU use to cumulative ns and uses wall-clock `read` and `preread`.
  It synthesizes system CPU time, reports host cores, sets kernel CPU to zero and puts summed
  network counters under `eth0`. The bridge substitutes zero for missing CPU. The pinned
  runtime derives both network directions from one optional and both block directions from
  another. The bridge omits an absent pair. In a present pair at these pins, zero is a guest
  value. The bridge can substitute host RAM for an absent guest memory limit.
- The app's current Unix transport (`DockerAPIClient.swift`) runs blocking I/O in
  `Task.detached`. It polls connect for up to 5 s and sets per-call socket I/O timeouts. Its
  descriptor closes on return. Dashboard needs its own cancellable byte transport.
- Guest usage is cgroup `memory.current`. The host-side Containerization statistics expose
  `cacheBytes` (cgroup `file`), `inactiveFile`, `anon`, `slabBytes` and `kernelStackBytes`.
  The runtime's `ContainerStats` drops them. The bridge emits no `memory_stats.stats` values.
  The guest reads `shmem` and leaves it out of the response.
- At `34b085e4`, `Cgroup2Manager.readIOStats` reads guest cgroup v2 `io.stat`. `Server+GRPC`
  forwards device `rbytes` and `wbytes`. Runtime `RuntimeService` sums them over devices.
  The bridge emits the sums as one synthetic device with read and write entries. These are
  cumulative guest cgroup block-device bytes. The controlled L3 comparison passed. The source
  of a historical 2.1 TB sample after 11 min is unknown.
- The plain Docker list omits plugin containers. List cluster nodes and the Apple builder by
  `com.apple.container.plugin=cluster` and `=builder`. `Names[0]` contains slash + native ID,
  the bundle directory name. Dashboard stats and inspect use that name. Keep Docker `Id`
  to verify the reply. At the pin, `getContainerWithoutPreparationWait` tries a native
  get first. A Docker ID for an existing VM normally costs a failed get and a full list
  (`ClientContainerService.swift:565-577`).
- The app lets the bridge use its default `socktainer-dns` mode. On a named network the bridge
  can start a VM with the name derived from `socktainer-dns-<networkId>`, one CPU and 256 MiB.
  `NetworkDNSManager.createSidecar` uses `ContainerNameUtility.sanitize`, which shortens
  names over 63 characters and appends a hash. The helper records
  `socktainer.role=dns` and `socktainer.network=<networkId>`. Stopping the project leaves the
  helper running. Network deletion or prune removes it. Bridge startup adopts running helpers
  with live networks and removes stale ones. Helper creation can also replace a stale helper
  under the same name (`createSidecar` and `clearSidecarName`). `ClientContainerService` excludes helpers from
  Docker listings and lookups, so both stats and inspect return 404.
- The helper uses `socktainer-dns:embedded` (`EmbeddedDNSImage` and dns-forwarder 0.2.0
  `SocktainerDNSImage.reference`). At the pin `/images/json` includes that tag when it is
  installed. The default infrastructure filter matches the configured Apple builder and init
  references, and the DNS tag is distinct. A running helper uses its image even though Docker
  omits the helper from its container inventory.
- The unsandboxed app can read same-user VM processes. The spike matched one standalone VM
  through its open bundle files and read `ri_phys_footprint` equal to `footprint -p`. It measured
  693 MiB held, 309 MiB guest usage with cache and a 2 GiB VM size. One pass took about 3 ms.
- `SystemDFRoute` emits `LayersSize`, inventory, equal container `SizeRw` and `SizeRootFs`, and
  volume `UsageData`. The pinned runtime measures allocated bytes in the bundle or volume
  directory. Its walk skips hidden files and can count shared allocations more than once.
  Container root files use copy-on-write clones. Buildx state is included as a named volume.
  Cluster, Apple builder and DNS helper container bundles are outside this accounting. A failed
  size walk can fail the whole reply. The route includes system images and derives image and
  volume references from a list that omits plugin containers, helpers and synthetic sessions.
  L4 checks sizes on disk.
- At the app base, `DockerDiskUsage` decodes `LayersSize` and the three inventory arrays.
  Its element types omit the size and reference fields the Dashboard needs. Overview lives
  in `DashboardView.swift`. The window starts on Containers. The 3 s health monitor does not
  sample resource use. Only `cstack doctor` runs the `memoryCommitment` diagnostic.

## 3. Decisions

- Ship host-held memory in v1. Dashboard can observe completed app status reads. Existing
  callers keep their own reads and cache behavior. Keep the accepted Dashboard result in
  memory until a replacement settles or a runtime transition invalidates it.
- Sample one-shot stats every 5 s while Dashboard is visible. Keep 5 minutes of history in memory.
  Dashboard rates use the app's own consecutive samples. The first answer gives guest memory.
- Use `file` as cache, including shared memory such as PostgreSQL `shared_buffers`. A full
  PostgreSQL can therefore have no near-limit mark. Ship the old-bridge display in the app first.
- Show a count for unused images. Dashboard computes its own count for VMs without a limit.
- Keep Dashboard first, permanent and selected by default. Reuse shell actions and navigation.

## 4. Requirements — ContainerStack Core

### RD-101 — Collect one round of VM statistics

- Start immediately on visibility and on socket recovery. Use a monotonic 5 s start cadence.
  Snapshot the running VM targets under RD-105. Send one parallel GET per distinct eligible
  target to `/containers/{name}/stats?stream=false&one-shot=true`. Use the escaped native
  name from `Names[0]` without its leading slash. Check the reply `id` against the Docker
  ID from inventory. Skip a tick if work from the
  previous round is still settling. Use no automatic immediate retry, stream or catch-up burst.
- Route Dashboard reads through a new Unix byte transport. Use nonblocking Darwin descriptors
  and Dispatch read, write and timer sources. They provide readiness at each I/O phase and let
  one queue own descriptor closure. No I/O wait blocks the cooperative pool. Use one absolute
  monotonic deadline from before connect through write and the entire response read. Use 4 s for
  stats. Cancellation closes the descriptor promptly. Connection, deadline, cancellation and
  completion races resolve once. Reuse DockerAPIClient's request framing, HTTP parser and error
  mapping. Share that code between both byte transports.
- For N addressable running VMs outside backoff, send N stats requests per 5 s. The current
  bridge ignores `one-shot` and takes up to 2N guest samples. The new bridge takes up to N.
  Each request pays for admission to the pre-start slot and one native get on a successful
  lookup. A native get that returns not found can still cause the bridge's full-list fallback.
  A rebuild holding the slot can time out the whole round. Each target backs off on its own.
  Affected rows show “No data”. Keep held memory and cached sizes and
  show missing guest totals and a CPU chart gap.
  Empty inventory costs zero stats requests. DNS helpers and Other VMs without an addressable
  target use host-held measurement only. RD-103, RD-104 and RD-105 set separate request
  budgets for limits, images, disk and plugin lists.
- On a stats timeout, double that target's request interval from 5 s to 10, 20, 40 and at most
  60 s. Schedule the next eligible round from the previous request start. A good response
  restores 5 s. Retain the current delay after a non-timeout failure. Clear backoff when the
  VM incarnation or runtime changes. A hidden interval never triggers a retry. While waiting,
  show “No data”. Keep held memory and size. Group and CPU totals
  remain partial, and the chart has a gap. The next good sample starts a new rate baseline.
- Decode each response independently. Treat timeout, HTTP error, empty body, malformed payload,
  or mismatched identity as a failed sample. A missing optional metric leaves only that metric
  unavailable. Ignore a result if its target left, changed incarnation or belongs to an old round.
- Use consecutive accepted rounds for the same incarnation. Compare the positive bridge `read`
  interval with the positive interval between local monotonic response completions for that
  target. If they differ by more than 1 s, discard the baseline and seed from this sample.
  Otherwise divide by the bridge interval. Use monotonic time for the round schedule and history.
  CPU cores = delta ns / elapsed ns. Network = sum of RX and TX byte deltas per second. Use only
  Read and Write byte counters for I/O under L3. Ignore Docker synthetic CPU fields and
  `precpu_stats` for Dashboard rates. Discard a CPU rate above `hw.ncpu` and clear its baseline.
- The first accepted sample is a baseline. Show guest use immediately, “Measuring” for CPU,
  and “—” for Network and Disk I/O. On a
  failed or missed round, removal, observed restart, regressing counter or invalid interval,
  discard the affected baseline. Use the next good sample to seed it again. A new VM has no rate.
  Treat a missing CPU total or `total_usage == 0` as absent. It is never a rate endpoint or
  baseline. The wire cannot distinguish a CPU counter zero from a fallback. Equal positive
  CPU totals yield a zero rate. For RX, TX, block read and block write, key presence decides
  availability. A present zero is a valid baseline and endpoint. Require both deltas for
  a combined rate. A VM with no network activity or attachments and two zero RX/TX samples
  shows “0”. A VM with no block activity and two zero read/write samples shows “0” if
  the column ships. Both add zero to group and header sums without a partial mark. When
  only one direction moves, the other contributes its zero delta. If a pair is absent,
  show “—” and mark the affected aggregate incomplete.
  Reset on a changed Docker ID or known start identity even if all counters increased.
- Keep measured CPU points from the last 300 s and one gap point for each run of gaps. Gaps
  mark missing or incomplete CPU rounds, changes to the measured VM set, hidden intervals and
  runtime transitions. Restart the baseline on return. A complete CPU zero remains a real point.
- Stop stats when the socket is unavailable, starting, or unverified. For degraded and detached
  states with a responding socket, keep reads and show the state. For a foreign bridge, show the
  runtime strip and keep host budgets unavailable until the app verifies they describe the local
  runtime. While unavailable, continue host-only reads when Dashboard is visible.
- **Acceptance.** In plain `swift test` on CI, open more test requests than active logical
  cores. Hold them on the new transport and require an old-transport request to finish
  before releasing them. Bound both waits with a watchdog outside the cooperative pool so
  starvation fails the test and releases the sockets. Repeat under
  `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`. Check the deadline across connect, write and a
  trickled response, prompt close on cancel and HTTP parser parity. A fake clock proves
  clock steps, backoff, call counts, isolation, zero and absence per counter type, impossible
  CPU, reset, churn, visibility and history gaps. L2 and L3 verify the pinned replies.

### RD-102 — Read host-held memory

- Table 1 in the plan is the status caller contract. Part 1c exposes the output and monotonic
  start time of completed app status reads to the Dashboard reader. A caller that starts a
  read still awaits its own read. The missing-root advisory keeps its existing cache and
  supersession. Restart proof and update checks keep their separate fresh calls. Part 1c
  changes no health decision and activates no Dashboard trigger.
- In 1e, on Dashboard entry or, while visible, an explicit Refresh, a lifecycle generation
  change or a change of published runtime health, the reader needs a read started after
  that trigger.
  Use a qualifying completed app read or start a read through `systemStatusOutput()`.
  Otherwise start a read only when the latest result is older than 30 s while visible.
  Maintain at most one Dashboard-owned read in flight. Coalesce forced triggers, discarding
  a result that predates the latest trigger, before starting follow-up work. An existing
  caller receives no Dashboard result.
- A socket transition is a change in published socket health (`runtimeState.isHealthy`)
  after the liveness filter. One failed ping does not count. A change to another published
  health case requests a fresh read. A lifecycle generation change also requests a fresh read
  and retains the usable root and held snapshot. Clear them immediately on a socket transition
  or entry to the foreign bridge state.
  On return from a foreign bridge, retain the verified local root and held snapshot during
  the new status read. Retain them during other same-root status reads as well. Failure or no path clears them
  when the accepted read settles. A different root discards the old snapshot and any scan
  using the old path. Scan on accepted settlement with a usable root. Keep the previous
  same-root held values until that scan publishes.
- Steady-state extra subprocess starts per minute for Dashboard are zero when hidden,
  zero to two when visible with the socket up, and up to two when visible with it down.
  Reuse of completed reads can reduce either visible count. Add at most one extra start
  per coalesced forced refresh that no qualifying completed read satisfies. The 5 s scan
  starts no subprocess. Persist no root for attribution. A stopped native API server emits
  no root (`SystemStatus.swift`). The bridge can be down while that server still answers.
- Canonicalize the absolute root. Enumerate same-user PIDs with `proc_listpids`. Identify
  Virtualization VM executables by the executable path used by the spike. Read
  `PROC_PIDLISTFDS`, `PROC_PIDFDVNODEPATHINFO` and `proc_pid_rusage(RUSAGE_INFO_V4)`.
  Associate a process only with verified `rootfs.ext4` or `initfs.ext4` bundle paths under the
  exact root. Join the verified native ID to `Names[0]` after removing its leading slash.
  Verify process identity across reads so an exit or PID reuse cannot assign another VM's bytes.
- Count each PID once. Apply L1's verified shared-VM mapping and RD-105 DNS identity before
  attribution. Put an in-root VM with no row or no unique owner in “Other VMs” in the same
  round. Hide a target that left a known list while the scan ran for that round. A DNS helper
  candidate awaiting its metadata retry follows RD-105. Show verified names and held values
  in the popover. Exclude processes confirmed outside the root. When a race or
  access failure prevents attribution, mark the scan incomplete. Use an identified name when
  available. Give no bytes or count to an unverified in-root process.
- An unreadable footprint stays unknown on the identified VM. A known subtotal with unknown
  members shows “≥” in a group and “at least” in the header. If no value is known, show “—”.
  Compute the header and rows from the same raw bytes. Sum disjoint top-level rows including
  Other VMs before rounding. Filtering and expanding rows do not change the accounting.
- **Acceptance.** Inject process and status readers. Cover duplicate paths, shared PID, exits,
  prefix collisions, unknown owner, unreadable footprint and a failed enumeration. In 1c
  assert accepted status, root, start time and unchanged results and cadence for the existing
  status callers. L1 is the only live gate for 1c. In 1e verify forced events, offline cadence,
  scan on settlement, retention during routine reads and held and helper rows across failure,
  root change and runtime transitions.

### RD-103 — Use one memory calculation

- Core labels guest use by its measurement. With valid `usage` and `0 ≤ file ≤ usage`, used
  bytes = usage minus file. The solid segment and the number use that value. The lighter
  segment uses file bytes. Use “Used inside the VMs, excluding file cache” in the header and
  “Memory used, excluding file cache / VM size” as the accessible row-column label. The
  visible column can use the shorter title with a legend that states the rule.
- Without valid file bytes, show usage as one segment. Use “Used inside the VMs, with file
  cache” and “Memory used, with file cache / VM size”. Never mark this value near its limit.
  In a mixed group or header, add the reported raw usage for every member, label it “with file
  cache”, and use one segment. Keep each leaf's own label and warning rule.
- Get VM size from positive `HostConfig.Memory`. Inspect once per running VM incarnation
  until an HTTP answer. Address `/containers/{name}/json` by the escaped native name from
  `Names[0]` without its leading slash and verify a successful reply's Docker ID. Each
  inspect pays the same lookup cost as stats. Use the RD-101 transport and a 4 s absolute
  deadline and no transport retry. At N addressable running VMs a cold Dashboard starts
  N inspects. Steady-state samples make zero inspect requests for cached targets. Part 1a
  supplies the single-attempt request path and the cache. RD-202 governs what the 1e
  caller caches and retries. Invalidate on known update, removal, replacement, runtime
  change or explicit Refresh. Inspect only affected targets. DNS helpers and sessions receive no
  inspect. Successful inspect with no positive limit gives used bytes without a bar.
  Add Dashboard's own “N VM(s) without a limit” count and say those VMs are excluded from the
  size total. Leave failed inspects out of `MemoryCommitment.measure` and count them separately
  as size unknown. The Docker stats limit can include a host-RAM fallback.
- Doctor diagnostics NFR-001 in `docs/specs/2026-09-11-doctor-diagnostics.md` governs API calls
  per diagnostic run. It excludes memory-limit inspects from `DiagnosticRunner`'s UI check set.
  Dashboard reads limits outside `DiagnosticRunner`, only for its visible resource view, with
  the cache and request bound above. Doctor's UI check set and per-run budget still apply there.
  Suppress a group usage bar if its available use and size describe different member sets.
- Mark a VM “Near memory limit” at used / size ≥ 90% only when valid file bytes and a positive
  size exist. Use the mark on leaf rows including builders and shared VMs. Sum sizes with
  `MemoryCommitment` and use its 50% and 80% bands. If any in-scope size is unknown, mark the
  subtotal incomplete and the band “Not measured”. A known subtotal at or above 80% still
  warrants the high band and keeps the incomplete label. A reported absence of a limit follows
  the separate count rule. Use host RAM from `HostMemory` for the
  three header bars. Held memory includes VM overhead and compressed memory. It can exceed
  VM size and is independent of the two guest numbers. Clamp bar geometry, keep the numbers.
- Docker CLI can subtract cgroup v2 `inactive_file` from usage when it is below usage. Its
  memory figure can fall after the fork update and can differ from Dashboard's usage minus
  `file`. Dashboard never uses the CLI figure.
- **Acceptance.** Test old and new replies, malformed cache, mixed groups, 89.9% and 90%,
  no limit, failed inspect, host capacity unavailable and held above VM size. Assert cold and
  steady-state inspect counts and band selection at 50% and 80% with missing sizes.
  L5 compares memory units and matching commitment inputs with `cstack doctor`.

### RD-104 — Account for disk

- Dashboard is the app's sole disk consumer. In 1e remove `diskUsage`, `storageSummary`,
  `refreshDiskUsage` and its five calls with the Overview tile. Remove `diskUsage = nil`
  from `clearInventory` with the property. Resource actions and `refresh()` keep their
  existing inventory work. They end without a disk read or await.
- The Dashboard coordinator uses `GET /system/df` through RD-101's byte transport with a
  60 s absolute deadline. Accept triggers only while Dashboard is visible. Dashboard entry
  always queues one read. Refresh buttons, published socket recovery and a changed successful
  inventory publication also queue a read. Each trigger returns immediately. Keep one read
  in flight and let it finish if Dashboard hides. Start no read or follow-up while hidden.
  Table 2 maps all callers.
- Hold the entry or recovery trigger until each container, volume and image list has
  succeeded or failed in the current inventory epoch. Use outcomes already available.
  A list with no successful publication in that epoch gives unknown coverage and no
  comparison. Coalesce the initial list outcomes with the pending trigger into one read.
- Record the container, volume and image inventories when a disk read starts. Compare
  current inventory once on entry, and compare each later successful publication with
  the inventory of the newest started disk read. Use only known lists for comparison.
  Compare the sets of container IDs, volume names and image IDs.
  A difference while visible marks the displayed value stale and queues one read.
  Coalesce changes during a walk into one follow-up. Keep the latest good snapshot in
  memory across start and stop and mark it stale on failure or disconnect. Always show
  the measurement time. On entry show the old snapshot as “Updating” through the entry read,
  or show the retry delay if the read is waiting on backoff. Use no periodic disk-size read or
  per-action trigger. After an action without a relevant list refresh, such as Compose Up,
  an image or volume change may first appear on the existing 60 s inventory cadence.
  Disk can lag until that list and the subsequent walk finish. Backoff or failed lists can
  extend the wait.
- The pinned `SystemDFRoute` awaits its directory walks before returning a response and has no
  client-disconnect cancellation or status probe for a walk. A client timeout can leave work
  in the old bridge. Do not start a second read while the app's first read is in flight.
  Every failed read starts an automatic retry delay, including timeout, disconnect,
  HTTP error and undecodable body. Start at 15 s and double to 30, 60 and at most 120 s
  on successive failures. Coalesce automatic triggers. After the wait allow one read
  while Dashboard is visible and the socket answers. Success resets the delay.
  A published socket recovery does not reset it. After a bridge restart during a delay,
  an automatic read can wait up to 120 s. A Refresh button can start one immediate read
  while Dashboard is visible, the socket answers and no read is in flight.
  While waiting, show the prior measurement with its time and delayed retry status.
  If there is no prior measurement, show “Disk sizes unavailable” with that status.
  A retry in flight shows “Updating”. A successful reply replaces it with the sizes
  and their measurement time. If the retry fails, return to the delayed retry state.
- The “up to” figure is `LayersSize + Σ SizeRw + Σ UsageData.Size` over the reported scope.
  Count each container ID and volume name once. Ignore `SizeRootFs` and `BuildCache` in the
  calculation. Missing or negative inputs stay unknown. Label their subtotal as incomplete
  and omit the host split if it would imply a complete total.
- Images use `LayersSize`. Containers use bundle allocation (`SizeRw`). Volumes use volume
  allocation (`UsageData.Size`). Move buildx `buildx_buildkit_*` containers and matching
  `<native-name>_state` volumes into Builder, once each, including a retained matching state
  volume after its container is gone. Exclude these from the Containers and Volumes lines.
- Add an exclusion caption for cluster, Apple builder or DNS helper container disks when
  present. Name all excluded kinds that exist. When their inventories are unknown, say
  coverage is unknown. Clones can
  share blocks. The estimate can overcount reported allocations and can miss space on the Mac.
  The estimate does not give bytes that Reclaim Space will free.
- Use the app's published `images` inventory, deduplicated by digest, for “N of M unused”. Compute
  references from regular containers, plugin containers, sessions and DNS helpers. Include
  stopped objects still in inventory. Match the immutable image ID first and a uniquely
  resolved canonical reference only when no ID is available. The published list hides
  the runtime images. They are outside N and M. Their bytes stay in `LayersSize`.
  Use the helper's verified bundle image identity even if its tag moved.
  Use no `/system/df` `Containers` count for this calculation. Dashboard starts no
  image request. Existing image readers keep their cadence, transport and awaits in both
  visibility states. The unused-image count can lag by one existing 60 s inventory interval
  plus the time for the list to complete. Refresh buttons still run the full refresh,
  which reads images. Table 3 maps these callers.
- Use the app's volume inventory and actual named volume mounts from the same complete
  consumer inventory for unused volume count and reported bytes. A volume used only by a
  plugin still counts as used. Preserve mount type, presence and name in the decoders.
  The pinned shared-session eligibility check rejects explicit and image-declared mounts.
  Its session list reports an empty mount list. Count parent mounts on the parent's own
  inventory entry. Use a session's own mounts if a bridge supplies them. The pinned DNS
  launch mounts no named volume. If a needed list or reference cannot
  be resolved, show the affected unused result as unknown. Do not infer use from a name
  prefix or use `/system/df` `RefCount` as proof.
- Show stopped non-builder container bytes and unused non-builder volume bytes in disk detail.
  Take running or stopped state from the published container list at render time. Take
  container bytes from the disk snapshot by container ID. A snapshot container absent
  from the published list adds no stopped bytes.
  Show buildx state as stopped only if all known buildx VMs are stopped and none runs. Rank
  the six largest individual reported volume or container sizes, including buildx items,
  by bytes descending, then name. Keep image entries out of this ranking.
- Get total and `volumeAvailableCapacityForImportantUsage` on the volume holding runtime
  data. Read capacity while visible even when the Docker socket is off. Record the verified
  live root used by the latest good disk snapshot in this app session. Use that path as the
  capacity fallback when live status has no usable root and the path still exists. Once
  there is a good snapshot in this session, a newer successful status read with a usable
  root replaces the fallback capacity path. Keep the disk snapshot's original measurement
  time and root. Without a live root or a usable fallback from this session, show free
  space unavailable. Persist neither the snapshot nor either path. The fallback supplies
  only capacity. On the host bar, cap the reported ContainerStack segment
  at occupied space, show the rest as estimated other files, and show free space.
  Without a usable estimate, show used and free only. Hide capacity
  percentages if the capacity read fails.
- **Acceptance.** Test ordinary, plugin, shared-parent, session and helper references including
  stopped objects, missing lists, moved tags and mounts used by only one kind. Test arithmetic,
  the deadline, single flight, hidden triggers and retries after every failure type, and
  explicit Refresh while visible and hidden. Prove HTTP 500 plus differing publications
  every 3 s permits one read per delay step. Prove one walk after visible recovery and
  no second walk from the first publications. Verify entry shows the old time and
  “Updating” and compares later lists with the newest started read. Hold a walk open and finish an action and
  monitor tick. Verify visible volume removal queues one read through inventory publication.
  Test capacity fallback, including a
  missing path and a new mount. L4 reconciles sizes and the buildx state-volume naming
  convention against live evidence.

### RD-105 — Group distinct VM consumers

Part 1b defines the consumer input value types, including held bytes. Parts 1c and 1e
supply the measured values.

- Use regular container inventory, plugin inventories and cluster records. Reuse Compose
  labels, existing stack association and shared-runtime identity. A standalone row is one
  VM and shows its image. A Compose row groups its running or stopped member containers.
  A cluster row groups nodes by exact runtime record membership. Keep a degraded cluster in
  Running if any node runs. A shared-runtime row counts the parent VM once and shows the
  running session count. Synthetic sessions never receive stats or limit reads.
- Read published container and network inventory from the existing 3 s health tick, and
  published images and volumes from the existing 60 s inventory cadence. Continue to
  consume their action and full-refresh publications. Dashboard starts none of these lists.
  In `refreshContainers`, `refreshNetworks`, `refreshImages` and `refreshVolumes`, give each
  request its start order. Drop a success that started before the last published success
  for that list. Only a published success advances this order. Failures still use the
  existing epoch guard and error reporting. They neither advance the success order nor
  get dropped by it. Keep the four call paths and their waits. After a drop, the tick's
  route check reads the newer published list. Test a late older success for each list.
- Reuse the existing cluster inventory publisher and its 5 s poll, which already runs
  on Overview and Kubernetes. Keep the full node summaries from the existing
  `listClusterNodes()` call in the same accepted publication as the cluster records.
  The base retains only the node names. Preserve its transport, cadence, guards and
  waits. In 1e keep the Dashboard branch of `clusterPollKey` active only while
  `isResourceDashboardVisible`. Cancel the poll when this signal clears and retain its
  existing cancellation guards. Leave the Kubernetes case unchanged. Dashboard starts
  no additional cluster or node list. Keep the publisher's
  request-start token and mark node coverage unknown if its inventory fails. After the app
  clears inventory, both lists are unknown until a cluster refresh started in the new epoch
  publishes them.
- Budget the Dashboard cluster poll at up to 12 rounds per uninterrupted visible minute
  while reachable.
  With cached capability and a responsive runtime, each round starts `system status`,
  `--version` and `cluster list`, up to 36 CLI starts per minute including the list.
  An uncached capability check can add up to four help starts. Slower rounds reduce the
  cadence. When runtime reachability fails before capability, the round starts none.
  The Dashboard case starts no rounds while hidden or minimized.
- Apple builder summaries have no app inventory publisher. While Dashboard is visible
  and the local socket is usable, list `/containers/json?all=1` with the builder plugin
  filter on entry, socket recovery and explicit Refresh, then every 5 s. Use the RD-101
  transport, a 4 s absolute deadline and no immediate retry. Allow one in-flight request.
  Coalesce triggers, skip missed ticks and discard older outcomes when visibility or
  the runtime changes. Keep Doctor and builder idle-stop requests independent.
  Use the published cluster nodes and the builder results for new plugin rows. Inspect
  new running targets once and start stats on the next eligible round.
- Assign an addressable VM to one consumer before summing. Resolve explicit shared identity
  and plugin ownership before Compose. Present buildx builders individually and label the
  Apple builder “Image builder”. If a VM represents several real containers, query the
  verified VM representative once. With ambiguous identity, retain known held bytes in
  Other VMs and omit uncertain per-VM attribution.
- Use the in-root `socktainer-dns-` bundle prefix as a helper candidate. Decode only
  `labels`, `image.reference` and `image.descriptor.digest` from bundle `config.json`.
  Verify `socktainer.role=dns` and take the complete network ID from `socktainer.network`,
  including for a shortened bundle name. Cache one successful read per bundle identity,
  using the canonical root and the bundle directory's filesystem identity. Drop the cache
  entry when that bundle disappears or is replaced. The runtime writes non-atomically.
  Retry a failed read on the next round. Until it succeeds, give a live candidate one
  temporary “Identifying VM” row with its held bytes and no guest metrics. Include it once
  in the VM count and held total, mark guest coverage incomplete and keep it outside Other VMs.
- Match the full ID to `listNetworks()`. Decode `Labels` from `/networks`, use
  `com.docker.compose.project` as the owner and `Name` as the network label. Prefer a verified
  regular-container match over a prefix collision. Use the same bundle's image reference
  and digest for unused accounting. Include stopped helper bundles in reference inventory.
  Inspect no helper through Docker.
- Label the child “DNS helper” and show its network name. Put all helpers last within their
  owning stack for every sort. Give a network without the Compose label a separate “Network ·
  DNS helper” row with the network name. Sort that row by held bytes when Held on Mac is active.
  For other sorts it follows rows with values. If the ID is missing from `/networks`, show
  “DNS helper” with the full verified network ID. It remains a known kind. An unmatched unknown kind goes to
  Other VMs. A helper row opens Networks with its network selected when the network is present.
- Count each helper once in Running and in the held total. When both kinds run, show
  “N VMs, 1 of them a DNS helper” for one helper and “N VMs, M of them DNS helpers” for two or more.
  Helpers contribute only held bytes, including to the owning stack's
  subtotal. Show “— not reported” for guest memory and size and “—” for CPU and transfer rates.
  Their excluded guest metrics do not make totals partial. Apply held incompleteness only if
  a footprint is missing. In the memory block, put “DNS helpers: held memory only” in gray
  below held bytes. State next to VM sizes that the 256 MiB configured for each helper is
  excluded from both VM sizes and `cstack doctor`. Use no amber helper mark.
- Sum CPU cores, held bytes, guest used bytes, known file bytes, VM sizes, network and
  validated I/O across distinct running VMs. Each metric has its own coverage. A failed
  stats call does not remove independent held or configured values. Other VMs make CPU,
  guest use and size incomplete. Count distinct running VMs in the table header.
- Default to CPU descending. Allow Held on Mac and memory used descending. Sort top-level
  consumers and visible children by the chosen number. Put unknowns after numbers, break
  ties by name then stable ID, and keep Other VMs last. Scale CPU row bars to the largest
  top-level consumer. Keep sort, expansion and focus by identity as values change.
- Use Stopped rows for groups with no running members. Sum known `SizeRw` for their member
  containers. Cluster and Apple builder disk rows show “Not reported”. A partially running
  group with running containers appears once in Running. A stack with all containers stopped
  and a running helper appears in Running as “Stack · 0 of N containers running”, with its
  held value. It also appears in Stopped for its container disks, with “N containers, DNS
  helper runs”. Stopped member bytes still contribute to disk accounting.
  In Stopped, rank by known disk bytes descending. Put unknown sizes last and break ties by name.
- **Acceptance.** Check precedence, deduplication, mixed and stopped states, counts,
  partial sums and stable sort. Count one Dashboard-owned builder list per 5 s and no
  extra Dashboard reads for cluster nodes, containers, networks, images or volumes.
  Verify a published new node and a newly listed builder appear during visibility without
  opening another section. Test metadata retry, cache invalidation
  and unchanged held accounting when the candidate becomes a DNS helper. L1 verifies
  live identities. L2 verifies node guest metrics separately.

## 5. Requirements — ContainerStack App

### RD-201 — Replace Overview and keep navigation

- Name the first sidebar row “Dashboard” and remove the General header. Keep the destination
  raw value `overview`. Default to it. The base uses in-memory main selection, so add no
  persistence. Strip `overview` from hidden values on
  read and write, preserve other valid hidden values and omit the Dashboard hide toggle.
- Move RuntimeDetails to Settings › Engine with API version, engine, architecture and socket
  path. Put Engine last in the Settings sidebar with raw value `engine`. Use the Settings
  sidebar to open it. Keep sidebar badges, toolbar subtitle, footer controls and the Welcome socket popover.
  Remove the ready hero, count tiles and Recent containers. Put cluster rows in Running and
  Stopped. Keep version and endpoint in Kubernetes and put cluster inventory errors in the runtime status area.
- Activate a row with mouse or keyboard. Set destination, clear search and any stack editor
  selection, set the exact resource selection and open the inspector in one navigation action.
  Container, stack member, buildx and shared VM go to Containers. Stack goes to Stacks. Cluster
  and node go to Kubernetes, selecting the cluster and focusing the node in its inspector for
  node links. Apple builder opens Settings › Image Builder. Volume and largest-container rows
  open their item. Disk kind and unused category links open the owning section, with a specific
  selection only when the link represents one item. Honor the existing unhide-on-jump behavior
  for explicit Dashboard links to a hidden section. If the item disappeared, open the owning
  section, clear the item selection and report it unavailable.
- Chevron toggles children only. Other VMs opens its own popover. Search filters table rows
  by name, visible subtitle, container image even when it is hidden, contents and stop instruction.
  Keep matching parents. Search does not change budgets, VM totals or the disk measurement.
- The Welcome window includes a `dashboard` step for release `0.16.0`. Its sidebar action opens
  the Dashboard through `DashboardDestination.welcomeRoute(for:)`. The card reads
  `presentation(runtime:inventoryError:)` and the Dashboard visibility. It starts no measurement
  and does not change visibility. Show CPU, memory and disk headline text only while the Dashboard
  is on screen. In each layout other than busy, show the strip title when the Dashboard is on
  screen and show the disk headline when a disk total exists. In confirmed idle, also show zero CPU
  and memory. When hidden, show “Open the Dashboard to see the values.” Keep the offline strip
  title and its detail visible, including the reason if the runtime failed to start. Show Start
  Runtime when the Dashboard offers the same action.
- **Acceptance.** Assert the default is `.overview`. Seed hidden items with
  `overview,images` and verify Dashboard stays visible and the stored value becomes `images`.
  Test target selection and search.
  Test the Welcome card for each layout with the Dashboard on screen and hidden, and the readout
  from the model with both visibility values.
  L5 verifies navigation, toolbar and focus in the running app.

### RD-202 — Render the approved states and controls

- Busy order is CPU, memory and disk side by side, then Running, then disk detail. CPU shows
  cores used of host cores from `hw.ncpu` and a Swift Charts area chart with a fixed 0 to host
  cores scale and time/value hover. Memory order is held, guest use, VM sizes. Show the
  commitment warning below sizes with icon and text. Use binary memory units consistently in
  Dashboard and `cstack doctor` with macOS-style GB labels. Change the CLI commitment output
  and its goldens in part 1e. Use decimal disk and transfer units.
  Busy and idle disk detail show “Not in use” with stopped container and unused volume sizes,
  alongside the largest items. Helpers and offline show the breakdown by kind with unused and
  stopped values. Scale each breakdown's bars to its largest entry.
- Show CPU chart points only while the app can read stats. The first frame after a return
  with running targets shows the CPU chart points from before the hide, aged against the
  current time. Show “Measuring” for current CPU until a new measurement is available.
  A runtime transition while hidden preserves the prior chart points. A gap separates them
  from new points. A change to the runtime root or identity while Dashboard is visible keeps
  the prior chart points with a gap before new points.
- Use window background, subtle tracks, hairlines and `groupHeaderBackground`. Add only
  `chartFill` (#338CED dark, #257DE0 light), `warning` (#FFC861, #8A5300) and `warningFill`
  (#E0A030, #C27800). Use chart fill at 46% dark and 42% light for file cache, 12% for chart
  area and warning fill at 45% for cache in an amber bar. Warnings have text and an icon.
- At 1040 × 680 with the widest sidebar, keep the three blocks side by side and allow vertical
  scrolling. Below 800 pt of content width, move validated I/O to accessible row help. Keep
  Held on Mac when available. Use truncation and help for names. Keep keyboard focus visible.
- Table states follow the measurements. Before a reply use “Measuring” in the CPU cell.
  After one reply show memory, keep “Measuring” in CPU and show “—” in Network and Disk I/O
  until rates are available. A row with no running VM shows “—” in CPU with no bar.
  While stats are allowed and the first container list outcome is pending, the CPU header and
  guest memory show “Measuring”. After that outcome, if there is no stats target, the CPU header
  shows “Not measured” and guest memory does not show “Measuring”. With a foreign bridge,
  VM rows show “—” for CPU and guest use, with no CPU bar. The runtime strip stays.
  Failed rows say “No data” for stats and retain held and size.
  A start identity that becomes known or temporarily unavailable does not restart measurement
  for the same Docker target. A change between two known start identities starts a new measurement.
  Cluster and node rows show “Not measured” in Network after the first CPU value until node
  network rates are proven.
  Mark partial subtotals and name missing CPU contributors. Show CPU chart gaps. For unreadable
  held values show “—” and name missing owners. With an unknown root, hide Held on Mac,
  promote VM sizes and state “Memory held on this Mac is not available”.
- A container that stops between the 3 s container list reads can fail its stats request.
  Its row shows “No data” and affected totals say “at least” until the next list read removes
  the row. A target leaves when a known list no longer shows it running. The same name with a
  different Docker ID is a different target. Exclude the departed target’s footprint from rows,
  totals, missing names and start identities until a scan started after its departure is accepted.
  The entry stays hidden if the name returns before then. The returned row shows “—” in
  Held on Mac. Name the returned row under the total and say “at least” beside any measured
  subtotal. If the newer scan still finds the departed process without an owner, show it
  under “Other VMs”. An unavailable list does not
  prove departure. If it leaves a footprint without an owner row, count the footprint under
  “Other VMs”. Hide a DNS helper when its owning network leaves a known list until a newer
  scan is accepted. If the newer scan still finds the helper, show its “DNS helper” row with
  the network ID and “Network unavailable”. A helper whose network was never listed keeps that row.
  A VM that a scan finds before its container list entry appears under “Other VMs” until the
  next list read, at most 3 s later.
- In 1e, an inspect timeout or transport failure leaves size unknown and schedules
  another single attempt on the 10, 20, 40 and capped 60 s stats backoff steps. Track the
  delay independently from stats for that target. Cache an HTTP answer for the matching
  incarnation, including a terminal HTTP error. Discard a superseded or mismatched reply.
  The 1a request path itself still makes one attempt.
- Follow the mockup's `dns-helper`, `helper-note` and `helper-idle` elements. When the main
  Running table shows a helper, add one line below it explaining that it resolves container
  names and runs until its network is removed. Point to `docker compose down` for a stack's
  managed network. Say that the command also removes its containers. Add no stop button.
- State 2a uses “No VMs are running” when ready inventory, a complete host scan and a builder
  list confirm zero VMs. On return to Dashboard in the same runtime, use the retained host and
  builder results and the current lists in the first frame. Use the same evidence when the
  last row leaves. If a new scan or builder list finds a VM, return to the busy layout.
  At launch and after a runtime change, wait for the first scan and builder list.
  Keep the CPU, memory and disk panels. Show zero CPU and zero held, used and configured
  memory. Draw only the CPU samples already in the history. Keep the unused image count in
  the disk panel. Put “No VMs are running” under Running, then show Disk with the unused
  and largest lists and the Reclaim Space action. Show Stopped when there is a stopped row.
  If an unmatched VM exists, retain the normal Running layout with Other VMs.
- State 2b applies when a complete inventory and a host scan confirm that only DNS helpers
  run. The retained scan is sufficient for the first frame after return in the same runtime.
  Use the info strip “No containers are running. N DNS helper VMs still hold X on this
  Mac.” Add the detail “DNS helpers resolve container names and run until their network is
  removed. Their CPU use is not reported.” Qualify missing held bytes per RD-102.
  Say “N VMs, all DNS helpers” above a compact
  Running table with Name, To stop it and Held on Mac. Under To stop it, a stack helper shows
  `docker compose down` and “also removes its containers”. For an unowned network show
  “Remove the network”. If the network cannot be listed, show the full verified ID and explain that
  the network is unavailable. Follow the table with Disk and Stopped. Unknown inventory or
  unresolved process ownership cannot trigger either idle claim.
- For stopped, starting, unknown, degraded, missing storage and foreign bridge, show a strip
  using `RuntimeState.title` and `.detail`. Offline shows “N VMs still run and hold X” only
  while the current successful status result supplies a root and a current scan finds VMs.
  Qualify an incomplete held sum. Keep the sentence during a routine status read or a
  lifecycle generation change. Omit it after a socket transition until a new root and scan
  are accepted, or when the read fails or supplies no root. Starting and offline show the last
  disk snapshot with time or an unavailable size on first launch. Keep free space live per RD-104.
- Run… opens the existing `RunContainerSheet` and calls `model.run`. More › Reclaim Space
  and the idle Disk button share the existing prune confirmation and `model.pruneSystem`.
  More › Refresh and footer Refresh Now use `model.refresh`. The button also triggers the
  disk coordinator while Dashboard is visible.
  Keep Search and the footer menu. Start Runtime calls `model.startRuntime`. Reveal Log calls
  `model.revealRuntimeLog`. Keep current action gates and confirmation text.
- Use one message line in the top action strip. Show the most recently set nonempty
  `containerMessage` or `resourceMessage` if both exist. Only Run produces output.
  Show Output opens a selectable, scrolling sheet based on the log sheet. Offer it only
  for the current Run result with nonempty output. Dismiss clears both model messages
  and `containerOutput`, so the strip goes away without revealing an older result.
  Other sections lose the cleared messages and Images loses its output card. Only Run
  and this dismissal clear `containerOutput`. Dismiss preserves any message equal to
  `checkingRuntimeMessage`. If one remains, show it without a dismiss control so
  `resolveRuntimeCheck` can still replace it with the recovery outcome.
  Keep runtime status and cluster inventory errors distinct within the status area.
  Exclude prototype-only controls, source marks and sample labels.
- **Acceptance.** Cover all frames in both appearances, at normal and minimum width. L5
  confirms control wiring, focus, cancellation and result output in the live app. Record
  app and helper CPU with Dashboard visible, first with no VM, then with running VMs.

## 6. Requirements — Runtime fork

- **RD-301.** Extend `ContainerStats` with optional `UInt64` fields
  `memoryCacheBytes`, `memoryInactiveFileBytes` and `memoryAnonBytes`. Populate them from
  `cacheBytes`, `inactiveFile` and `anon` in RuntimeService. Add default nil initializer
  arguments. Preserve existing wire keys and XPC routes. Encode available zeros. Use no
  guest or Containerization change. Release a signed fork package with its tag and checksum.
- **Acceptance.** Old Codable input decodes with absent fields. An old client reads a new XPC
  response. New client sees all three values on the new runtime and absent fields on the old.

## 7. Requirements — Bridge fork and app pins

### RD-401 — Optional cache fields and true one-shot stats

- Replace the `ContainerClient.stats` call inside the bridge route's default sampler with
  raw XPC using the public APIs in the current Apple Container 1.8.0 dependency. Send
  `XPCMessage(route: .containerStats)` to `com.apple.container.apiserver` with the resolved
  native ID. On either non-stream path use a 2 s `responseTimeout` per guest sample.
  Use a request-owned XPC connection and close it on the deadline or cancellation.
  In streaming mode pass no response timeout and allow a slow sample to finish, as at the
  pin. The pinned `XPCClient.send` waits on a
  callback continuation inside its task group. Its timeout alone cannot release a lost
  reply. Verify the close unblocks the reply path. Decode `XPCKeys.statistics` JSON
  into a bridge-local struct with all current fields and the three optional new fields.
  Use the local type for the injected sampler and `RESTContainerStats.build`. The current
  dependency already provides the route, keys, data accessor and timed send. Use the same
  package graph. A timeout ends that sample request; it does not promise to interrupt native work.
- Map the optional fields to `memory_stats.stats` keys `file`, `inactive_file`, `anon`.
  Omit missing keys and omit the map if all are absent. Preserve real zero cache fields.
  Old app + new bridge keeps its existing behavior. New app + old bridge uses RD-103 fallback.
  New bridge + old runtime sends no cache keys.
- With `stream=false&one-shot=true`, take one sample and return immediately after it.
  Emit a zero `precpu_stats` and `preread` of `0001-01-01T00:00:00Z`. Keep `read` and current cumulative
  fields usable by the app. Preserve the two-sample `stream=false` behavior when `one-shot`
  is absent or false. End a failed non-stream response promptly. Keep current streaming
  sample and disconnect behavior.
- **Acceptance.** Use a real anonymous XPC listener that receives the request and never
  replies. Construct `XPCClient` with `init(connection:label:)` and assert that the awaiting
  `send` returns after `close()` within a bounded test. Test old and new payloads, response
  timeout on both non-stream forms, a streaming sample slower than 2 s that still returns,
  exact optional keys, call counts, zero previous fields and stream disconnect. Verify the
  pairing matrix and Docker CLI's inactive-file calculation in L6.

### RD-402 — Release pins

- After the signed runtime package is available and the bridge change is merged, update
  the runtime tag, build commit, package SHA and bridge revision together in ContainerStack.
  The existing Apple package dependency checks still apply. Verify bundled and standalone
  build paths.
- **Acceptance.** Verify the signed runtime package and stamped bridge in the release build.
  Run the app and CLI leg of L6.

## 8. Concurrency

Use one owner for visible Dashboard work. Define a new `isResourceDashboardVisible` signal
from Dashboard selection and its window being visible and not minimized. A visible unfocused
window qualifies. Leave `isDashboardOpen` as the existing window-lifetime signal. Cancel
Dashboard stats and inspect tasks on hide, minimize, close or runtime transition. Treat the
shared disk request under RD-104. Guard publication by visibility, runtime and round identity.
Publish a coherent round. Host and guest paths can finish independently. Keep process and
disk reads off the main actor. Keep lifecycle and builder idle-stop separate.

## 9. Tests and order of work

Use sanitized raw replies from the installed pin. The plan defines unit acceptance and L1–L6.
Run the three product builds, Swift tests, strict swift-format and SwiftLint, and the comment gate.

Parts 1a–1e use the current bridge. PR 4 follows 1e and both fork changes.

- **PR 1a, ContainerStack Core.** Add Dashboard byte transport, stats decode, cadence, rates,
   history and memory calculations. No production caller. Merge after unit gates and available
   read-only L2/L3 captures from workloads already running. A cluster start is not a gate
   for 1a. L2 passed for node identity, CPU and guest memory. L3 passed for block I/O.
- **PR 1b, ContainerStack Core.** Add disk fields, accounting and consumer inventory including
   DNS helpers. Start from the tip of 1a and merge after it. Use its byte transport for
   the Dashboard disk read and the builder list with stopped entries. Run unit gates and L4.
- **PR 1c, ContainerStack.** Add the footprint reader and offer completed app status reads
   to Dashboard in one direction. Preserve existing status callers. Merge after unit
   gates and L1 checks for kinds already running. The five recorded VM kinds count.
   The reader has no visible consumer before 1e.
- **PR 1d, ContainerStack App.** Move engine details to Settings and give Overview the action
   strip and output sheet. These are useful before Dashboard ships. Keep Overview's role and
   default navigation until the new content arrives. Merge after unit gates and the L5 shell
   checks in the running app with owner permission on any Mac. An open L5 blocks merge.
- **PR 1e, ContainerStack App.** Wire metrics and replace Overview content. Rename and move
   the row, select it by default and enable row navigation in the same commit. Switch memory
   figures in `cstack doctor` to binary units here so the two surfaces change together.
   The five recorded kinds satisfy their L1 mapping gate. Verify DNS helper mapping
   before merge. Check the rows in the signed app under L5. Ship node CPU and guest
   memory. In the 1e verification window capture a node sample with network traffic
   that proves a positive rate. Until that passes, node rows show network as not
   measured and network aggregates show incomplete coverage. Ship the I/O column.
- **PR 2, runtime fork.** Merge additive XPC fields on unit tests and fork CI. Produce the
   signed package for PR 4.
- **PR 3, bridge fork.** Ship optional Docker keys and true one-shot sampling. Run L6 bridge
   checks before PR 4. Merge in the fork on unit tests and fork CI. The additive bridge
   code can merge before the runtime package is published.
- **PR 4, ContainerStack.** After 1e and both fork changes, pin the pair and verify the
   release bundle. L6 runtime, bridge, app and CLI checks block PR 4 only. This is the
   release path to ContainerStack users for both fork changes.

## 10. Non-goals and later

Host CPU load, free RAM, pressure, streams, per-session usage, row lifecycle controls, storage
prune changes, migration of other Docker callers to the new transport and upstream submissions
are outside v1. Later work can pass guest `shmem` to
separate reclaimable file cache, expose unused image reclaimable bytes and account for plugin disks.
Later, make the disk walk single flight inside the bridge across client requests.
To show helper stats and size later, add a read-only helper discovery and stats/inspect path
in the bridge. Keep the existing exclusion from Docker lifecycle operations.
Stopping a helper when the last container on its network stops is later work. It needs a
stable address because existing containers keep the helper's old address in their DNS settings.

## 11. Live evidence

The captures used app 0.14.0 build 690, runtime 1.8.0-bshk.1 (`5b01c01`) and bridge
`5c2ca40`.

- L1 proved the standalone, cluster node and Apple builder joins on one Mac and the buildx
  and shared-runtime joins on a second Mac. The shared VM had two sessions. All five VMs
  held open files under `containers/<native id>/{rootfs,initfs}.ext4` in the runtime root.
  DNS helper mapping remains a 1e gate. One Mac lacked `socktainer-dns:embedded` in its
  image store, and the other could not create the required network. Check the rows
  in the signed app under L5.
- L2 passed for node identity, CPU and guest memory. Two one-shot replies matched the
  Docker ID, and CPU and guest memory agreed with native readings. Network deltas were
  0 B received and 0 B sent. A sample with traffic in the 1e verification window still
  needs to prove the node network rate. Until then, show it as not measured.
- L3 passed. The I/O column ships. The unknown source of the historical 2.1 TB sample
  does not gate it. L3 matched bridge read and write totals to the sum of guest device `rbytes` and
  `wbytes` during controlled I/O. Restart reset the counters. Buildx matched the guest
  root cgroup even though exec ran in `/init`. Discard bytes stopped at guest gRPC.
  `fstrim` added about 541 GB of discards per trimmed disk in the guest and exposed
  0 B of those discards in the bridge.

## 12. Open questions

The source of the historical 2.1 TB sample remains unknown. The tested idle, build, prune,
trim and restart phases did not reproduce it. L1 still needs the DNS helper check. L4, L5 and L6
still need live evidence. L5 and L6 need permission for their live changes. Use existing
workloads for read-only evidence where available.
