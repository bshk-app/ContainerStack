# Spec — Resource Dashboard

Date 2026-12-28. Draft for owner review and second review. App base is `main` at `8516518`.
Design sources are `claudedocs/dashboard-design/design-notes.md`, `dashboard.html`, the busy
and idle renders, and `spike/Probe.swift` in the main checkout. The owner decisions dated
2026-12-28 take precedence over the prototype.

## 1. Overview

Dashboard replaces Overview and opens by default. It shows the CPU used by VMs, memory held
on the Mac, use and size inside the VMs, and disk use. It shows which consumers account for
these totals. When no VM runs, a short status line and the disk section take the top of the page.

## 2. Facts

- ContainerStack pins runtime `beshkenadze/container` tag `1.8.0-bshk.1` (`5b01c01`) and
  `beshkenadze/socktainer` commit `5c2ca40de2996c0fc4adfe10771af589bd4c3e6a`.
  The runtime uses `beshkenadze/containerization` at `34b085e4`. The bridge builds against
  Apple Container 1.8.0 and Containerization 0.60.1 today.
- At the bridge pin, `ContainerStatsRoute` takes two guest samples about 1 s apart for
  `stream=false`. A failed sample can produce an empty HTTP 200. `RESTContainerStats` maps
  guest CPU use to cumulative ns, supplies `read` and `preread`, synthesizes system CPU time
  and reports host cores. It sets kernel CPU to zero and puts summed network counters under
  `eth0`. It can substitute host RAM when the guest memory limit is absent.
- Guest usage is cgroup `memory.current`. The host-side Containerization statistics expose
  `cacheBytes` (cgroup `file`), `inactiveFile`, `anon`, `slabBytes` and `kernelStackBytes`.
  The runtime's `ContainerStats` drops them. The bridge emits no `memory_stats.stats` values.
  The guest reads `shmem` and leaves it out of the response.
- At `34b085e4`, `Cgroup2Manager.readIOStats` reads guest cgroup v2 `io.stat`. `Server+GRPC`
  forwards device `rbytes` and `wbytes`. Runtime `RuntimeService` sums them over devices.
  The bridge emits the sums as one synthetic device with read and write entries. These are
  cumulative guest cgroup block-device bytes. A sample of 2.1 TB after 11 min still needs L3.
- The plain Docker list omits plugin containers. List cluster nodes and the Apple builder by
  `com.apple.container.plugin=cluster` and `=builder`. `Names[0]` contains slash + native ID,
  the bundle directory name. Docker `Id` is a separate identity. Use it for API calls.
- The unsandboxed app can read same-user VM processes. The spike matched one standalone VM
  through its open bundle files and read `ri_phys_footprint` equal to `footprint -p`. It measured
  693 MiB held, 309 MiB guest usage with cache and a 2 GiB VM size. One pass took about 3 ms.
  L1 covers builders, cluster nodes and a shared VM.
- `SystemDFRoute` emits `LayersSize`, inventory, equal container `SizeRw` and `SizeRootFs`, and
  volume `UsageData`. The pinned runtime measures allocated bytes in the bundle or volume
  directory. Its walk skips hidden files and can count shared allocations more than once.
  Container root files use copy-on-write clones. Buildx state is included as a named volume.
  Cluster and Apple builder disks are outside this accounting. L4 checks sizes on disk.
- At the app base, `DockerDiskUsage` decodes `LayersSize` and the three inventory arrays.
  Its element types omit the size and reference fields the Dashboard needs. Overview lives
  in `DashboardView.swift`. The window starts on Containers. The 3 s health monitor does not
  sample resource use. Doctor already calculates VM memory commitment.

## 3. Decisions

- Ship host-held memory in v1. Read the runtime root live. Keep no remembered root for the reader.
- Sample one-shot stats every 5 s while Dashboard is visible. Keep 5 minutes of history in memory.
  All app rates use the app's own consecutive samples. The first answer gives guest memory.
- Use `file` as cache, including shared memory such as PostgreSQL `shared_buffers`. A full
  PostgreSQL can therefore have no near-limit mark. Ship the old-bridge display in the app first.
- Show a count for unused images. Use Doctor's count for VMs without a limit.
- Keep Dashboard first, permanent and selected by default. Reuse shell actions and navigation.

