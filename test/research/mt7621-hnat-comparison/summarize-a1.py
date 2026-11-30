#!/usr/bin/env python3
"""Summarize a Phase VIII-A A1/B/A2 results CSV by case (median/min/max)."""

import csv
import statistics
import sys
from collections import defaultdict


FIELDS = [
    ("offered_bps", "offered Mbps", 1e-6),
    ("received_bps", "received Mbps", 1e-6),
    ("sent_pps", "sent pps", 1.0),
    ("recv_pps", "recv pps", 1.0),
    ("loss_pct", "loss %", 1.0),
    ("cpu_agg", "CPU agg %", 1.0),
    ("cpu0", "CPU0 %", 1.0),
    ("cpu1", "CPU1 %", 1.0),
    ("cpu2", "CPU2 %", 1.0),
    ("cpu3", "CPU3 %", 1.0),
    ("softnet_dropped", "softnet drop", 1.0),
    ("time_squeeze", "time squeeze", 1.0),
    ("mv7_rx", "mv7 RX", 1.0),
    ("eth1_rx", "eth1 RX", 1.0),
]


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: summarize-a1.py <results.csv>")
    rows = list(csv.DictReader(open(sys.argv[1], newline="")))
    groups = defaultdict(list)
    for row in rows:
        groups[(row["case"], row["family"], row["proto"], row["size"])].append(row)

    header = ["case", "family", "proto", "size", "n"]
    for _, label, _ in FIELDS:
        header.extend([f"{label} median", f"{label} min", f"{label} max"])
    writer = csv.writer(sys.stdout, lineterminator='\n')
    writer.writerow(header)
    for key in sorted(groups):
        group = groups[key]
        out = [key[0], key[1], key[2], key[3], len(group)]
        for field, _, scale in FIELDS:
            vals = []
            for row in group:
                try:
                    vals.append(float(row[field]))
                except (KeyError, ValueError):
                    pass
            if vals:
                out.extend([f"{statistics.median(vals) * scale:.2f}",
                            f"{min(vals) * scale:.2f}", f"{max(vals) * scale:.2f}"])
            else:
                out.extend(["na", "na", "na"])
        writer.writerow(out)


if __name__ == "__main__":
    main()
