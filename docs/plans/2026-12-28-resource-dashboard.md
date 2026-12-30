# Plan — Resource Dashboard

Date 2026-12-28.
Spec `docs/specs/2026-12-28-resource-dashboard.md`. App base `main` at `8516518`.
Use Decision 9 of the design notes and the updated busy and idle-helper frames for DNS helpers.

Implement after review. File names marked “new” are proposed. Part 1b starts from the tip of 1a and merges after it.
Parts 1c and 1d start from `main`. Use the same runtime and bridge pins for all 1a–1e evidence. Use the owner's Mac or an
authorized Apple silicon test Mac. Ask the owner before starting or stopping a builder, a cluster
or the runtime, including on a test Mac. Permission is pending for live changes in L1 (DNS helper), L5 and L6. Reuse matching running workloads
for read-only checks when available. Run all independent captures and tests while approval is
pending. Use injected status results for root changes. Never change the live root for a check.

## 1a. ContainerStack Core — Dashboard transport, stats and memory

This part adds Core code with no app caller. It adds the binary memory formatter for use in 1e.
`cstack doctor` first adopts the formatter in 1e, where its output change ships with Dashboard.
Merge on the unit gates and available read-only L2/L3 captures of running workloads. This
part needs no new cluster or builder start.

### RD-101 — Transport, sampler and history

**Files**

- `Sources/ContainerStackCore/DockerAPIClient.swift` and `DockerHTTPResponse.swift` in the same
  directory. Reuse request framing, HTTP parsing, status mapping and decode. Add a dedicated
  client path for Dashboard reads.
- `Sources/ContainerStackCore/DashboardUnixSocketTransport.swift` (new). Use a nonblocking
  descriptor and Dispatch sources for connect/write and read readiness, plus a deadline source.
  Keep descriptor ownership on one queue. Handle partial writes, interrupted syscalls, EOF,
  deadline and cancellation. Close exactly once, including cancellation before setup. Use
  the common Unix address helper. Keep the existing transport for other callers.
- `Sources/ContainerStackCore/DockerAPIClient+Resources.swift`. Add the Dashboard stats read
  with `stream=false&one-shot=true`, no retry and a 4 s absolute deadline. Use the escaped
  native name from `Names[0]` without its leading slash and check the returned Docker ID.
- `Sources/ContainerStackCore/BuilderIdleStop.swift`. Reuse only compatible cumulative field
  decoding. Keep its separate activity contract and polling.
- `Sources/ContainerStackCore/DashboardSampler.swift` (new). Inject the clock and request function.
  Own round scheduling, target backoff, consecutive baselines and the CPU history ring.

**Unit acceptance**

- Put the regression in the default `swift test` suite used by CI. A controlled Unix-socket
  endpoint accepts and holds `activeProcessorCount + 1` Dashboard requests. Require an actual
  old-transport request to finish while all held connections are pending. Set a watchdog
  outside the cooperative pool for both acceptance and completion. On expiry, close the
  held sockets and fail the test. The regression must fail under plain `swift test` if
  the new path blocks the pool. Also run the sampler and transport suites with
  `LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`.
- Inject readiness for a stalled connect and blocked write. Use a trickled response to prove
  the 4 s budget covers the whole request and is independent of per-read progress. Cancel
  before connect and during each phase. Observe peer closure and one completion. Check empty
  HTTP 200, HTTP errors, fragmented data and shared chunked/body parser behavior.
- With a fake clock, prove N parallel requests, zero for an empty inventory, no duplicate
  per target and no catch-up. Check one timeout with good replies from the others. Assert
  backoff at 10, 20, 40 and 60 s and recovery to 5 s with a fresh baseline.
  Assert native-name paths and Docker-ID reply checks. Simulate the bridge lookup slot
  blocking all targets. Each backs off independently and retains held memory and cached size.
- Test CPU zero as an absent endpoint and baseline. Follow it with a large total and check
  there is no spike. For block read, block write, RX and TX, check absence versus a real zero,
  zero-to-positive movement, a zero direction paired with a moving direction, a VM without
  network activity, and empty `io.stat`. Verify known zero rates and sums without partial
  marks. Test equal positive CPU totals, CPU above host cores,
  real elapsed time, exactly 1 s clock difference and a difference above 1 s. Test restart,
  reappearance, empty first sample, missing data, cancellation, stale reply and history gaps.
  Keep builder idle-stop tests green.

**Live check L2 — Cluster stats**

L2 passed for identity, CPU and guest memory at the L3 pins. Both one-shot replies
matched the node's Docker ID. CPU and guest memory agreed with the native readings.
RX and TX deltas were both 0 B. In the 1e verification window, capture a node sample
with network traffic that demonstrates a positive rate. Until it passes, show the
node network rate as not measured and mark aggregate network coverage incomplete.

**Live check L3 — Block I/O**

The controlled comparison passed at app 0.14.0 build 690, runtime 1.8.0-bshk.1
(`5b01c01`) and bridge `5c2ca40`. The bridge matched the guest sums of `rbytes`
and `wbytes` over devices. Buildx matched the root cgroup even though exec ran in
`/init`. VM restart reset the counters. Discards stop at guest gRPC. A controlled
`fstrim` added about 541 GB of discards per trimmed disk in the guest and 0 B of
those discards in the bridge. Idle, build, prune, trim and restart did not reproduce
the historical 2.1 TB sample. Its source is unknown and does not gate the I/O column.
L3 passed. The column ships. L5 checks the column and narrow layout.

### RD-103 — Guest usage, size and commitment

**Files**

- `Sources/ContainerStackCore/DashboardMemory.swift` (new). Keep memory labels, segments,
  validity, completeness and warning logic in one Core calculation.
