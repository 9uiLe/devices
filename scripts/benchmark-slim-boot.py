#!/usr/bin/env python3
"""Compare full and slim boot on disposable iPhone 17 Pro simulators.

The guest job selection is adapted from https://github.com/MobAI-App/simslim.
The simslim MIT notice follows.

Copyright (c) 2026 Interlap

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
"""

import argparse
import ctypes
import json
import math
import plistlib
import subprocess
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path
from uuid import UUID

DEVICE_TYPE = "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"
RUNTIME = "com.apple.CoreSimulator.SimRuntime.iOS-27-0"
DISABLED_LABELS = (
    "com.apple.PosterBoard",
    "com.apple.chronod",
    "com.apple.liveactivitiesd",
    "com.apple.navd",
    "com.apple.assistant_cdmd",
    "com.apple.corespeechd",
    "com.apple.generativeexperiencesd",
    "com.apple.intelligenceflowd",
    "com.apple.intelligenceplatformd",
    "com.apple.modelcatalogd",
    "com.apple.siri.context.service",
    "com.apple.siriactionsd",
    "com.apple.siriinferenced",
    "com.apple.siriknowledged",
    "com.apple.sirittsd",
    "com.apple.textunderstandingd",
    "com.apple.searchd",
    "com.apple.spotlightknowledged.updater",
    "com.apple.cloudd",
    "com.apple.syncdefaultsd",
    "com.apple.SafariBookmarksSyncAgent",
    "com.apple.WebBookmarks.webbookmarksd",
    "com.apple.familycircled",
    "com.apple.ScreenTimeAgent",
    "com.apple.ScreenTimeSettingsAgent",
    "com.apple.fitcore",
    "com.apple.fitnesscoachingd",
    "com.apple.healthd",
    "com.apple.homed",
    "com.apple.newsd",
    "com.apple.weatherd",
)


class RusageInfoV2(ctypes.Structure):
    _fields_ = [
        ("uuid", ctypes.c_uint8 * 16),
        ("user_time", ctypes.c_uint64),
        ("system_time", ctypes.c_uint64),
        ("events_and_sizes", ctypes.c_uint64 * 5),
        ("physical_footprint", ctypes.c_uint64),
        ("remaining_fields", ctypes.c_uint64 * 10),
    ]


def process_sample(root_pid):
    libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
    list_children = libproc.proc_listchildpids
    list_children.argtypes = (ctypes.c_int, ctypes.c_void_p, ctypes.c_int)
    pids = {root_pid}
    pending = [root_pid]
    while pending:
        parent = pending.pop()
        capacity = 128
        while True:
            children = (ctypes.c_int * capacity)()
            count = list_children(parent, children, ctypes.sizeof(children))
            if count < capacity:
                break
            capacity *= 2
        if parent == root_pid and count < 0:
            raise RuntimeError(f"Could not list the children of launchd_sim {root_pid}")
        new = {pid for pid in children[:max(0, count)] if pid > 0} - pids
        pids.update(new)
        pending.extend(new)

    timebase = (ctypes.c_uint32 * 2)()
    system = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
    if system.mach_timebase_info(timebase) != 0 or not timebase[1]:
        raise RuntimeError("Could not read the Mach timebase")
    usage = libproc.proc_pid_rusage
    usage.argtypes = (ctypes.c_int, ctypes.c_int, ctypes.POINTER(RusageInfoV2))
    footprint = cpu_ticks = sampled = 0
    for pid in pids:
        info = RusageInfoV2()
        if usage(pid, 2, ctypes.byref(info)) == 0:
            footprint += info.physical_footprint
            cpu_ticks += info.user_time + info.system_time
            sampled += 1
    if sampled == 0:
        raise RuntimeError(f"Could not sample any process under launchd_sim {root_pid}")
    return {
        "host_processes": len(pids),
        "sampled_processes": sampled,
        "physical_footprint_bytes": footprint,
        "live_process_cpu_seconds": round(cpu_ticks * timebase[0] / timebase[1] / 1e9, 3),
    }


def simctl(devices, *arguments):
    result = subprocess.run(
        ["/usr/bin/xcrun", "simctl", "--set", str(devices), *arguments],
        capture_output=True,
        text=True,
        timeout=180,
    )
    if result.returncode:
        raise RuntimeError(f"simctl {' '.join(arguments)}: {result.stderr or result.stdout}")
    return result.stdout


