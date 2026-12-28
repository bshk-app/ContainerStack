# Plan — Resource Dashboard

Date 2026-12-28. Draft for owner review and second review.
Spec `docs/specs/2026-12-28-resource-dashboard.md`. App base `main` at `8516518`.

Implement only after both reviews. File names marked “new” are proposed. Paths are relative to
the repository named in the pull request. Run the app and installed-pin checks on the owner's Mac
or an authorized Apple silicon test Mac with the same runtime and bridge. Use existing workloads
where possible. Use disposable workloads for controlled changes only with permission for that
test environment. These are implementation checks. This document commit changes no runtime.

## 1. PR 1 — ContainerStack Dashboard with the current bridge

### RD-101 — Sampler and history

**Files**

- `Sources/ContainerStackCore/DockerAPIClient+Resources.swift`, `DockerAPIClient.swift` in the same
  directory. Add the no-retry one-shot read through the existing socket transport. Check that the
  deadline covers connect, headers and body and cancellation closes the connection.
- `Sources/ContainerStackCore/BuilderIdleStop.swift`. Reuse the cumulative stats decoding where
  compatible. Preserve the builder idle-stop activity contract and its separate polling.
- `Sources/ContainerStackCore/DashboardSampler.swift` (new). Inject the clock and request function.
  Own round scheduling, baselines, reset logic and the CPU ring.
- `Sources/ContainerStackApp/DashboardMetricsModel.swift` (new). Feed visibility, inventory and
  runtime transitions into the sampler. Publish results on the main actor after epoch checks.

**Unit acceptance.** Add `DashboardSamplerTests` and transport tests. Release N requests at the
same tick. Make one hang and one answer empty 200. Assert one call per ID, deadlines, cancellation,
no catch-up and good values from the remaining calls. Assert first reply memory only. Check
actual elapsed time, isolated missing fields, reset with falling counters and unchanged ID,
remove/add, skipped round, reopen, old replies after recovery and eviction by count and time.
Test a complete zero, an incomplete total and a chart gap. Keep `BuilderIdleStopTests` green.

**Live check L2 — Cluster stats, before merging PR 1.** The worker reads two one-shot replies
for a node on a running cluster. Use its Docker ID and verify the resolved native name against
the cluster record. Compare CPU and guest usage with the pinned native stats path and check
the network counters. Show a node and its cluster with plausible deltas in the running app.
If a supported ID or native-name lookup cannot return usable node stats, record the failure
and show unavailable node metrics and partial totals. Keep the node, its size and its held
reading. Verify cadence, loss of a target and stop on hide using request counts from the app.

**Live check L3 — Block I/O, before enabling the column in PR 1.** The worker records the exact
guest image and traces `io.stat` from the guest through `Server+GRPC`, `RuntimeService` and
the bridge. Check the real read/write entries for a buildx VM and a regular VM. Compare paired
deltas with the matching guest cgroup's device counters over a quiet interval and a known
I/O interval. Capture timestamps and counts per operation. Explain sampling skew, device
accounting and the reported 2.1 TB case using evidence from the same path. A large cumulative
counter alone does not make its delta wrong. If the source, deltas or the anomaly cannot be
reconciled, omit Disk I/O and its help text. Do not label these counters as host disk throughput.

### RD-102 — Physical footprint and live root

**Files**

- `Sources/ContainerStackCore/VMFootprintReader.swift` (new). Put Darwin reads behind a small
  injectable boundary. Separate process identity and path evidence from the row join.
- `Sources/ContainerStackCore/RuntimeProcessConfiguration.swift`,
  `Sources/ContainerStackApp/RuntimeViewModel+Control.swift` and
  `Sources/ContainerStackApp/RuntimeViewModel+Monitoring.swift`. Use the live status output
  and existing parser. Share fresh status work with health, including when the Docker socket
  is down. Where the current health tick throttles or skips status, supply a fresh shared read
  for the visible Dashboard. Pass the parsed path to the scan only. Use Darwin calls for every
  process sample. Use the same live location to read volume capacity.
- `DashboardMetricsModel.swift`. Use one root result per pass and drop old results on change.

**Unit acceptance.** Add `VMFootprintReaderTests` with fake PIDs and file descriptors. Check exact
path boundaries, symlinks, repeated FDs/PIDs, shared VM, absent and changed roots, process exit,
PID reuse, permission failures, unmatched VM, incomplete sums and owned/foreign paths. Count a
known in-root VM even if its footprint fails. Assert the raw header equals its top-level rows.

**Live check L1 — Held memory, first gate of PR 1.** The worker runs the approved spike and the
signed app on the same Mac. Record the PID, root, bundle evidence, list name and owning row for
a standalone VM, `buildx_buildkit_*`, Apple `buildkit`, a cluster node and a shared runtime
with two active sessions. Compare each footprint with an adjacent `footprint -p` read. Allow
only changes measured between reads. Require a correct buildx row and verify every listed kind.
Record scan time and compare the total with the sum of unique PIDs. Check one unmatched VM and
one failed read with a controlled input in the running app. Verify that changing or losing
the live root removes the previous held values. If an identity is ambiguous, fix the mapping
using verified runtime evidence and rerun L1 before merge. Unknown runtime ownership remains
explicit in the app. A standalone-only pass does not pass L1.