- `Sources/ContainerStackCore/MemoryCommitment.swift` and `ByteSize.swift` in the same directory.
  Reuse size bands and host RAM. Add binary memory formatting. Add no diagnostic UI check.
- `DockerAPIClient+Resources.swift`. Make the existing inspect decode available through the
  Dashboard transport. Use the escaped native name and validate the reply's Docker ID.
  Set a 4 s absolute deadline and no immediate retry. Provide a cache keyed by runtime and
  VM incarnation for the 1e caller.

**Unit acceptance.** Test an installed old-bridge fixture, all cache states, mixed group coverage,
exactly 90% and just below it. A known no-limit VM has no bar and increments the no-limit count.
A failed inspect increments a separate unknown count and contributes no entry to
`MemoryCommitment.measure`. Test incomplete totals below 50%, from 50% to below 80%, and at
80% or higher. Require “Not measured” for the first two, and high with an incomplete total
for the third. Check binary formatting, inspect counts and targeted invalidation. The Doctor
UI check set must still issue no memory inspects.

**Live check.** In L5 the worker checks labels, no fallback amber mark, and the same host RAM
and matching VM sizes as `cstack doctor`. Compare common contributors when the sets differ.
L6 adds the new bridge, cache split and Docker CLI comparison.

## 1b. ContainerStack Core — Disk and consumer inventory

Start 1b from the tip of 1a and merge after 1a. The two parts edit the same client files.
The Dashboard disk read, builder list with stopped entries and disk deadline test use the
1a byte transport. The shipping UI keeps its existing refresh and render paths until 1e.
CLI output stays unchanged.

### RD-104 — Disk accounting and capacity

**Files**

- `Sources/ContainerStackCore/DockerResources.swift`, `DockerAPIClient.swift` and
  `DockerAPIClient+Resources.swift`. Preserve optional size data, volume mount evidence and
  missing arrays. Decode the Dashboard reply into a separate type with optional arrays.
  Reuse the element types. This keeps the existing `DockerDiskUsage` arrays and empty-array
  defaults intact for all existing callers. Add the Dashboard disk read with a 60 s
  absolute deadline and shared framing. Keep the existing CLI transport and app image list path.
- `Sources/CStackCLI/CStackCommands.swift`. Return the df rows from a pure function
  callable by the CLI tests. The command renders those rows with the existing formatting.
- `Sources/ContainerStackCore/DashboardDiskUsage.swift` (new). Calculate categories, largest
  rows, unused counts, stopped bytes, coverage, capacity and host-volume bar data. Take
  running or stopped state from the published container list at render time. Match bytes
  from the disk snapshot by container ID. A snapshot container absent from the published
  list adds no stopped bytes. Add the
  single-flight Dashboard disk coordinator with an injected clock and request function.
  Wire its visible triggers in 1e.

**Unit acceptance**

- Use real disk replies and targeted copies. Cover missing, zero, negative and overflow
  cases, duplicate IDs, state volumes kept without their builders, plugin and helper bundle
  exclusions, ranking and ties. Test scaled bars without inventing unknown sizes.
  Add a golden of the df rows from `DockerDiskUsage`. Check populated replies and missing
  arrays against the pre-change counts, size placeholders and units. Test a stop with the
  same ID and unchanged snapshot. The stopped bytes and builder state update without a walk.
  Remove the ID from the published list and verify the snapshot entry adds no stopped bytes.
- Build image and volume references from each consumer kind. Cover ordinary running and stopped
  objects, nodes and Apple builder, a shared parent, a session's distinct image, a volume only
  a plugin mounts and a running helper whose runtime image is filtered from the published list.
  Pass the list the app already filtered. Assert a helper reference to an unlisted image
  changes neither N nor M, and the Images line equals `LayersSize`.
  Cover digest aliases, a moved helper tag, a failed plugin list and unknown mounts. Prove that
  conflicting Docker `Containers` and `RefCount` values do not change the result.
- With a gated request, prove the disk trigger returns immediately and one read publishes
  the Dashboard snapshot. Run the coordinator tests in 1b and the caller tests from Table 2
  in 1e. Assert the disk read passes 60 s to the Dashboard transport. Test timeout, disconnect,
  HTTP 500 and invalid JSON.
  With the HTTP 500 case, publish differing inventory and container lists each 3 s. Advance
  through the 15, 30, 60 and capped 120 s waits. Require one retry per visible wait rather
  than one per publication. Verify a socket recovery keeps the wait. Explicit Refresh
  can start one immediate read while visible. A successful read clears backoff and replaces
  “Disk sizes unavailable” with the measurement and time. Hiding lets a read finish;
  neither a timer nor a Refresh pressed while hidden starts a read.
- Gate entry and recovery on a success or failure for each of the three lists in the
  current epoch, including when separate reads settle them without a full refresh.
  Test sequential first publications and assert one walk after recovery with no follow-up
  from those publications. Test an initial list failure as unknown coverage with no
  comparison. Reenter with an old snapshot and changed inventory. Assert the old time
  and “Updating” through the entry read, and one follow-up only for a change from the
  newest started read's sets of container IDs, volume names and image IDs. Matching sets
  with changed status text must not queue a second walk.
- Test live capacity on the current mount, the snapshot's recorded path while offline,
  loss of that path, a newer successful root replacing it and absent session history.
  Check no root or snapshot is persisted. Keep fallback capacity separate from held memory.

**Live check L4 — Reconcile disk**

