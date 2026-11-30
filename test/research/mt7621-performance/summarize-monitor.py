#!/usr/bin/env python3
"""Summarize a Phase VII ER-X sampler log (key=value output)."""

import re
import sys


def cpu_samples(lines, label):
    out = []
    for line in lines:
        if line.startswith(label + " "):
            parts = line.split()
            if len(parts) >= 9:
                out.append([int(x) for x in parts[1:9]])
    return out


def busy_pct(first, last):
    total = sum(last) - sum(first)
    idle = (last[3] - first[3]) + (last[4] - first[4])
    if total <= 0:
        return 0.0
    return 100.0 * (total - idle) / total


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: summarize-monitor.py <monitor.log>")
    lines = open(sys.argv[1], errors="replace").read().splitlines()

    for label in ("cpu", "cpu0", "cpu1", "cpu2", "cpu3"):
        samples = cpu_samples(lines, label)
        if len(samples) >= 2:
            print(f"{label}_busy_pct={busy_pct(samples[0], samples[-1]):.1f}")
            print(f"{label}_samples={len(samples)}")

    mem = [int(m.group(1)) for line in lines
           for m in [re.match(r"MemAvailable:\s+(\d+)", line)] if m]
    if mem:
        print(f"mem_available_min_kb={min(mem)}")
        print(f"mem_available_max_kb={max(mem)}")

    eth = []
    for line in lines:
        if "1e100000.ethernet" not in line or "MIPS GIC" not in line:
            continue
        tail = line.split(":", 1)[1].split("MIPS GIC", 1)[0]
        nums = [int(x) for x in re.findall(r"\d+", tail)]
        if len(nums) >= 4:
            eth.append(sum(nums[:4]))
    if len(eth) >= 2:
        print(f"eth_irq_delta={eth[-1] - eth[0]}")

    for idx in range(4):
        vals = []
        for line in lines:
            if line.startswith("NET_RX:"):
                parts = line.split()
                if len(parts) > idx + 1:
                    vals.append(int(parts[idx + 1]))
        if len(vals) >= 2:
            print(f"net_rx_softirq_cpu{idx}_delta={vals[-1] - vals[0]}")

    loads = [line.split("load average:", 1)[1].strip()
             for line in lines if "load average:" in line]
    if loads:
        print(f"load_first={loads[0]}")
        print(f"load_last={loads[-1]}")


if __name__ == "__main__":
    main()
