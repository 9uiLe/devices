import json
import os
from pathlib import Path
import socket
import subprocess
import sys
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

    def saved_session(self, created=1, lease=None):
        self.sessions.mkdir(exist_ok=True)
        session_id = str(uuid4()).upper()
        session = {
            "id": session_id, "name": "Android test", "createdAt": created, "leaseUntil": lease,
            "members": [{"id": "android:emulator-5554", "name": "TestAVD"}],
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

    def test_unresponsive_axe_is_reaped_once_and_the_next_command_can_run(self):
        self.state.mkdir(parents=True)
        udid = str(uuid4()).upper()
        target = "simulator:" + udid
        (self.state / "ManagediOS.json").write_text(json.dumps([udid]))
        axe = self.state / "fake-axe"
        axe.write_text("""#!/bin/sh
echo "$1 $$" >> "$0.calls"
if [ "$1" != swipe ]; then
    trap '' TERM
    exec /bin/sleep 10
fi
""")
        axe.chmod(0o700)
        self.env["DEVICES_AXE"] = str(axe)
        commands = [("home", target), ("tap", target, "--label", "private label")]
        children = [subprocess.Popen([CLI, *args], env=self.env, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, text=True) for args in commands]
        results = [child.communicate(timeout=15) for child in children]
        for child, (_, error) in zip(children, results):
            self.assertNotEqual(child.returncode, 0, error)
            self.assertIn("timed out", error)
            self.assertNotIn("private label", error)
        calls = Path(str(axe) + ".calls").read_text().splitlines()
        self.assertCountEqual([line.split()[0] for line in calls], ["button", "tap"])
        for line in calls:
            with self.assertRaises(ProcessLookupError):
                os.kill(int(line.split()[1]), 0)
        followup = self.cli("swipe", target, "0", "0", "1", "1")
        self.assertEqual(followup.returncode, 0, followup.stderr)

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