The worker captures a raw installed `/system/df` reply through the existing Unix-socket client
and compares it with `docker system df -v` on the same socket. Locate a running and a stopped
container bundle, a regular volume and a buildx state volume. Confirm the association and
observed suffix. Compare reported bytes with a read-only walk using the pin's allocated-size
rules and with `du -sk`. Record why visible allocation, logical size and unique clone use can
differ. Verify plugin exclusions and data-volume capacity. Compare unused accounting against
the app's filtered image list and the consumer inventory in RD-105. Check that the vminit,
builder shim and DNS helper images are outside N and M while their bytes remain in
`LayersSize`. If a number cannot
be reconciled, fix its basis or render it unavailable. A remaining subtotal must show coverage.

### RD-105 — Group consumers and collect references

**Files**

- `Sources/ContainerStackCore/DashboardConsumers.swift` (new). Build disjoint VM consumers.
  Reuse `ContainerGroup.swift` and `SharedRuntimesStatus.swift`. Separate addressable VM
  targets from sessions, helpers and unmatched VMs. Addressable VM targets are 1a's
  `DashboardVM` values. Resolve disk reference coverage per kind.
  Define the consumer input value types, including held bytes, in 1b. Parts 1c and 1e
  supply the measured values. Use fixtures for held values in 1b.
- `DockerResources.swift`, `DockerAPIClient.swift` and `DockerAPIClient+Resources.swift` in
  the same directory. Decode network labels and named mounts. Expose regular and plugin
  inventory including stopped entries. Retain the session IDs and image references the bridge
  returns. Decode `Labels` in `DockerNetworkSummary`. Use the stopped and running helper
  bundle evidence under the root for disk accounting.
  Decode only `labels`, `image.reference` and `image.descriptor.digest` from helper
  `config.json`. Cache each successful read by verified bundle identity. Retry failed reads
  on the next round. Keep unknown reference coverage explicit.
- `Sources/ContainerStackApp/RuntimeViewModel+Clusters.swift` and `ClusterSectionModel.swift`
  supply the existing cluster publication in 1e. Retain the node summaries the existing poll
  already fetches, alongside names and cluster records. Bind nodes by full native name.
  Keep the existing requests and poll. Resolve helper ownership with the full verified network ID
  and the network's Compose label. Read the stored ID even when name shortening hides it.

**Unit acceptance.** Cover dual labels, missing owner, duplicate rows, regular and shared Compose
members, running and stopped clusters, multi-node sums, builders and stable sorting. Include a
stack with all containers stopped and two running helpers, an external network, a shortened
helper bundle name, an ordinary container with a helper-like name and an unlisted network.
Require helpers to stay last within their stack under every sort. In a held sort, separate
network helpers follow their held value. In other sorts they follow valued rows. Check the
stack appears in Running and Stopped for separate measures without double counting. Require no
stats or inspect for helpers. Empty inventory and failed inventory must lead to different
presentation. Verify unknowns and Other VMs last. With a partial config write, verify a
temporary “Identifying VM” row counts its bytes exactly once and stays outside Other VMs.
Check the successful retry moves that value to the helper row, failed reads retry and
successful reads are reused until bundle replacement. For an unlisted network show the full ID.

**Live check.** L1 proves the VM identities and session count and L2 proves node measurements
or their explicit unavailable state. L4 confirms image and mount coverage. L5 checks grouping
and sorting in the installed app.

## 1c. ContainerStack — Footprint reader and status observation

This part keeps the current Overview. It adds a reader that can observe completed app status
reads. Health keeps its decisions, inputs and cadence. All Dashboard forced reads and the visible
30 s freshness check start in 1e. Merge on unit gates and L1 for kinds already running without a
new start. Five kinds have live evidence. L1 is the only live gate for 1c. The DNS helper still
gates 1e. No view uses the reader in 1c.

### RD-102 — Physical footprint and live root

**Files**

- `Sources/ContainerStackCore/VMFootprintReader.swift` (new). Put Darwin reads behind an
  injectable boundary. Separate process identity and path evidence from the row join.
- `Sources/ContainerStackApp/RuntimeViewModel+Control.swift` and
  `RuntimeViewModel+Staleness.swift`. Observe status completions at the shared app
  function with monotonic launch time, runtime identity and generation. Preserve the
  passed executable path and the result returned to the original caller. Keep the
  missing-root advisory's `CachedAdvisory` behavior and leave Doctor and other independent
  probes alone. Table 1 covers their call sites. Test the Dashboard reader in isolation.
- `Sources/ContainerStackApp/DashboardMetricsModel.swift` in 1e owns the join. Keep its scan
  and held values during a routine read. Invalidate at a generation or socket transition,
  or when a settled read fails, has no path or reports a new root. Schedule the fresh scan
  when the accepted read settles and guard publication against a stale root.

**Unit acceptance.** Fake descriptors to cover exact root boundaries, symlinks, repeated FDs/PIDs,
shared VM, exit, PID reuse, permission failures, unmatched VM and foreign paths. For status
acceptance assert only accepted status, root and start time, and unchanged behavior of each
existing caller in Table 1. Hold a routine read open and verify the accepted output stays
available. Prove a blocked Dashboard read cannot supply or delay a fresh restart proof or
update check. Use distinctly timestamped results to verify Dashboard rejects an older
completion and never satisfies a forced trigger with a read that predates it.

**Live check L1 — Held memory**

Use the spike or an implementation harness for the remaining DNS helper mapping in 1e.
The other five recorded kinds satisfy L1. Check the rows in the signed app under L5. For each kind, record the PID, root, bundle evidence, list name or network identity,
row and footprint. Compare bytes with an adjacent `footprint -p` read and account for changes
measured between reads. Require the exact buildx row and sum unique PIDs.

- A standalone container.
- A buildx builder under a new name.
- Apple builder `buildkit`. Use the one fixed instance. Only start and stop it with permission.
  Never remove it or its owner's cache volume.
- A one-node cluster under a new name if L1 needs its own setup. This cluster supplies L1
  held-memory mapping. L2 has its own check window.