### RD-103 — Guest usage, size and commitment

**Files**

- `Sources/ContainerStackCore/DashboardMemory.swift` (new). Keep memory labels, segments,
  validity, batching and warning logic in one Core calculation.
- `Sources/ContainerStackCore/MemoryCommitment.swift` and `ByteSize.swift` in the same directory.
  Reuse size bands and host RAM. Add a binary memory format without changing the decimal disk
  format. Use it in Dashboard and Doctor's memory lines in `Sources/ContainerStackApp/DoctorView.swift`
  or their existing formatter.
- `DockerAPIClient+Resources.swift`. Reuse inspect. Key limit cache by runtime instance and VM
  incarnation. Wire refresh and successful updates to invalidation.

**Unit acceptance.** Test real old-bridge fixture, optional new keys, valid zero file bytes,
missing or out-of-range file bytes, mixed cache coverage and exactly 90%. Verify no warning or
bar on no-limit rows, the Doctor count, and a distinct unknown failed inspect. Check byte units,
host memory unavailable, inspect reuse, invalidation and hold over size.

**Live check.** In L5 the worker checks the fallback label on the current bridge, no amber mark,
and the same host RAM in Doctor and Dashboard. L6 adds the new bridge and CLI comparison.

### RD-104 — Disk accounting and capacity

**Files**

- `Sources/ContainerStackCore/DockerResources.swift` and `DockerAPIClient+Resources.swift`.
  Preserve optional image reference counts, container allocation and volume usage data from
  `/system/df`. Keep the list, inspect and CLI callers compatible. Distinguish missing arrays
  from known empty arrays for Dashboard coverage.
- `Sources/ContainerStackCore/DashboardDiskUsage.swift` (new). Calculate categories, largest
  rows, unused counts, stopped bytes, coverage and host-volume bar data.
- `Sources/ContainerStackApp/RuntimeViewModel+Resources.swift` and `DashboardMetricsModel.swift`.
  Reuse or share the existing disk refresh. Coalesce entry, action, explicit refresh and recovery.
  Do not couple disk walks to 5 s ticks. Keep a timestamped Dashboard snapshot across inventory
  clearing. Prevent a late answer from replacing a newer snapshot.

**Unit acceptance.** Use real disk replies and targeted copies. Check missing, zero, negative and
overflow cases, duplicate IDs, state volumes kept without their builders, plugin exclusions,
size ranking and stable ties. Check action during refresh, timeout, late answer, stale time,
initial failure and capacity for a relocated root. Compare totals before formatting.

**Live check L4 — Reconcile disk, before merging PR 1.** The worker captures a raw installed
`/system/df` reply through the existing Unix-socket client and compares it with
`docker system df -v` on the same socket. Locate a running and a stopped container bundle,
a regular volume and a buildx state volume. Compare their reported bytes with a read-only
walk using the pin's allocated-size rules and with `du -sk`. Record why visible allocation,
logical size, and a clone's unique physical use can differ. Check the estimate, category
reassignment, exclusions and the actual data-volume capacity. If an input cannot be reconciled
with the pin's basis, fix the decoder or show that field as unavailable before merge. An
unreconciled subtotal must read as incomplete. Record the result for each kind.

### RD-105 — Group consumers

**Files**

- `Sources/ContainerStackCore/DashboardConsumers.swift` (new). Build one disjoint VM inventory
  from `ContainerGroup.swift`, `SharedRuntimesStatus.swift` and plugin inventories. Keep
  virtual sessions out of the stats targets. Preserve exact names and owning selection keys.
- `DockerAPIClient+Resources.swift` and `Sources/ContainerStackApp/ClusterSectionModel.swift`.
  Expose plugin list entries with names and IDs. Bind nodes to the cluster records by name.
  Reuse existing inventory cadence and degrade coverage on list failure.

**Unit acceptance.** Cover dual labels, missing owner, duplicate rows, regular and shared Compose
members, running and stopped clusters, multi-node sums, builders, mixed known/missing metrics,
stable CPU/held/memory sorting and Other VMs last. Assert that empty inventory and failed
inventory produce distinct outcomes.

**Live check.** L1 proves the VM identities and session count. L2 proves node measurements or
their explicit unavailable state. In L5 inspect the resulting sort and group expand behavior.

### RD-201 — Entry, sidebar and destination

**Files**

- `Sources/ContainerStackApp/DashboardView.swift`, `AppChrome.swift`. Keep `overview` as the
  destination value, sanitize hidden state, add row routing and replace Overview content.
- `ResourceListComponents.swift`, `ContainersView.swift`, `KubernetesView.swift` in the same
  directory. Set `ResourceSelection` plus the model's container ID. Add a node-focus target
  to the existing cluster inspector. Verify the destination after the inventory updates.
- `SettingsNavigation.swift`, `SystemSettingsView.swift` in the same directory. Reuse
  `.imageBuilder` routing and add Engine settings. Preserve the Welcome socket step.

