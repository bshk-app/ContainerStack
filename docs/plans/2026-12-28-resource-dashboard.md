# Plan — Resource Dashboard

Date 2026-12-28. Revised after second review.
Spec `docs/specs/2026-12-28-resource-dashboard.md`. App base `main` at `8516518`.
Use Decision 9 of the design notes and the updated busy and idle-helper frames for DNS helpers.

Implement after review. File names marked “new” are proposed. Each pull request can ship on its
own. Use the same runtime and bridge pins for all 1a–1e evidence. Use the owner's Mac or an
authorized Apple silicon test Mac. Ask the owner before starting or stopping a builder, a cluster
or the runtime, including on a test Mac. Permission for live changes in L1, L2, L3, L5 and L6 is
pending. Reuse matching running workloads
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

The worker reads two one-shot replies for a running cluster node. Use a cluster already running
when 1a is under review. If none is available, defer this check to the 1e verification window.
Use a cluster already running then, or request permission for a dedicated L2 cluster in that
window. L2 does not depend on the cluster from L1. Use the native name from the cluster
record and verify the reply's Docker ID against inventory. Compare CPU, guest memory and network
counters with the pinned native stats path. The current bridge takes two samples per reply.
Record whether the pin yields usable deltas. If L2 fails or is still open when 1e merges,
keep node guest metrics unavailable and totals partial. In 1e, verify the running app
preserves node identity, size and held memory. L1 validates those mappings separately.

**Live check L3 — Block I/O**

The worker records the exact guest image and traces `io.stat` from the guest through
`Server+GRPC`, `RuntimeService` and the bridge. Compare paired read/write deltas on a buildx
VM and a regular VM with their guest cgroup device counters. Use quiet and known I/O windows.
Record timestamps, the source of each counter and sampling skew. Reconcile the reported 2.1 TB
observation with the same path or with a fresh controlled reproduction. Omit I/O and its row
help in 1e if the source, deltas or anomaly cannot be reconciled. The display is guest cgroup
block activity. L5 checks the column and narrow layout if L3 passes.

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

This part adds parse and accounting support. The shipping UI and CLI keep their existing
refresh and render paths until 1e.

### RD-104 — Disk accounting and capacity

**Files**

- `Sources/ContainerStackCore/DockerResources.swift`, `DockerAPIClient.swift` and
  `DockerAPIClient+Resources.swift`. Preserve optional size data, volume mount evidence and
  missing arrays. Add the coordinated app disk read with a 60 s absolute deadline and shared
  framing. Add the bounded image read used while Dashboard is visible in 1e.
  Keep the existing CLI transport.
- `Sources/ContainerStackCore/DashboardDiskUsage.swift` (new). Calculate categories, largest
  rows, unused counts, stopped bytes, coverage, capacity and host-volume bar data. Add the
  single-flight disk coordinator. Wire every app disk caller to it in 1e.

**Unit acceptance**

- Use real disk replies and targeted copies. Cover missing, zero, negative and overflow
  cases, duplicate IDs, state volumes kept without their builders, plugin and helper bundle
  exclusions, ranking and ties. Test scaled bars without inventing unknown sizes.
- Build image and volume references from each consumer kind. Cover ordinary running and stopped
  objects, nodes and Apple builder, a shared parent, a session's distinct image, a volume only
  a plugin mounts and a running helper with the embedded image. Cover digest aliases, a moved
  helper tag, a plugin omitted by a failed list and an unknown mount inventory. Prove that
  conflicting Docker `Containers` and `RefCount` values do not change the result.
- With a gated request, prove the disk trigger returns immediately and one read publishes
  to the shared snapshot. Run the coordinator tests in 1b and the real app caller tests from
  Table 2 in 1e. Inventory churn during a read schedules one follow-up. At 60 s the
  connection closes. Advance a fake clock through 15, 30, 60 and 120 s waits and verify one
  retry per wait, the cap, success reset and immediate explicit Refresh. Verify a missing
  holder list, socket bounce or removal-only change keeps the delay. Verify `[A, B]`
  clears the delay after entering backoff with `[A]` even when A is still listed first.
  Ignore late results.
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
`/images/json` and the full inventory in RD-105, including the helper's image. If a number cannot
be reconciled, fix its basis or render it unavailable. A remaining subtotal must show coverage.