- A shared runtime with two active sessions. Verify one VM and one held value.
- A Compose project on a named network, first running and then stopped. Measure the helper's
  physical footprint and verify the PID-to-bundle-to-network join during both states. Record the
  network's Compose label and the helper's image ID. In 1e verify that the helper still accounts
  for held memory after the regular containers stop. Check state 2b when only helpers remain.
  The example held bytes in the mockup are sample data.

Record scan time. Use an injected fixture for an unmatched VM, unreadable footprint and changes or
loss of the root. Resolve ambiguous mappings with evidence from the pinned runtime and repeat the
check.

Recorded at the same pins as L3: standalone, cluster node and Apple builder passed on one
Mac. Buildx and a shared runtime with two sessions passed on another. All five followed
`containers/<native id>/{rootfs,initfs}.ext4` under the runtime root. The first Mac lacked
`socktainer-dns:embedded` and started no DNS helper. The second could not create the
required network. The DNS helper check remains a 1e merge gate.

## 1d. ContainerStack App — Engine settings and action results

Engine details move to Settings and Overview gets the dismissible action strip and Show Output.
The existing sidebar order, selection and Overview content still describe the screen. These
settings and result improvements work before Dashboard metrics ship.

### RD-201 and RD-202 — Shell subset

**Files.** In `Sources/ContainerStackApp`, edit `DashboardView.swift`,
`SettingsNavigation.swift`, `SystemSettingsView.swift`, `RuntimeViewModel.swift` and
`RuntimeViewModel+Containers.swift`. Move `RuntimeDetails` to the Settings pane and add
its sidebar and icon entries. Add `case engine` last, with raw value `engine` and title
Engine. The pane reads `model.snapshot` and starts no request. Its empty text is
“Start the runtime to see engine details.” No link opens it in 1d. The cluster inventory
card and runtime hero stay until 1e.

Use the single-line action strip from RD-202. In `RuntimeViewModel.swift`, a `didSet`
on each message advances one shared `actionMessageWriteSequence` and stores its value
as that message's write sequence. Recovery replacements count as writes. Run stores
the sequence of its result message with `containerOutput`. Show the newest nonempty
message. A matching Run result with nonempty output gets Show Output. Reuse the log
sheet layout.

Dismiss clears both model messages and `containerOutput`. No older result reappears.
Other sections lose the cleared messages and Images loses its output card. Only Run
and dismissal clear that output. The dismiss function preserves any message equal to
`checkingRuntimeMessage`. If one remains, it stays in the strip without a dismiss
control so `resolveRuntimeCheck` can still replace it.

**Unit acceptance.** Set the stored pane value to `engine` and assert that it restores
Engine. Assert it is the last pane. Verify the newest message wins in both write orders,
even with repeated message text. Only a current Run result with nonempty output gets
Show Output. Dismiss with both ordinary messages present and verify both clear, the
output clears and the strip disappears. Call the model dismiss function with a
`checkingRuntimeMessage` in either message property and verify it stays, the other
message and output clear, the strip has no dismiss control, and recovery then replaces
the checking message. Test the Welcome socket step in L5.

**Live check.** Run the corresponding Settings, Welcome, toolbar, result, keyboard and sheet
checks in L5 before 1d merges. Obtain owner permission to use the running app on any Mac.
An open L5 shell check blocks 1d. Repeat these checks on the new Dashboard in 1e.

## 1e. ContainerStack App — Replace Overview and ship Dashboard

Move, rename and default the section in the same change that replaces its content. Ship
the I/O column. Use the current bridge's old-stats fallback. Switch the
`cstack doctor` memory commitment output to binary units in this part.

The five recorded kinds satisfy their L1 mapping gate. Merge after L1 verifies the
DNS helper. Check all rows in the signed app under L5. Ship node CPU and guest memory.
Keep the node network rate not measured until a positive traffic sample passes in 1e.

### RD-201 — Entry, sidebar and destination

**Files.** `Sources/ContainerStackApp/DashboardView.swift`, `AppChrome.swift`,
`ResourceListComponents.swift`, `ContainersView.swift` and `KubernetesView.swift`. Replace
Overview content, keep its destination value, sanitize hidden state and add typed row routing.
Set `ResourceSelection` plus the current container ID when relevant. Add node focus inside the
existing cluster inspector. Use the existing Settings router for the Apple builder.

**Unit acceptance.** Assert default `.overview`. Seed hidden items with `overview,images` and
assert Dashboard remains visible and the stored value is rewritten to `images`. Check every
target, including network for a helper, clear search and editor state, inspector open and
missing-item fallback. There is no persisted main selection to restore.

**Live check.** In L5 the worker opens every row type using keyboard and mouse and checks the
inspector selection, including from a hidden destination. Verify that a chevron only expands.

### RD-202 — Views, visibility and actions

**Files**

- `Sources/ContainerStackApp/DashboardMetricsModel.swift`, `ResourceDashboardView.swift` and
  `ResourceDashboardTables.swift` (new). Wire the Core components to the app and implement the
  budgets, chart, rows, status, disk detail and popover. Follow the mockup for the DNS helper row.
- `DashboardView.swift`, `RuntimeViewModel.swift`, `RuntimeViewModel+Monitoring.swift` and
  `RuntimeViewModel+Resources.swift` in the same directory. Add `isResourceDashboardVisible`
  and wire the status observer and stats. Implement Tables 1–3. Dashboard owns the disk
  coordinator and starts reads only while visible. Remove `refreshDiskUsage`, its five
  calls, `diskUsage` and `storageSummary` with the Overview tile. Remove `diskUsage = nil`
  from `clearInventory`. Let the Dashboard branch of `clusterPollKey` use the visibility
  signal. Keep the Kubernetes branch as it is.
