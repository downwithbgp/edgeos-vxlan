# edgeos-frr-runtime — target userspace capability record

**Status:** Phase IX-B off-device verification record, 2026-11-30.
**Target:** Ubiquiti EdgeRouter X (`ER-e50`), EdgeOS 3.0.1 build 5862409,
Linux `4.14.54-UBNT`, MIPS32r2/o32/FPXX, `mipsel`.
**Fixture:** retained firmware extraction
`EdgeRouter.ER-e50.v3.0.1.5862409.250924.1407`, executed with
`qemu-mipsel-static` 8.2.2 in a disposable `chroot` inside a privileged
container.  No physical router, production configuration or host network
namespace was touched.
**Evidence class:** `S`/`A` (emulated target userspace and package-manager
execution).  This is not `H` hardware evidence; actual systemd unit
execution and kernel behavior remain IX-C/IX-D gates.

## 1. Firmware and ABI

| Item | Value | Method |
|---|---|---|
| Firmware identity | `EdgeRouter.ER-e50.v3.0.1.5862409.250924.1407` | `/etc/version` |
| Debian base | 9.13 (stretch) | `/etc/debian_version` |
| dpkg | 1.18.25 (`mipsel`) | `dpkg --version` |
| dpkg architecture | `mipsel`; no foreign architecture | `dpkg --print-architecture`, `dpkg --print-foreign-architectures` |
| Loader | `/lib/ld.so.1` -> `mipsel-linux-gnu/ld-2.24.so` | rootfs inspection |
| libc | Debian GLIBC 2.24-11+deb9u4; exports through `GLIBC_2.24` | `dpkg -s libc6`, `readelf` |
| systemd | 232-25+deb9u12 | `systemctl --version` |
| iproute2 | `ss171113` | `/sbin/ip -V` |
| util-linux | 2.29.2-1+deb9u1 | `dpkg -s util-linux` |
| bash | 4.4-5 (4.4.12) | `bash --version` |
| dash | 0.5.8-2.4 | `dpkg -s dash` |
| `/bin/sh` | symlink to `bash` | rootfs inspection |
| libcap2-bin | 1:2.25-1 (`getcap`, `setcap`, `capsh`) | `dpkg -s libcap2-bin` |

## 2. Package-manager behavior

| Facility | Result | Evidence |
|---|---|---|
| `.deb` archive compression | `dpkg-deb` accepts `gzip`, `xz` and `none`; the product uses gzip | `dpkg-deb --help` |
| Exact dependency removal refusal | Target dpkg refuses `--remove edgeos-frr-runtime` while a package with `Depends: edgeos-frr-runtime (= version)` is installed | `test/frr-runtime-package.sh` target lifecycle |
| Maintainer-script execution | `preinst`/`prerm`/`postinst`/`postrm` run under the target `/bin/sh` (bash) through qemu | target lifecycle evidence |
| Unpack/configure split | `dpkg --unpack` leaves the package unpacked and the lifecycle marker present; `dpkg --configure -a` completes it | target lifecycle evidence |
| Failed transaction | An active consumer makes `dpkg --remove` fail in `prerm`; the package remains installed | target lifecycle evidence |
| Multi-package install/upgrade/remove | Not exercised as a four-package transaction in IX-B; the runtime is installed independently and the dependent fixture covers exact-dependency refusal | `—` for the four-package transaction |
| `dpkg-divert` | Present; not used by the runtime package | rootfs inspection |
| `dpkg-statoverride` | Present; not used | rootfs inspection |

## 3. systemd facilities

`systemd-analyze` is present (`/usr/bin/systemd-analyze`) but `verify`
cannot initialize a manager in the chroot fixture
(`Cannot determine cgroup we are running in` / `Failed to initialize
manager`).  Directive presence below is therefore taken from the target
`systemd` binary's embedded directive names, not from a parsed unit.  Unit
execution is an IX-C implementation gate and an IX-D physical gate.

