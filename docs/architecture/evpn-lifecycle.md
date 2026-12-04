# EVPN lifecycle, failure recovery and security model

**Status:** implemented Phase IX-C lifecycle model, 2026-11-30.
**Implementation status:** implemented in `packages/edgeos-evpn` and off-device qualified in the
scope recorded in [`evpn-implementation.md`](evpn-implementation.md). This document remains the
accepted state machine, authorization, recovery and security model; physical gates and
implementation deviations are recorded in the implementation record.
**Scope:** desired-state reconciliation, state machine, failure handling, mutation authorization,
resource ownership and the security/resource model. Package decisions are in
[`ADR-native-evpn-integration.md`](ADR-native-evpn-integration.md); the configuration grammar is in
[`evpn-configuration-model.md`](evpn-configuration-model.md).
**Evidence convention:** `I` implementation/source, `A` automated off-device, `S` simulated
EdgeOS, `N`/`N6`/`N6-R`/`N6-R-P` Linux namespace, `H` physical ER-X, `L` inferred, `—` not
exercised. Full definitions are in `AGENTS.md` and `docs/README.md`.

## 1. Principles

1. **Desired state comes from EdgeOS configuration.** `/config/config.boot` is the only persistent
   product configuration. The EVPN reconciler reads the working configuration through the EdgeOS
   configuration API, not by parsing the file or accepting ad-hoc command-line state.
2. **One writer per instance.** Every forward mutation is serialized by a per-instance lock and
   authorized by a generation-bound operation record. Status commands are read-only and do not take
   the mutation lock.
3. **The namespace is the ownership boundary.** EdgeOS owns the default namespace; EVPN owns only
   the namespace and objects it created. The only EVPN-created default-namespace objects are the
   exact tenant veth host ends.
4. **Fail closed on missing prerequisites, ownership evidence or authorization.** An ambiguous
   device, a missing namespace record, an expired authorization or a stale heartbeat aborts before
   mutation. There is no "best effort" destructive path.
5. **Compensate only owned state.** A failed operation removes or restores its own generation's
   objects; it never flushes global FDB state, deletes all VXLAN interfaces, replaces default-
   namespace routes or restarts EdgeOS daemons.
6. **Restoration and quiescence are always available.** A rollback/restore or a fail-closed quiesce
   does not need a new forward authorization; it revokes the active generation so the same operation
   cannot continue. This is the Phase VIII-B lesson applied to the product.
7. **Persistent state is minimal.** Only `config.boot` and package files survive a reboot. Namespace,
   devices, routes, FDB entries, generated FRR configuration and operation state are ephemeral and
   reconstructed.
8. **No new performance study.** The lifecycle uses the recorded resource envelope as a guard, not
   as a tuning program. IX-D measures the product topology; it does not reopen the Phase VII/VIII
   performance question.

## 2. State model

### 2.1 Desired and observed states

The reconciler computes a **desired** state from the configuration and records an **observed** state
from the live namespace/services. The two are separate; a desired `running` instance can be observed
`degraded` because a BGP session is down.

| State | Meaning | Owned dataplane present | Daemons | Typical next state |
|---|---|---|---|---|
| `absent` | No `protocols evpn` instance. | No | No | `prepared` on first commit |
| `disabled` | Instance configured with `disable`. | No | No | `prepared` when enabled |
| `prepared` | Namespace and VNI devices exist; generated config is ready; daemons not yet healthy. | Yes | Starting | `running` or `failed` |
| `running` | Daemons healthy; local VNI state visible; BGP sessions may be up or down. | Yes | Running | `degraded`, `stopping`, `failed` |
| `degraded` | Daemons healthy but a non-fatal condition exists: a BGP session is down, the underlay is down, a resource warning is active, or one VNI is unhealthy. | Yes | Running | `running`, `failed`, `stopping` |
| `stopping` | An authorized disable/remove/upgrade is tearing down owned objects. | Being removed | Stopping | `disabled`, `absent`, `failed` |
| `failed` | A fatal local condition exists; forwarding is quiesced, daemons stopped or namespace lost. | Quiesced or absent | Stopped | `recovering` on an authorized recovery; `stopping` on removal |
| `recovering` | A bounded restore/rebuild of the last-known-good generation is in progress. | Rebuilding | Rebuilding | `running`, `degraded`, `failed` |

| From | Trigger | To |
|---|---|---|
| `absent` | First configuration commit, instance enabled | `prepared` |
| `prepared` | Local daemon/VNI health passes | `running` |
| `prepared` | Health fails or partial initialization is unrecoverable | `failed` |
| `running` | BGP session or underlay loss; resource warning | `degraded` |
| `degraded` | Session/underlay returns; warning clears | `running` |
| `running`, `degraded` | Fatal local failure (restart limit, namespace loss, resource stop) | `failed` |
| `failed` | Authorized recovery of last-known-good | `recovering` |
| `recovering` | Recovery succeeds and local health passes | `running` or `degraded` |
| `recovering` | Recovery fails | `failed` |
| `running`, `degraded`, `failed` | Disable, remove or upgrade | `stopping` |
| `disabled` | Remove configuration/package | `stopping` |
| `stopping` | Teardown completes, configuration retained | `disabled` |
| `stopping` | Teardown completes, configuration removed | `absent` |
| `stopping` | Teardown fails and cannot be safely completed | `failed` |
| `disabled` | Enable | `prepared` |

`degraded` is not a commit failure. A BGP session or underlay outage is a network condition; the
local service remains configured and resumes when the peer/underlay returns. `failed` is a local
condition that requires restoration or operator action.

### 2.2 State file

The reconciler maintains a line-oriented state file under the ephemeral state directory, for
example `/run/edgeos-evpn/evpn0/state`:

```text
instance=evpn0
schema=1
desired=running
observed=running
generation=<sha256>
phase=committed
operation=<uuid-or-monotonic-id>
owner_pid=<pid>
owner_start=<proc-start-time>
deadline=<unix-epoch>
last_good_generation=<sha256>
namespace=evpn0
namespace_inode=<inode>
device.evpn0-u.kind=macvlan
device.evpn0-u.ifindex=<n>
device.vxlan5001.kind=vxlan
device.vxlan5001.ifindex=<n>
device.vb5001.kind=bridge
device.vb5001.ifindex=<n>
veth.e0t5001.peer=t5001
veth.e0t5001.peer_namespace=evpn0
```

The file is written atomically (temporary file, `fsync`, `rename`). It is an ownership record, not a
configuration source. A missing or unreadable state file with live derived names is a fail-closed
condition, not an invitation to adopt the devices.

### 2.3 Generation identity

A generation is a SHA-256 over a canonical, newline-separated representation of:

* schema version (v1);
* instance name;
* normalized `protocols evpn` subtree (canonical addresses, sorted route-targets, default MTU
  applied, derived names);