- Start the Apple builder list on entry, recovery and Refresh, then every 5 s while visible.
  Give that list and inspects 4 s absolute deadlines with no immediate transport retry.
  Reuse the published containers, networks, images, volumes, cluster records and node summaries.
  In `RuntimeViewModel+Containers.swift` and `RuntimeViewModel+Resources.swift` in the same
  directory, apply the existing runtime epoch guard to all results. Order only successful
  publications by request start. Leave failures on their existing error path. Keep the
  existing list readers, transport, cadence and awaits.
  Retain the cluster publisher's existing request-start guard.
  Schedule inspect retries only in the 1e caller, per RD-202. Cache matching HTTP answers
  for the incarnation and use 10, 20, 40 and capped 60 s delays for transport failure or timeout.
- `AppChrome.swift` and `SidebarRuntimePanel.swift` in the same directory. Add the three theme
  tokens and connect the existing actions and result sheet from 1d.
- `Sources/ContainerStackCore/DiagnosticRunner+Projection.swift` and the existing CLI diagnostic
  goldens. Switch only memory commitment byte displays to the binary formatter. Keep number
  values, diagnostic check set and verdicts.

**Unit acceptance.** Test busy, idle state 2a, helper-only state 2b, starting, offline, degraded,
detached and foreign states. In 2b require the informational strip with count and held subtotal,
the Name, To stop it and Held on Mac columns, managed and external network instructions and
the stopped stack's disk row. Check the exact helper count, gray coverage note, excluded size
note, row navigation and layout with a missing network ID. Include disk before the first
measurement and stale disk, first stats result,
a target in backoff, CPU absence versus real transfer zero, held root failures and action responses.
Count one Dashboard-owned builder list per 5 s and one initial inspect per VM incarnation.
Verify Dashboard adds no image, container, volume, network, cluster record or cluster node
list. Exercise each inventory guard with a late older success. Verify a newer failure does
not prevent an older success from publishing if there is no newer published success.
An older failure still reports its error under the existing epoch guard and leaves the list
in place. After dropping a success, the tick's route check reads the newer published list.
Check the inspect retry steps, terminal
HTTP answer and size unknown while waiting. A stats success does not clear inspect backoff.
Start a node and a builder in the inventory fake
while Dashboard stays selected and verify both rows appear independently of other sections.
Hold a disk read open and require a recovery monitor tick and a resource action to complete,
with their busy flags cleared, before publication. Remove a volume with Dashboard visible
and verify its list publication queues one read. Refresh with Dashboard hidden and prove no
disk start. Test visible entry, recovery, explicit Refresh and inventory change under backoff.
Recovery waits for the three current-epoch list outcomes and starts one walk. Verify entry shows
the old time and “Updating”. A publication that matches the newest started read's inventory
queues no second walk. Verify a failed list has unknown coverage. Hold a routine status
read open and verify the held snapshot and helper rows stay visible. A filtered single
failed ping must schedule no transition work. A published up/down transition must trigger
the new read and a scan on settlement. Check
widths on either side of the I/O threshold. Verify that switching sections, hiding, minimizing,
closing and runtime changes stop visible stats and that a visible unfocused window still samples.
Assert the Dashboard cluster poll stops when hidden or minimized and the Kubernetes branch
still follows its existing selection key.
Test CLI memory commitment text and exact unchanged UI Doctor check membership.

**Live check L5 — Running app**

The worker runs the staged signed app. Compare light and dark at normal and 1040 × 680 with the
widest sidebar. Check the rendered rows for all six VM kinds against the L1 mappings.
Verify the measured paths from L2–L4. Compare the updated busy and idle-helper
frames. In 2b open a helper's Network inspector. Verify “also removes its containers” by the
Compose command, and “Remove the network” for an external network. Exercise a stack in both
Running and Stopped. Use controlled presentation inputs for
fault states. Check chart gaps, held column, scroll, search, hit targets, context actions and
focus. Check toolbar Run, More, Refresh, footer, prune confirmation, Reveal Log, Start Runtime
gating, Settings, Welcome popover and the action result sheet. Use an authorized disposable
stand for mutations. Compare units and common memory commitment inputs with `cstack doctor`.
Record the app and helper CPU for a visible Dashboard with no VMs and with running VMs.
Count cluster poll subprocess starts in both scenarios and compare with the RD-105 budget.
Offscreen captures prove colors and rows. The worker and reviewer use the running app to verify
navigation, toolbar and focus.

## 2. Runtime fork — RD-301

**Files.** `Sources/ContainerResource/Container/ContainerStats.swift`,
`Sources/Services/RuntimeLinux/Server/RuntimeService.swift` and their existing test targets.
Release through the fork's signed package workflow. Keep the Containerization pin.

**Unit acceptance.** Test field mapping with guest memory present and absent. Test old and new
Codable models in both directions. Preserve initializer calls, CLI output and the XPC route.

**Live check L6, runtime leg.** Verify the signed package tag and checksum on the test Mac.
Use an old client against the new runtime and compare the new fields with the guest's cgroup data.

## 3. Bridge fork — RD-401

This patch can merge against the existing runtime. The optional JSON fields appear when the
new runtime is available.

**Files.** `Sources/socktainer/Routes/Containers/ContainerStatsRoute.swift`,
`Sources/socktainer/Models/RESTContainerStats.swift`,
`Tests/socktainerTests/Routes/ContainerStatsRouteTests.swift` and
`Tests/socktainerTests/Routes/ContainerStatsTests.swift`. Use public XPC APIs from the current
Apple dependency. Add a bridge-local stats decoder and change the route's sampler injection and
REST builder to use it. On both non-stream paths pass `responseTimeout` to XPC and close the
dedicated connection at the deadline or on cancellation so the reply continuation can finish.
The stream path uses no response timeout and waits for a slow sample. Keep Package.swift and
Package.resolved as pinned.

