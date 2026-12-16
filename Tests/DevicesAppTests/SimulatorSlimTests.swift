import Testing
@testable import DevicesCore

struct SimulatorSlimTests {
    private func services(_ enabled: Set<String>, disabled: String? = nil) throws -> SimulatorInspection.Services {
        let jobs = ["PID Status Label"] + enabled.sorted().map { "- 0 " + $0 }
        let overrides = disabled.map { "disabled services = {\n\"\($0)\" => disabled\n}" }
            ?? "\tdisabled services = (no disabled services)\n"
        return try SimulatorInspection.Services(jobs: jobs.joined(separator: "\n"), overrides: overrides)
    }

    @Test func keepsAllFiveFeaturesAndSelectedGroups() throws {
        let plan = SimulatorSlim.Plan(keeping: [.health, .weather])
        let protected: Set<String> = [
            "com.apple.apsd", "com.apple.storekitd", "com.apple.itunesstored", "com.apple.amsaccountsd",
            "com.apple.swcd", "com.apple.cloudd", "com.apple.chronod", "com.apple.liveactivitiesd",
            "com.apple.healthd", "com.apple.fitcore", "com.apple.fitnesscoachingd", "com.apple.weatherd",
        ]
        #expect(plan.required == protected)
        #expect(plan.unload.contains("com.apple.assistantd"))
        #expect(plan.unload.contains("com.apple.homed"))
        #expect(protected.isDisjoint(with: plan.unload))
        try plan.verify(services(protected.union(plan.unload)), applied: false)
        try plan.verify(services(protected), applied: true)
    }

    @Test func refusesMissingOrDisabledRequirementsAndIncompleteRemoval() throws {
        let plan = SimulatorSlim.Plan(keeping: [.news])
        let all = plan.required.union(plan.unload)
        for label in ["com.apple.apsd", "com.apple.newsd"] {
            #expect(throws: DeviceError.self) {
                try plan.verify(services(all, disabled: label), applied: false)
            }
            #expect(throws: DeviceError.self) {
                try plan.verify(services(plan.required.subtracting([label])), applied: true)
            }
        }
        #expect(throws: DeviceError.self) {
            try plan.verify(services(all), applied: true)
        }
        #expect(throws: DeviceError.self) {
            try plan.verify(services(plan.required, disabled: "com.apple.homed"), applied: true)
        }
    }

    @Test func keepingEverythingNeverRequestsABootout() {
        let plan = SimulatorSlim.Plan(keeping: Set(SimulatorSlim.Group.allCases))
        #expect(plan.unload.isEmpty)
    }
}
