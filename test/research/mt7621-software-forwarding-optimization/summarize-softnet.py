#!/usr/bin/env python3
"""Summarize Phase VIII-B monitor logs: NET_RX, softnet and per-CPU deltas.

The Phase VII `summarize-monitor.py` expects NET_RX at column zero; the vendor
`/proc/softirqs` output has leading spaces, so that helper omits the NET_RX
lines. This helper parses the same raw 1 Hz sampler log and writes one CSV row
per run with the first-to-last deltas.

Usage: summarize-softnet.py <monitor-dir> <output.csv>
"""

import csv
import glob
import os
import re
import sys


def parse(path):
    lines = open(path, errors="replace").read().splitlines()
    netrx, soft, irq, mem = [], [], [], []
    cpus = {}
    for line in lines:
        stripped = line.strip()
        if stripped.startswith("NET_RX:"):
            vals = [int(x) for x in stripped.split(":", 1)[1].split()]
            if len(vals) >= 4:
                netrx.append(vals[:4])
        elif re.match(r"^[0-9a-f]{8} ", line):
            parts = line.split()
            if len(parts) >= 3:
                soft.append([int(x, 16) for x in parts[:3]])
        elif line.startswith(("cpu ", "cpu0 ", "cpu1 ", "cpu2 ", "cpu3 ")):
            parts = line.split()
            if len(parts) >= 9:
                cpus.setdefault(parts[0], []).append([int(x) for x in parts[1:9]])
        elif "1e100000.ethernet" in line and "MIPS GIC" in line:
            tail = line.split(":", 1)[1].split("MIPS GIC", 1)[0]
            nums = [int(x) for x in re.findall(r"\d+", tail)]
            if len(nums) >= 4:
                irq.append(sum(nums[:4]))
        elif line.startswith("MemAvailable:"):
            match = re.search(r"(\d+)", line)
            if match:
                mem.append(int(match.group(1)))

    out = {}
    if len(netrx) >= 2:
        for i in range(4):
            out[f"net_rx{i}"] = netrx[-1][i] - netrx[0][i]
    if len(soft) >= 8 and len(soft) % 4 == 0:
        for i in range(4):
            out[f"sn_proc{i}"] = soft[-4 + i][0] - soft[i][0]
            out[f"sn_drop{i}"] = soft[-4 + i][1] - soft[i][1]
            out[f"sn_squeeze{i}"] = soft[-4 + i][2] - soft[i][2]
    for label in ("cpu", "cpu0", "cpu1", "cpu2", "cpu3"):
        samples = cpus.get(label, [])
        if len(samples) >= 2:
            total = sum(samples[-1]) - sum(samples[0])
            idle = (samples[-1][3] - samples[0][3]) + (samples[-1][4] - samples[0][4])
            out[f"{label}_busy"] = round(100 * (total - idle) / total, 1) if total > 0 else 0
    if len(irq) >= 2:
        out["irq_delta"] = irq[-1] - irq[0]
    if mem:
        out["mem_min"] = min(mem)
    return out


def main():
    if len(sys.argv) != 3:
        sys.exit("usage: summarize-softnet.py <monitor-dir> <output.csv>")
    monitor_dir, output = sys.argv[1], sys.argv[2]
    rows = []
    for path in sorted(glob.glob(os.path.join(monitor_dir, "*.monitor.txt"))):
        name = os.path.basename(path)
        label = name.rsplit("-", 1)[0]
        data = parse(path)
        if not data:
            continue
        row = {"label": label}
        row.update(data)
        rows.append(row)
    fields = ["label"]
    for key in ("net_rx0", "net_rx1", "net_rx2", "net_rx3",
                "sn_proc0", "sn_proc1", "sn_proc2", "sn_proc3",
                "sn_drop0", "sn_drop1", "sn_drop2", "sn_drop3",
                "sn_squeeze0", "sn_squeeze1", "sn_squeeze2", "sn_squeeze3",
                "cpu_busy", "cpu0_busy", "cpu1_busy", "cpu2_busy", "cpu3_busy",
                "irq_delta", "mem_min"):
        fields.append(key)
    with open(output, "w", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields, extrasaction="ignore",
                                lineterminator="\n")
        writer.writeheader()
        for row in rows:
            writer.writerow(row)
    print(f"wrote {output} ({len(rows)} runs)")


if __name__ == "__main__":
    main()
