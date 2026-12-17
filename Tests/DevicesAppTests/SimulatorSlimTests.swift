import Foundation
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
            "com.apple.PosterBoard",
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
        for label in ["com.apple.apsd", "com.apple.newsd", "com.apple.PosterBoard"] {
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

    @Test func wallpaperBuildAndPreferenceVerification() throws {
        #expect(SimulatorSlim.Wallpaper.supports("24A434"))
        #expect(!SimulatorSlim.Wallpaper.supports("24A435"))
        #expect(!SimulatorSlim.Wallpaper.supports(nil))
        try SimulatorSlim.Wallpaper.requireSupportedBuild("24A434")
        #expect(throws: DeviceError.self) { try SimulatorSlim.Wallpaper.requireSupportedBuild(nil) }
        #expect(throws: DeviceError.self) { try SimulatorSlim.Wallpaper.requireSupportedBuild("24A435") }
        try SimulatorSlim.Wallpaper.verify(["KEYNOTE_MODE": true])
        let invalidPreferences: [[String: Any]] = [[:], ["KEYNOTE_MODE": false], ["KEYNOTE_MODE": 1], ["KEYNOTE_MODE": "1"]]
        for invalid in invalidPreferences {
            #expect(throws: DeviceError.self) { try SimulatorSlim.Wallpaper.verify(invalid) }
        }
    }

    @Test func onlyOptedInRecordsOwnTheWallpaperPreference() throws {
        let decoder = JSONDecoder()
        func record(keeping: [String], reducesWallpaperWork: Bool? = nil) throws -> DeviceSession.Slim {
            var data: [String: Any] = ["simulatorID": "simulator:fixture", "keeping": keeping]
            data["reducesWallpaperWork"] = reducesWallpaperWork
            return try decoder.decode(DeviceSession.Slim.self, from: JSONSerialization.data(withJSONObject: data))
        }
        #expect(try !record(keeping: []).ownsWallpaperPreference)
        #expect(try !record(keeping: [], reducesWallpaperWork: false).ownsWallpaperPreference)
        #expect(try record(keeping: [], reducesWallpaperWork: true).ownsWallpaperPreference)
        #expect(try !record(keeping: ["wallpaper"], reducesWallpaperWork: true).ownsWallpaperPreference)
    }

    @Test func automaticCopyRetainsEveryServiceAndRequiresAnEligiblePreference() throws {
        let id = "simulator:fixture"
        #expect(DeviceSession.Slim.policy(for: id, keeping: nil, reduce: false) == nil)
        let copy = try #require(DeviceSession.Slim.policy(for: id, keeping: nil, reduce: true))
        #expect(!copy.ownsWallpaperPreference)
        #expect(copy.wallpaperSetupPending == true)
        let plan = SimulatorSlim.Plan(keeping: Set(copy.keeping))
        #expect(plan.unload.isEmpty)
        #expect(plan.required.isSuperset(of: SimulatorSlim.Group.allCases.flatMap(\.labels)))
        let explicit = try #require(DeviceSession.Slim.policy(for: id, keeping: [.wallpaper], reduce: true))
        #expect(!explicit.ownsWallpaperPreference)
        #expect(!SimulatorSlim.Plan(keeping: Set(explicit.keeping)).unload.isEmpty)
    }

    @Test func keepingEverythingNeverRequestsABootout() {
        let plan = SimulatorSlim.Plan(keeping: Set(SimulatorSlim.Group.allCases))
        #expect(plan.unload.isEmpty)
    }
}
