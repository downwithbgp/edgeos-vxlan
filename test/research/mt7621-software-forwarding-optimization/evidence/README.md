# Phase VIII-B evidence

This directory contains the sanitized evidence for the compressed Phase VIII-B
maintenance window on 2026-11-30. T0 was 12:06:05 UTC; the mutation hard stop
was 12:51:05 UTC; the absolute restoration deadline was 12:56:05 UTC; the
window ended at 13:06:05 UTC. The physical work (including restoration and
cleanup) completed well before the deadline.

## Files

| File | Content |
|---|---|
| `results.csv` | Per-run static IPv6 VXLAN measurements: offered/received rate, loss, ER-X iperf3 remote CPU, `vxe7`/`mv7`/`tn7`/`eth1` counter deltas, per-CPU busy, IRQ delta, memory, timestamp. `remote_cpu_pct` holds the ER-X iperf3 remote CPU for TCP/UDP and the RTT string for the ping run. The `net_rx0..3` columns are `na` because the runs predate the fixed helper; `receive-path-summary.csv` is authoritative for NET_RX/softnet. UDP `lost_pct` is the ER-X iperf3 endpoint report, not delivery; the received rate and softnet drops are the delivery figures. |
| `receive-path-summary.csv` | Per-run NET_RX softirq, softnet processed/dropped/time_squeeze and per-CPU deltas, parsed from the same 1 Hz sampler logs. `summarize-softnet.py` fixes the leading-space NET_RX parsing that the Phase VII summarizer did not handle. |
| `ping-under-load.txt` | Tenant ICMP latency under a 12 s TCP flow (0% loss). |
| `endpoint-veth-baseline.csv` | Host-only veth calibration of the paced sender/receiver; 0% loss. |
| `discovery.txt` | Sanitized read-only discovery: CPU/IRQ topology, RPS/RFS/XPS, net.core controls, queue/ring support, production identities and endpoint calibration. |
| `original-values.txt` | Device-local snapshot of every mutable runtime value and the production verification identities, taken at 12:06:39 UTC before any mutation. |
| `rollback-validation.txt` | Compressed manual validation summary from the 60-minute window, including the partial-failure check and the observed completion after the foreground call returned. The reusable, re-runnable validator is `../rollback/validate-rollback.sh`; the SSH target is omitted from the committed summary. |
| `safety-correction-regression.txt` | Off-device authorization regression output: 36 passed, 0 failed, using a temporary fake root/state and the actual device scripts. No router access; off-device validation, not physical target qualification. |
| `rollback-device/` | Device-local `rollback.log`, `watchdog.log`, `apply.log`, `result`, `verify-all.log`, `verify-mutable.log`, `original-values.txt`, copied before the tooling was removed. |

## Privacy boundary

Raw production configuration, the full production baseline capture, production
addresses/prefixes, MACs, BGP peer/ASN identities, keys and raw packet
captures remain private off-repository. The committed CSV/summary files contain
documentation addressing, interface names, counters, hashes and timings only.
The raw iperf3 JSON and 1 Hz monitor logs stayed in the session scratch area;
`results.csv` and `receive-path-summary.csv` retain their structured values.

## Checksums

`SHA256SUMS` covers every file in this directory except itself. Verify with
`(cd test/research/mt7621-software-forwarding-optimization/evidence &&
sha256sum -c SHA256SUMS)`.