* FRR runtime version and build identity;
* platform profile identity (`ER-e50`, EdgeOS 3.0.1 build, kernel `4.14.54-UBNT`, `mipsel`);
* product package version.

The generation does **not** include timestamps, PIDs, live counters or log state. Re-running the
same desired state with the same runtime/profile produces the same generation. Any desired-state or
runtime/platform change produces a new generation.

The generation is the unit of authorization, not the unit of every service restart. A daemon restart
without a desired-state change keeps the generation; a new operation still needs a valid operation
record, but it does not need a new configuration generation.

### 2.4 Last-known-good

After a generation reaches `running` (daemons healthy, VNI state visible, no fatal resource
condition), the reconciler records it as `last_good_generation` and keeps a normalized copy of its
desired configuration and owned-resource inventory under
`/run/edgeos-evpn/<instance>/last-good/`.

`last-good` is used only for restoration/rebuild, never to apply a new operator configuration. If the
last-good generation cannot be reconstructed, the instance stays `failed`/`disabled` and the
operator re-commits the desired state.

## 3. Operation phases and transaction classification

### 3.1 Phases

Every forward operation follows the same phases:

1. **Validate** — parse the working configuration, canonicalize, compute the generation, check the
   platform profile and package version. No mutation.
2. **Prepare** — acquire the lock, create the operation authorization and watchdog, check
   prerequisites and ownership. No destructive mutation; may create the lock/state directories.
3. **Apply** — create/update owned dataplane objects, generate FRR configuration, start/restart
   affected services. Every destructive step re-checks authorization.
4. **Verify** — daemon health, namespace identity, VNI visibility, ZAPI/mgmtd registration, optional
   BGP session observation. BGP session establishment is **not** a local health gate.
5. **Commit** — atomically record the new generation and observed state; release the lock; revoke
   the operation authorization.
6. **Compensate (on failure)** — remove/restore the current generation's owned objects, restore the
   last-known-good generation if possible, otherwise quiesce; revoke the generation; release the
   lock; report failure.

### 3.2 Transactional, compensating and non-atomic operations

| Operation | Class | Behaviour |
|---|---|---|
| Template/grammar validation | Transactional | Rejects before any mutation. |
| Canonical generation computation | Transactional | Pure function; same inputs produce the same generation. |
| State/config file replacement | Transactional | Temporary file + `fsync` + `rename`; readers see old or new, not partial. |
| Lock acquisition | Transactional | `flock` on the per-instance lock; no operation without it. |
| Operation authorization/watchdog creation | Compensating | If the watchdog cannot be armed, the operation does not start. |
| Namespace creation | Compensating | Created namespace can be removed if no owned devices exist. |
| Macvlan creation/move/addressing | Compensating | Remove/recreate on failure; previous generation restored if available. |
| VNI bridge/VXLAN creation | Compensating | Per-VNI objects are removed in reverse order on failure. |
| Tenant veth creation/bridge membership | Compensating | Remove the exact veth/port on failure; never flush the EdgeOS bridge. |
| Generated FRR config switch | Compensating | Atomic file replacement; daemon restart/reload is bounded. |
| Service start/stop | Compensating | systemd start/stop is not atomic with device creation. |
| Multi-VNI apply | Non-atomic | Per-VNI operations are individually compensating; a failure stops the batch. |
| Package install/upgrade/downgrade | Non-atomic across packages | `dpkg` transaction; the product stops the target during upgrade and restarts only after validation. |
| EdgeOS commit | Non-atomic | The config engine can write the successful part of a failed commit. |
| BGP route convergence | Non-atomic | Network event; not a product transaction. |
| Kernel FDB updates | Non-atomic | Per-entry netlink operations; zebra reconciles partial state. |
| Reboot | Non-atomic | Boot reconstruction; config load and unit ordering are gates. |

### 3.3 Deadlines and constants

The first implementation uses fixed constants, not user-facing knobs. IX-D may adjust a value only
with recorded evidence.

| Constant | Initial value | Meaning |
|---|---:|---|
| `RECONCILE_DEADLINE` | 120 s | A commit-time reconcile must complete or abort. |
| `SERVICE_HEALTH_DEADLINE` | 60 s | mgmtd/zebra/bgpd local health window inside the reconcile. |
| `STOP_DEADLINE` | 30 s | Bounded daemon stop before forced termination/compensation. |
| `MGMTD_REGISTER_DEADLINE` | 30 s | mgmtd backend registration window before a zebra restart. |
| `RESTORE_DEADLINE` | 60 s | Last-known-good restoration window. |
| `STALE_HEARTBEAT` | 60 s | Watchdog heartbeat freshness limit. |
| `GUARD_INTERVAL` | 5 s | Resource/health sampling interval. |
| `RESTART_LIMIT` | 5 restarts / 300 s | Per-unit restart threshold before `failed`. |
| `RECOVERY_ATTEMPTS` | 3 | Namespace/device rebuild attempts before `failed`. |
| `RESOURCE_WARN_PSS` | 48 MiB | Aggregate PSS warning. |
| `RESOURCE_STOP_PSS` | 64 MiB | Aggregate PSS stop. |
| `RESOURCE_STOP_RSS` | 96 MiB | Aggregate RSS stop; RSS is recorded independently of PSS. |
| `MEMAVAILABLE_FLOOR` | 40 MiB | System memory floor. |
| `NAND_FLOOR` | 50 MiB | Flash free floor. |
| `CPU_STOP` | >50% of online-CPU capacity for 60 s | Sustained product-process CPU stop (supervisor, mgmtd/zebra/bgpd, guard self and reaped helpers). |
| `CPU_STARTUP_SETTLE` | 60 s | Post-readiness steady-state CPU settle. |
| `CPU_STARTUP_STOP` | >95% for 30 s | Startup hard cap during the settle. |
| `LOG_GROWTH_STOP` | >1 MiB/min | Log-growth stop. |

The resource values are derived from the Phase VI physical research configuration, not from a
product qualification. They are provisional and apply to the EVPN daemon set, not to the whole
router. The target kernel exposes no cgroup memory controller, so the guard is a monitoring-and-
termination mechanism, not hard aggregate containment.

## 4. Mutation authorization and serialization

### 4.1 Why a generation-bound gate is required

The Phase VIII-B incident is the design input: an independent watchdog restored the baseline, but
the mutation path did not require a live watchdog, generation or deadline. Later mutations ran
without the independent rollback protection. The root cause was **implicit mutation authority**:
the apply script checked a snapshot but not an active authorization.

EVPN must not repeat that pattern. A reconciler process, a service unit, a guard or a manual helper
must not be able to mutate owned state merely because it is running as root or because a marker file
exists. The Phase VIII-B correction is off-device evidence (`A`) only; IX-C must implement and test
the product equivalent, and IX-D must qualify it physically before any product claim.

### 4.2 Authorization record

A forward operation creates an authorization record before its first mutation:

```text
instance=evpn0
operation=<id>
generation=<sha256>
created_at=<unix-epoch>
mutation_hard_stop=<unix-epoch>
deadline=<unix-epoch>
stale_interval=60
watchdog_pid=<pid>
watchdog_start=<proc-start-time>
status=active
```

The independent watchdog records the same generation, PID/start identity, deadline and hard stop in
a `watchdog.state` file. The heartbeat content includes the generation; its **mtime** is the freshness
signal. A heartbeat cannot move the authorization's deadline or hard stop.

### 4.3 Checks at every mutation entry point

`evpn-auth-require` fails closed unless all of the following hold:

1. the per-instance mutation lock is held by the calling operation;
2. the authorization exists and `status=active`;
3. the authorization generation equals the operation's generation;
4. the current time is before both `deadline` and `mutation_hard_stop`;
5. a watchdog process is alive and its PID/start time match the record;
6. the heartbeat mtime is within `stale_interval`;
7. the heartbeat generation matches the authorization.

The reconciler re-checks before acquiring the lock, after acquiring it, before each destructive
step, and before the final commit. A failure aborts the operation and runs the compensating path.
The guard/service units call the same check in `ExecStartPre`; a service cannot start against an
expired or mismatched generation.

### 4.4 Restoration, quiescence and revocation

* **Restore** (last-known-good) and **quiesce** (take owned VXLAN ports down, stop daemons) do not
  require a live forward authorization. They must remain available after a deadline expires or a
  heartbeat goes stale; otherwise the fail-closed path would be blocked by its own gate.
* A successful restore/quiesce revokes the active generation (`status=restored`, a `restored`
  marker) and releases the lock. The same generation cannot mutate again. A retry requires a new
  operation record and a new generation/epoch, created by the commit handler or an operator.
* A partial mutation failure releases the lock, restores the last-known-good snapshot if possible,
  revokes the generation, and reports the failure. It does not leave the lock held or the
  authorization active.
* The watchdog refuses to start without a valid authorization and writes generation-bound state.
  Heartbeat renewal cannot extend the authorization.
* `disarm`/disable refuses to remove the watchdog if restoration fails.

### 4.5 Who may mutate

| Actor | May create/apply a new generation | May restore/quiesce | May read status |
|---|---|---|---|
| EdgeOS commit handler → `evpn-reconcile` | Yes, with a new authorization | Yes | Yes |
| Package postinst refresh | Yes, only for the already-configured generation/instance | Yes | Yes |
| Guard/watchdog | **No forward mutation** | Yes | Yes |
| Op-mode `show evpn` wrapper | No | No | Yes |
| Operator with root | Can bypass the product; documented unsupported | Yes | Yes |

The guard cannot apply a new desired configuration. It can rebuild the last-known-good generation
within `RECOVERY_ATTEMPTS` using a bounded recovery authorization. It cannot use the recovery path
to introduce a new VTEP, VNI, peer or route-target. A namespace-loss rebuild is a recovery of the
same last-known-good desired configuration, not a restore after a failed forward mutation: it uses a
new operation id/epoch, the last-good generation, and the same bounded checks.

## 5. Desired-state reconciliation

### 5.1 Reading the configuration

The reconciler reads the `protocols evpn` subtree through the EdgeOS configuration API:

* `exists`/`returnValues` for the **working** configuration during the current commit;
* `existsEffective`/`returnValues` only for the previously active configuration, used to identify the
  old generation and the restoration target.

During a subtree's own `end:` action, `existsEffective` does not see the newly added nodes; the
working API does. This is the same distinction the static VXLAN reconciler uses. An API diagnostic is
a fail-closed condition, not "node absent".

### 5.2 Normalization

The reconciler canonicalizes before comparison:

* IPv6 addresses use the platform's `inet_ntop` canonical text; prefixes are preserved;
* the VTEP address and neighbor addresses are compared canonically, not textually;
* route-targets are sorted and deduplicated;
* the default MTU 1430 is applied when absent;
* derived device names are computed from the instance/VNI rules in the configuration model;
* RT/RD text is normalized only for comparison; the operator's spelling is preserved in the
  generated FRR configuration where FRR accepts it.

### 5.3 Diff strategy

| Change | Strategy | Downtime / impact |
|---|---|---|
| Instance absent → enabled | Create namespace, macvlan, all VNI devices/veths; generate config; start target; verify. | New service; no existing EVPN state. |
| Instance enabled → disabled | Stop target; take VXLAN ports down; remove owned namespace/devices/veths; keep configuration. | EVPN extension stops; tenant EdgeOS bridge remains. |
| VNI added | Create bridge/VXLAN/veth, attach; regenerate config; restart the affected daemons; verify. | New VNI only; existing VNIs unaffected if the runtime supports a reload; otherwise a bounded target restart. |
| VNI removed | Regenerate config without the VNI; stop advertising it; then remove its owned devices/veth. | That VNI's extension stops; other VNIs unaffected where the runtime supports per-VNI removal. |
| MTU changed | Set VXLAN, namespace bridge and veth MTU; verify. | In-place; PMTUD effects must be considered. |
| RD/RT changed | Regenerate config; restart/reload bgpd; verify. | Route withdrawal/re-advertisement for the affected VNI. |
| Neighbor/ASN/route-reflector flag changed | Regenerate config; restart/reload bgpd; verify. | Session reset for the affected peer. |
| Tenant bridge changed | Move the exact veth host end from old bridge to new; verify; restore on failure. | That VNI's local attachment moves; no other bridge port is touched. |
| VTEP local address or underlay parent changed | Treat as identity-changing: quiesce the instance, rebuild the macvlan/namespace transport, regenerate config, start, verify. | Bounded EVPN outage; no default-namespace change beyond owned veths. |
| Description changed | Update generated metadata/description only; no dataplane restart. | None. |
| `disable` toggled | Disable/enable path above. | Bounded. |

The reconciler does not recreate the whole namespace for a BGP neighbor change, and does not delete
the VXLAN device for an MTU change. The strategy is intentionally conservative: identity-changing
fields rebuild the affected transport; mutable fields are applied in place.

### 5.4 Creation order

1. State/lock directories, operation authorization, watchdog.
2. Namespace.
3. Underlay macvlan, move to namespace, address, optional default route.
4. For each VNI: namespace bridge, VXLAN device (`nolearning`), bridge membership with learning off,
   tenant veth pair, host-end bridge membership, namespace-end bridge membership.
5. Generated FRR configuration (atomic replacement).
6. mgmtd, zebra, bgpd, guard (bounded start and health check).
7. Verify and record last-known-good.

### 5.5 Deletion order

1. Stop or quiesce the affected control plane (stop advertising; stop bgpd/zebra as needed).
2. Remove the veth host end from the EdgeOS bridge (exact name/peer check).
3. Remove the namespace-end veth/bridge/VXLAN devices (or delete the namespace, which removes them).
4. Remove the underlay macvlan/namespace.
5. Remove generated config/state for the generation.
6. Release the lock and revoke the authorization.