## 4. Requirements — ContainerStack Core

### RD-101 — Collect one round of VM statistics

- Start immediately on visibility and on socket recovery. Use a monotonic 5 s start cadence.
  Snapshot the running VM targets under RD-105. Send one parallel GET per distinct target to
  `/containers/{id}/stats?stream=false`. Set a 4 s total deadline per request, including body
  read. Close the request on cancellation or timeout. Use no retry, stream or catch-up burst.
  Skip a tick if work from the previous round is still settling.
- At N addressable running VMs, the app sends N stats requests and the bridge takes up to 2N
  guest samples per 5 s. N is zero for an empty inventory. Other VMs without an addressable
  target get only host-held measurement. Inventory and limit reads have separate cadences.
- Decode each response independently. Treat timeout, HTTP error, empty body, malformed payload,
  or mismatched identity as a failed sample. A missing optional metric leaves only that metric
  unavailable. Ignore a result if its target left, changed incarnation or belongs to an old round.
- Use consecutive accepted rounds for the same incarnation. Divide counter differences by the
  actual positive time between the two current-sample `read` times. Store local monotonic round
  time for scheduling and history. CPU cores = delta ns / elapsed ns. Network = sum of RX and TX
  byte deltas per second. Use only Read and Write byte counters for I/O under L3. Ignore Docker
  synthetic CPU fields and `precpu_stats` for Dashboard rates.
- The first accepted sample is a baseline. Show guest use immediately and “—” for rates. On a
  failed or missed round, removal, observed restart, regressing counter or invalid interval,
  discard the affected baseline. Use the next good sample to seed it again. A new VM has no rate.
  Compare individual counters before summing their deltas. A missing field never produces zero.
  At the pin the bridge can encode absent native CPU as zero. Check for this in L2. A wire
  zero cannot distinguish it from a true zero. Reset on a changed Docker ID or known start
  identity even if all counters increased. Restarts the inventory and counters do not reveal
  can go undetected between samples.
- Keep up to 60 CPU points within a rolling 300 s window. Keep gaps at missing or incomplete CPU
  rounds, changes to the measured VM set, hidden intervals and runtime transitions. Restart the
  baseline on return. Age old points out on return. A complete CPU zero remains a real point.
- Stop stats when the socket is unavailable, starting, or unverified. For degraded and detached
  states with a responding socket, keep reads and show the state. For a foreign bridge, show the
  runtime strip and keep host budgets unavailable until the app verifies they describe the local
  runtime. While unavailable, continue host-only reads when Dashboard is visible.
- **Acceptance.** A fake clock and socket prove call counts, parallel deadlines, cadence, isolated
  failures, reset, churn, visibility, history gaps and the first memory-only sample. L2 and L3
  verify the eligible counters on the installed pin.

### RD-102 — Read host-held memory

- Use the existing live status path and `RuntimeStatusParser.appRoot` for `paths.appRoot`.
  Share the status read with runtime health. Run one in-process scan per visible round,
  starting with a fresh status result on entry. Pass the parsed root directly to that scan.
  A status failure or absent path discards held values immediately. Keep no last-root cache or
  default path for VM attribution. The reader launches no subprocess and needs no new permission.
- Canonicalize the absolute root. Enumerate same-user PIDs with `proc_listpids`. Identify
  Virtualization VM executables by the executable path used by the spike. Read
  `PROC_PIDLISTFDS`, `PROC_PIDFDVNODEPATHINFO` and `proc_pid_rusage(RUSAGE_INFO_V4)`.
  Associate a process only with verified `rootfs.ext4` or `initfs.ext4` bundle paths under the
  exact root. Join the verified native ID to `Names[0]` after removing its leading slash.
  Verify process identity across reads so an exit or PID reuse cannot assign another VM's bytes.
- Count each PID once. Apply L1's verified shared-VM mapping before attribution. Put an in-root
  VM with no row or no unique owner in “Other VMs” in the same round. Show its verified names
  and held values in the popover. Exclude processes confirmed outside the root. When a race or
  access failure prevents attribution, mark the scan incomplete. Use an identified name when
  available. Give no bytes or count to an unverified in-root process.
