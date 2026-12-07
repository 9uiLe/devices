#!/usr/bin/env python3
import argparse
import json
import os
import selectors
import statistics
import subprocess
import time


def jpeg_sample(axe, udid, seconds):
    process = subprocess.Popen(
        [axe, "stream-video", "--udid", udid, "--format", "raw", "--fps", "30"],
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
    )
    buffer = bytearray()
    observations = []
    started = None
    startup_deadline = time.monotonic() + 15
    try:
        with selectors.DefaultSelector() as ready:
            ready.register(process.stdout, selectors.EVENT_READ)
            while True:
                deadline = startup_deadline if started is None else started + seconds
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not ready.select(remaining):
                    break
                chunk = os.read(process.stdout.fileno(), 1 << 18)
                if not chunk:
                    raise RuntimeError("AXe closed its stream during measurement")
                buffer.extend(chunk)
                offset = 0
                while len(buffer) - offset >= 4:
                    length = int.from_bytes(buffer[offset:offset + 4], "big")
                    if not 4 <= length <= 16_777_216:
                        raise RuntimeError("Invalid AXe JPEG frame length")
                    if len(buffer) - offset < 4 + length:
                        break
                    end = offset + 4 + length
                    if buffer[offset + 4:offset + 6] != b"\xff\xd8" or buffer[end - 2:end] != b"\xff\xd9":
                        raise RuntimeError("Invalid AXe JPEG frame")
                    now = time.monotonic()
                    if started is None:
                        started = now + 1
                    elif started <= now < started + seconds:
                        observations.append(now)
                    offset = end
                del buffer[:offset]
    finally:
        process.stdout.close()
        process.terminate()
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()

    if len(observations) < 2:
        raise RuntimeError("Fewer than two AXe frames arrived")
    intervals = sorted((b - a) * 1000 for a, b in zip(observations, observations[1:]))
    return {
        "fps": len(observations) / seconds,
        "frames": len(observations),
        "medianIntervalMS": statistics.median(intervals),
        "p95IntervalMS": intervals[(len(intervals) - 1) * 95 // 100],
        "seconds": seconds,
    }


def main():
    parser = argparse.ArgumentParser(description="Compare simulator frame delivery with a continuous animation playing")
    parser.add_argument("udid")
    parser.add_argument("--axe", default=os.environ.get("DEVICES_AXE", "axe"))
    parser.add_argument("--cli", default=".build/release/devices")
    parser.add_argument("--seconds", default=4, type=int, choices=range(1, 61))
    parser.add_argument("--repeats", default=5, type=int, choices=range(1, 11))
    args = parser.parse_args()
    for run in range(1, args.repeats + 1):
        baseline = jpeg_sample(args.axe, args.udid, args.seconds)
        print(json.dumps({"run": run, "transport": "axe-jpeg", **baseline}), flush=True)
        native = subprocess.check_output([
            args.cli, "measure-mirror", f"simulator:{args.udid}", str(args.seconds),
        ])
        print(json.dumps({"run": run, "transport": "iosurface", **json.loads(native)}), flush=True)


if __name__ == "__main__":
    main()
