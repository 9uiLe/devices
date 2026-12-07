import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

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

    def test_default_capacity_and_empty_managed_inventory(self):
        report = self.output("capacity")
        self.assertEqual(Path(report.pop("settingsPath")).resolve(), self.settings)
        self.assertEqual(report, {
            "ios": {"used": 0, "limit": 4, "remaining": 4},
            "android": {"used": 0, "limit": 2, "remaining": 2},
        })
        self.assertEqual(self.output("list", "--json")["devices"], [])

    def test_zero_ios_capacity_refuses_provisioning(self):
        self.state.mkdir(parents=True)
        self.settings.write_text('{"iosSimulators":0,"androidInstances":2}')
        self.assertEqual(self.output("capacity")["ios"], {"used": 0, "limit": 0, "remaining": 0})
        self.rejected("add", "ios", "--name", "Capacity check", "--device-type", "no-such-device-type",
                      "--runtime", "com.apple.CoreSimulator.SimRuntime.iOS-0",
                      reason="iOS simulator capacity reached (0/0)")
        self.assertFalse((self.state / "ManagediOS.json").exists())

    def test_unmanaged_devices_cannot_be_used_or_claimed(self):
        for device in ("simulator:00000000-0000-0000-0000-000000000001", "android:emulator-5554"):
            with self.subTest(device=device):
                self.rejected("home", device, reason="is not managed by Devices")
                self.rejected("session", "start", "unmanaged", device, reason="was not found")
        self.assertEqual(self.output("session", "list"), [])


if __name__ == "__main__":
    unittest.main()