### RD-105 — Group consumers and collect references

**Files**

- `Sources/ContainerStackCore/DashboardConsumers.swift` (new). Build disjoint VM consumers.
  Reuse `ContainerGroup.swift` and `SharedRuntimesStatus.swift`. Separate addressable VM
  targets from sessions, helpers and unmatched VMs. Resolve disk reference coverage per kind.
- `DockerResources.swift`, `DockerAPIClient.swift` and `DockerAPIClient+Resources.swift` in
  the same directory. Decode network labels and named mounts. Expose regular and plugin
  inventory including stopped entries. Retain the session IDs and image references the bridge
  returns. Decode `Labels` in `DockerNetworkSummary`. Use the stopped and running helper
  bundle evidence under the root for disk accounting.
  Decode only `labels`, `image.reference` and `image.descriptor.digest` from helper
  `config.json`. Cache each successful read by verified bundle identity. Retry failed reads
  on the next round. Keep unknown reference coverage explicit.
- `Sources/ContainerStackApp/ClusterSectionModel.swift` supplies live cluster records in 1e.
  Bind nodes by full native name. Resolve helper ownership with the full verified network ID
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
new start. The standalone case is already proven. L1 is the only live gate for 1c. Remaining
L1 kinds still gate 1e. No view uses the reader in 1c.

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

Use the spike or an implementation harness in 1c for kinds already running. Verify every
kind in the signed running app in 1e. For each kind, record the PID, root, bundle evidence, list name or network identity,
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
check. A standalone-only pass leaves L1 open.

## 1d. ContainerStack App — Engine settings and action results

Engine details move to Settings and Overview gets the dismissible action strip and Show Output.
The existing sidebar order, selection and Overview content still describe the screen. These
settings and result improvements work before Dashboard metrics ship.

### RD-201 and RD-202 — Shell subset

**Files.** `Sources/ContainerStackApp/DashboardView.swift`, `SettingsNavigation.swift` and
`SystemSettingsView.swift`. Move the engine detail block and introduce the action strip with
the output sheet. Leave other sections' action behavior as supplied by their current bindings.

**Unit acceptance.** Test Engine routing and the Welcome socket step. Check that a container
result opens only its output, a resource result cannot open stale container output, and dismiss
clears the matching action result. Check status and inventory warnings stay distinct.

**Live check.** Run the corresponding Settings, Welcome, toolbar, result, keyboard and sheet
checks in L5 before 1d merges. Obtain owner permission to use the running app on any Mac.
An open L5 shell check blocks 1d. Repeat these checks on the new Dashboard in 1e.

## 1e. ContainerStack App — Replace Overview and ship Dashboard

Move, rename and default the section in the same change that replaces its content. Enable all
metrics except I/O if L3 stays open. Use the current bridge's old-stats fallback. Switch the
`cstack doctor` memory commitment output to binary units in this part.

Merge only after L1 passes for all six kinds: standalone, buildx, Apple builder, cluster
node, shared runtime and DNS helper. If permission or evidence is missing, keep 1e open
unless the owner explicitly changes that gate. An open or failed L2 leaves node guest
metrics unavailable; it does not waive the L1 node mapping.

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
  and wire the status observer and stats. Implement Tables 1–3. Use one app disk coordinator
  in every section and across window close. Remove the app's direct `client.diskUsage()`
  call and separate disk snapshot. Triggers return immediately and snapshot publication
  reaches all sections.
