"""Observe one lock/unlock cycle of a managed iOS session. Never drive the lock screen by default."""
import argparse
import json
from pathlib import Path
import selectors
import signal
import subprocess
import time
from uuid import UUID


LOCK = "com.apple.springboard.lockstate"
SIMCTL = ["/usr/bin/xcrun", "simctl"]


def report(event, **fields):
    print(json.dumps(dict(event=event, time=time.time(), **fields)), flush=True)


def observe(udid, timeout):
    # A fresh lock must precede the unlock. Starting on a blank screen is not evidence of a stall.
    command = [*SIMCTL, "spawn", udid, "notifyutil", "-v", "-w", LOCK]
    with subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, bufsize=0) as process:
        try:
            with selectors.DefaultSelector() as selector:
                selector.register(process.stdout, selectors.EVENT_READ)
                deadline = time.monotonic() + timeout
                locked = False
                report("listening", simulator=udid)
                while (remaining := deadline - time.monotonic()) > 0 and selector.select(remaining):
                    fields = process.stdout.readline().split()
                    if not fields:
                        raise SystemExit("Simulator notification stream ended.")
                    if len(fields) != 5 or fields[2] != LOCK.encode():
                        continue
                    if fields[3] == b"1":
                        locked = True
                        report("locked")
                    elif fields[3] == b"0" and locked:
                        report("unlocked")
                        return
                raise SystemExit("Timed out waiting for a lock/unlock cycle.")
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    process.kill()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=UUID)
    parser.add_argument("--cli", type=Path, default=Path(".build/release/devices"))
    parser.add_argument("--timeout", type=int, default=60, help="Seconds to wait for a cycle")
    parser.add_argument("--recover", action="store_true", help="Request one recovery of a confirmed stall")
    args = parser.parse_args()
    if args.timeout <= 0:
        parser.error("--timeout must be positive")
    session_id = str(args.session).upper()
    cli = args.cli.resolve(strict=True)

    def target():
        sessions = json.loads(subprocess.check_output([cli, "session", "list"], timeout=10))
        for session in sessions:
            if session["id"] != session_id:
                continue
            if (session.get("preboot") or session.get("hasE2ECommand") or "submitted" not in session["startup"]
                    or (args.recover and session.get("hasAgentCommand"))):
                raise SystemExit("Session is not available for this probe.")
            for member in session["members"]:
                if member["id"].startswith("simulator:"):
                    return member["id"]
        raise SystemExit("No iOS simulator in this session.")

    device = target()
    observe(str(UUID(device.split(":")[1])).upper(), args.timeout)
    # The screen can briefly unblank and blank again while SpringBoard is animating.
    time.sleep(2)
    if target() != device:
        raise SystemExit("Session owner changed.")
    probe = subprocess.run([cli, "diagnose", device], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=20)
    if not probe.stdout:
        raise SystemExit(probe.stderr.decode())
    result = json.loads(probe.stdout)
    checks = result["checks"]
    if result["deviceID"] != device or "screenAwake" not in checks or result.get("error"):
        raise SystemExit("Screen state unavailable.")
    if result["ready"]:
        report("awake")
        return
    required = ("booted", "SpringBoard", "backboardd", "hidConnected", "unlocked")
    if checks["screenAwake"] is not False or not all(checks.get(key) is True for key in required):
        raise SystemExit("Locked, transitioning, or input unavailable.")
    report("blankAfterUnlock")
    if args.recover:
        # The CLI rechecks the condition under the session and manual-input locks.
        attempt = subprocess.run([cli, "session", "recover-display", session_id], stdout=subprocess.DEVNULL)
        if attempt.returncode:
            raise SystemExit("Recovery declined or failed. No retry.")
        report("recovered")


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, signal.default_int_handler)
    try:
        main()
    except KeyboardInterrupt:
        raise SystemExit(130)