**Unit acceptance.** Assert the native ID and the non-stream XPC response timeout. Use a
real anonymous XPC listener that receives the request and never replies. Construct the
client with `XPCClient.init(connection:label:)`. Wait until the listener receives the
request, call `close()` on the sending connection, and assert its awaiting `send` returns
before a bounded test deadline. Keep the listener and peer alive through the close. In the
route tests prove both non-stream forms end promptly when their sample fails and a streaming
sample taking more than 2 s still reaches the client. Use both payloads with and
without cache fields. Check exact keys, partial and omitted map, real zero and unchanged usage.
Assert a single guest call and zero previous fields for `stream=false&one-shot=true`, two guest
calls for the old one-shot form, prompt completion on failure and normal streaming disconnect.

**Live check L6, bridge leg.** Capture raw old-runtime and new-runtime replies through the new
bridge. Verify old app compatibility, and verify one and two guest sample calls for the two
query forms. Compare Docker CLI's inactive-file adjustment with bytes in the reply. Stamp the
bridge revision for the app pin.

## 4. ContainerStack — RD-402 release pins

PR 2 and PR 3 merge in their forks on unit tests and fork CI. PR 4 follows 1e and both
fork changes. All L6 legs gate PR 4 only. The fork changes reach ContainerStack users
through this pin update.

**Files.** `scripts/prepare-container-runtime.sh` and `scripts/prepare-v1-runtime.sh`. Update
package tag, expected build commit, SHA and bridge revision as a pair. Reuse
`scripts/check-socktainer.sh` and `scripts/stage-containerstack-app.sh` to verify the stamps.
The Apple dependency resolution checks still apply.

**Unit acceptance.** Check the packaged identifiers and rejection of a wrong runtime checksum
or bridge stamp. Run the existing bundled-runtime checks.

**Live check L6, app leg.** Verify the two pins in the signed bundle and stale bridge replacement
through the normal path on the authorized stand. Check labels on both bridge versions. Compare
`usage - file` to Dashboard and `usage - inactive_file` to Docker CLI for valid counters.
Verify the 90% warning and a cache-heavy row without a warning. The reviewer checks the final
pair and compatibility matrix.

## Caller tables

Bare app file names are relative to `Sources/ContainerStackApp`. Line numbers refer to
`8516518`. Core, CLI and helper paths include their target directory.

### Table 1 — Status reads

The app records the monotonic start immediately before invoking `steps.systemStatus` and
offers its completed output to Dashboard with the executable and runtime generation.
The original caller gets its own output. The existing advisory keeps its own cached answer
and supersession inside `CachedAdvisory`. Dashboard never writes to that cache.

| Call site | Today | After this work | Trigger | Test |
| --- | --- | --- | --- | --- |
| `RuntimeViewModel.swift:321` → `RuntimeViewModel+Advisories.swift:13-14` → `RuntimeViewModel+Control.swift:134-142` | On a responding steady-state tick, reuse the advisory cache or start a read at its 30 s cadence. | Same cache, cadence and parsing. Offer only actual read completions to Dashboard. | Automatic health tick | Start a Dashboard read while the cache is due. The advisory starts its own read and reports its own result. A cache hit spawns nothing. |
| `RuntimeViewModel.swift:278,337-340`, restart proof | When the failed ping meets the recovery condition, start a new status read after that ping. | Same uncached read. Offer its output to Dashboard after completion. | Automatic recovery proof | Seed “running” earlier, fail the ping and return “stopped” from the new read. Recovery uses the fresh proof. |
| `RuntimeViewModel+Staleness.swift:39,51-60`, stale-bridge adoption | If bundled, read status for this compatibility check. | Same fresh read with the supplied executable and existing lifecycle and cancellation guards. | Automatic adoption check | An older Dashboard output cannot satisfy the update check. |
| `RuntimeViewModel+Lifecycle.swift:199`, helper launch | Calls `deferBundledUpdate` before launch. The bundled check starts its own read. | Same launch check and result. | Start operation, user or automatic | Start after an older status result and require a new check. |
| `RuntimeViewModel+Lifecycle.swift:313`, bridge-only restart | Calls `deferBundledUpdate` after choosing the bridge-only path. The bundled check starts its own read. | Same restart check and result. | Restart operation, user or automatic | Count the fresh compatibility read with another read held open. |
| `RuntimeViewModel.swift:459` → `RuntimeViewModel+Advisories.swift:34-35`, successful full refresh | Start a fresh missing-root read and update the advisory cache before publishing health. | Same order, read and cache update. Dashboard may observe the completion. | Explicit button or automatic full refresh | Assert the existing health result and a new read on success even after a Dashboard read. |
| `RuntimeViewModel.swift:497` → `RuntimeViewModel+Advisories.swift:34-35`, failed full refresh | After the inventory clear, start a fresh missing-root read and use the new epoch guard. | Same order, read and guard. Dashboard may observe the completion. | Explicit button or automatic full refresh | Failed HTTP health still runs the status probe and applies only a current result. |
| `DoctorViewModel.swift:15,341` → `ContainerStackCore/DiagnosticRunner.swift:567` → `ContainerStackCore/SystemProbe.swift:38-39` | Doctor starts a new probe for an eligible diagnostic run. Automatic runs use its 30 s cadence. | Keep the independent Doctor probe and report path. | Doctor's existing automatic or explicit diagnostic run | Run Doctor with a Dashboard read held open and test unchanged probe calls. |
| `CStackCLI/CStackCommands.swift:15`, CLI Doctor | The CLI diagnostic uses its own `ShellSystemProbe`. | Independent process and probe. | Explicit CLI command | CLI Doctor probe tests pass. |
| `CStackCLI/CStackRuntimeControl.swift:128,175`, CLI start proof | Fresh compatibility read for the bundled runtime before start. | Independent CLI path. | Explicit CLI start | Existing CLI start tests still gate on current compatibility. |
| `CStackCLI/CStackRuntimeControl.swift:224`, CLI bridge start step | Fresh bundled-runtime status before that step starts the bridge. | Independent CLI path. | CLI lifecycle step | Guard still uses that step's status. |
| `ContainerStackCore/ClusterCapability.swift:74` | New status probe per capability check. Only the later command capability is cached by build. | Keep the separate cluster probe. | Cluster polling or an explicit cluster check | A cached build capability still checks live server status first. |
| `ContainerStackCore/ClusterRuntimeLifecycle.swift:143-149` | New status probe for each budgeted inventory preflight. | Keep lifecycle's separate probe and budget. | Restart or stop preflight | Existing preflight tests still distinguish stopped from unavailable. |
| `ContainerStackRuntime/ContainerStackRuntime.swift:152` | Helper reads fresh bundled-runtime compatibility before starting the runtime. | Independent helper process. | Helper launch | Existing compatibility tests pass. |
| `ContainerStackRuntime/ContainerStackRuntime.swift:330-346` | Helper starts a new status probe on each startup wait attempt, with a 1 s pause, up to 30 attempts. | Independent helper wait. | Automatic helper startup wait | File not changed in 1c. |
| Dashboard root reader, new | No status caller. | 1c implements the reader and observation. 1e adds entry, Refresh, lifecycle generation and published health changes as forced triggers. Reuse an already completed read only if it started after the trigger. Otherwise call the same status function. Check freshness every 30 s by read-start time while visible, including offline. | Automatic except Refresh buttons | In 1c assert the accepted output, root and start time. In 1e assert zero extra starts while hidden and at most two cadence starts per minute while visible in either socket state. Count at most one extra start per coalesced unsatisfied force trigger. Prove a single failed ping schedules none. |