- Start the two plugin inventory lists on entry, recovery and Refresh, then every 5 s while
  visible. Use one bounded request per filter. Route the shared visible Images refresh through
  the new byte transport on entry, recovery, Refresh, relevant actions and its 30 s cadence.
  Give plugin lists, image reads and inspects 4 s absolute deadlines and no immediate retry.
  All image readers join the same request while Dashboard is visible. While hidden each
  keeps its existing behavior. Publish visible image results in request-start order.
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
Count two plugin-list requests per 5 s, image reads at most once per 30 s apart from explicit
events, and one initial inspect per VM incarnation. Check the inspect retry steps, terminal
HTTP answer and size unknown while waiting. A stats success does not clear inspect backoff.
Start a node and a builder in the inventory fake
while Dashboard stays selected and verify both rows appear independently of other sections.
Hold a disk read open and require a recovery monitor tick and a resource action to complete,
with their busy flags cleared, before publication. Verify all app sections consume the same
snapshot and only Refresh buttons break backoff. Publish a differing volume, container or
image inventory and verify the time, stale marker and one queued read. Hold a routine status
read open and verify the held snapshot and helper rows stay visible. A filtered single
failed ping must schedule no transition work. A published up/down transition must trigger
the new read and a scan on settlement. Check
widths on either side of the I/O threshold. Verify that switching sections, hiding, minimizing,
closing and runtime changes stop visible stats and that a visible unfocused window still samples.
Test CLI memory commitment text and exact unchanged UI Doctor check membership.

**Live check L5 — Running app**

The worker runs the staged signed app. Compare light and dark at normal and 1040 × 680 with the
widest sidebar. Verify the measured paths from L1–L4. Compare the updated busy and idle-helper
frames. In 2b open a helper's Network inspector. Verify “also removes its containers” by the
Compose command, and “Remove the network” for an external network. Exercise a stack in both
Running and Stopped. Use controlled presentation inputs for
fault states. Check chart gaps, held column, scroll, search, hit targets, context actions and
focus. Check toolbar Run, More, Refresh, footer, prune confirmation, Reveal Log, Start Runtime
gating, Settings, Welcome popover and the action result sheet. Use an authorized disposable
stand for mutations. Compare units and common memory commitment inputs with `cstack doctor`.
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
| `ContainerStackRuntime/ContainerStackRuntime.swift:330-346` | Helper starts a new status probe on each startup wait attempt, with a 1 s pause, up to 30 attempts. | Independent helper wait. | Automatic helper startup wait | Existing wait checks still detect a fresh running status. |
| Dashboard root reader, new | No status caller. | 1c implements the reader and observation. 1e adds entry, Refresh, lifecycle generation and published health changes as forced triggers. Reuse an already completed read only if it started after the trigger. Otherwise call the same status function. Check freshness every 30 s by read-start time while visible, including offline. | Automatic except Refresh buttons | In 1c assert the accepted output, root and start time. In 1e assert zero extra starts while hidden and at most two cadence starts per minute while visible in either socket state. Count at most one extra start per coalesced unsatisfied force trigger. Prove a single failed ping schedules none. |

### Table 2 — Full refresh callers and disk triggers

Today the full refresh and the four direct action callers await `refreshDiskUsage`. That
uses the 5 s default for I/O and can replace a snapshot with nil on failure. In 1e each
disk trigger returns immediately. Existing inventory requests and action results still
complete through their own paths. The 60 s absolute disk request belongs only to the
coordinator. Only rows marked “Explicit Refresh” can bypass the retry delay. User
actions that change resources are automatic disk triggers. “Inventory change” refers to
RD-104's comparison with the last disk snapshot, including while Dashboard is hidden.
For actions that can partly succeed, enqueue once after the outcome is known if any
step changed storage. A later inventory publication can also detect the change.