Deletion never uses a broad pattern. It never removes an EdgeOS bridge, its other ports, default-
namespace routes or static VXLAN devices.

## 6. Event behaviour matrix

The following table covers the events required by the assignment. "Commit" means the EdgeOS
configuration commit that triggered the operation; a network event does not fail a commit.

| Event | Behaviour | Commit result | Automatic recovery |
|---|---|---|---|
| **Package installation** | Files, templates and units are installed. No namespace, no daemon, no configuration change. The runtime package starts nothing; the EVPN package does not enable its target. | Not a commit. | None; installation is inert until configured. |
| **First configuration commit** | Validate, authorize, create namespace/macvlan/VNIs/veths, generate FRR config, start mgmtd/zebra/bgpd, verify local health. BGP session may be `Active`. | Succeeds only if local health passes; otherwise compensate and fail. | Last-known-good does not exist; a failure removes owned objects and leaves the instance `failed`. |
| **Configuration modification** | Diff and apply the strategy in §5.3. Mutable changes avoid unnecessary recreation. | Succeeds if the new generation verifies; otherwise restore last-known-good and fail. | Restore last-known-good; if restore fails, quiesce. |
| **Invalid configuration** | Template/reconciler rejects before mutation. The previous generation continues if it was running. | Fails; do not `save`. | No automatic repair; operator corrects and re-commits. |
| **Partial initialization failure** | Remove only the current generation's created objects in reverse order; restore last-known-good if present; otherwise delete the owned namespace/veths. | Fails. | Bounded compensation; no global cleanup. |
| **Daemon crash** | systemd restarts the unit; guard marks `degraded`; if `RESTART_LIMIT` is exceeded, stop the target, take owned VXLAN ports down, enter `failed`. | Not a commit. | Bounded restart; no infinite loop. BGP/FDB reconverge after restart. |
| **MGMTd restart** | systemd restarts mgmtd; zebra re-registers; verify within `MGMTD_REGISTER_DEADLINE`; if not, restart zebra once; if still not, stop target. | Not a commit. | Bounded re-register/restart; Phase VI demonstrated re-registration (`H` for the research build). |
| **Zebra restart** | systemd restarts zebra; bgpd reconnects ZAPI; guard takes owned VXLAN ports down during the gap to prevent stale forwarding, then brings them up after FDB sanity. | Not a commit. | Bounded restart; FDB reprogrammed from BGP. No global flush. |
| **BGP session failure** | Session goes `Active`; FRR withdraws that peer's routes and remote FDB entries; local service stays running; state `degraded`. | Not a commit. | Automatic when the peer/underlay returns. No local restart loop. |
| **Namespace loss** | Owned devices and daemons disappear; units fail; guard stops the target and enters `failed`. A bounded recovery may rebuild the last-known-good generation (max 3 attempts). | Not a commit. | Bounded recovery; if it fails, operator intervention. No default-namespace change. |
| **Underlay connectivity loss** | BGP sessions drop; remote FDB entries withdraw; state `degraded`. If the macvlan/address itself disappears, guard quiesces forwarding and waits for reconcile. | Not a commit. | Automatic on underlay return; address/parent loss requires reconcile. |
| **Reboot** | EdgeOS config load runs the EVPN end handler; namespace/devices/config are rebuilt; target starts; FRR reprograms FDB. Static VXLAN restores independently. | Boot config load; a failure leaves EVPN stopped. | Boot reconstruction from `config.boot`; no persistent FRR config. |
| **Package upgrade** | `preinst` records running/disabled intent and stops the EVPN target; `postinst` reloads units, validates the new runtime, runs `evpn-reconcile --refresh` if configured, waits local health, restarts the target only if it was running. | Not an EdgeOS commit. | If health fails, stay stopped/`failed`; operator rolls back. Static VXLAN is untouched. |
| **Upgrade failure** | `dpkg` failure or failed postinst leaves the target stopped; no half-configured service is activated. The previous package can be reinstalled. | Not a commit. | Compensating package rollback by the operator; the product does not auto-downgrade packages. |
| **Disablement** | `disable` commit stops the target, takes owned VXLAN ports down, removes owned namespace/devices/veths, keeps the configuration and tenant bridge. | Succeeds if teardown verifies. | Re-enable recreates. |
| **Uninstall** | Removal is refused while `protocols evpn` exists or owned devices/namespace are live. After configuration removal and commit, the package stops the target, removes its files/units/state, and leaves EdgeOS/static VXLAN untouched. | Not a commit. | Operator must remove configuration first; force-removal is unsupported. |

## 7. Failure recovery model

### 7.1 Failure classes and recovery ladder

| Class | Examples | Recovery |
|---|---|---|
| Configuration | Malformed leaf, invalid RD/RT, missing tenant bridge | Reject before mutation; operator corrects; previous generation continues. |
| Prerequisite | Underlay parent missing, tenant bridge missing, VTEP address conflict | Reject before mutation; no namespace/device created. |
| Ownership | Unknown device with a derived name, namespace without a matching record, wrong veth peer | Abort; do not adopt or delete; operator inspects. |
| Mutation | Device creation/move failure, bridge attach failure, config parse failure | Compensate current generation; restore last-known-good; else quiesce. |
| Daemon | Crash, restart loop, mgmtd/zebra registration failure | Bounded restart; quiesce on failure; no global cleanup. |
| Control plane | BGP session down, route withdrawal, VTEP unreachable | Degraded; FRR handles; no local restart loop. |
| Namespace | Namespace deleted or unmounted; devices gone | Stop target; bounded rebuild of last-known-good; else failed. |
| Underlay | Parent down, macvlan address lost, carrier loss | Degraded; if local transport is lost, quiesce forwarding; reconcile on return. |
| Resource | PSS/RSS/MemAvailable/NAND/CPU/log threshold | Guard stops the EVPN target and takes owned VXLAN ports down; it does not touch EdgeOS. |
| Package | Upgrade/unpack/postinst failure | Target stays stopped; operator rolls back; static VXLAN unaffected. |

The recovery ladder is always:

1. **Retry the idempotent prepare step** once if the failure is transient and no destructive step
   has occurred.
2. **Compensate the current generation** by removing/restoring only its owned objects.
3. **Restore the last-known-good generation** if it can be reconstructed and verified.
4. **Quiesce**: stop daemons, take owned VXLAN ports down, leave the namespace/bridges/veths in a
   non-forwarding state if they cannot be safely removed.
5. **Fail and report**: state `failed`, no further mutation until an authorized recovery/commit.

### 7.2 What is never a recovery mechanism

