import Testing
@testable import DevicesCore

struct SimulatorInspectionTests {
    @Test func recognizesOnDemandJobsAndDistinguishesMissingFromDisabled() throws {
        let jobs = """
        PID Status Label
        - 0 com.apple.apsd
        100 0 com.apple.cloudd
        200 0 com.apple.storekitd
        """
        let overrides = """
        disabled services = {
            "com.apple.apsd" => enabled
            "com.apple.cloudd" => disabled
            "com.apple.liveactivitiesd" => disabled
        }
        """
        let checks = try SimulatorInspection.serviceChecks(jobs: jobs, overrides: overrides)
        #expect(checks["push"]?.passes == true)
        #expect(checks["icloud"]?.disabled == ["com.apple.cloudd"])
        #expect(checks["icloud"]?.registered == [])
        #expect(checks["storekit"]?.passes == false)
        #expect(checks["widgets"]?.unverified == ["com.apple.chronod"])
        #expect(checks["widgets"]?.disabled == ["com.apple.liveactivitiesd"])
        #expect(checks["universal-links"]?.passes == false)
    }

    @Test func rejectsUnknownServiceOutput() {
        #expect(throws: (any Error).self) {
            try SimulatorInspection.serviceChecks(jobs: "PID Status Label", overrides: "unavailable")
        }
        #expect(throws: (any Error).self) {
            try SimulatorInspection.serviceChecks(jobs: "", overrides: "disabled services = {}")
        }
    }
}
