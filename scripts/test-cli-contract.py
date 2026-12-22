import fcntl
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import time
from tempfile import TemporaryDirectory
import unittest
from uuid import uuid4

CLI = Path(sys.argv.pop(1)).resolve(strict=True)


class DeviceCLIContract(unittest.TestCase):
    def setUp(self):
        temporary = TemporaryDirectory(prefix="devices-cli-")
        self.addCleanup(temporary.cleanup)
        home = Path(temporary.name).resolve()
        self.state = home / "Library" / "Application Support" / "Devices"
        self.settings = self.state / "Capacity.json"
        self.sessions = home / "sessions"
        self.env = {
            **os.environ,
            "CFFIXED_USER_HOME": str(home),
            "DEVICES_SESSION_HOME": str(self.sessions),
        }
        self.env.pop("DEVICES_SESSION_ID", None)

    def saved_session(self, created=1, lease=None, members=None):
        self.sessions.mkdir(exist_ok=True)
        session_id = str(uuid4()).upper()
        session = {
            "id": session_id, "name": "Android test", "createdAt": created, "leaseUntil": lease,
            "members": members or [{"id": "android:emulator-5554", "name": "TestAVD"}],
            "startup": {"submitted": {}}, "usesManagedDevices": True,
        }
        (self.sessions / f"{session_id}.json").write_text(json.dumps(session))
        return session_id

    def cli(self, *args):
        return subprocess.run([CLI, *args], env=self.env, capture_output=True, text=True, timeout=30)

    def output(self, *args):
        result = self.cli(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def rejected(self, *args, reason):
        result = self.cli(*args)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn(reason, result.stderr)

    def test_preboot_options_and_active_session_protection(self):
        for value in ("0", "-1", "61"):
            self.rejected("session", "preboot", "--timeout", value, "Test", reason="1 to 60")
        self.rejected("session", "preboot", reason="Usage:")
        self.rejected("session", "preboot", "Test", "android:auto", reason="No unassigned stopped")
        active = self.saved_session()
        self.rejected("session", "cancel", active, reason="no pending preboot")
        self.assertEqual(self.output("session", "list")[0]["id"], active)

    def test_preboot_launch_requires_one_valid_identifier_before_reserving(self):
        for options in [
            ["--launch"], ["--launch", "--timeout", "30", "Test"],
            ["--launch", "com.example.one", "--launch", "com.example.two", "Test"],
            ["--timeout", "10", "--timeout", "20", "Test"],
        ]:
            self.rejected("session", "preboot", *options, reason="Usage:")
        for bundle in ["", "-unsafe", "not an id", "com.example/App"]:
            self.rejected("session", "preboot", "--launch", bundle, "Test", reason="bundle identifier")
        for options in [
            ["--launch", "com.example.app", "--timeout", "10"],
            ["--timeout", "10", "--launch", "com.example.app"],
        ]:
            self.rejected("session", "preboot", *options, "Test", "android:auto", reason="No unassigned stopped")
        self.assertEqual(self.output("session", "list"), [])

    def test_failed_prelaunch_reports_error_and_releases_only_its_reservation(self):
        active = self.saved_session()
        device_id = str(uuid4()).upper()
        session = self.saved_session(members=[{"id": f"simulator:{device_id}", "name": "Test"}])
        path = self.sessions / (session + ".json")
        data = json.loads(path.read_text())
        data["preboot"] = {
            "expiresAt": time.time() - 978307200 + 60, "ready": False,
            "launchBundleID": "com.example.missing",
            "boot": {"identifier": device_id, "pid": os.getpid(), "started": 0},
        }
        data["startup"] = {"failed": {"_0": ["Could not launch com.example.missing during preboot."]}}
        path.write_text(json.dumps(data))
        self.rejected("session", "wait", session, reason="Could not launch com.example.missing")
        self.assertIn("closedAt", json.loads(path.read_text()))
        self.assertEqual([s["id"] for s in self.output("session", "list")], [active])

    def test_pending_reservation_requires_wait_and_recovers_after_expiry(self):
        session = self.saved_session(members=[{"id": "simulator:" + str(uuid4()), "name": "Test"}])
        path = self.sessions / (session + ".json")
        data = json.loads(path.read_text())
        data["preboot"] = {"expiresAt": time.time() - 978307200 + 60, "ready": False}
        data["startup"] = {"requesting": {}}
        path.write_text(json.dumps(data))
        self.rejected("session", "renew", session, reason="session wait")
        for command in ("exec", "e2e"):
            self.rejected("session", command, session, "--", "/usr/bin/true", reason="session wait")
        data["preboot"]["expiresAt"] = 1
        path.write_text(json.dumps(data))
        with (self.sessions / f"agent-{session}.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertEqual(self.output("session", "list")[0]["id"], session)
        self.assertEqual(self.output("session", "list"), [])
        self.assertIn("closedAt", json.loads(path.read_text()))

    def test_cancel_after_restart_does_not_touch_the_replacement(self):
        device_id = str(uuid4()).upper()
        session = self.saved_session(members=[{"id": "simulator:" + device_id, "name": "Test"}])
        path = self.sessions / (session + ".json")
        data = json.loads(path.read_text())
        data["preboot"] = {
            "expiresAt": time.time() - 978307200 + 60, "ready": True,
            "boot": {"identifier": device_id, "pid": os.getpid(), "started": 0},
        }
        path.write_text(json.dumps(data))
        self.assertIn("closedAt", self.output("session", "cancel", session))
        self.assertEqual(self.output("session", "list"), [])

    def fake_android_sdk(self):
        sdk = self.sessions.parent / "sdk"
        avd_home = self.sessions.parent / "source-avds"
        template = avd_home / "TestAVD.avd"
        snapshot = template / "snapshots" / "default_boot"
        snapshot.mkdir(parents=True)
        (avd_home / "TestAVD.ini").write_text(f"path={template}\ntarget=android-32\n")
        hardware = "hw.lcd.width=1080\nhw.lcd.height=1920\nhw.lcd.density=480\n"
        image = sdk / "system-images" / "test"
        image.mkdir(parents=True)
        (image / "system.img").write_bytes(b"Test image")
        (template / "config.ini").write_text(hardware + "image.sysdir.1=system-images/test/\n")
        (snapshot / "hardware.ini").write_text(hardware)
        (snapshot / "snapshot.pb").write_bytes(b"template snapshot")
        (snapshot / "ram.bin").write_bytes(b"template RAM")
        probe = self.sessions.parent / "emulator.json"
        emulator = sdk / "emulator" / "emulator"
        adb = sdk / "platform-tools" / "adb"
        emulator.parent.mkdir(parents=True)
        emulator.with_name("source.properties").write_text("Pkg.BuildId=16970787\n")
        adb.parent.mkdir()
        emulator.write_text(f"#!{sys.executable}\n" + """import json
import os
from pathlib import Path
import signal
import socket
import sys

signal.signal(signal.SIGTERM, signal.SIG_DFL)
signal.pthread_sigmask(signal.SIG_UNBLOCK, {signal.SIGTERM})
args = sys.argv[1:]
if args == ["-list-avds"]:
    print("TestAVD")
    sys.exit()
if args == ["-help-share-vid"]:
    sys.exit()

avd_home = Path(os.environ["ANDROID_AVD_HOME"])
ini = avd_home / (args[args.index("-avd") + 1] + ".ini")
template = Path(next(line[5:] for line in ini.read_text().splitlines() if line.startswith("path=")))
snapshot = template / "snapshots" / "default_boot" / "snapshot.pb"
prior_snapshot = snapshot.read_text() if snapshot.exists() else None
if snapshot.exists():
    snapshot.write_text("emulator updated snapshot")
probe = Path(os.environ["FAKE_EMULATOR_PROBE"])
report = probe.with_suffix(".tmp")
report.write_text(json.dumps({
    "avdHome": str(avd_home), "avdPath": str(template), "args": args,
    "snapshot": prior_snapshot, "pid": os.getpid(),
}))
report.replace(probe)
if os.environ.get("FAKE_EMULATOR_FAIL"):
    sys.exit(1)
if prior_snapshot and "-no-snapshot-load" not in args:
    if os.environ.get("FAKE_EMULATOR_RESTORE_FAILURE"):
        print("WARNING | Failed to load snapshot 'default_boot'", flush=True)
    else:
        print("INFO | Successfully loaded snapshot 'default_boot' using 12 ms", flush=True)
with socket.socket() as listener:
    listener.bind(("127.0.0.1", int(args[args.index("-port") + 1])))
    listener.listen()
    while True:
        connection, _ = listener.accept()
        connection.close()
""")
        adb.write_text(f"#!{sys.executable}\n" + """import json
import os
from pathlib import Path
import sys
import time

idle = os.environ.get("FAKE_ANDROID_IDLE")
target = Path(idle) if idle else None
args = sys.argv[3:]
if target and args in (["emu", "avd", "status"], ["emu", "avd", "pause"], ["emu", "avd", "resume"]):
    if args[-1] == "pause":
        target.with_suffix(".pausing").touch()
        time.sleep(0.5)
        target.write_text("paused")
    elif args[-1] == "resume":
        target.unlink(missing_ok=True)
    else:
        state = "stopped" if target.exists() else "running"
        print(f"virtual device is {state}")
    print("OK")
    sys.exit()
if target and target.exists() and args[:1] in (["shell"], ["exec-out"]):
    with target.with_suffix(".bad").open("a") as log:
        log.write(f"{args}\\n")
    sys.exit(1)
if sys.argv[1:] == ["devices", "-l"]:
    print("List of devices attached")
    if target:
        launch = json.loads(Path(os.environ["FAKE_EMULATOR_PROBE"]).read_text())
        port = launch["args"][launch["args"].index("-port") + 1]
        print(f"emulator-{port} device transport_id:1")
elif target and args[:1] == ["exec-out"]:
    sys.stdout.buffer.write(bytes((137, 80, 78, 71, 13, 10, 26, 10)))
elif target and args[:1] == ["shell"] and "resolve-activity" in args[-1]:
    print("com.example.fixture/.Activity")
elif target and args[:1] == ["shell"] and "start" in args[-1]:
    time.sleep(float(os.environ.get("FAKE_ANDROID_IDLE_LAUNCH_DELAY", "0")))
    print("Status: ok")
elif target and args == ["emu", "kill"]:
    launch = json.loads(Path(os.environ["FAKE_EMULATOR_PROBE"]).read_text())
    os.kill(launch["pid"], 15)
    print("OK")
elif target and args == ["shell", "getprop sys.boot_completed; dumpsys input"]:
    print("1\\nDispatchEnabled: true\\nDispatchFrozen: false\\nFocusedWindows:\\n displayId=0, name='Test'")
elif sys.argv[3:] == ["emu", "avd", "name"]:
    print("TestAVD\\nOK")
elif sys.argv[3:] == ["shell", "getprop", "sys.boot_completed"]:
    print("1")
elif sys.argv[3:] == ["emu", "avd", "snapshot", "save", "default_boot"]:
    launch = json.loads(Path(os.environ["FAKE_EMULATOR_PROBE"]).read_text())
    if "-read-only" in launch["args"]:
        sys.exit(1)
    avd = Path(launch["avdPath"])
    snapshot = avd / "snapshots" / "default_boot"
    snapshot.mkdir(parents=True, exist_ok=True)
    (snapshot / "snapshot.pb").write_bytes(b"prepared snapshot")
    (snapshot / "ram.bin").write_bytes(b"prepared RAM")
    (snapshot / "hardware.ini").write_text((avd / "config.ini").read_text())
    print("OK")
""")
        emulator.chmod(0o700)
        adb.chmod(0o700)
        self.env.update(ANDROID_HOME=str(sdk), ANDROID_AVD_HOME=str(avd_home),
                        DEVICES_ADB=str(adb), FAKE_EMULATOR_PROBE=str(probe))
        with socket.socket() as listener:
            for port in range(5682, 5553, -2):
                try:
                    listener.bind(("127.0.0.1", port))
                    break
                except OSError:
                    continue
            else:
                self.fail("All emulator console ports are in use.")
        return avd_home, snapshot / "snapshot.pb", probe, f"avd:TestAVD@{port}"

    def test_simulator_automation_rejects_unmanaged_targets_without_disclosing_input(self):
        target = "simulator:" + str(uuid4()).upper()
        for args in [("home", target), ("tap", target, "--label", "private label"),
                     ("tap", target, "--id", "private id"), ("swipe", target, "0", "0", "1", "1")]:
            result = self.cli(*args)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("not managed", result.stderr)
            self.assertNotIn("private", result.stderr)
        self.assertFalse((self.state / "SimulatorAutomation").exists())

    def test_diagnostics_obey_session_scope(self):
        session = self.saved_session()
        self.rejected("session", "exec", session, "--", CLI, "diagnose", "android:emulator-5556",
                      reason="outside session")

    def test_inspection_only_accepts_assigned_simulators_and_known_features(self):
        target = "simulator:" + str(uuid4()).upper()
        self.rejected("inspect", target, "--requires", "unknown", reason="Unknown simulator feature")
        self.rejected("inspect", target, "--requires", "push,,icloud", reason="Unknown simulator feature")
        self.rejected("inspect", target, reason="is not managed by Devices")
        self.rejected("inspect", "android:emulator-5554", reason="iOS simulator")
        self.rejected("boot", target, "--measure", "--no-wait", reason="Invalid command")
        session = self.saved_session()
        self.rejected("session", "exec", session, "--", CLI, "inspect", target, reason="outside session")

    def test_default_capacity_and_empty_managed_inventory(self):
        report = self.output("capacity")
        self.assertEqual(Path(report.pop("settingsPath")).resolve(), self.settings)
        self.assertEqual(report, {
            "ios": {"used": 0, "limit": 4, "remaining": 4},
            "android": {"used": 0, "limit": 2, "remaining": 2},
        })
        self.assertEqual(self.output("list", "--json")["devices"], [])

    def test_auto_simulator_never_provisions_a_new_device(self):
        self.rejected("session", "start", "Reuse", "simulator:auto", reason="No unassigned iOS simulator")
        self.rejected("session", "start", "--slim", "Reuse", "simulator:auto", reason="cannot be combined")
        self.assertEqual(self.output("session", "list"), [])
        self.assertFalse((self.state / "ManagediOS.json").exists())

    def test_full_hd_applies_only_to_android_and_preserves_capacity_checks(self):
        self.state.mkdir(parents=True)
        self.settings.write_text('{"iosSimulators":0,"androidInstances":0}')
        self.env["ANDROID_HOME"] = str(self.sessions / "missing-sdk")
        with socket.socket() as probe:
            for port in range(5682, 5553, -2):
                try:
                    probe.bind(("127.0.0.1", port))
                    break
                except OSError:
                    continue
            else:
                self.fail("All emulator console ports are in use.")
        self.rejected("add", "android", "--avd", "TestAVD", "--port", str(port), "--full-hd",
                      reason="Android emulator capacity reached (0/0)")
        self.rejected("add", "ios", "--full-hd", reason="Unexpected or repeated option")
        self.rejected("add", "android", "--full-hd", "--full-hd", reason="Unexpected or repeated option")

    def test_zero_ios_capacity_refuses_provisioning(self):
        self.state.mkdir(parents=True)
        self.settings.write_text('{"iosSimulators":0,"androidInstances":2}')
        self.assertEqual(self.output("capacity")["ios"], {"used": 0, "limit": 0, "remaining": 0})
        self.rejected("add", "ios", "--name", "Capacity check", "--device-type", "no-such-device-type",
                      "--runtime", "com.apple.CoreSimulator.SimRuntime.iOS-0",
                      reason="iOS simulator capacity reached (0/0)")
        self.assertFalse((self.state / "ManagediOS.json").exists())

    def test_released_and_expired_sessions_still_own_their_device(self):
        self.state.mkdir(parents=True)
        self.settings.write_text('{"iosSimulators":0,"androidInstances":0}')
        original = self.saved_session(lease=2)
        for state in ("expired", "renewed", "released"):
            if state == "renewed":
                self.output("session", "renew", original)
            if state == "released":
                self.output("session", "release", original)
            with self.subTest(state=state):
                self.rejected("session", "start", "Other", "avd:TestAVD@5554", reason="capacity reached")
                self.assertEqual([s["id"] for s in self.output("session", "list")], [original])
        self.assertIn("closedAt", self.output("session", "close", original))
        self.assertEqual(self.output("session", "list"), [])
        self.rejected("session", "renew", original, reason="closed")

    def test_slim_start_rejects_invalid_options_before_assigning_devices(self):
        target = "avd:TestAVD@5554"
        cases = [
            (("--keep", "siri"), "--keep requires --slim"),
            (("--keep", "wallpaper"), "--keep requires --slim"),
            (("--slim", "--keep", "siri,unknown"), "Unknown slim group 'unknown'"),
            (("--slim", "--keep", "siri,,home"), "Unknown slim group ''"),
            (("--slim", "--keep", ""), "Unknown slim group ''"),
            (("--slim", "--keep", "health", "--keep", "home"), "Unexpected session start option"),
            (("--slim", "--slim"), "Unexpected session start option"),
            (("--slim", "--keep", "--name"), "comma-separated list"),
            (("--slim",), "requires an iOS simulator"),
            (("--slim", "--keep", "wallpaper"), "requires an iOS simulator"),
            (("--slim", "--keep", "siri,spotlight,health,home,weather,news", "--name"), "requires an iOS simulator"),
        ]
        for options, reason in cases:
            with self.subTest(options=options):
                self.rejected("session", "start", *options, "Slim", target, reason=reason)
        self.assertEqual(self.output("session", "list"), [])

    def test_session_start_rejects_duplicate_or_inapplicable_android_options(self):
        for flag in ("--full-hd", "--cold"):
            self.rejected("session", "start", flag, flag, "Android", "avd:TestAVD@5554",
                          reason=f"Unexpected session start option '{flag}'")
            for target in ("android:emulator-5554", "simulator:" + str(uuid4()).upper()):
                with self.subTest(flag=flag, target=target):
                    self.rejected("session", "start", flag, "Android", target, reason="require an avd: template")
        self.assertEqual(self.output("session", "list"), [])

    def test_session_quick_boot_uses_private_snapshot_until_close(self):
        source, original_snapshot, probe, target = self.fake_android_sdk()
        closed = False
        try:
            session = self.output("session", "start", "Quick Boot", target)
            self.assertIn("submitted", session["startup"])
            launch = json.loads(probe.read_text())
            private_home = Path(launch["avdHome"])
            private_avd = Path(launch["avdPath"])
            self.assertNotEqual(private_home, source)
            self.assertTrue(private_avd.is_relative_to(private_home))
            self.assertEqual(launch["snapshot"], "template snapshot")
            self.assertIn("-no-snapshot-save", launch["args"])
            self.assertNotIn("-no-snapshot-load", launch["args"])
            self.assertIn("-grpc-use-token", launch["args"])
            self.assertEqual(launch["args"][launch["args"].index("-grpc") + 1], "0")
            self.assertEqual(original_snapshot.read_bytes(), b"template snapshot")
            self.assertEqual((private_avd / "snapshots/default_boot/snapshot.pb").read_text(),
                             "emulator updated snapshot")
            self.output("session", "release", session["id"])
            self.assertTrue(private_home.exists())
            self.assertIn("closedAt", self.output("session", "close", session["id"]))
            closed = True
            self.assertFalse(private_home.exists())
            self.assertEqual(original_snapshot.read_bytes(), b"template snapshot")
        finally:
            if not closed and probe.exists():
                try:
                    os.kill(json.loads(probe.read_text())["pid"], signal.SIGTERM)
                except ProcessLookupError:
                    pass

    def test_prepared_quick_boot_is_verified_and_invalidated(self):
        source, original, probe, target = self.fake_android_sdk()
        ram = original.with_name("ram.bin")
        ram.unlink()
        self.assertEqual(self.output("avds", "status", "TestAVD", "--json")["standard"]["state"], "missing")

        self.settings.parent.mkdir(parents=True)
        self.settings.write_text('{"iosSimulators": 4, "androidInstances": 0}')
        self.rejected("avds", "prepare", "TestAVD", reason="capacity reached")
        self.settings.unlink()
        prepared = self.output("avds", "prepare", "TestAVD")
        self.assertEqual(prepared["standard"]["state"], "ready")
        self.assertEqual(prepared["fullHD"]["state"], "missing")
        base = prepared["standard"]["baseID"]
        self.assertFalse(ram.exists())
        self.assertEqual(original.read_bytes(), b"template snapshot")
        self.assertEqual(self.output("capacity")["android"]["used"], 0)

        session = self.output("session", "start", "--require-restore", "Restore", target)
        try:
            self.assertEqual(session["androidBoot"], {"outcome": "restored", "baseID": base})
            self.assertEqual(json.loads(probe.read_text())["snapshot"], "prepared snapshot")
        finally:
            self.output("session", "close", session["id"])

        result = self.cli("avds", "prepare", "TestAVD")
        self.assertEqual(result.returncode, 0, result.stderr)
        replacement = json.loads(result.stdout)["standard"]["baseID"]
        self.assertNotEqual(replacement, base)
        old_directory = self.state / "AndroidBootBases" / "TestAVD" / "default" / base
        self.assertTrue(old_directory.is_dir())
        self.assertIn(f"Retained Quick Boot generation: {old_directory.resolve()}", result.stderr)
        self.assertRegex(result.stderr, r"Retained Quick Boot generations total: [1-9][0-9]* bytes")
        base = replacement

        self.env["FAKE_EMULATOR_RESTORE_FAILURE"] = "1"
        try:
            self.rejected("avds", "prepare", "TestAVD", reason="rejected")
        finally:
            self.env.pop("FAKE_EMULATOR_RESTORE_FAILURE")
        self.assertEqual(self.output("avds", "status", "TestAVD", "--json")["standard"]["baseID"], base)
        self.assertEqual(self.output("capacity")["android"]["used"], 0)

        config = source / "TestAVD.avd" / "config.ini"
        config.write_text(config.read_text() + "hw.ramSize=2048\n")
        status = self.output("avds", "status", "TestAVD", "--json")["standard"]
        self.assertEqual(status["state"], "stale")
        self.assertIn("source AVD configuration changed", status["reason"])
        result = self.cli("session", "start", "Fallback", target)
        self.assertEqual(result.returncode, 0, result.stderr)
        session = json.loads(result.stdout)
        try:
            self.assertEqual(session["androidBoot"]["outcome"], "coldFallback")
            self.assertIn("source AVD configuration changed", result.stderr)
            self.assertIn("-no-snapshot-load", json.loads(probe.read_text())["args"])
        finally:
            self.output("session", "close", session["id"])

        sdk = Path(self.env["ANDROID_HOME"])
        (sdk / "system-images" / "test" / "system.img").write_bytes(b"Updated image")
        status = self.output("avds", "status", "TestAVD", "--json")["standard"]
        self.assertEqual(status["state"], "stale")
        self.assertIn("system image changed", status["reason"])
        (sdk / "emulator" / "source.properties").write_text("Pkg.BuildId=16970788\n")
        status = self.output("avds", "status", "TestAVD", "--json")["standard"]
        self.assertEqual(status["state"], "stale")
        self.assertIn("Emulator changed", status["reason"])

    def test_require_restore_fails_on_missing_or_rejected_snapshot(self):
        _, original, probe, target = self.fake_android_sdk()
        ram = original.with_name("ram.bin")
        ram.unlink()
        result = self.cli("session", "start", "--require-restore", "Missing", target)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(json.loads(result.stdout)["androidBoot"]["outcome"], "coldFallback")
        self.assertFalse(probe.exists())
        ram.write_bytes(b"template RAM")
        self.env["FAKE_EMULATOR_RESTORE_FAILURE"] = "1"
        result = self.cli("session", "start", "--require-restore", "Rejected", target)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(json.loads(result.stdout)["androidBoot"]["outcome"], "coldFallback")
        self.assertIn("rejected", result.stderr)
        self.assertEqual(self.output("capacity")["android"]["used"], 0)
        self.assertFalse(Path(json.loads(probe.read_text())["avdHome"]).exists())

    def await_idle(self, predicate, timeout=25):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            if predicate():
                return
            time.sleep(0.05)
        self.fail("Android idle condition was not reached")

    def start_idle_android(self):
        _, _, probe, target = self.fake_android_sdk()
        marker = probe.with_name("paused")
        self.env["FAKE_ANDROID_IDLE"] = str(marker)
        self.env["DEVICES_TEST_ANDROID_IDLE_GRACE"] = "4"
        session = self.output("session", "start", "Idle", target)
        self.addCleanup(self.cli, "session", "close", session["id"])
        return session["id"], session["members"][0]["id"], marker

    def test_android_idle_respects_lease_display_and_agent_death(self):
        session, device, marker = self.start_idle_android()
        state = self.sessions / (session + ".json")
        saved = json.loads(state.read_text())
        time.sleep(6)
        self.assertFalse(marker.exists(), "The live lease protects a hidden terminal")
        child = subprocess.Popen(
            [CLI, "session", "exec", session, "--", "/bin/sh", "-c", "echo $$; exec sleep 20"],
            env=self.env, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        )
        self.addCleanup(child.stdout.close)
        self.addCleanup(lambda: child.poll() is None and child.kill())
        agent_child = int(child.stdout.readline())
        def stop_agent_child():
            try:
                os.kill(agent_child, signal.SIGTERM)
            except ProcessLookupError:
                pass
        self.addCleanup(stop_agent_child)
        saved = json.loads(state.read_text())
        saved["leaseUntil"] = 1
        replacement = state.with_suffix(".tmp")
        replacement.write_text(json.dumps(saved))
        replacement.replace(state)
        time.sleep(1)
        with open(self.sessions / ("agent-" + session + ".lock"), "rb") as lock:
            with self.assertRaises(BlockingIOError):
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        self.assertFalse(marker.exists(), "An agent protects an expired, hidden session")
        child.kill()
        child.wait(timeout=5)
        self.await_idle(marker.exists)
        self.assertFalse(marker.with_suffix(".bad").exists())

    def test_android_idle_display_lock_and_operation_racing_pause(self):
        session, device, marker = self.start_idle_android()
        self.output("list", "--json")
        use = next((self.state / "AndroidIdle").glob("*.use.lock"))
        display = subprocess.Popen([sys.executable, "-c",
            "import fcntl,sys,time; f=open(sys.argv[1]); fcntl.flock(f,fcntl.LOCK_SH); print('visible',flush=True); time.sleep(60)",
            str(use)], stdout=subprocess.PIPE)
        self.addCleanup(display.stdout.close)
        self.addCleanup(lambda: display.poll() is None and display.kill())
        self.assertEqual(display.stdout.readline(), b"visible\n")
        self.output("session", "release", session)
        time.sleep(6)
        self.assertFalse(marker.with_suffix(".pausing").exists(), "A displayed device must never start pausing")
        display.kill()
        display.wait(timeout=5)
        self.await_idle(marker.with_suffix(".pausing").exists)
        result = self.cli("screenshot", device, str(self.sessions / "screen.png"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((self.sessions / "screen.png").is_file())
        self.assertFalse(marker.with_suffix(".bad").exists())

    def test_android_idle_status_resume_and_opt_out(self):
        session, device, marker = self.start_idle_android()
        self.output("session", "release", session)
        self.await_idle(marker.exists)
        devices = self.output("list", "--json")["devices"]
        self.assertEqual(next(row for row in devices if row["id"] == device)["state"], "Paused")
        diagnostics = self.cli("diagnose", device)
        self.assertIn("devices resume", json.loads(diagnostics.stdout)["error"])
        self.output("session", "list")
        self.assertTrue(marker.exists())
        self.assertFalse(marker.with_suffix(".bad").exists())
        result = self.cli("resume", device)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(marker.exists())
        self.output("session", "auto-pause", session, "off")
        self.output("session", "release", session)
        time.sleep(6)
        self.assertFalse(marker.exists())

    def test_android_idle_wait_and_close_when_paused(self):
        session, device, marker = self.start_idle_android()
        self.output("session", "release", session)
        self.await_idle(marker.exists)
        self.output("session", "wait", session)
        self.assertFalse(marker.exists())
        self.await_idle(marker.exists)
        self.output("session", "renew", session)
        self.assertFalse(marker.exists())
        self.output("session", "release", session)
        self.await_idle(marker.exists)
        self.output("session", "close", session)
        self.assertFalse(marker.exists())
        self.assertEqual(self.output("capacity")["android"]["used"], 0)
        self.assertFalse(marker.with_suffix(".bad").exists())

    def test_android_idle_actions_restart_grace_after_lease_expires(self):
        session, device, marker = self.start_idle_android()
        state = self.sessions / (session + ".json")
        saved = json.loads(state.read_text())
        saved["leaseUntil"] = 1
        replacement = state.with_suffix(".tmp")
        replacement.write_text(json.dumps(saved))
        replacement.replace(state)
        self.await_idle(marker.exists)

        self.env["FAKE_ANDROID_IDLE_LAUNCH_DELAY"] = "2"
        launch = self.cli("launch", device, "com.example.fixture")
        self.assertEqual(launch.returncode, 0, launch.stderr)
        attempted = marker.with_suffix(".pausing")
        attempted.unlink()
        time.sleep(2.5)
        self.assertFalse(marker.exists())
        self.assertFalse(attempted.exists(), "Launch completion must start a new grace period")

        shot = self.cli("screenshot", device, str(self.sessions / "second.png"))
        self.assertEqual(shot.returncode, 0, shot.stderr)
        time.sleep(2.5)
        self.assertFalse(attempted.exists(), "The next operation must extend the grace period")
        self.await_idle(marker.exists)
        self.assertFalse(marker.with_suffix(".bad").exists())

    def test_android_idle_lease_uses_uptime_when_wall_time_disagrees(self):
        session, _, marker = self.start_idle_android()
        state = self.sessions / (session + ".json")
        saved = json.loads(state.read_text())
        self.assertGreater(saved["leaseUntil"], time.time() - 978307200)
        self.assertEqual(saved["androidLeaseTime"]["date"], saved["leaseUntil"])
        saved["androidLeaseTime"]["uptime"] = 0
        replacement = state.with_suffix(".tmp")
        replacement.write_text(json.dumps(saved))
        replacement.replace(state)
        self.await_idle(marker.exists)

    def test_android_idle_shutdown_when_paused(self):
        session, device, marker = self.start_idle_android()
        self.output("session", "release", session)
        self.await_idle(marker.exists)
        result = self.cli("shutdown", device)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.await_idle(lambda: self.output("capacity")["android"]["used"] == 0)
        self.assertFalse(marker.exists())
        self.assertFalse(marker.with_suffix(".bad").exists())

    def test_interrupted_android_start_checks_ownership_before_cleanup(self):
        _, original, probe, target = self.fake_android_sdk()
        session = self.output("session", "start", "Interrupted", target)
        file = self.sessions / (session["id"] + ".json")
        saved = json.loads(file.read_text())
        saved["startup"] = {"requesting": {}}
        home = Path(json.loads(probe.read_text())["avdHome"])
        try:
            saved["members"][0]["name"] = "OtherAVD"
            file.write_text(json.dumps(saved))
            self.rejected("session", "close", session["id"], reason="owner changed")
            self.assertTrue(home.exists())
            self.assertEqual(self.output("capacity")["android"]["used"], 1)
        finally:
            saved["members"][0]["name"] = "TestAVD"
            file.write_text(json.dumps(saved))
            self.output("session", "close", session["id"])
        self.assertFalse(home.exists())
        self.assertEqual(original.read_bytes(), b"template snapshot")
        self.assertEqual(self.output("capacity")["android"]["used"], 0)

    def test_failed_android_start_removes_private_avd_and_honors_boot_flags(self):
        source, original_snapshot, probe, target = self.fake_android_sdk()
        (self.sessions.parent / "sdk/emulator/source.properties").write_text("Pkg.BuildId=1\n")
        self.env["FAKE_EMULATOR_FAIL"] = "1"
        for options, compatible, cold in [(("--cold",), True, True),
                                            (("--full-hd",), True, False),
                                            (("--full-hd", "--cold"), True, True),
                                            (("--full-hd",), False, True)]:
            with self.subTest(options=options):
                if not compatible:
                    hardware = original_snapshot.with_name("hardware.ini")
                    hardware.write_text(hardware.read_text().replace("hw.lcd.density=480", "hw.lcd.density=420"))
                result = self.cli("session", "start", *options, "Failed boot", target)
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue(result.stdout, result.stderr)
                session = json.loads(result.stdout)
                self.assertIn("failed", session["startup"])
                launch = json.loads(probe.read_text())
                private_home = Path(launch["avdHome"])
                self.assertNotEqual(private_home, source)
                self.assertFalse(private_home.exists())
                self.assertNotIn("-grpc-use-token", launch["args"])
                self.assertNotIn("-grpc", launch["args"])
                self.assertEqual("-no-snapshot-load" in launch["args"], cold)
                self.assertIn("-no-snapshot-save", launch["args"])
                if "--full-hd" in options:
                    self.assertIn("1080x1920", launch["args"])
                    self.assertIn("qemu.sf.lcd_density=480", launch["args"])
                else:
                    self.assertNotIn("-skin", launch["args"])
                self.assertEqual(original_snapshot.read_bytes(), b"template snapshot")
                self.output("session", "close", session["id"])
                probe.unlink()

    def session_record(self, session_id):
        return next(session for session in self.output("session", "list") if session["id"] == session_id)

    def wait_for(self, predicate):
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            if predicate():
                return
            time.sleep(0.05)
        self.fail("Timed out waiting for the session command")

    def stop_session_command(self, process):
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=10)

    def test_e2e_excludes_manual_input_only_for_the_target_session(self):
        target = self.saved_session(members=[
            {"id": "simulator:fixture", "name": "Test iOS"},
            {"id": "android:emulator-5554", "name": "TestAVD"},
        ])
        other = self.saved_session(members=[{"id": "simulator:other", "name": "Other iOS"}])
        started = self.sessions / "started"
        finish = self.sessions / "finish"
        expected = f"{target}\nsimulator:fixture\nandroid:emulator-5554\nemulator-5554\n"
        script = r'''
printf '%s\n' "$DEVICES_SESSION_ID" "$DEVICES_IOS_ID" "$DEVICES_ANDROID_ID" "$ANDROID_SERIAL" > started
while [ ! -f finish ]; do sleep 0.05; done
'''
        with (self.sessions / f"manual-{target}.lock").open("w") as manual:
            fcntl.flock(manual, fcntl.LOCK_SH)
            process = subprocess.Popen([CLI, "session", "e2e", target, "--", "/bin/sh", "-c", script],
                                       env=self.env, cwd=self.sessions)
            try:
                self.wait_for(lambda: self.session_record(target).get("hasE2ECommand"))
                self.assertFalse(started.exists())
                self.assertFalse(self.session_record(other).get("hasE2ECommand"))
                self.assertEqual(self.cli("session", "exec", other, "--", "/usr/bin/true").returncode, 0)
                for verb in ("release", "close", "recover-display"):
                    self.rejected("session", verb, target, reason="active command")
                self.rejected("session", "exec", target, "--", "/usr/bin/true", reason="active command")
                fcntl.flock(manual, fcntl.LOCK_UN)
                self.wait_for(lambda: started.exists() and started.read_text() == expected)
                finish.touch()
                self.assertEqual(process.wait(timeout=10), 0)
                self.assertFalse(self.session_record(target).get("hasE2ECommand"))
            finally:
                fcntl.flock(manual, fcntl.LOCK_UN)
                self.stop_session_command(process)

    def test_e2e_sync_is_private_and_recording_never_replaces_an_existing_file(self):
        target = self.saved_session()
        prefix = ("session", "e2e", target)
        script = 'test -d "$DEVICES_E2E_SYNC" && printf %s "$DEVICES_E2E_SYNC"'
        paths = []
        for _ in range(2):
            result = self.cli(*prefix, "--", "/bin/sh", "-c", script)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertTrue(result.stdout)
            self.assertFalse(Path(result.stdout).exists())
            paths.append(result.stdout)
        self.assertNotEqual(*paths)
        existing = self.sessions / "existing.mp4"
        existing.write_bytes(b"previous")
        marker = self.sessions / "must-not-start"
        for output in (existing, self.sessions / "bad.mov"):
            self.rejected(*prefix, "--record", output, "--", "/usr/bin/touch", marker, reason="new .mp4")
        self.assertEqual(existing.read_bytes(), b"previous")
        self.assertFalse(marker.exists())
        self.assertFalse(self.session_record(target).get("hasE2ECommand"))

    def test_e2e_releases_locks_on_failure_and_cancellation(self):
        target = self.saved_session()
        prefix = ("session", "e2e", target, "--")
        self.assertEqual(self.cli(*prefix, "/bin/sh", "-c", "exit 37").returncode, 37)
        self.assertFalse(self.session_record(target).get("hasE2ECommand"))
        process = subprocess.Popen([
            CLI, *prefix, "/bin/sh", "-c", "trap '' TERM; touch started; while :; do sleep 1; done",
        ], env=self.env, cwd=self.sessions)
        try:
            self.wait_for(lambda: (self.sessions / "started").exists())
            process.terminate()
            self.assertEqual(process.wait(timeout=10), 143)
        finally:
            self.stop_session_command(process)
        self.assertFalse(self.session_record(target).get("hasE2ECommand"))
        self.assertEqual(self.cli("session", "exec", target, "--", "/usr/bin/true").returncode, 0)
        self.output("session", "release", target)

    def test_cancelling_e2e_while_manual_input_drains_does_not_run_the_command(self):
        target = self.saved_session()
        with (self.sessions / f"manual-{target}.lock").open("w") as manual:
            fcntl.flock(manual, fcntl.LOCK_SH)
            process = subprocess.Popen([
                CLI, "session", "e2e", target, "--", "/usr/bin/touch", "started",
            ], env=self.env, cwd=self.sessions)
            try:
                self.wait_for(lambda: self.session_record(target).get("hasE2ECommand"))
                process.terminate()
                self.assertEqual(process.wait(timeout=10), 143)
                self.assertFalse(self.session_record(target).get("hasE2ECommand"))
                self.assertFalse((self.sessions / "started").exists())
                self.output("session", "release", target)
            finally:
                self.stop_session_command(process)

    def test_wallpaper_setup_requires_a_new_dedicated_simulator(self):
        simulator = "simulator:" + str(uuid4()).upper()
        session_id = self.saved_session(members=[{"id": simulator, "name": "Existing iPhone"}])
        path = self.sessions / f"{session_id}.json"
        session = json.loads(path.read_text())
        self.assertEqual(self.cli("session", "_watch-wallpaper", session_id).returncode, 0)
        self.assertEqual(json.loads(path.read_text()), session)
        session["slim"] = {
            "simulatorID": simulator, "wallpaperSetupPending": True,
            "keeping": ["siri", "spotlight", "health", "home", "weather", "news"],
        }
        path.write_text(json.dumps(session))
        for command in ("_watch-wallpaper", "wait"):
            self.rejected("session", command, session_id, reason="does not own simulator")
        self.assertEqual(json.loads(path.read_text()), session)

    def test_display_recovery_does_not_interrupt_a_gesture_or_target_android(self):
        session_id = self.saved_session()
        self.rejected("session", "recover-display", session_id, reason="No stalled")
        with (self.sessions / f"manual-{session_id}.lock").open("w") as manual:
            fcntl.flock(manual, fcntl.LOCK_SH)
            self.rejected("session", "recover-display", session_id, reason="active command")

    def test_slim_close_rejects_a_simulator_not_owned_by_the_session(self):
        session_id = self.saved_session()
        session_file = self.sessions / f"{session_id}.json"
        session = json.loads(session_file.read_text())
        simulator = "simulator:" + str(uuid4()).upper()
        session["members"] = [{"id": simulator, "name": "Existing iPhone"}]
        session["slim"] = {"simulatorID": simulator, "keeping": ["siri"], "unloaded": []}
        for flag in ({}, {"reducesWallpaperWork": True}, {"reducesWallpaperWork": False}):
            with self.subTest(wallpaper=flag):
                session["slim"].update(flag)
                session_file.write_text(json.dumps(session))
                self.assertEqual(self.output("session", "release", session_id)["slim"], session["slim"])
                self.rejected("session", "close", session_id, reason="does not own simulator")
                self.assertEqual([record["id"] for record in self.output("session", "list")], [session_id])

    def test_concurrent_claims_use_distinct_ports_and_close_frees_the_original(self):
        # No SDK is installed in this fixture. Capture the assignments saved before boot fails.
        self.env["ANDROID_HOME"] = str(self.sessions / "missing-sdk")
        first = self.saved_session()
        processes = [
            subprocess.Popen([CLI, "session", "start", name, "avd:TestAVD@5554"], env=self.env,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            for name in ("Second", "Third")
        ]
        members = []
        for process in processes:
            output, error = process.communicate(timeout=30)
            self.assertNotEqual(process.returncode, 0)
            self.assertTrue(output, error)
            session = json.loads(output)
            self.assertIn("failed", session["startup"])
            members.append(session["members"][0])
        self.assertEqual(len({member["id"] for member in members} | {"android:emulator-5554"}), 3)
        self.assertEqual({member["name"] for member in members}, {"TestAVD"})
        self.output("session", "close", first)
        result = self.cli("session", "start", "Reuse", "avd:TestAVD@5554")
        self.assertEqual(json.loads(result.stdout)["members"][0]["id"], "android:emulator-5554")

    def test_legacy_overlap_cannot_reopen_an_old_canvas(self):
        old = self.saved_session(created=1)
        current = self.saved_session(created=2)
        self.assertEqual([s["id"] for s in self.output("session", "list")], [current])
        self.rejected("session", "exec", old, "--", "/usr/bin/true", reason="superseded")
        self.output("session", "close", current)
        self.assertEqual(self.output("session", "list"), [])
        self.rejected("session", "wait", old, reason="superseded")

    def test_close_cannot_reassign_a_device_during_an_agent_command(self):
        original = self.saved_session()
        with subprocess.Popen([CLI, "session", "exec", original, "--", "/bin/sh", "-c", "echo ready; read line"],
                              env=self.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as agent:
            try:
                self.assertEqual(agent.stdout.readline().strip(), "ready")
                self.assertTrue(self.session_record(original).get("hasAgentCommand"))
                self.assertFalse(self.session_record(original).get("hasE2ECommand"))
                self.rejected("session", "close", original, reason="active command")
            finally:
                agent.communicate("done\n", timeout=10)
        self.assertIn("closedAt", self.output("session", "close", original))

    def test_agent_receives_assigned_ids_and_rejects_foreign_targets(self):
        original = self.saved_session()
        command = ("session", "exec", original, "--")
        result = self.cli(*command, "/bin/sh", "-c", 'echo "$DEVICES_SESSION_ID"; echo "$DEVICES_ANDROID_ID"; echo "$ANDROID_SERIAL"')
        self.assertEqual(result.stdout.splitlines(), [original, "android:emulator-5554", "emulator-5554"])
        self.rejected(*command, CLI, "home", "android:emulator-5556", reason="outside session")
        self.rejected(*command, CLI, "batch", "home", "android:emulator-5554", "android:emulator-5556",
                      reason="outside session")

    def test_unmanaged_devices_cannot_be_used_or_claimed(self):
        for device in ("simulator:00000000-0000-0000-0000-000000000001", "android:emulator-5554"):
            with self.subTest(device=device):
                self.rejected("home", device, reason="is not managed by Devices")
                self.rejected("session", "start", "unmanaged", device, reason="was not found")
        self.assertEqual(self.output("session", "list"), [])


if __name__ == "__main__":
    unittest.main()
