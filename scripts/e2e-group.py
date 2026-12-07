#!/usr/bin/env python3
"""Exercise concurrent device control and verify the resulting state on each device."""

import argparse
import concurrent.futures
import json
import os
from pathlib import Path
import statistics
import subprocess
import time


def run(*command):
    return subprocess.run(command, capture_output=True, check=True, timeout=60).stdout


def together(items, operation):
    with concurrent.futures.ThreadPoolExecutor(max_workers=len(items)) as executor:
        return list(executor.map(operation, items))


def appearance(id, adb):
    platform, serial = id.split(":", 1)
    if platform == "simulator":
        return run("/usr/bin/xcrun", "simctl", "ui", serial, "appearance").decode().strip()
    state = run(adb, "-s", serial, "shell", "dumpsys", "uimode").decode().split()
    if "mComputedNightMode=true" in state:
        return "dark"
    if "mComputedNightMode=false" in state:
        return "light"
    raise RuntimeError(f"{id} did not report its effective appearance")


def trial(label, cli, ids, mode, adb):
    origin = time.monotonic()

    def legacy(id):
        start = (time.monotonic() - origin) * 1000
        run(cli, "appearance", id, mode)
        end = (time.monotonic() - origin) * 1000
        return id, start, end

    if label == "legacy_parallel":
        spans = together(ids, legacy)
    elif label == "legacy_serial":
        spans = [legacy(id) for id in ids]
    elif label == "rust_single":
        # Establish each target's own command time without another target dispatching.
        spans = []
        for id in ids:
            receipt, = json.loads(run(cli, "batch", mode, id))
            spans.append(receipt_span(receipt))
    else:
        receipts = json.loads(run(cli, "batch", mode, *ids))
        spans = [receipt_span(receipt) for receipt in receipts]
        if [id for id, _, _ in spans] != ids:
            raise RuntimeError(f"Receipt targets did not match: {spans}")
    wall = (time.monotonic() - origin) * 1000
    states = dict(zip(ids, together(ids, lambda id: appearance(id, adb))))
    if set(states.values()) != {mode}:
        raise RuntimeError(f"{label} expected {mode}, observed {states}")

    overlap = min(end for _, _, end in spans) - max(start for _, start, _ in spans)
    if label == "rust_batch" and overlap <= 0:
        raise RuntimeError(f"Rust command windows did not overlap: {spans}")
    return {
        "implementation": label,
        "wallMs": wall,
        "startSkewMs": max(start for _, start, _ in spans) - min(start for _, start, _ in spans)
        if label != "rust_single" else None,
        "overlapMs": overlap if label != "rust_single" else None,
        "devices": [{"id": id, "commandStartMs": start, "commandEndMs": end,
                     "effectiveAppearance": states[id]} for id, start, end in spans],
    }


def receipt_span(receipt):
    if set(receipt["outcome"]) != {"completed"}:
        raise RuntimeError(f"Device operation failed: {receipt}")
    return receipt["member"]["id"], receipt["startedAfterMs"], receipt["finishedAfterMs"]


def summary(rows):
    result = {}
    for label in dict.fromkeys(row["implementation"] for row in rows):
        samples = [row for row in rows if row["implementation"] == label]
        times = [row["wallMs"] for row in samples]
        device_times = {}
        for device in samples[0]["devices"]:
            id = device["id"]
            durations = [item["commandEndMs"] - item["commandStartMs"] for sample in samples
                         for item in sample["devices"] if item["id"] == id]
            device_times[id] = [statistics.median(durations), min(durations), max(durations)]
        result[label] = {
            "runs": len(times),
            "wallMsMedianMinMax": [statistics.median(times), min(times), max(times)],
            "perDeviceMsMedianMinMax": device_times,
        }
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--baseline", type=Path)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--runs", type=int, default=6)
    parser.add_argument("--android-only", action="store_true", help="Run a two-Android smoke test")
    parser.add_argument("ids", nargs="+")
    options = parser.parse_args()
    ids = options.ids
    platforms = [id.split(":", 1)[0] for id in ids]
    if sorted(platforms) != (["android"] * 2 if options.android_only else ["android"] * 2 + ["simulator"] * 2):
        parser.error("Supply two Android IDs and two iOS IDs, or two Android IDs with --android-only")
    if len(ids) != len(set(ids)) or options.runs < 1:
        parser.error("Supply distinct targets and at least one repeat.")
    cli = os.fspath(options.cli.resolve())
    baseline = os.fspath(options.baseline.resolve()) if options.baseline else None
    adb = os.environ.get("DEVICES_ADB")
    if not adb or not Path(adb).is_file():
        parser.error("Run the benchmark in the Devices Android Nix shell.")
    def original_setting(id):
        platform, serial = id.split(":", 1)
        if platform == "simulator":
            mode = appearance(id, adb)
            if mode not in ("light", "dark"):
                raise RuntimeError(f"{id} reported an unsupported appearance {mode}")
            return ("/usr/bin/xcrun", "simctl", "ui", serial, "appearance", mode)
        mode = run(adb, "-s", serial, "shell", "cmd", "uimode", "night").decode().strip()
        mode = mode.removeprefix("Night mode: ")
        if mode not in ("yes", "no", "auto", "custom"):
            raise RuntimeError(f"{id} reported an unsupported night policy {mode}")
        return (adb, "-s", serial, "shell", "cmd", "uimode", "night", mode)

    restore = together(ids, original_setting)

    scenarios = [("rust_batch", cli), ("rust_single", cli)]
    if baseline:
        scenarios = [("legacy_parallel", baseline), *scenarios, ("legacy_serial", baseline)]

    rows = []
    options.output.mkdir(parents=True, exist_ok=True)
    try:
        for iteration in range(options.runs):
            # Reverse the order every other round. Each implementation runs both modes.
            order = scenarios if iteration % 2 == 0 else list(reversed(scenarios))
            mode = "dark" if (iteration // 2) % 2 == 0 else "light"
            run(cli, "batch", "light" if mode == "dark" else "dark", *ids)
            for label, binary in order:
                row = trial(label, binary, ids, mode, adb)
                rows.append(row)
                mode = "light" if mode == "dark" else "dark"
        for index, id in enumerate(ids):
            destination = options.output / f"device-{index + 1}.png"
            run(cli, "screenshot", id, os.fspath(destination.resolve()))
            if not destination.read_bytes().startswith(b"\x89PNG\r\n\x1a\n"):
                raise RuntimeError(f"{id} did not return PNG evidence")
    finally:
        report = {"ids": ids, "trials": rows, "summary": summary(rows)}
        (options.output / "results.json").write_text(json.dumps(report, indent=2) + "\n")
        print(json.dumps(report["summary"], indent=2))
        together(restore, lambda command: run(*command))


if __name__ == "__main__":
    main()