| Call site | Today | After | Origin | RD-104 trigger or none | Test |
| --- | --- | --- | --- | --- | --- |
| `RuntimeViewModel+Resources.swift:85-89`, `refreshDiskUsage` | Awaits the direct disk call at the 5 s default, assigns its result or nil. | Remove this direct call and its state assignment. Read the coordinator's publication. | Per caller | None from this method | Only coordinator makes app disk requests. |
| `RuntimeViewModel+Resources.swift:138`, pull image | Awaits disk after images while `busyResource` is held. | Enqueue after mutation and existing image refresh. | Automatic action | Storage change | Hold the walk open and finish the pull action. |
| `RuntimeViewModel+Resources.swift:148`, remove image | Awaits disk after images while busy. | Enqueue after mutation and image refresh. | Automatic action | Storage change | Remove completes with a pending read and honors backoff. |
| `RuntimeViewModel+Resources.swift:209`, prune stopped containers and images | Awaits disk after container and image refreshes while busy. | Enqueue after any successful prune. Coalesce with published lists. | Automatic action | Storage change | One trigger if both prune steps succeed, including one follow-up when an older walk is pending. |
| `RuntimeViewModel+Resources.swift:221`, prune unused volumes | Awaits disk after volumes while busy. | Enqueue after the prune and volume refresh. | Automatic action | Storage change | Volume prune completes while a walk is pending. |
| `RuntimeViewModel.swift:441-442,447-477`, full refresh | Holds `isLoading` through disk after health and lists. The failed health path starts no disk read. | Accept an explicit origin from the named buttons. Inventory and health completion remain independent of disk. A successful list publication can enqueue a changed inventory. | Per caller | Explicit Refresh only when passed. Otherwise use the caller's trigger below. | Finish full refresh and clear `isLoading` while a disk read is held. |
| `RuntimeViewModel.swift:298`, monitor recovery | Awaits the full refresh including disk. | Continue health and inventory without waiting for disk. Drive disk from the published up transition. | Automatic recovery | Socket recovery | Hold disk open and require the recovery tick to complete. One ping failure never generates a recovery trigger. |
| `RuntimeViewModel+Lifecycle.swift:163`, Start after helper launch | Awaits full refresh including disk. | Keep inventory and health awaits. Use the published up transition and inventory changes. | Automatic lifecycle | Socket recovery or inventory change | Start does not wait on disk or bypass its delay. |
| `RuntimeViewModel+Lifecycle.swift:180`, Start adopts serving socket | Awaits full refresh including disk. | Keep refresh. If health was already up, disk can follow inventory change only. | Automatic lifecycle | Socket recovery or inventory change | Adoption with unchanged inventory and no up transition starts no walk. |
| `RuntimeViewModel+Control.swift:86`, restart refresh with injected health | Awaits full refresh including disk. | Complete restart health checks before disk publication. | Automatic lifecycle | Socket recovery or inventory change | Restart seam can finish while disk is pending. |
| `RuntimeViewModel+Control.swift:88`, restart refresh with live health | Awaits full refresh including disk. | Same as injected branch. | Automatic lifecycle | Socket recovery or inventory change | Restart preserves retry delay when the holder set has no new PID. |
| `DashboardView.swift:251`, window opens | Awaits full refresh including disk before starting later tasks. | Full refresh remains automatic. Opening with Dashboard selected triggers its own entry. | Automatic window open | Dashboard entry if visible, otherwise inventory change only | Window setup finishes with disk pending. Reopening respects backoff. |
| `ContainerStackApp.swift:223`, menu-bar opens | Awaits full refresh including disk on each open. | Refresh health and lists. No disk request for the menu opening itself. | Automatic menu open | Inventory change only | Unchanged menu opens neither read disk nor bypass backoff. |
| `DashboardView.swift:166`, toolbar Refresh | Awaits full refresh including disk. | Send explicit intent from the button and refresh existing lists. | Explicit Refresh | Refresh | A serving socket can start one immediate read in backoff. |
| `SidebarRuntimePanel.swift:98`, Refresh Now | Awaits full refresh including disk. | Send explicit intent from the button. | Explicit Refresh | Refresh | The shared coordinator joins an existing walk. |
| `ContainerStackApp.swift:204`, menu-bar Refresh | Awaits full refresh including disk. | Send explicit intent from the button even when the main window is hidden. | Explicit Refresh | Refresh | The same immediate read rule works while hidden. |
| Dashboard section entry, new | Window appearance may refresh. Switching sections does not request disk. | Entering visible Dashboard enqueues once. | Automatic section entry | Dashboard entry | Selecting Dashboard during a walk coalesces. |
| `RuntimeViewModel+Resources.swift:152-160`, create volume | Awaits volume list only. | Enqueue after creation and list refresh. | Automatic action | Storage change | Counts one queued walk for the new volume. |
| `RuntimeViewModel+Resources.swift:163-168`, remove volume | Awaits volume list only. | Enqueue after successful removal and list refresh. | Automatic action | Storage change | The old snapshot immediately carries its time and removal queues one read. |
| `RuntimeViewModel+Containers.swift:6-29`, Run | Awaits container refresh after the run. | Enqueue when the run finishes and coalesce with inventory publication. | Automatic action | Storage change | A transient container can finish without staying in the inventory and still trigger the read. |
| `RuntimeViewModel+Containers.swift:56-64`, remove container | Awaits container list through `withContainer`. | Enqueue after successful removal. | Automatic action | Storage change | Removing one container queues one walk. |
| `RuntimeViewModel+Resources.swift:36-44`, remove group | Awaits container list on success, no disk. | Enqueue after removal and coalesce with inventory publication. | Automatic action | Storage change | Multiple members removed produce one queued walk for the action. |
| `RuntimeViewModel+Containers.swift:37-54`, container Start or Stop | Awaits container list, no disk. | Use the published state change, including a disappearing disposable container. | Automatic action | Inventory change | Running-to-stopped or removed inventory marks the old disk snapshot stale. |
| `RuntimeViewModel+Resources.swift:92-97`, container restart | Awaits container list, no disk. | Use published inventory change. | Automatic action | Inventory change | Recreated identity queues a read. |
| `RuntimeViewModel+Resources.swift:10-18`, Compose group Start | Awaits container list, no disk. | Use published inventory change. | Automatic action | Inventory change | Group state changes queue one read. |
| `RuntimeViewModel+Resources.swift:25-33`, Compose group Stop | Awaits container list, no disk. | Use published inventory change. | Automatic action | Inventory change | Multiple stopped members coalesce. |
| `RuntimeViewModel+Resources.swift:47-52`, stop shared VM | Awaits container list through `withContainer`, no disk. | Use published inventory change. | Automatic action | Inventory change | A disappearing parent or session set refreshes disk accounting once. |
| `RuntimeViewModel+Stacks.swift:112-117`, Compose Up | Awaits the stack action and stack status, no disk. | Enqueue when the action completes. | Automatic action | Storage change | An Up that creates an image, volume or container enqueues without waiting for the global poll. |
| `RuntimeViewModel+Stacks.swift:133-143`, Compose Down | Awaits the stack action and stack status, no disk. | Enqueue after Down, including the remove-volumes variant. | Automatic action | Storage change | Both Down variants return while the walk is pending. |
| `RuntimeViewModel+Stacks.swift:119-124`, Compose Stop | Awaits stack status, no disk. | Use published container inventory change. | Automatic action | Inventory change | Stopped totals become stale on the next list. |
| `RuntimeViewModel+Stacks.swift:150-155`, Compose Restart | Awaits stack status, no disk. | Use published container inventory change. | Automatic action | Inventory change | No duplicate walk for unchanged inventory. |
| `RuntimeViewModel+Stacks.swift:201,216,233,297-345`, register, unregister, create or edit Compose file | Changes files or registrations, never applies runtime storage changes. | Keep file and configuration actions independent of runtime disk reads. | User action | None | A file-only edit does not queue a walk. |
| `RuntimeViewModel+Resources.swift:171-179`, create network | Awaits networks only. | Update network labels and owner mapping on publication. | User action | None | Creating a network alone does not queue a walk. |
| `RuntimeViewModel+Resources.swift:182-194`, remove network | Awaits networks only. May remove a DNS helper. | Refresh helper coverage on scan. The estimate excludes helper bundles. | User action | None from network removal alone | Removed helper leaves the coverage line; the capacity read can still change. |
| `ClusterSectionModel.swift:285-301`, create cluster | Awaits cluster operation and inventory, no disk. | Enqueue after successful create, which can add images. | Automatic action | Storage change | Creation can add measured layers without waiting on the walk. |
| `ClusterSectionModel.swift:253-282`, start, stop, restart or delete cluster | Awaits cluster operation and inventory, no disk. | Enqueue for completed lifecycle work that can change storage, coalescing any inventory trigger. Keep kubeconfig-only writes separate. | Automatic action | Storage change | Node deletion completes with walk pending; kubeconfig write triggers none. |
| `KubernetesView.swift:44`, cluster Retry | Refreshes cluster records via `ClusterSectionModel`; it never calls the full app refresh. | Keep it a cluster-only retry. | User action | None | It cannot bypass disk backoff. |
| `RuntimeViewModel+Containers.swift:68-93` and `RuntimeViewModel+Resources.swift:59-69`, successful inventory publications | Update the image, container or volume inventory without comparing it with disk. | Feed accounting-relevant differences to the coordinator. Keep times for stale snapshots. | Automatic inventory change | Inventory change | A terminal pull, volume removal or changed container state enqueues once. Reorder alone and failed lists do not enqueue removal. |
| `CStackCLI/CStackCommands.swift:128`, CLI disk command | Makes its own Docker disk request. | Keep the separate CLI transport and request. | Explicit CLI command | None in app | The CLI remains independent. |

