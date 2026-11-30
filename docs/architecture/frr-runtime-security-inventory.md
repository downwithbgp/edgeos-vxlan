# edgeos-frr-runtime — dependency and privilege security inventory

**Status:** Phase IX-B focused security review, 2026-11-30.  This is an
engineering inventory, not a legal opinion and not a claim that the runtime
is vulnerability-free.
**Package:** `edgeos-frr-runtime 10.7.1+edgeos3.0.1.e50-1` (rebuilt after
the lifecycle hardening; see the delivery record for the final digest).
**Target:** ER-X, EdgeOS 3.0.1 build 5862409, Linux 4.14.54-UBNT, glibc
2.24-11+deb9u4.

## 1. Component inventory

| Component | Version | Disposition | Source identity |
|---|---|---|---|
| FRRouting | 10.7.1 | Shipped (`mgmtd`, `zebra`, `bgpd`, `staticd`, `vtysh`, `libfrr`, `libmgmt_be_nb`) | Upstream commit `f8c0b08dcb0c78f9e42b9b86ae70b049e4e617c1` |
| libyang | 3.13.6 | Shipped private library | Pinned archive `5cd5018f…` |
| json-c | 0.12.1 | Shipped private library | GitHub tag archive `989e09b9…` |
| pcre2 | 10.42 | Shipped private library | Pinned archive `c33b418e…` |
| readline | 8.2 | Shipped private library | Pinned archive `3feb7171…` |
| ncurses / tinfo | 6.4 | Shipped private libraries | Pinned archive `6931283d…` |
| glibc / libm / libpthread / librt / libdl / libcrypt | 2.24-11+deb9u4 | Target-provided; not redistributed | Vendor EdgeOS 3.0.1 image |
| libatomic1 / libgcc1 | 6.3.0-18+deb9u1 | Target-provided; not redistributed | Vendor EdgeOS 3.0.1 image |
| util-linux (`flock`) | 2.29.2-1+deb9u1 | Target-provided; runtime dependency for the lifecycle helper | Vendor EdgeOS 3.0.1 image |
| Debian 9 amd64 build tools | pinned set | Build-time only; not shipped | `build-tools.sha256` |
| Python 3.8.18, CMake 3.31.6 | pinned archives | Build-time host tools; not shipped | `sources.sha256` |
| Cross image | `lochnair/debian-crossenv:mipsel@sha256:91cbaa3d…` | Build environment | Community digest-pinned image |

## 2. Authoritative information used

* NVD CVE API 2.0 keyword queries for FRRouting, libyang, json-c, pcre2,
  readline and ncurses (2026-11-30).  Version-range statements below are
  taken verbatim from the NVD descriptions; a keyword hit is not proof of
  applicability.
* Debian security tracker package data (2026-11-30).  Debian 9 is end of
  life; the current tracker does not provide a stretch release column, so
  target-package fixes cannot be established from current Debian support.
* Upstream component releases and the pinned source archives.

## 3. Findings by component

### FRRouting 10.7.1

NVD keyword query returned 58 CVE records.  The explicit version ranges in
the returned descriptions end at 9.1, 10.1, 10.3, 10.4.1, 10.5.1, 10.5.3
or stable/10.6; none of those ranges includes 10.7.1.  This is
**version-range triage only**, not a code audit.  No confirmed applicable
CVE was identified from the returned ranges.  BGP/EVPN is network-facing;
unresolved, future or undisclosed issues remain a release-review risk.
`CVE-2026-5107` (EVPN type-2 handler, up to 10.5.1) is outside the shipped
version range but is relevant to the EVPN feature surface and should be
rechecked against the upstream fix before a release.

### libyang 3.13.6

NVD returned 24 records.  Several 2026 records state ranges that include
3.13.6:

* `CVE-2026-115327` — uninitialized pointer free in
  `lydxml_env_netconf_rpc()` while parsing a NETCONF RPC action envelope
  (through 6.4.13).
* `CVE-2026-136905`–`CVE-2026-136908` — cleanup/status/file-descriptor and
  invalid-pointer issues in `ly_out_reset()` / `ly_in_*` (through 6.4.13).
* `CVE-2026-41401` — heap use-after-free write in
  `lyd_parser_set_data_flags` (before 5.4.3).
* `CVE-2026-44673` — integer overflow in `lyb_read_string()` (the NVD
  range uses an unclear “SO 5.2.15” boundary; unresolved).

Reachability: FRR uses libyang for its built-in YANG modules and local
configuration/management data.  The NETCONF RPC entry point is not part of
the v1 runtime contract; no call path to `lydxml_env_netconf_rpc()` was
identified.  The file-descriptor/status issues require local file inputs
that are package-owned.  **Status: affected version range, applicability
unresolved; not a confirmed network-exposure blocker.**

### json-c 0.12.1

NVD returned five records.  `CVE-2020-12762` (integer overflow and
out-of-bounds write via a large JSON file in `printbuf_memappend`) states
“json-c through 0.14”, which includes 0.12.1.  The other records are out of
range or unrelated.  FRR uses json-c for local JSON/management data; no
remote BGP JSON parser path was identified.  **Status: affected version
range, local-input reachability; unresolved.**  A newer json-c is a
candidate for a separately qualified dependency update, not a silent change.

