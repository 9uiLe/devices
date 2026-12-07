#!/usr/bin/env python3
"""Summarize per-device frame submission windows from Devices stderr."""

import argparse
import json
from pathlib import Path
from statistics import median


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--windows", type=int, default=5)
    options = parser.parse_args()
    if options.windows < 1:
        parser.error("--windows must be positive")

    groups = {}
    for line in options.log.read_text().splitlines():
        try:
            sample = json.loads(line)
        except json.JSONDecodeError:
            continue
        if isinstance(sample, dict) and {"canvas", "device", "fps", "p95GapMs"} <= sample.keys():
            groups.setdefault((sample["canvas"], sample["device"]), []).append(sample)

    if not groups:
        parser.error("No frame submission samples found")
    print("canvas\tdevice\twindows\tfps (median, min, max)\tmedian p95 gap (ms)")
    for (canvas, device), samples in sorted(groups.items()):
        recent = samples[-options.windows:]
        fps = [sample["fps"] for sample in recent]
        p95 = median(sample["p95GapMs"] for sample in recent)
        print(f"{canvas}\t{device}\t{len(recent)}\t{median(fps):.2f}, {min(fps):.2f}, {max(fps):.2f}\t{p95:.2f}")


if __name__ == "__main__":
    main()
