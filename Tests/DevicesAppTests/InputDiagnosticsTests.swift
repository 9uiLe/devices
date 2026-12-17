import Foundation
import Testing
@testable import DevicesCore

struct InputDiagnosticsTests {
    @Test func simulatorRequiresRunningProcesses() {
        let system = "123\t0\tcom.apple.SpringBoard\n-\t0\tcom.apple.backboardd\n44 0 com.apple.backboardd.Other"
        let checks = InputDiagnostics.simulatorServices(system)
        #expect(checks["SpringBoard"] == true)
        #expect(checks["backboardd"] == false)
        #expect(InputDiagnostics.simulatorServices(system + "\n345 0 com.apple.backboardd").values.allSatisfy { $0 })
    }

    @Test func simulatorReportsSuccessfulChecksAfterAProbeFails() {
        let report = InputDiagnostics.simulatorChecks(includeScreen: true) { probe in
            switch probe {
            case .services: return ["SpringBoard": true, "backboardd": false]
            case .screen: throw DeviceError("Could not read screen state.")
            case .hid: return ["hidConnected": true]
            }
        }

        #expect(report.checks == ["SpringBoard": true, "backboardd": false, "hidConnected": true])
        #expect(report.error == "Could not read screen state.")
    }

    @Test func simulatorReportsFirstFailedProbeInCheckOrder() {
        let report = InputDiagnostics.simulatorChecks(includeScreen: true) { probe in
            switch probe {
            case .services: throw DeviceError("Could not read services.")
            case .screen: return ["unlocked": true, "screenAwake": true]
            case .hid: throw DeviceError("Could not connect HID.")
            }
        }

        #expect(report.checks == ["unlocked": true, "screenAwake": true, "hidConnected": false])
        #expect(report.error == "Could not read services.")
    }

    @Test func otherSimulatorRuntimesOmitScreenChecks() {
        let report = InputDiagnostics.simulatorChecks(includeScreen: false) { probe in
            switch probe {
            case .services: return ["SpringBoard": true, "backboardd": true]
            case .screen: throw DeviceError("Screen probe is unavailable.")
            case .hid: return ["hidConnected": true]
            }
        }

        #expect(report.checks == ["SpringBoard": true, "backboardd": true, "hidConnected": true])
        #expect(report.error == nil)
    }

    @Test func displayRecoveryRequiresAWorkingInputRouteAndAnUnlockedBlankScreen() {
        var checks = ["booted": true, "SpringBoard": true, "backboardd": true, "hidConnected": true,
                      "unlocked": true, "screenAwake": false]
        func canRecover() -> Bool {
            InputDiagnostics(deviceID: "simulator:test", route: "SimulatorKit HID", ready: false,
                             checks: checks, error: nil, developerDirectory: nil, runtime: SimulatorSlim.runtime)
                .canRecoverDisplay
        }
        #expect(canRecover())
        for key in ["booted", "SpringBoard", "backboardd", "hidConnected", "unlocked", "screenAwake"] {
            checks[key]?.toggle()
            #expect(!canRecover())
            checks[key]?.toggle()
        }
        checks["screenAwake"] = nil
        #expect(!canRecover())
    }

    @Test func androidRequiresActiveDispatchAndPrimaryFocus() {
        let ready = """
        1
          DispatchEnabled: true
          DispatchFrozen: false
          FocusedWindows:
            displayId=0, name='Test'
          Windows:
            displayId=0, name='Other'
        """
        #expect(InputDiagnostics.androidServices(ready).values.allSatisfy { $0 })
        for (source, replacement) in [
            ("1\n", "0\n"), ("Enabled: true", "Enabled: false"), ("Frozen: false", "Frozen: true"),
            ("displayId=0, name='Test'", "displayId=1, name='Secondary'"), ("FocusedWindows:", "FocusedApplications:"),
        ] {
            let sample = ready.replacingOccurrences(of: source, with: replacement)
            #expect(InputDiagnostics.androidServices(sample).values.contains(false))
        }
        #expect(InputDiagnostics.androidServices("").values.allSatisfy { !$0 })
    }

    @Test func shutdownCannotPassEvenWhenAnInputToolIsInstalled() throws {
        let device = Device(identifier: UUID().uuidString, name: "Test", platform: .simulator,
                            state: "Shutdown", isReady: false)
        let result = Devices.diagnose(device)
        #expect(!result.ready)
        #expect(result.summary.contains("Shutdown"))
        #expect(result.checks == ["booted": false])
    }

    @Test func stalledProbeIsReapedAndTheNextProbeSucceeds() throws {
        try Devices.withTemporaryDirectory { directory in
            let path = directory.appending(path: "child")
            let args = ["-c", #"echo $$ > "$1"; trap '' TERM; printf 'incomplete'; exec /bin/sleep 20"#,
                        "probe", path.path, "private input"]
            do {
                _ = try RustCore.call(.probe(executable: "/bin/sh", arguments: args))
                Issue.record("A partial response must fail.")
            } catch {
                #expect(error.localizedDescription.contains("timed out"))
                #expect(!error.localizedDescription.contains("private input"))
            }
            let value = try String(contentsOf: path, encoding: .utf8)
            let pid = try #require(pid_t(value.trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(kill(pid, 0) == -1 && errno == ESRCH)
            let data = try RustCore.call(.probe(executable: "/bin/echo", arguments: ["recovered"]))
            #expect(String(decoding: data, as: UTF8.self) == "recovered\n")
        }
    }
}
