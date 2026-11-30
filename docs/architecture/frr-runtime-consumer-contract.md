# edgeos-frr-runtime consumer contract (v1)

**Status:** implemented in Phase IX-B, 2026-11-30.
**Audience:** `edgeos-evpn` (IX-C) and future routing applications that
explicitly add a dependency on the runtime package.
**Scope:** the static contract in
`/usr/lib/edgeos-frr/<version>/share/edgeos-frr-runtime.manifest`.  There is
no plugin framework, dynamic discovery or general-purpose service
orchestrator.

## 1. Locate and verify the runtime

Resolve `/usr/lib/edgeos-frr/current` (a package-owned relative symlink) and
read `share/edgeos-frr-runtime.manifest`.  Parse it as key=value data; do
not source or evaluate it.  The runtime package pins a `runtime-format` and
a `target-profile`.

A consumer must:

1. open the manifest under the resolved prefix;
2. require `runtime-format=1`;
3. require the expected `target-profile`
   (`er-x-edgeos3.0.1-4.14.54-UBNT-mipsel`) and, in v1, the exact
   `package-version` that the consuming package depends on;
4. verify `architecture=mipsel`, `isa=mips32r2`, `abi=o32`,
   `float-abi=fpxx` and `interpreter=/lib/ld.so.1`;
5. verify `payload-manifest-sha256` against `share/payload.manifest`;
6. fail closed on a missing, malformed, mismatched or unreadable manifest.

`current` selects the one installed runtime version.  It is not a
multi-version selector: v1 installs one `edgeos-frr-runtime` version at a
time, and a downgrade is a package transaction.

## 2. Paths

The manifest lists the authoritative paths.  For the initial version:

| Purpose | Path |
|---|---|
| Runtime prefix | `/usr/lib/edgeos-frr/10.7.1` |
| Executables | `/usr/lib/edgeos-frr/10.7.1/bin/{mgmtd,zebra,bgpd,staticd,vtysh}` |
| Private libraries | `/usr/lib/edgeos-frr/10.7.1/lib` |
| YANG modules | `/usr/lib/edgeos-frr/10.7.1/share/yang` |
| Read-only configuration defaults | `/usr/lib/edgeos-frr/10.7.1/etc/frr` |
| Runtime manifest | `/usr/lib/edgeos-frr/10.7.1/share/edgeos-frr-runtime.manifest` |
| Payload manifest | `/usr/lib/edgeos-frr/10.7.1/share/payload.manifest` |
| Lifecycle helper | `/usr/lib/edgeos-frr/10.7.1/bin/edgeos-frr-runtime-hold` |
| FRR pathspace run directory | `/run/edgeos-frr/frr/<instance>` |
| FRR pathspace libstate directory | `/run/edgeos-frr/lib/frr/<instance>` |

The executables carry a private `RUNPATH` to the versioned `lib` directory.
Do not construct `LD_LIBRARY_PATH`.  Do not write into the runtime prefix:
it is package-owned and read-only to consumers.

## 3. Instance identity and paths

Each consumer instance selects a private FRR pathspace with `-N <instance>`.
The instance name is consumer-defined and must match `[A-Za-z0-9][A-Za-z0-9_-]{0,31}`.
The consumer owns:

* generated daemon configuration, under `/run/edgeos-evpn/<instance>/frr/`
  or an equivalent private `/run` directory owned by that consumer;
* the instance VTY/ZAPI/mgmtd socket namespace selected by `-N`;
* PID files and logs under the pathspace run directory;
* the instance's lifecycle registration through the helper.

One instance must not share another instance's pathspace, socket directory
or generated configuration.  The runtime package creates none of them.

## 4. Start, readiness and stop

The consumer starts its own qualified daemon set.  For EVPN v1 the set is
`mgmtd`, `zebra` and `bgpd`; `staticd` is shipped but not started.  A
representative launch, inside the consumer's network namespace, is:

```sh
R=/usr/lib/edgeos-frr/current
I=evpn0
C=/run/edgeos-evpn/$I/frr

ip netns exec "$I" "$R/bin/mgmtd" -N "$I" -P 0 &
ip netns exec "$I" "$R/bin/zebra" -N "$I" -P 0 -f "$C/zebra.conf" &
ip netns exec "$I" "$R/bin/bgpd"  -N "$I" -P 0 -f "$C/bgpd.conf" &
```

`-P 0` disables the TCP VTY listener; management is through the private
Unix VTY sockets.  The consumer must start `mgmtd` before the other daemons
and allow zebra/bgpd to register.  Do not use the default VTY TCP ports and
do not bind management sockets on the underlay.
FRR 10.7.1 `mgmtd` does not accept `-f`; it reads `mgmtd.conf` from the
compiled private config directory.  v1 does not require a per-instance
`mgmtd.conf`; the package ships an empty private config directory and the
consumer generates the zebra/bgpd configs it passes explicitly.  A future
runtime version that supports a per-instance mgmtd config must add it to
the manifest and the consumer contract.

Readiness:

```sh
"$R/bin/vtysh" -N "$I" --config_dir "$C" -c 'show version'
```

`vtysh` appends the pathspace to `--config_dir`; the consumer may create
`$C/$I/vtysh.conf` and `$C/$I/frr.conf` (empty is sufficient) to avoid
configuration-file warnings.