### Table 2 — Dashboard disk reads

Remove the Overview storage tile, `refreshDiskUsage`, `diskUsage`, `storageSummary` and
the five call sites below in 1e. Dashboard is the app's only disk consumer. All Dashboard
triggers return immediately. The 60 s absolute request may finish while hidden. New
requests and retries require visibility. Every failure enters backoff and socket
recovery keeps the delay.

| Call site | Today | After or trigger | Test |
| --- | --- | --- | --- |
| `RuntimeViewModel+Resources.swift:138`, pull image | Awaits the disk walk after image refresh. | Remove the disk call. Keep image refresh. | Pull and its busy state finish while the Dashboard walk stays open. |
| `RuntimeViewModel+Resources.swift:148`, remove image | Awaits the disk walk after image refresh. | Remove the disk call. Keep image refresh. | Image removal completes while the walk is pending. |
| `RuntimeViewModel+Resources.swift:209`, prune stopped containers and images | Awaits the disk walk after list refreshes. | Remove the disk call. Keep container and image refreshes. | A changed publication queues one visible read. |
| `RuntimeViewModel+Resources.swift:221`, prune unused volumes | Awaits the disk walk after volume refresh. | Remove the disk call. Keep volume refresh. | The action completes while the walk is pending. |
| `RuntimeViewModel.swift:477`, full refresh | Holds `isLoading` through the disk walk. | Remove the disk call. Keep health and list awaits. | A recovery monitor tick and a full refresh finish with the walk held open. |
| `DashboardView.swift:166`, toolbar Refresh | Runs full refresh. | Keep full refresh and send an explicit disk trigger only while Dashboard is visible. | Can bypass delay while visible. Starts no disk request from another section. |
| `SidebarRuntimePanel.swift:98`, Refresh Now | Runs full refresh. | Keep full refresh and send an explicit disk trigger only while Dashboard is visible. | Joins or queues work without starting a second walk. Starts no disk request while hidden. |
| `ContainerStackApp.swift:204`, menu-bar Refresh | Runs full refresh. | Keep full refresh and send an explicit disk trigger only while Dashboard is visible. | Refresh with the main window hidden starts no disk request. |
| `DashboardView.swift:251`, window opens | Automatic full refresh. | Keep it automatic. No explicit disk trigger. | Opening during backoff cannot bypass it. |
| `ContainerStackApp.swift:223`, menu-bar opens | Automatic full refresh. | Keep it automatic. No explicit disk trigger. | Opening the menu cannot bypass backoff. |
| `RuntimeViewModel.swift:298`, monitor recovery | Automatic full refresh after publishing recovery. | Keep it automatic. The published recovery trigger waits for the lists. | The tick and list refresh finish without waiting for disk. |
| `RuntimeViewModel+Lifecycle.swift:163`, Start after helper launch | Automatic full refresh. | Keep it automatic. The published recovery trigger waits for the lists. | Start does not bypass backoff. |
| `RuntimeViewModel+Lifecycle.swift:180`, Start adopts socket | Automatic full refresh. | Keep it automatic. The published recovery trigger waits for the lists. | Adoption does not bypass backoff. |
| `RuntimeViewModel+Control.swift:86`, restart with injected health | Automatic full refresh. | Keep it automatic. The published recovery trigger waits for the lists. | The restart seam does not bypass backoff. |
| `RuntimeViewModel+Control.swift:88`, restart with live health | Automatic full refresh. | Keep it automatic. The published recovery trigger waits for the lists. | Restart does not bypass backoff. |
| Dashboard entry | No section-entry disk trigger. | Queue one visible read after all three lists have a success or failure in the current epoch. | Reenter with and without a cached snapshot. With a snapshot, show the old time and “Updating”. Backoff still applies. |
| Published socket recovery | Recovery tick awaits full refresh and disk. | Queue one automatic read while visible after all three lists have a success or failure in the current epoch. | Recovery honors backoff. The first list publications cause no second walk. |
| Successful container, image or volume inventory publication | Updates the list. | While visible, a difference from the newest started read's inventory queues one read. A list without a current-epoch success contributes unknown coverage. | A visible volume removal queues one read. A matching list or unknown baseline causes no second read. |
| `CStackCLI/CStackCommands.swift:127-133`, `cstack df` | Decodes `DockerDiskUsage` and prints the counts and image size. | Unchanged output and independent request. | Golden of the df rows from `DockerDiskUsage` for populated and missing arrays. |
| All other actions and callers | Keep their own action, full refresh or list behavior. | Unchanged. No direct disk trigger. The next differing successful inventory publication can queue a visible read. | Compose Up has no action trigger. Its changes can appear at the next image or volume tick. Confirm the snapshot time remains visible until publication. |