def shutdown(devices, device):
    deadline = time.monotonic() + 30
    while True:
        response = simctl(devices, "list", "devices", device, "--json")
        entry, = json.loads(response)["devices"][RUNTIME]
        state = entry["state"]
        if state == "Shutdown":
            return
        if state not in {"Booting", "Shutting Down"}:
            simctl(devices, "shutdown", device)
        if time.monotonic() > deadline:
            raise RuntimeError(f"Timed out shutting down {device}: {state}")
        time.sleep(0.2)


@contextmanager
def disposable_device(devices):
    result = simctl(devices, "create", "Devices Slim benchmark", DEVICE_TYPE, RUNTIME)
    device = str(UUID(result.strip())).upper()
    try:
        yield device
    finally:
        shutdown(devices, device)
        simctl(devices, "delete", device)


@contextmanager
def guest_profile(device, slim):
    if not slim:
        yield
        return

    # Xcode's --disabledJob flag did not disable these guest jobs on iOS 27.0.
    # This private CoreSimulator location is scoped to the disposable device UUID.
    store = Path(f"/private/var/tmp/com.apple.CoreSimulator.SimDevice.{device}/disabled.plist")
    original = store.read_bytes() if store.exists() else None
    overrides = plistlib.loads(original) if original is not None else {}
    overrides.update(dict.fromkeys(DISABLED_LABELS, True))
    store.parent.mkdir(mode=0o700, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=store.parent) as temporary:
        staged = Path(temporary) / "disabled.plist"
        staged.write_bytes(plistlib.dumps(overrides))
        staged.replace(store)
        try:
            yield
        finally:
            if original is None:
                store.unlink(missing_ok=True)
            else:
                staged.write_bytes(original)
                staged.replace(store)


def benchmark(devices, device, slim, settle, run):
    with guest_profile(device, slim):
        try:
            start = time.monotonic()
            simctl(devices, "boot", device)
            simctl(devices, "bootstatus", device)
            ready = time.monotonic() - start

            root_pid = int(simctl(devices, "spawn", device, "launchctl", "managerpid").strip())
            if root_pid <= 1:
                raise RuntimeError(f"Unexpected simulator bootstrap PID {root_pid}")
            time.sleep(max(0, settle - (time.monotonic() - start)))
            elapsed = time.monotonic() - start
            sample = process_sample(root_pid)
            sample_duration = time.monotonic() - start - elapsed
            disabled = simctl(devices, "spawn", device, "launchctl", "print-disabled", "user/foreground")
            effective = sum(f'"{label}" => disabled' in disabled for label in DISABLED_LABELS)
            expected = len(DISABLED_LABELS) if slim else 0
            if effective != expected:
                raise RuntimeError(f"Expected {expected} disabled jobs, found {effective}")
            jobs = simctl(devices, "spawn", device, "launchctl", "list")
            active = sum(
                pid.isdigit() and not label.endswith(".launchctl")
                for pid, _, label in (line.split() for line in jobs.splitlines() if line.strip())
            )
            print(json.dumps({
                "run": run,
                "mode": "slim" if slim else "full",
                "ready_seconds": round(ready, 3),
                "sample_seconds_from_start": round(elapsed, 3),
                "sample_duration_seconds": round(sample_duration, 3),
                "running_guest_jobs": active,
                "profile_jobs_disabled": effective,
                **sample,
            }), flush=True)
        finally:
            # launchd_sim can persist its in-memory overrides during shutdown.
            shutdown(devices, device)


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--runs", type=int, default=3, help="full/slim pairs, default 3")
    parser.add_argument("--settle", type=float, default=60, help="seconds from start to sample, default 60")
    parser.add_argument("--fresh", action="store_true", help="create a fresh device for each boot")
    options = parser.parse_args()
    if options.runs < 1 or not math.isfinite(options.settle) or options.settle < 0:
        parser.error("Choose at least one run and a nonnegative settling time")

    with tempfile.TemporaryDirectory(prefix="devices-slim-") as temporary:
        devices = Path(temporary) / "Devices"
        devices.mkdir()
        if options.fresh:
            for run in range(1, options.runs + 1):
                for slim in (False, True):
                    with disposable_device(devices) as device:
                        benchmark(devices, device, slim, options.settle, run)
        else:
            with disposable_device(devices) as device:
                simctl(devices, "bootstatus", device, "-b")
                shutdown(devices, device)
                for run in range(1, options.runs + 1):
                    for slim in (False, True):
                        benchmark(devices, device, slim, options.settle, run)


if __name__ == "__main__":
    main()