### Table 3 — Image list readers

The app's image read currently decodes and filters the image inventory at
`RuntimeViewModel+Containers.swift:68-78`. While Dashboard is visible, all app rows
below use one in-flight request, RD-101 transport and a 4 s absolute deadline.
Coalesce a post-mutation read that needs newer data behind any already-running read
started before the mutation. Publish in request-start order. An older response or
failure cannot overwrite newer accepted inventory, including across visibility changes.

| Reader | Visible Dashboard | Dashboard hidden | Test |
| --- | --- | --- | --- |
| `RuntimeViewModel.swift:27,316-318`, 60 s health tick | Join the visible image cadence. An overlapping 60 s tick joins the shared request or skips if the 30 s cadence already served it. | Existing 60 s tick uses the existing image path. | No extra request at an overlapping tick. |
| `RuntimeViewModel+Resources.swift:137`, pull image | Join the shared image read. Ensure one result from after the mutation. | Await its existing image refresh. | An older response cannot hide the pulled image after the newer response. |
| `RuntimeViewModel+Resources.swift:147`, remove image | Join the shared image read and coalesce any needed post-mutation read. | Await its existing image refresh. | A removed tag does not reappear after a late response. |
| `RuntimeViewModel+Resources.swift:208`, system prune | Join the same shared read with the action's inventory requirement. | Await its existing image refresh. | Pull and prune triggers never open two visible requests at once. |
| `RuntimeViewModel.swift:473`, full refresh | Join the shared read. Retain the full refresh's inventory epoch guard. | Run its existing image refresh. | An overlapping Dashboard entry and full refresh use one response. |
| Dashboard image consumer, new | Start on entry, recovery, explicit Refresh and image-changing action. Otherwise use its 30 s cadence. | No Dashboard image request. | Count starts, assert one in flight and ignore an older completion on hide or reopen. |
| `CStackCLI/CStackCommands.swift:66`, CLI image list | Independent CLI request. | Independent CLI request. | The CLI remains outside the app feed. |

## Evidence and merge gates

Capture raw installed-bridge replies through the project's Unix-socket client. Sanitize names,
IDs and paths consistently across list, plugin list, network, inspect, stats and disk fixtures.
Keep field presence, types and values. Capture both bridge versions during L6. Keep live evidence
with its PR and identify version, Mac, scenario and observed values. Run the three product builds,
`swift test`, strict `swift-format` and `swiftlint`, and the comment gate from
`.github/workflows/ci.yml`. Run the additional strict-pool suite in 1a and again when 1e wires it in.
