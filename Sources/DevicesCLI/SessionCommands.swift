import Darwin
import DevicesCore
import Foundation

func runSession(_ arguments: [String]) throws {
    switch arguments.first {
    case "start":
        var values = arguments.dropFirst()
        var slim = false
        var androidFullHD = false
        var androidCold = false
        var keeping: Set<SimulatorSlim.Group>?
        while let option = values.first, option.hasPrefix("--"), option != "--name" {
            values = values.dropFirst()
            switch option {
            case "--slim" where !slim:
                slim = true
            case "--full-hd" where !androidFullHD:
                androidFullHD = true
            case "--cold" where !androidCold:
                androidCold = true
            case "--keep" where keeping == nil:
                guard let list = values.first, !list.hasPrefix("--") else {
                    throw CLIError(message: "Provide a comma-separated list of groups after --keep.")
                }
                values = values.dropFirst()
                let known = SimulatorSlim.Group.allCases.map(\.rawValue).joined(separator: ", ")
                keeping = Set(try list.split(separator: ",", omittingEmptySubsequences: false).map { name in
                    guard let group = SimulatorSlim.Group(rawValue: String(name)) else {
                        throw CLIError(message: "Unknown slim group '\(name)'. Available groups: \(known).")
                    }
                    return group
                })
            default:
                throw CLIError(message: "Unexpected session start option '\(option)'.")
            }
        }
        if keeping != nil, !slim { throw CLIError(message: "--keep requires --slim.") }
        let hasNameFlag = values.first == "--name"
        if hasNameFlag { values = values.dropFirst() }
        let missingName = CLIError(message: "A session name is required. Use 'devices session start <name> <device> [<device>]'.")
        guard let name = values.first?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            throw missingName
        }
        if !hasNameFlag, let separator = name.firstIndex(of: ":") {
            let prefix = String(name[..<separator])
            if prefix == "avd" || Device.Platform(rawValue: prefix) != nil { throw missingName }
        }
        let targets = Array(values.dropFirst())
        guard !targets.isEmpty else {
            throw CLIError(message: "Specify one device or one of each platform after the session name.")
        }
        let session = try DeviceSessions.start(
            name: name, targets: targets, slimKeeping: slim ? keeping ?? [] : nil,
            androidFullHD: androidFullHD, androidCold: androidCold
        )
        try printJSON(session)
        if case .failed(let errors) = session.startup { throw CLIError(message: errors.joined(separator: "\n")) }
    case "list" where arguments.count == 1:
        try printJSON(DeviceSessions.list())
    case "wait" where arguments.count == 2:
        guard let id = UUID(uuidString: arguments[1]) else { throw CLIError(message: "Provide a session ID.") }
        try printJSON(DeviceSessions.waitUntilReady(id))
    case "exec" where arguments.count >= 4 && arguments[2] == "--":
        guard let id = UUID(uuidString: arguments[1]), !arguments[3].hasPrefix("-"), !arguments[3].contains("=") else {
            throw CLIError(message: "Enter a session ID and a command to run.")
        }
        let status = try DeviceSessions.withAgent(id) { session in
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/env")
            process.arguments = Array(arguments.dropFirst(3))
            var environment = ProcessInfo.processInfo.environment
            environment["DEVICES_SESSION_ID"] = id.uuidString
            environment["DEVICES_IOS_ID"] = session.members.first { $0.platform == .simulator }?.id
            let android = session.members.first { $0.platform == .android }?.id
            environment["DEVICES_ANDROID_ID"] = android
            environment["ANDROID_SERIAL"] = android.map { String($0.dropFirst("android:".count)) }
            process.environment = environment
            try process.run()
            let pid = process.processIdentifier
            let signals = [SIGINT, SIGTERM, SIGHUP].map { number in
                signal(number, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
                source.setEventHandler { _ = kill(pid, number) }
                source.resume()
                return source
            }
            defer { signals.forEach { $0.cancel() } }
            process.waitUntilExit()
            return process.terminationReason == .uncaughtSignal ? process.terminationStatus + 128 : process.terminationStatus
        }
        exit(status)
    case "renew", "release", "close":
        guard arguments.count == 2, let id = UUID(uuidString: arguments[1]) else {
            throw CLIError(message: "Provide a session ID from 'devices session list'.")
        }
        switch arguments[0] {
        case "renew": try printJSON(DeviceSessions.renew(id))
        case "release": try printJSON(DeviceSessions.release(id))
        default: try printJSON(DeviceSessions.closeSession(id))
        }
    default:
        throw CLIError(message: "Run 'devices --help' for session commands.")
    }
}
