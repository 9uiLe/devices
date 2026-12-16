import Darwin
import DevicesCore
import Foundation
import os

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
    case "exec", "e2e":
        guard arguments.count >= 4, arguments[2] == "--" else {
            throw CLIError(message: "Use 'devices session \(arguments[0]) <session-id> -- <command> [args...]'.")
        }
        guard let id = UUID(uuidString: arguments[1]), !arguments[3].hasPrefix("-"), !arguments[3].contains("=") else {
            throw CLIError(message: "Enter a session ID and a command to run.")
        }
        let e2e = arguments[0] == "e2e"
        let status = try withSessionCommandSignals(e2e: e2e) { signals in
            let run: (DeviceSession) throws -> Int32 = { session in
                try runSessionCommand(Array(arguments.dropFirst(3)), session: session, signals: signals, e2e: e2e)
            }
            if !e2e { return try DeviceSessions.withAgent(id, run) }
            do {
                return try DeviceSessions.withE2E(id, isCancelled: {
                    signals.withLock { $0.received != nil }
                }, run)
            } catch is CancellationError {
                return signals.withLock { ($0.received ?? SIGINT) + 128 }
            }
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

private struct CommandSignals: Sendable {
    var target: pid_t?
    var received: Int32?
}

private func withSessionCommandSignals(
    e2e: Bool, _ operation: (OSAllocatedUnfairLock<CommandSignals>) throws -> Int32
) rethrows -> Int32 {
    let signals = OSAllocatedUnfairLock(initialState: CommandSignals())
    let queue = DispatchQueue(label: "devices.session.signals")
    let sources = [SIGINT, SIGTERM, SIGHUP].map { number in
        // A caught signal is reset to its default disposition when the child executes.
        let previous = signal(number) { _ in }
        let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
        source.setEventHandler {
            signals.withLock { state in
                state.received = state.received ?? number
                if let target = state.target {
                    _ = kill(target, number)
                    if e2e {
                        queue.asyncAfter(deadline: .now() + .seconds(3)) {
                            signals.withLock { state in
                                if state.target == target { _ = kill(target, SIGKILL) }
                            }
                        }
                    }
                }
            }
        }
        source.resume()
        return (number, previous, source)
    }
    defer {
        for (number, previous, source) in sources {
            source.cancel()
            signal(number, previous)
        }
    }
    return try operation(signals)
}

private func runSessionCommand(
    _ arguments: [String], session: DeviceSession, signals: OSAllocatedUnfairLock<CommandSignals>, e2e: Bool
) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/env")
    process.arguments = arguments
    var environment = ProcessInfo.processInfo.environment
    environment["DEVICES_SESSION_ID"] = session.id.uuidString
    environment["DEVICES_IOS_ID"] = session.members.first { $0.platform == .simulator }?.id
    let android = session.members.first { $0.platform == .android }?.id
    environment["DEVICES_ANDROID_ID"] = android
    environment["ANDROID_SERIAL"] = android.map { String($0.dropFirst("android:".count)) }
    process.environment = environment
    if let signal = try signals.withLock({ state -> Int32? in
        if let signal = state.received { return signal }
        try process.run()
        let pid = process.processIdentifier
        state.target = e2e && getpgid(pid) == pid ? -pid : pid
        return nil
    }) {
        return signal + 128
    }
    process.waitUntilExit()
    let received = signals.withLock { state in
        if e2e, state.received != nil, let target = state.target, target < 0 {
            // A shell can exit on cancellation while a descendant still holds the terminal.
            _ = kill(target, SIGKILL)
        }
        state.target = nil
        return state.received
    }
    if e2e, let received { return received + 128 }
    return process.terminationReason == .uncaughtSignal ? process.terminationStatus + 128 : process.terminationStatus
}
