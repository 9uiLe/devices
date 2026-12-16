import DevicesCore
import Foundation

func inspectSimulator(_ arguments: [String]) async throws {
    guard let target = arguments.first, arguments.count == 1 ||
            (arguments.count == 3 && arguments[1] == "--requires") else {
        throw CLIError(message: "Usage: devices inspect <simulator> [--requires push,storekit,universal-links,icloud,widgets]")
    }
    guard target.hasPrefix("simulator:") else { throw CLIError(message: "Choose an iOS simulator.") }
    var required: Set<SimulatorInspection.Feature> = []
    if arguments.count == 3 {
        for name in arguments[2].split(separator: ",", omittingEmptySubsequences: false) {
            guard let feature = SimulatorInspection.Feature(rawValue: String(name)) else {
                throw CLIError(message: "Unknown simulator feature '\(name)'. See 'devices --help'.")
            }
            required.insert(feature)
        }
    }
    let report = try await SimulatorInspection.capture(Devices.operationTarget(target), requiring: required)
    try printJSON(report)
    if !report.unmetRequirements.isEmpty {
        throw CLIError(message: "Disabled or unverified services for: " + report.unmetRequirements.joined(separator: ", "))
    }
}

func measureBoot(_ device: Device) throws {
    struct Measurement: Encodable {
        let device: String
        let initialState: String
        let bootStatusSeconds: Double
    }
    let start = ProcessInfo.processInfo.systemUptime
    try Devices.boot(device)
    try printJSON(Measurement(device: device.id, initialState: device.state,
                              bootStatusSeconds: ProcessInfo.processInfo.systemUptime - start))
}