**Unit acceptance.** Extend `DashboardNavigationTests` for default, legacy raw value, hidden
preferences and every row target. Check cleared search, cleared editor state, inspector open,
missing-item fallback and settings routing.

**Live check.** In L5 the worker starts with a fresh preference set and an old hidden-items value,
opens each row type, checks keyboard activation and the inspector at minimum width, and confirms
that a chevron only expands. Verify the selected item is visible even from a hidden destination.

### RD-202 — States, layout and actions

**Files**

- `Sources/ContainerStackApp/ResourceDashboardView.swift` and
  `ResourceDashboardTables.swift` (new). Implement budgets, history, table rows, disk details,
  runtime strip and Other VMs popover. Keep layout and data-state code small enough for lint.
- `DashboardView.swift`, `AppChrome.swift`, `SidebarRuntimePanel.swift` in the same directory.
  Connect the shared actions, visibility, output sheet and theme tokens.

**Unit acceptance.** Test presentation inputs for busy, idle, starting with/without old disk data,
offline with/without a fresh root, degraded, detached and foreign. Include measurement pending,
first answer, failed stats, unreadable held memory, root unknown, unmatched VM and action result.
Check widths on both sides of the I/O threshold, stale disks, runtime gating and result dismissal.

**Live check L5 — Running app, before merging PR 1.** The worker runs the staged app on the
authorized Mac. Compare light and dark at normal and 1040 × 680 with the widest sidebar. Exercise
every state with the installed bridge where available and controlled presentation inputs for
fault states. Check chart gaps, intact held column, scroll, search, hit targets and focus order.
Navigate with keyboard and mouse. Check toolbar Run, More, Refresh and footer, prune confirmation,
Reveal Log, Start Runtime gating, Settings and the Welcome popover. Use a disposable stand for
actual mutations. Verify a real action result and selectable Show Output, then dismiss it.
Use offscreen captures to check colors and rows. Use the running app for navigation, toolbar and
focus. The reviewer repeats those interactions and checks the L1–L4 evidence.

## 2. PR 2 — Runtime fork RD-301

**Files.** `Sources/ContainerResource/Container/ContainerStats.swift`,
`Sources/Services/RuntimeLinux/Server/RuntimeService.swift` and their existing test targets.
Release through the fork's signed package workflow. Keep the runtime's Containerization pin.

**Unit acceptance.** Check mapping from present guest memory and from absent guest memory.
Test Codable in both directions with the old model and new values, including zero and omitted
keys. Preserve constructor calls, CLI output and the existing XPC route.

**Live check L6, runtime leg.** The worker installs the signed package on the authorized test
Mac and verifies the tag, checksum, XPC fields and old client against new runtime. Compare
file, inactive file and anon bytes with the same guest's cgroup statistics.

## 3. PR 3 — Bridge fork RD-401

**Files.** `Package.swift`, `Package.resolved`, `Sources/socktainer/Models/RESTContainerStats.swift`
and `Tests/socktainerTests/Routes/Containers/ContainerStatsRouteTests.swift`. Resolve the runtime
fork and its Containerization revision together. Confirm one package identity per dependency.

**Unit acceptance.** Check the exact cgroup v2 keys, optional or partial map, real zero and
unchanged usage, limit and other metrics. Keep one-shot and streaming route tests green.

**Live check L6, bridge leg.** The worker records raw old-runtime and new-runtime replies through
the new bridge and verifies old app compatibility with the new bridge. Compare Docker CLI's
inactive-file adjustment against bytes in the reply. Keep the new bridge commit available
before the app pins it.

## 4. PR 4 — ContainerStack pins RD-402

**Files.** `scripts/prepare-container-runtime.sh`, `scripts/prepare-v1-runtime.sh` and their release
checks when needed. Update the runtime package tag, expected build commit and SHA, the bridge
revision, and the dependency resolution guard. Reuse `scripts/check-socktainer.sh` and
`scripts/stage-containerstack-app.sh` for stamped bundle verification.

**Unit acceptance.** Check the new manifest resolution and packaged runtime/bridge identifiers.
Reject a mismatched runtime checksum or bridge stamp. Run the existing bundled-runtime checks.

**Live check L6, app leg.** The worker uses the staged signed bundle to verify the two pins,
stale bridge replacement through the normal path, and precise Dashboard labels on both bridge
versions. On the new pair compare `usage - file` to the Dashboard and `usage - inactive_file`
to Docker CLI for valid counters. Verify a 90% warning and a cache-heavy row without a warning
using controlled values. The reviewer checks the final pair and the compatibility matrix.

## 5. Evidence and merge gates

Capture raw installed-bridge replies through the project's Unix-socket client. Sanitize names,
IDs and paths consistently across list, plugin list, inspect, stats and disk fixtures. Keep
the field presence, types and values. Reuse them in Core tests. Capture both bridge versions
during L6. Keep live evidence with its implementing PR and identify runtime tag, bridge commit,
Mac, scenario and observed values. Run the three product builds, `swift test`, strict
`swift-format` and `swiftlint`, and the comment gate from `.github/workflows/ci.yml`.