- An unreadable footprint stays unknown on the identified VM. A known subtotal with unknown
  members shows “≥” in a group and “at least” in the header. If no value is known, show “—”.
  Compute the header and rows from the same raw bytes. Sum disjoint top-level rows including
  Other VMs before rounding. Filtering and expanding rows do not change the accounting.
- **Acceptance.** Inject process and status readers. Cover duplicate paths, shared PID, exits,
  stale roots, prefix collisions, unknown owner, unreadable footprint and a failed enumeration.
  L1 must verify both builders, a cluster node and a shared VM in the signed running app.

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
- Get VM size from positive `HostConfig.Memory`. Inspect once per running VM incarnation.
  Invalidate on a known update, removal, replacement, runtime change or explicit Refresh.
  Retry a failed inspect on a later inventory or Refresh event. Successful inspect with no
  positive limit gives used bytes without a bar. Add Doctor's “N VM(s) without a limit”
  count under VM sizes and say those VMs are not counted in the size total. Show a failed
  inspect as size unknown. The Docker stats limit can include a host-RAM fallback.
  Suppress a group usage bar if its available use and size describe different member sets.
- Mark a VM “Near memory limit” at used / size ≥ 90% only when valid file bytes and a positive
  size exist. Use the mark on leaf rows including builders and shared VMs. Sum sizes with
  `MemoryCommitment` and use its 50% and 80% bands. Use host RAM from `HostMemory` for the
  three header bars. Held memory includes VM overhead and compressed memory. It can exceed
  VM size and is independent of the two guest numbers. Clamp bar geometry, keep the numbers.
- Docker CLI can subtract cgroup v2 `inactive_file` from usage when it is below usage. Its
  memory figure can fall after the fork update and can differ from Dashboard's usage minus
  `file`. Dashboard never uses the CLI figure.
- **Acceptance.** Test old and new replies, malformed cache, mixed groups, 89.9% and 90%,
  no limit, failed inspect, host capacity unavailable and held above VM size. L5 checks labels.

### RD-104 — Account for disk

- Use one `GET /system/df` on entry, on Refresh, after a completed action that can change
  storage, and when the socket becomes usable again. Coalesce simultaneous triggers. Allow
  one follow-up when a change completes during a read. Use no disk-size poll. Keep the latest
  good snapshot and its measurement time in memory across start and stop. Mark it stale
  on failure or disconnect. A first failure leaves sizes unknown.
- The “up to” figure is `LayersSize + Σ SizeRw + Σ UsageData.Size` over the reported scope.
  Count each container ID and volume name once. Ignore `SizeRootFs` and `BuildCache` in the
  calculation. Missing or negative inputs stay unknown. Label their subtotal as incomplete
  and omit the host split if it would imply a complete total.
- Images use `LayersSize`. Containers use bundle allocation (`SizeRw`). Volumes use volume
  allocation (`UsageData.Size`). Move buildx `buildx_buildkit_*` containers and matching
  `<native-name>_state` volumes into Builder, once each, including a retained matching state
  volume after its container is gone. Exclude these from the Containers and Volumes lines.
- Add an exclusion caption for cluster disks or Apple builder disks when present. Name both
  when both exist. When their inventories are unknown, say coverage is unknown. Clones can
  share blocks. The estimate can overcount reported allocations and can miss space on the Mac.
  The estimate does not give bytes that Reclaim Space will free.
- Show unused image count with `Containers == 0` out of the reported image count. Show stopped
  non-builder container bytes and unused non-builder volume bytes using `RefCount == 0`.
  Show buildx state as stopped only if all known buildx VMs are stopped and none runs. Rank
  the six largest individual reported volume or container sizes, including buildx items,
  by bytes descending, then name. Keep image entries out of this ranking.
- Get total and `volumeAvailableCapacityForImportantUsage` on the volume holding runtime
  data. Read capacity while visible even when the Docker socket is off. Resolve the volume
  from the same live root or a separately proven current storage location. If neither locates
  it, show free space unavailable. On the host bar, cap the reported ContainerStack segment
  at occupied space, show the rest as estimated other files, and show free space. A stale
  snapshot carries its time. Without a usable estimate, show used and free only. Hide capacity
  percentages if the capacity read fails.
- **Acceptance.** Test arithmetic, unknowns, builder and plugin cases, timestamps, triggers,
  stale completions and capacity from a different mount. L4 must reconcile samples with disk.