The image and volume tick is due on a 60 s cadence. Work that does not publish an affected
list, such as Compose Up, can wait for that cadence plus list and walk completion. Retry delay
and list failures can extend the wait.

### Table 3 — Inventory list methods

Keep the existing calls, transport and awaits whether Dashboard is visible or hidden.
Keep runtime epoch checks on all results. Drop an older success only when a later-started
success for that list has already published in the epoch. Failed requests still follow
their existing error path, regardless of success order. After a drop, the tick's route
check reads the newer published list.

| List method | Existing call sites | After | Test |
| --- | --- | --- | --- |
| `refreshImages` (`RuntimeViewModel+Containers.swift:68`) | `RuntimeViewModel.swift:317,473`; `RuntimeViewModel+Resources.swift:137,147,208`. | Unchanged, except that an older success is dropped. | A late pre-pull success cannot overwrite the post-pull list. A newer failure alone cannot block an older success. |
| `refreshContainers` (`RuntimeViewModel+Containers.swift:81`) | `RuntimeViewModel.swift:314,474`; `RuntimeViewModel+Resources.swift:17,32,43,207,253`; `RuntimeViewModel+Containers.swift:25`. | Unchanged, except that an older success is dropped. | Hold a tick's list while a newer list publishes. Release the tick and check it uses the newer list for route health. |
| `refreshVolumes` (`RuntimeViewModel+Resources.swift:59`) | `RuntimeViewModel.swift:318,475`; `RuntimeViewModel+Resources.swift:159,167,220`. | Unchanged, except that an older success is dropped. | A late success cannot restore a removed volume after a newer success publishes. |
| `refreshNetworks` (`RuntimeViewModel+Resources.swift:72`) | `RuntimeViewModel.swift:315,476`; `RuntimeViewModel+Resources.swift:178,193`. | Unchanged, except that an older success is dropped. | A late success cannot restore old routes. An older failure still reports its error under the epoch guard. |
| Dashboard inventory consumer, new | Reads the published lists. | No direct requests for these four lists. | Opening Dashboard adds zero requests for them. |
| CLI image list, `CStackCLI/CStackCommands.swift:66` | Independent CLI request. | Unchanged. | CLI remains independent. |


Other readers of the element types changed in 1b keep their existing request and publication behavior.
Line numbers are at `8516518`.

| Call site | Today | Change | Test |
| --- | --- | --- | --- |
| `CStackCLI/CStackCommands.swift:24` | Lists container summaries for CLI rows. | Decode added fields when present. Keep the command output. | Assert the decoded ID, image, state, name and status that the CLI prints. |
| `CStackCLI/CStackCommands.swift:103` | Lists volume summaries for CLI rows. | Keep list and output behavior with optional added fields. | Assert the decoded name, driver and mount point that the CLI prints. |
| `CStackCLI/CStackCommands.swift:119` | Lists network summaries for CLI rows. | Accept optional labels. Keep displayed columns. | Assert the decoded ID, name, driver and subnet that the CLI prints. |
| `ContainerStackCore/BuilderIdleStop.swift:179` | Lists running containers and selects buildx IDs by name and command. | Keep the current list path and selection. | Missing or present new fields select the same builder IDs. |
| `ContainerStackCore/SharedContainerSweep.swift:20` | Lists all containers for shared-runtime cleanup. | Keep list and cleanup behavior. | Legacy and extended replies select the same owned leftovers. |
| `ContainerStackCore/DockerAPIClient+Resources.swift:203` | Decodes one volume after create. | Keep the result type with optional usage data. | A create reply without usage data still decodes. |
| `ContainerStackCore/DockerAPIClient+Resources.swift:259` | Decodes the filtered cluster node list with retry. | Keep request and retry behavior. | A legacy node without added fields still decodes. |
| `ContainerStackCore/DockerAPIClient+Resources.swift:310` | Decodes the running Apple builder list and returns IDs. | Keep that path separate from the new Dashboard list with stopped entries. | Optional added fields leave the running IDs unchanged. |
| `ContainerStackCore/DockerAPIClient+Resources.swift:319` | Decodes the cluster node list with a caller-provided timeout. | Keep the timeout and result type. | Decode legacy and extended replies through the timed path. |

## Evidence and merge gates

Capture raw installed-bridge replies through the project's Unix-socket client. Sanitize names,
IDs and paths consistently across list, plugin list, network, inspect, stats and disk fixtures.
Keep field presence, types and values. Capture both bridge versions during L6. Keep live evidence
with its PR and identify version, Mac, scenario and observed values. Run the three product builds,
`swift test`, strict `swift-format` and `swiftlint`, and the comment gate from
`.github/workflows/ci.yml`. Run the additional strict-pool suite in 1a and again when 1e wires it in.