A zero exit status and the expected version are necessary but not
sufficient; the consumer also verifies its own protocol state.  For mgmtd
backend registration, use the documented `show` commands for the selected
FRR version.

Stop by signalling the daemon processes and waiting for exit.  The
`edgeos-frr-runtime-hold` supervisor must remain the parent/foreground
process for the whole instance lifetime; it holds the consumer lock.

## 5. Lifecycle participation

The consumer must wrap its instance process with the helper:

```sh
/usr/lib/edgeos-frr/current/bin/edgeos-frr-runtime-hold \
    --instance evpn0 \
    --runtime-prefix /usr/lib/edgeos-frr/current \
    --expect-version 10.7.1+edgeos3.0.1.e50-1 \
    --expect-profile er-x-edgeos3.0.1-4.14.54-UBNT-mipsel \
    -- /opt/edgeos-evpn/libexec/evpn-instance-run
```

The helper:

* validates the manifest and the selected executables;
* takes a shared lock on `/run/edgeos-frr/.lifecycle.lock` and holds it for
  the lifetime of the command;
* refuses to start while a package transaction marker
  `/run/edgeos-frr/.lifecycle.package` exists;
* creates `/run/edgeos-frr/frr/<instance>` and
  `/run/edgeos-frr/lib/frr/<instance>` with mode 0750 and a private umask;
* exports `EDGEOS_FRR_RUNTIME_PREFIX`, `EDGEOS_FRR_BIN_DIR`,
  `EDGEOS_FRR_LIB_DIR`, `EDGEOS_FRR_YANG_DIR`, `EDGEOS_FRR_CONFIG_DIR`,
  `EDGEOS_FRR_MANIFEST`, `EDGEOS_FRR_INSTANCE`, `EDGEOS_FRR_RUN_DIR`,
  `EDGEOS_FRR_LIBSTATE_DIR` and `EDGEOS_FRR_PACKAGE_VERSION`;
* refuses a duplicate instance and recovers a stale activation record only
  after verifying that its PID is gone.

The package `preinst`/`prerm` take the corresponding exclusive lock and
leave the marker present for the entire package transaction.  Consequently:

* `dpkg` upgrade or removal is refused while an instance is active;
* a consumer cannot start between a package pre-check and unpack/removal;
* v1 refuses a live-runtime upgrade rather than replacing daemons under a
  running instance.

If a package operation is interrupted, the marker can remain.  Consumers
must fail closed.  After establishing that no package operation or consumer
is running, an operator may clear a stale marker with:

```sh
/usr/lib/edgeos-frr/current/bin/edgeos-frr-runtime-hold --recover
```

The helper does not start, stop or reconfigure daemons; that is the
consumer's responsibility.

## 6. Exit and restart behavior

* Daemon exit is an instance failure.  The consumer decides whether to
  restart, with its own backoff and bounded restart policy.
* `mgmtd` restart: backend clients re-register; the consumer re-runs its
  readiness check before declaring the instance healthy.
* `zebra` restart: VXLAN devices are consumer-owned and must survive; zebra
  reprograms FDB state.  The consumer verifies its own dataplane state.
* `bgpd` restart: sessions re-establish; the consumer verifies the EVPN RIB.
* On instance stop, the helper removes the activation record and releases
  the lock.  On a crash, the kernel releases the lock and the next
  activation recovers the stale activation record after checking its PID.
* Do not restart a daemon with a different runtime version inside a running
  instance; a version change is a package transaction.

## 7. Privilege model

The qualified v1 baseline is root inside the consumer's network namespace,
matching the physically qualified research runtime.  The namespace is a
forwarding-state ownership boundary, not a process/filesystem security
sandbox.  The consumer must not add setuid/setgid bits, file capabilities or
unrestricted sudo on runtime files.  A dedicated-user/capability variant is
evaluated in the implementation record; until it is qualified on the ER-X,
do not describe v1 as least-privilege.

## 8. Errors

| Condition | Required action |
|---|---|
| Manifest missing, unreadable or format > 1 | Fail closed; do not start. |
| Package version/profile mismatch | Fail closed; do not start. |
| Payload manifest digest mismatch | Fail closed; treat the installation as corrupt. |
| Package lifecycle marker present | Wait or fail closed; do not remove files or start daemons. |
| Consumer lock held exclusively | Fail closed; a package operation is active. |
| Missing executable or library resolution failure | Fail closed; report the exact path. |
| `vtysh` readiness failure | Do not declare the instance healthy; stop or retry per policy. |
| Stale marker after a crash | Use `--recover` only after verifying that no package operation or consumer is active. |

## 9. Minimal example

`test/lib/frr-runtime-target-lifecycle.sh` is an isolated fixture that
installs the package into a retained EdgeOS rootfs, starts the helper
against the installed runtime, and exercises package upgrade/removal
refusal.  `edgeos-evpn` should use the same helper and paths, but owns its
namespace, devices, generated configuration and protocol verification.

## 10. Non-goals

No plugin API, no dynamic daemon discovery, no arbitrary executable
injection, no simultaneous multi-version installation, no EVPN-specific
configuration in the runtime package and no replacement of the EdgeOS
routing stack.