### RD-105 — Group distinct VM consumers

- Use regular container inventory, plugin inventories and cluster records. Reuse Compose
  labels, existing stack association and shared-runtime identity. A standalone row is one
  VM and shows its image. A Compose row groups its running or stopped member containers.
  A cluster row groups nodes by exact runtime record membership. Keep a degraded cluster in
  Running if any node runs. A shared-runtime row counts the parent VM once and shows the
  running session count. Synthetic sessions never receive stats or limit reads.
- Assign an addressable VM to one consumer before summing. Resolve explicit shared identity
  and plugin ownership before Compose. Present buildx builders individually and label the
  Apple builder “Image builder”. If a VM represents several real containers, query the
  verified VM representative once. With ambiguous identity, retain known held bytes in
  Other VMs and omit uncertain per-VM attribution.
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
  group appears once in Running. Stopped member bytes still contribute to disk accounting.
  In Stopped, rank by known disk bytes descending. Put unknown sizes last and break ties by name.
- **Acceptance.** Check precedence, deduplication, mixed and stopped states, counts,
  partial sums and stable sort. L1 and L2 verify the live identities.

## 5. Requirements — ContainerStack App

### RD-201 — Replace Overview and keep navigation

- Name the first sidebar row “Dashboard” and remove the General header. Keep the destination
  raw value `overview`. Default to it. An old saved `overview` resolves to Dashboard. The base
  uses in-memory main selection, so add no persistence. Strip `overview` from hidden values on
  read and write, preserve other valid hidden values and omit the Dashboard hide toggle.
- Move RuntimeDetails to Settings › Engine with API version, engine, architecture and socket
  path. Keep sidebar badges, toolbar subtitle, footer controls and the Welcome socket popover.
  Remove the ready hero, count tiles and Recent containers. Put cluster rows in Running and
  Stopped. Keep version and endpoint in Kubernetes and put cluster inventory errors in the strip.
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
  and keeps matching parents. It does not change budgets, VM totals or the disk measurement.
- **Acceptance.** Test legacy raw values, hidden preferences, target selection and search.
  L5 verifies navigation, toolbar and focus in the running app.

### RD-202 — Render the approved states and controls

- Busy order is CPU, memory and disk side by side, then Running, then disk detail. CPU shows
  cores used of host cores from `hw.ncpu` and a Swift Charts area chart with a fixed 0 to host
  cores scale and time/value hover. Memory order is held, guest use, VM sizes. Show the
  commitment warning below sizes with icon and text. Use binary memory units consistently in
  Dashboard and Doctor with macOS-style GB labels. Use decimal disk and transfer units.
  Busy disk detail shows space for stopped containers, unused volumes and the largest items.
  Idle disk detail shows the breakdown by kind with unused and stopped values. Scale each
  breakdown's bars to its largest entry.