### pcre2 10.42

NVD returned 24 records.  The 2026 records `CVE-2026-86145`,
`CVE-2026-89156`–`CVE-2026-89162` and `CVE-2026-103111` state “before
10.48”/“before 10.49”, which includes 10.42.  They cover `pcre2_dfa_match`,
`pcre2_match` invalid-UTF handling, 32-bit compile/pattern conversion and
JIT-related paths.  `CVE-2022-41409` affects `pcre2test` before 10.41;
`pcre2test` is not shipped.  `CVE-2025-58050` is specific to 10.45 and is
not applicable.

Reachability: FRR uses PCRE2 for configured route-map/AS-path regular
expressions.  The pattern is local configuration; the subject can include
remote BGP attributes.  Whether the shipped build enables the affected JIT
path and whether invalid-UTF subjects are reachable was not demonstrated.
**Status: affected version range, potential remote-input path; unresolved
security finding.**  Do not silently upgrade; a dependency update requires
a new runtime build and requalification.

### readline 8.2

NVD returned 18 keyword records, none of which identifies an 8.2-specific
vulnerability; several are unrelated utilities or other projects.  No
confirmed applicable CVE was identified.  Readline is linked only into
`vtysh`, which is a local root CLI over a private Unix socket, not a
network listener.  **Status: no confirmed applicable finding from the
queried data; unresolved for future disclosures.**

### ncurses / tinfo 6.4

NVD returned 32 records.  Two are version-relevant:

* `CVE-2023-29491` — malformed terminfo memory corruption before
  `6.4-20230408`; the upstream description scopes the issue to use by a
  setuid application.  `vtysh` is not setuid; the runtime ships no setuid
  binary.
* `CVE-2025-6141` — `postprocess_termcap` issue up to `6.5-20250322`.

Reachability requires a malformed terminfo database and a local invocation
of the linked client.  The package installs no terminfo data and no setuid
program; the EdgeOS terminfo tree is system-owned.  **Status: affected
version range, local/terminfo exposure; unresolved, not a confirmed
network-exposure blocker.**

### Target glibc 2.24-11+deb9u4 and target libraries

The target glibc is the vendor EdgeOS 3.0.1 Debian 9 baseline.  Debian 9 is
end of life and the current Debian security tracker does not provide a
stretch support column.  The version predates the current glibc security
release stream; known post-2019 glibc issues are not individually triaged
here.  The runtime package does not redistribute or replace glibc.
**Status: material target-baseline risk and release-review blocker for
public distribution.**  Remediation requires a vendor firmware/glibc update
or an explicitly risk-accepted private deployment; it is outside the
runtime package's authority.  `util-linux`, `libatomic1` and `libgcc1` are
target-provided and are used only through `flock`/the compiler runtime.

## 4. Build-time and provenance limitations

* The cross image is a community image pinned by digest.  The digest fixes
  its content but does not establish that the image was built from a
  reviewed, reproducible Dockerfile.  The image is disposable and is not
  shipped; the runtime source/toolchain identities are pinned separately.
* Debian build-tool `.deb` files are verified by SHA-256 from
  `build-tools.sha256`; Debian archive signatures are not verified in this
  offline build path.
* Source archives are SHA-256 pinned; FRR's git commit is authoritative.
  No GPG signature verification is performed for the archives.
* No vulnerability scanner was run over the MIPS payload.  The inventory
  above is manual NVD/Debian triage; it is not an SBOM vulnerability
  certification.

## 5. Privilege baseline and permissions

* The qualified baseline is **root inside the consumer's network
  namespace**, matching the physically qualified research runtime.  The
  namespace isolates forwarding state, not UID/GID, capabilities,
  filesystem or IPC.  It is not privilege separation.
* No dedicated `frr` user, file capabilities, setuid/setgid bits or sudo
  access is installed.  A dedicated-user/capability build was not
  completed or physically qualified; least-privilege is not claimed.
* `/usr/lib/edgeos-frr/<version>` and package docs are root-owned; runtime
  files are not group/other writable.  `/run/edgeos-frr` is mode 0700 and
  the global lock is mode 0600; instance directories are 0750; instance
  locks and records are 0600/0640.
* Management is through private Unix VTY/mgmtd sockets; consumers start
  daemons with `-P 0` to disable TCP VTY.  The runtime installs no service.
* IX-C must state its own privilege requirements; it cannot infer
  least-privilege qualification from this record.

## 6. Disposition

1. **No confirmed remotely exploitable CVE in the shipped FRR 10.7.1
   version range was identified from the NVD ranges.**  This is not a
   code-audit guarantee.
2. **Unresolved dependency findings** (libyang 3.13.6, json-c 0.12.1,
   pcre2 10.42, ncurses 6.4) require a maintainer decision: accept for the
   private/experimental IX-B package, or produce a separately qualified
   dependency-update build before public release.
3. **Target glibc 2.24 / Debian 9 is a material target-baseline blocker**
   for public distribution.  It cannot be remediated by this package.
4. Do not silently upgrade FRR or the pinned dependencies to close these
   findings; any change requires a new build, source/license review,
   reproducibility, ELF/ABI validation, target lifecycle tests and runtime
   requalification.
5. This inventory is an engineering record, not legal advice or a
   certification.