| Directive / facility | Presence in the target systemd | Note |
|---|---|---|
| `After=`, `Wants=`, `PartOf=` | present | ordinary ordering |
| `Restart=`, `ExecStartPre=`, `StartLimitIntervalSec=`, `StartLimitBurst=` | present | service supervision |
| `RuntimeDirectory=`, `RuntimeDirectoryMode=` | present | `/run` directory creation |
| `WatchdogSec=` | present | watchdog signal |
| `ProtectSystem=`, `PrivateTmp=`, `NoNewPrivileges=` | present | hardening options |
| `CapabilityBoundingSet=`, `AmbientCapabilities=` | present | capability selection |
| `NetworkNamespacePath=` | **not found** | Use `ip netns exec` as the documented fallback; IX-C verifies |
| Journal rate limiting (`RateLimitIntervalSec`/`RateLimitBurst`) | not independently exercised | journal policy is IX-D |
| `journalctl` | present | not exercised without a running journald |
| cgroup memory controller | absent in the physical research record; `/sys/fs/cgroup` is not a live controller in the rootfs fixture | no hard aggregate memory containment |

The runtime package itself installs no unit.  These findings constrain the
future `edgeos-evpn` units; they do not change the runtime package.

## 4. Shells, locking and process tools

| Facility | Result |
|---|---|
| `/bin/sh` | bash 4.4.12 |
| `/bin/dash` | 0.5.8-2.4, executes |
| `flock` | util-linux 2.29.2; shared and exclusive `flock(2)` semantics are the lifecycle contract |
| `useradd`/`groupadd`/`adduser`/`getent` | present under `/usr/sbin` and `/usr/bin` |
| `getcap`/`setcap`/`capsh` | present under `/sbin` (libcap2-bin 1:2.25-1) |
| `ip`/`unshare`/`nsenter` | present; `ip netns exec` is the namespace-entry fallback |
| `date`, `awk`, `sed`, `mkdir`, `rm`, `mv`, `kill` | present; used by the lifecycle helper and maintainer scripts |

## 5. Filesystem and runtime conventions

| Item | Observed |
|---|---|
| `/run` | directory in the image; tmpfs at boot |
| `/var/run` | symlink to `/run` |
| `/etc` | root-owned 0755 |
| `/usr/lib` | root-owned 0755 |
| `/lib/systemd/system`, `/etc/systemd/system` | present |
| `/lib/modules/4.14.54-UBNT` | present with `extra/` and `kernel/` |
| `systemd-analyze` | `/usr/bin/systemd-analyze` |
| `/config/config.boot` | present; not modified by the runtime |

The runtime uses `/usr/lib/edgeos-frr/<version>` and
`/run/edgeos-frr` only.  It does not use `/usr/lib/frr`, `/usr/bin/vtysh`,
`/etc/frr`, `/var/run/frr` or `/var/lib/frr`.

## 6. Privilege and capability mechanisms

* The target has `setcap`/`getcap` and systemd `CapabilityBoundingSet=`.
* The qualified runtime baseline is `--enable-user=root --enable-group=root
  --disable-capabilities`, matching the physically qualified research build.
* A dedicated `frr` user/group build is evaluated off-device in the
  implementation record.  If it does not demonstrate zebra netlink/FDB
  operation, it is not adopted and the root-in-namespace limitation is
  recorded explicitly.
* File capabilities, setuid and unrestricted sudo are not granted by the
  runtime package.

## 7. Open items assigned to IX-C/IX-D

1. Parse and execute a real `edgeos-evpn` unit on the target systemd 232
   (the chroot fixture cannot initialize a manager).
2. Verify `ip netns exec` namespace entry for the product unit; do not
   assume `NetworkNamespacePath=` exists.
3. Measure journald rate limiting and log growth under daemon churn.
4. Qualify the dedicated-user/capability variant on hardware, or keep the
   documented root-in-namespace baseline.
5. Measure NAND/RAM/CPU and cgroup availability on the physical ER-X.
6. Exercise the four-package install/upgrade/remove transaction and a failed
   transaction on the target or an authorized hardware session.