- Use window background, subtle tracks, hairlines and `groupHeaderBackground`. Add only
  `chartFill` (#338CED dark, #257DE0 light), `warning` (#FFC861, #8A5300) and `warningFill`
  (#E0A030, #C27800). Use chart fill at 46% dark and 42% light for file cache, 12% for chart
  area and warning fill at 45% for cache in an amber bar. Warnings have text and an icon.
- At 1040 × 680 with the widest sidebar, keep the three blocks side by side and allow vertical
  scrolling. Below 800 pt of content width, move validated I/O to accessible row help. Keep
  Held on Mac when available. Use truncation and help for names. Keep keyboard focus visible.
- Table states follow the measurements. Before a reply use “Measuring”. After one reply show
  memory and leave rates blank. Failed rows say “No data” for stats and retain held and size.
  Mark partial subtotals and name missing CPU contributors. Show CPU chart gaps. For unreadable
  held values show “—” and name missing owners. With an unknown root, hide Held on Mac,
  promote VM sizes and state “Memory held on this Mac is not available”.
- Use the idle line only when ready inventory and a complete current scan confirm no VM.
  Show Disk first, then Stopped. If an unmatched VM exists, retain Running and Other VMs.
  Unknown inventory or an incomplete process scan cannot trigger the idle claim.
- For stopped, starting, unknown, degraded, missing storage and foreign bridge, show a strip
  using `RuntimeState.title` and `.detail`. Offline shows “N VMs still run and hold X” only
  from a successful live root read and attributable scan in that round. Qualify an incomplete
  held sum. Omit the sentence when the root read fails. Starting and offline show the last
  disk snapshot with time or an unavailable size on first launch. Keep free space live per RD-104.
- Run… opens the existing `RunContainerSheet` and calls `model.run`. More › Reclaim Space
  and the idle Disk button share the existing prune confirmation and `model.pruneSystem`.
  More › Refresh and footer Refresh Now use `model.refresh` and the single disk refresh path.
  Keep Search and the footer menu. Start Runtime calls `model.startRuntime`. Reveal Log calls
  `model.revealRuntimeLog`. Keep current action gates and confirmation text.
- Put action messages in one dismissible top strip. Pair `containerMessage` or
  `resourceMessage` with its own output. Show Output is a new button for a selectable,
  scrolling sheet based on the log sheet. Show it only for that action's output. Dismiss
  clears that result. Keep runtime status and cluster inventory errors distinct within the
  status area. Exclude prototype-only controls, source marks and sample labels.
- **Acceptance.** Cover all frames in both appearances, at normal and minimum width. L5
  confirms control wiring, focus, cancellation and result output in the live app.

## 6. Requirements — Runtime fork

- **RD-301.** Extend `ContainerStats` with optional `UInt64` fields
  `memoryCacheBytes`, `memoryInactiveFileBytes` and `memoryAnonBytes`. Populate them from
  `cacheBytes`, `inactiveFile` and `anon` in RuntimeService. Add default nil initializer
  arguments. Preserve existing wire keys and XPC routes. Encode available zeros. Use no
  guest or Containerization change. Release a signed fork package with its tag and checksum.
- **Acceptance.** Old Codable input decodes with absent fields. An old client reads a new XPC
  response. New client sees all three values on the new runtime and absent fields on the old.

## 7. Requirements — Bridge fork and app pins

- **RD-401.** Build against the new runtime fork's client code with one compatible
  Containerization dependency graph. Map the three fields to `memory_stats.stats` keys
  `file`, `inactive_file`, `anon`. Omit missing keys and omit the map if all are absent.
  Preserve everything else. Old app + new bridge keeps existing behavior. New app + old
  bridge uses RD-103 fallback. New bridge + old runtime sends no cache keys.
- **RD-402.** After the runtime release and bridge commit, update the runtime tag, build commit,
  package SHA and bridge revision together in ContainerStack. Update dependency checks for the
  actual fork pins. Check both bundled and standalone build paths.
- **Acceptance.** Test key omission and real zero, all version pairings and Docker CLI
  inactive-file calculation. Verify the signed package and stamped bridge in the final bundle.

## 8. Concurrency

Use one owner for visible Dashboard work. Cancel socket tasks on hide, minimize, window close
or runtime transition. Allow visible unfocused windows. Guard publication by visibility, runtime
and round identity. Publish a coherent round; host and guest paths can finish independently.
Keep process and disk reads off the main actor. Keep lifecycle and builder idle-stop separate.

## 9. Tests and order of work

Use sanitized raw replies from the installed pin. The plan defines unit acceptance and L1–L6.
Run the three product builds, Swift tests, strict swift-format and SwiftLint, and the comment gate.

1. **PR 1, ContainerStack.** Ship Dashboard with old bridge support. Before merge run L1 held
   mapping, L2 node stats, L3 I/O validation, L4 disk reconciliation and L5 UI. Ship I/O only if
   L3 passes. L2 failure leaves node guest metrics unavailable and explicitly partial.
2. **PR 2, runtime fork.** Ship additive XPC fields and the signed package. Run L6 runtime checks.
3. **PR 3, bridge fork.** Ship optional Docker keys and pin its client dependency. Run L6 bridge checks.
4. **PR 4, ContainerStack.** Pin the pair, verify the release bundle and run L6 app and CLI checks.

## 10. Non-goals and later

Host CPU load, free RAM, pressure, streams, per-session usage, row lifecycle controls, storage
prune changes and upstream submissions are outside v1. Later work can pass guest `shmem` to
separate reclaimable file cache, expose unused image reclaimable bytes and account for plugin disks.

## 11. Open questions

No owner question remains. L1–L4 are implementation evidence gates with outcomes defined in the plan.