* `ip link show type vxlan` plus deletion of every VXLAN interface.
* `bridge fdb flush` or any global FDB cleanup.
* Deleting, recreating or flushing the EdgeOS tenant bridge.
* Replacing default-namespace routes, NSM/RIBD state or firewall rules.
* Restarting EdgeOS routing daemons, IMI, NSM or RIBD.
* Reboot as a routine recovery action.
* Force-removing a package or configuration to clear a failure.
* Adopting an unknown namespace/device because its name matches a derived name.

A targeted delete of an owned VXLAN device or a targeted `ip link set ... down` inside the namespace
is allowed when the ownership record verifies the object. The guard's quiesce action uses link-down,
not deletion, unless the device is already gone.

### 7.3 Interrupted operation recovery

The state file records `phase` (`validate`, `prepare`, `apply`, `verify`, `committed`, `compensating`,
`quiesced`). On the next operation:

* if `phase=committed`, the generation is stable; a new generation is compared normally;
* if `phase` is an in-progress phase and the owner PID is alive, the operation is still owned; a
  second operation waits for the lock/deadline;
* if the owner PID is dead or the deadline expired, the new operation treats the previous generation
  as uncommitted: it verifies the exact ownership inventory, removes only the partial generation's
  objects, then restores last-known-good or quiesces;
* an unknown object in the inventory is a fail-closed condition; it is reported, not deleted.

### 7.4 Stale reconciler protection

A reconciler is stale if its PID is dead, its process start time differs, its deadline expired, or
its authorization was revoked. A stale process cannot mutate because every mutation re-checks the
authorization and lock. A new reconciler may take over only after:

1. acquiring the lock (the old process's lock is released when it dies);
2. confirming the old authorization is revoked/expired;
3. verifying the ownership inventory;
4. creating a new operation record with a new generation/epoch;
5. running the compensation/restore path before any new desired-state apply.

The guard does not "help" by deleting devices. It only quiesces and restores.

### 7.5 Health checks

Local health is deliberately separate from BGP convergence:

| Check | Required for `running` | Notes |
|---|---|---|
| Namespace exists and matches ownership record | Yes | Missing/mismatched → `failed`. |
| Macvlan exists, has the configured address, is in the namespace | Yes | Missing/address lost → quiesce/reconcile. |
| VNI bridge/VXLAN/veth exist with expected kind/peer | Yes | Missing → `failed`/recovery. |
| mgmtd, zebra, bgpd processes active | Yes | systemd/guard. |
| mgmtd backend registration (zebra client) | Yes within window | Phase VI evidence; not a BGP session. |
| ZAPI between bgpd and zebra | Yes | `show` command or socket check. |
| `show evpn vni` contains configured VNIs | Yes | No remote VTEP required. |
| BGP session Established | **No** | Session down is `degraded`, not local failure. |
| Remote FDB/flood entries present | Not for local health | They depend on remote peers/routes. |
| Resource thresholds | Yes (no stop condition) | Warn/stop thresholds above. |

## 8. Security and resource model

### 8.1 Trust boundaries

| Boundary | What crosses it | Control | Residual risk |
|---|---|---|---|
| EdgeOS config → EVPN reconciler | Desired state | Template/reconciler validation; API reads; no shell interpolation of leaf values | A malformed value must be rejected, not executed. |
| EVPN namespace ↔ default namespace | Owned macvlan/veth devices only | Network-state isolation; exact device names; no default-ns routes | Network namespace does not isolate UID/GID, capabilities, filesystem, signals or IPC; root-in-namespace is not privilege separation. |
| EVPN → EdgeOS bridge | One veth host port | Exact name/peer ownership check; no bridge deletion/flush | EdgeOS bridge reconciliation may remove the port (IX-C gate). |
| Underlay/tenant network → FRR | BGP/VXLAN/tenant frames | Underlay/tenant segmentation; no v1 namespace firewall or BGP authentication | Spoofing and DoS are possible on a shared segment. |
| Package → runtime | Binaries/libraries/config | Checksums, pinned source, private paths, no stock-path overwrite | Supply-chain and licensing obligations. |
| Operator → product | Commits, op-mode, root | EdgeOS authentication; private sockets; root can bypass | Root compromise is outside the product's threat model. |

### 8.2 Privilege model

The physically qualified research build uses `--enable-user=root --enable-group=root` and
`--disable-capabilities`. v1 starts from that baseline because it is the configuration that actually
executed on the target with the vendor loader/libc and kernel.

**Network namespace isolation is not process or filesystem privilege isolation.** The namespace
prevents FRR from seeing or modifying the default namespace's interfaces, routes, FDB and netfilter
state. It does not change the process UID/GID, capabilities, filesystem view, signals or IPC; a root
FRR process remains host root unless the dedicated-user/capability variant is adopted. The product
therefore adds defense-in-depth controls, not privilege separation:

* a private runtime prefix and private filesystem paths;
* a private FRR pathspace/run directory, with a product ownership record that is checked before
  any cleanup; a foreign resource at an `evpn<N>` path is preserved and refused;
* systemd filesystem and capability hardening where the target supports it;
* private Unix VTY sockets, no TCP VTY;
* no EdgeOS daemon replacement;
* a dedicated `frr` user/capability variant as an IX-B off-device evaluation and IX-D target gate.

If the dedicated-user variant is not qualified, the root-in-namespace limitation is stated in the
package README/support boundary. It must not be described as privilege separation. The namespace
remains a network-state ownership boundary, not a complete security policy.

### 8.3 Secure management sockets and files

| Object | Mode / location | Rule |
|---|---|---|
| EVPN state directory | `0750 root:vyattacfg`, `/run/edgeos-evpn/<instance>` | Owner/group only; no world read. |
| FRR run directory | `0750 root:vyattacfg`, `/run/edgeos-frr/<instance>` | Private PID/VTY/socket directory. |
| Generated FRR config | `0440 root:vyattacfg`, `/run/edgeos-evpn/<instance>/frr` | Read-only to daemons and operators; regenerated. |
| VTY sockets | Unix domain sockets, `0660 root:vyattacfg` (target value confirmed in IX-C) | No TCP VTY; `vtysh` only. |
| `vtysh` wrapper | `/opt/edgeos-evpn/sbin/evpn-vtysh` | Fixed command set; no arbitrary shell. |
| Operation authorization/state | `0600 root` or `0640 root:vyattacfg` | No secrets; integrity-critical. |
| Logs | systemd journal, volatile by default | No unbounded private log file. |

BGP/179 and VXLAN/4789 listen only inside the namespace. There is no NAT/proxy from the default
namespace. The operator reaches FRR through the wrapper or root namespace entry, not through a TCP
VTY.

Listener and management access:

| Access path | Bound where | Exposure / control |
|---|---|---|
| BGP TCP/179 | Inside `evpn0` | Reachable from the underlay via the macvlan; no default-namespace NAT/proxy; no BGP MD5/TCP-AO in v1; the underlay must restrict peers. |
| VXLAN UDP/4789 | Inside `evpn0` | Reachable from the underlay via the macvlan; no VXLAN authentication; the underlay must restrict senders. |
| FRR VTY | Unix domain sockets under `/run/edgeos-frr/<instance>` | No TCP VTY; root/`vyattacfg`; the `vtysh` wrapper exposes fixed commands, not a general shell. |
| mgmtd frontend/backend | Private Unix sockets under `/run/edgeos-frr/<instance>` | Reachable from the default namespace via the shared filesystem; access limited by socket owner/mode, not by the namespace. |
| EdgeOS `show evpn` | Op-mode wrapper | Reads through the private VTY path; opens no listener. |

`edgeos-evpn` does not intentionally bind a listener in the default namespace; BGP/VXLAN sockets
belong to the owned namespace. The underlay segment still sees them through the macvlan. A root
operator can enter the namespace directly; that is outside the supported op-mode path.

### 8.4 Network exposure and EdgeOS firewall/HNAT

* EVPN traffic is not covered by EdgeOS interface policy in every path. Traffic sent from the
  namespace to an on-link peer or an external underlay router bypasses the EdgeOS IP stack; a
  namespace default route via an EdgeOS-owned address is forwarded by EdgeOS and may be seen by its
  forward/local policy, conntrack and HNAT. Bridge-forwarded tenant traffic is a separate path and
  is not covered by routed firewall hooks. The EVPN package does not install a namespace firewall
  in v1.
* The underlay parent and tenant VLANs must be segmented and trusted at the switch/EdgeOS boundary.
  Do not expose BGP/179 or VXLAN/4789 to an untrusted network.
* v1 does not implement BGP MD5/TCP-AO, VXLAN authentication, IPsec or MACsec. Use an external
  authenticated transport where required.
* A namespace-local base policy is a candidate for a later milestone. It is not hidden in v1.
* This is a deliberate support-boundary difference from static VXLAN, where native EdgeOS firewall
  attachments are available on routed interfaces.
* Namespace isolation is a network-state ownership boundary, not a complete security policy. The
  underlay and tenant segments must be trusted or externally filtered; EdgeOS firewall coverage is
  path-dependent and is not a substitute for a namespace-local policy.

### 8.5 Resource budget and guard

The target kernel has no cgroup memory controller. The guard is a sampler/terminator, not a hard
container.

| Metric | Warning | Stop | Action |
|---|---:|---:|---|
| Aggregate PSS of mgmtd/zebra/bgpd | 48 MiB | 64 MiB | Stop EVPN target; owned VXLAN ports down; report. |
| Aggregate RSS | — | 96 MiB | Same; independent of PSS and recorded always. |
| `MemAvailable` | — | <40 MiB | Same; do not touch EdgeOS processes. |
| NAND free | — | <50 MiB | Stop EVPN; report; do not delete unrelated files. |
| CPU (product supervisor, daemons, guard and its reaped helpers) | — | >50% of online-CPU capacity for 60 s after a 60 s settle | Stop EVPN; report; >95% for 30 s is a startup hard cap. |
| Log growth | — | >1 MiB/min | Stop EVPN; report; preserve a bounded diagnostic. |

The guard samples every 5 s. The CPU metric is the sum of `utime+stime` for the instance's
supervisor and `mgmtd`/`zebra`/`bgpd`, plus the guard's own `utime+stime+cutime+cstime`, read from
`/proc/<pid>/stat` with the process start time as identity; a restart or a reused pid starts a new
baseline. The guard's reaped-child fields include the periodic `vtysh` query and the short-lived
helpers it runs. The supervisor's reaped-child fields are deliberately not included: the supervisor
reaps daemons, so charging that CPU would double-count daemon time already sampled. The process stat
aggregates all threads of the thread group, so a main-pid read does not double-count threads. The
interval uses the monotonic `/proc/uptime`; the percentage is normalized by the online CPU count and
the 100 Hz USER_HZ, so 50% means 50% of the device's CPU capacity, not one core. The reference peer,
the qualification driver, vendor processes and iowait are outside the metric. The first 60 s after
readiness is a bounded settle: the 50%/60 s stop is not applied, but a >95%/30 s hard cap and the
memory, storage and log-growth stops remain active. After the settle the 60 s window starts fresh.
Each guard-triggered stop records one bounded decision line (metric, observed value, threshold,
window, capacity, process identities, phase and timestamp) in the instance state and
`/etc/edgeos-evpn/evidence/guard-decisions.log`; the line names the actual stop metric (CPU, CPU
startup, PSS, RSS, MemAvailable, NAND, log growth or lifecycle), so a memory or storage stop is not
mislabelled as a CPU stop. The decision file is mode 0640 and is separate from the D1 marker and
hardware-qualification evidence. The guard unit grants the evidence directory with `ReadWritePaths=`;
`ProtectSystem=full` otherwise makes `/etc` read-only on the target systemd 232. The guard never kills an EdgeOS process, deletes a
non-EVPN file, reboots the router or changes kernel modules. If a metric cannot be read (for example
no `smaps_rollup`), the guard records the limitation and does not claim the threshold was enforced;
IX-D records the exact measurement method.

The exact log-growth measurement is an IX-C/IX-D gate. The preferred source is the systemd journal's
per-unit output rate. If the target journal cannot provide a per-unit rate, the product uses a
size-capped state-directory log file; it does not use an unbounded `/var/log` file.

### 8.6 Persistent versus ephemeral state

| State | Persistent? | Where | Reconstructed on boot? |
|---|---|---|---|
| Desired configuration | Yes | `/config/config.boot` | Loaded by EdgeOS. |
| Package files/runtime | Yes | `/usr/lib/edgeos-frr/...`, `/opt/edgeos-evpn/...` | Installed. |
| Namespace/devices | No | Kernel | Recreated by the EVPN end handler. |
| FDB/routes/neighbor state | No | Kernel/namespace | FRR/BGP reconverges. |
| Generated FRR config | No | `/run/edgeos-evpn/...` | Regenerated from config. |
| Operation authorization/state | No | `/run/edgeos-evpn/...` | Cleared; a new operation is required. |
| Logs | No (journal volatile by default) | systemd journal | Not restored; historical logs are not a recovery source. |
| Last-known-good snapshot | No | `/run/edgeos-evpn/...` | Rebuilt after a successful boot generation. |

A reboot clears the ephemeral state. The product must not depend on a stale `/run` file for
configuration or authority.

### 8.7 Threat summary

| Threat | v1 control | Residual |
|---|---|---|
| Spoofed BGP peer | Explicit neighbor list; underlay segmentation | No BGP authentication; a same-segment attacker can attempt a session. |
| Spoofed VXLAN source | Explicit remote VTEP/FDB state; VXLAN `nolearning` | VXLAN has no authentication; underlay filtering is external. |
| Tenant L2 attack (ARP/ND spoofing, MAC flooding) | Normal Linux bridge behavior; no EVPN-specific protection | EdgeOS firewall coverage is path-dependent; bridge-forwarded tenant traffic is not covered by routed hooks; segment/trust the tenant. |
| Compromised FRR daemon | Private namespace/pathspace; systemd hardening | Root-in-namespace baseline can reach host filesystem; dedicated-user variant is a gate. |
| Stale reconciler writes | Generation/deadline/watchdog/lock/ownership checks | Root can bypass the product; documented. |
| Resource exhaustion | Guard stop thresholds | No cgroup; a fast allocation between samples may still pressure the system. |
| Package/supply-chain compromise | Pinned source, hashes, private paths, existing release checksums | New runtime source/licence process must be reviewed in IX-B. |
| Config injection through leaf values | Typed leaves, validation, fixed command construction, no `eval` of leaf text | A future helper must preserve this rule. |

## 9. Boot, upgrade, disable and uninstall procedures

### 9.1 Boot

1. EdgeOS loads `/config/config.boot`.
2. The configuration engine runs the `protocols evpn` end handler.
3. `evpn-reconcile` validates, creates/repairs the namespace and owned devices, generates FRR
   configuration, starts the target, and records the generation.
4. mgmtd, zebra and bgpd start in order; the guard starts last.
5. FRR discovers VNIs, establishes BGP sessions when the underlay is ready, and programs FDB state.
6. Static VXLAN restoration is independent and unchanged.

If the config load or end handler fails, EVPN remains stopped; static VXLAN is unaffected. Boot
ordering between the EdgeOS config loader and systemd units is an IX-C gate. The design does not
depend on a systemd `NetworkNamespacePath=` feature; `ip netns exec` is the baseline mechanism.
IX-B records which systemd unit directives, namespace-entry mechanisms, journald features and dpkg
transaction behaviors actually exist on the exact firmware; IX-C uses only those verified mechanisms
or a documented fallback.

### 9.2 Upgrade

The package-manager sequence below is conditional on IX-B verifying the target dpkg behavior; it is
the intended sequence, not an assumption that every Debian facility exists.

1. `preinst upgrade` records whether the target was active and stops it before files are replaced.
   It does not remove the namespace or configuration; it may leave owned VXLAN ports down.
2. `dpkg` unpacks the new runtime/EVPN files. The runtime `current` symlink switches to the new
   version.
3. `postinst configure` runs `systemctl daemon-reload`, validates the new runtime and generated
   configuration, and runs `evpn-reconcile --refresh` if the instance is configured.
4. If the target was active before the upgrade and the new generation verifies, the target restarts
   and the guard resumes. If it was disabled, it stays disabled.
5. If any step fails, the target stays stopped and the instance is `failed`; the operator reinstalls
   the previous package, removes the failed generation and re-commits.

The upgrade is compensating, not atomic. The product does not auto-downgrade packages and does not
touch the default namespace. Static VXLAN upgrades remain independent. The versioned runtime
directory and `current` symlink identify the installed version; they do not mean two versions are
installed. A rollback is a package downgrade, not a switch to a retained older runtime.

### 9.3 Upgrade failure

A failed unpack or postinst can leave a partially replaced runtime. The pre-stop ensures no daemon
is running from a half-replaced tree. The operator's rollback is a package transaction with the
previous versions, followed by a reconcile/commit. The product must not claim an automatic rollback
it cannot guarantee.

### 9.4 Disable

`disable` is a configuration change, not package removal:

1. stop the target (bounded);
2. take owned VXLAN ports down;
3. remove the tenant veth host ends from the EdgeOS bridges;
4. remove the namespace and owned devices;
5. remove generated config/state for the generation;
6. keep the `protocols evpn` configuration and the EdgeOS bridge/tenant configuration.

The tenant bridge continues to switch its local ports; EVPN extension stops. Re-enabling recreates
the owned state.

### 9.5 Uninstall

1. The removal guard queries the committed configuration with the vendor's session-independent
   `existsActive` verb and the saved startup configuration with `cfExists`. `preinst remove`/`prerm`
   refuse if either contains `protocols evpn`, if an owned namespace is live, or if a runtime
   consumer holds the `/run/edgeos-frr` lifecycle lock. An API diagnostic, a missing API, an
   unreadable saved configuration, a namespace-enumeration failure or an unopenable lock is a
   refusal, not absence. The guard creates no configuration session and performs no commit or save.
2. The saved-configuration query is deliberately separate: deleting and committing `protocols
   evpn` without saving would otherwise leave a startup configuration that references a removed
   package. The operator must delete `protocols evpn`, commit and save; the disable/removal path
   stops the service and removes owned objects.
3. The upgrade stop path enumerates instances with the session-independent `listActiveNodes` verb
   and refuses the upgrade when the query or a stop fails. The package postinst refresh remains
   best-effort and leaves the instance stopped when it cannot read the desired state.
4. `dpkg -r edgeos-evpn` removes helpers, templates, units and state. EdgeOS bridges, static VXLAN
   and the default namespace are untouched.
5. `edgeos-frr-runtime` remains installed until no package depends on it; then it can be removed.
6. `edgeos-vxlan` removal remains gated by the static VXLAN rules; EVPN does not weaken them.
7. The existing exact `edgeos-vxlan` → `edgeos-vxlan-kmod` dependency and `install.sh` static
   semantics are unchanged.

### 9.6 Native template compatibility

The `protocols evpn` templates are parsed by the vendor `vyatta-cfg`
implementation, and the operational templates by the vendor operational
wrapper.  A template file that the vendor grammar rejects invalidates its whole
parent tree: `type: empty` on the `disable` child made every
`set protocols evpn ...` fail with "The specified configuration node is not
valid" on EdgeOS 3.0.1.  Valueless flag nodes therefore use the vendor
bare-`help:` convention, with no `type:` line, and both `disable` and
`route-reflector-client` follow it.

Operational tagged commands receive their value positionally from the vendor
wrapper (`$4`, `$5`, ...), not through configuration-mode `$VAR(@)`.  The
latter expands to the literal string `(@)` in the operational shell.

The product regression suite exercises every shipped configuration and
operational template.  When a retained EdgeOS 3.0.1 rootfs is available
(`EVPN_VENDOR_ROOTFS`), it executes the actual vendor `check_tmpl` and the
actual operational wrapper against the package tree, with negative controls.
Without that rootfs it reports the vendor-parser checks as skipped and does not
represent the static grammar checks as vendor-parser qualification.

## 10. Test and evidence plan

### 10.1 Test layers

| Layer | What it proves | Evidence class |
|---|---|---|
| Template/unit tests | Grammar, ranges, required leaves, RD/RT parsing, naming, generation hash | `A` |
| Vendor parser compatibility | Actual vendor `check_tmpl` and operational wrapper against every shipped template, plus negative controls | `A` (retained rootfs); static grammar checks otherwise |
| Mock EdgeOS API tests | Working-vs-effective reads, partial configuration, commit failure, API diagnostics, bridge port handling | `A` |
| Authorization tests | Missing/expired/revoked generation, stale heartbeat, dead watchdog, lock contention, post-restore mutation rejection | `A` |
| State-machine tests | Every transition, compensation order, last-known-good restore, disable/uninstall gates | `A` |
| Namespace tests with the real runtime | Two/three VTEPs, external RR, multiple remote VTEPs, withdrawal, competing advertisement, daemon crash, namespace loss, underlay loss, BGP session loss | `N`/`N6` |
| Emulated EdgeOS tests | Template commit ordering, `end:` handler, bridge port preservation, first-commit/rollback | `S` |
| Physical IX-D | Install/upgrade/downgrade/reboot/disable/uninstall, resource, firewall/HNAT interaction, capture, cleanup | `H` |
| Listener/socket/firewall-path checks | Default namespace has no EVPN BGP/179 or VXLAN/4789 listener; the owned namespace binds them; VTY/mgmtd sockets are private Unix sockets; no TCP VTY; EdgeOS policy/HNAT path characterization | `A`/`N`/`H` |

### 10.2 Negative controls

* Mutation without an authorization.
* Expired deadline and stale heartbeat; a mutation after the watchdog restores must fail.
* Wrong generation, revoked generation and stale owner PID.
* Unknown device with a derived name; unknown namespace; wrong veth peer.
* Attempted global FDB flush / broad VXLAN deletion (must be absent from the code paths and rejected
  by the test).
* Default-namespace canaries: a route, an address, a static VXLAN FDB entry and an EdgeOS bridge
  port must be unchanged across EVPN operations.
* A tenant bridge effective MTU greater than the VNI MTU is rejected; a 1430 VNI with a 1500 tenant
  bridge must not silently pass.
* Static VXLAN lifecycle and firewall tests must remain green.
* EdgeOS bridge port preservation: add and remove another bridge member and change a bridge address
  while EVPN is running; verify the veth host end remains attached and the VNI path stays up. If it
  fails, IX-C is blocked and returns to the maintainer; no silent redesign.
* Competing advertisement: two VTEPs advertise the same MAC/IP concurrently; record native FRR
  selection/withdrawal behavior. Do not add a product MAC Mobility knob or claim complete sequence
  processing.
* Listener/socket exposure: BGP/179 and VXLAN/4789 are absent from the default namespace and bound
  inside the owned namespace; no TCP VTY; VTY/mgmtd socket owner/mode is as specified; the op-mode
  wrapper does not expose a general shell.

### 10.3 Evidence rules

* A namespace result is not hardware evidence.
* A daemon start is not a BGP session; a BGP session is not forwarding; forwarding is not
  production stability.
* A skipped privilege/capture/underlay condition is reported as skipped/blocked, not passed.
* The physical IX-D record must include the exact firmware/kernel, package hashes, topology,
  commands, results, limitations and cleanup verification.
* Historical research records are not rewritten; new product evidence is added and linked.

## 11. Open gates and blockers

| Gate | Why it matters | Milestone |
|---|---|---|
| EdgeOS bridge reconciliation preserves the unconfigured veth port across member/address changes | Tenant attachment depends on it; IX-C implementation is blocked until the test passes. If it fails, escalate with a fallback; no silent redesign. | IX-C |
| EdgeOS service-management and package-manager behavior | systemd unit directives, namespace entry, journald, dpkg transaction ordering, exact-dependency removal, divert/upgrade behavior | IX-B (verify), IX-C (use only verified mechanisms) |
| Dedicated `frr` user/capability variant | Security model; root-in-namespace is the fallback. | IX-B/IX-D |
| Namespace firewall policy and underlay listener exposure | EdgeOS firewall/HNAT coverage is path-dependent; BGP/179 and VXLAN/4789 are exposed on the underlay segment; no namespace firewall in v1. | Later milestone |
| Log-growth measurement source | Guard threshold enforcement. | IX-C/IX-D |
| FRR reload vs restart for per-VNI/neighbor changes | Downtime and route churn. | IX-C |
| MTU consistency across tenant bridge/SVI, veth, namespace bridge and VXLAN | Tenant traffic and PMTUD. | IX-C/IX-D |
| Boot ordering after EdgeOS config load | First-generation restore. | IX-C/IX-D |
| Exact daemon flags (pathspace, logging, namespace entry) | Runtime package and service contract. | IX-B/IX-C |
| Physical authorization and production safety | No hardware claim without IX-D. | IX-D |
| FRR upstream patch acceptance | Long-term maintenance burden. | Separate upstream work |
| Readline GPLv3/source compliance | Runtime distribution. | IX-B |

## 12. Invariants

The implementation is not acceptable unless all of these hold:

1. One writer per EVPN instance; every forward mutation holds the lock and a valid generation-bound
   authorization.
2. A mutation without a live watchdog, fresh heartbeat, unexpired deadline and matching generation is
   refused.
3. A restore/quiesce is always available and revokes the generation; the same generation cannot
   continue after restoration.
4. EdgeOS owns the default namespace; EVPN creates only its macvlan namespace devices and the exact
   tenant veth host ends in the default namespace.
5. No EVPN operation deletes or flushes an EdgeOS bridge, its other ports, default-namespace routes,
   static VXLAN devices or global FDB state.
6. Remote MAC and flood FDB state is programmed only by FRR zebra; the EVPN reconciler never adds or
   replaces it.
7. VXLAN dataplane learning is disabled in EVPN mode; bridge learning remains on the tenant veth.
8. Package installation enables nothing; an unconfigured or disabled instance starts no daemon and
   creates no namespace.
9. Only `/config/config.boot` and package files persist; all EVPN runtime state is ephemeral.
10. Last-known-good restoration is bounded and scoped; if it cannot be reconstructed, the instance
    stays failed/quiesced.
11. The guard may quiesce and restore last-known-good; it may not apply a new desired configuration.
12. Static VXLAN remains independently installable, upgradeable and removable; EVPN removal does not
    touch it.
13. The FRR runtime is private, versioned, source/licence-complete and starts nothing on install.
14. The namespace is not described as a security sandbox; the root-in-namespace limitation is
    explicit until a dedicated-user model is qualified.
15. Every product claim states its evidence class, and a missing test/privilege/capture is not a
    pass.
16. Network namespace isolation is not process/filesystem privilege isolation; root-in-namespace is
    not described as sandboxing or least privilege.
17. BGP/179 and VXLAN/4789 are exposed only inside the owned namespace and to the underlay segment;
    management uses private Unix sockets and no TCP VTY.
18. Native FRR MAC Mobility behavior is preserved; no product knob disables or reimplements it;
    complete sequence processing and competing-advertisement resolution remain unqualified.
