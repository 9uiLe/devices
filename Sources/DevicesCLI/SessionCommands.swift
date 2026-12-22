import Darwin
import DevicesCore
import DevicesVideo
import Foundation
import os

private func startWatcher(_ command: String, _ id: UUID) throws {
    let watcher = Process()
    watcher.executableURL = Bundle.main.executableURL
    watcher.arguments = ["session", command, id.uuidString]
    watcher.standardInput = FileHandle.nullDevice
    watcher.standardOutput = FileHandle.nullDevice
    watcher.standardError = FileHandle.nullDevice
    try watcher.run()
}

func ensureAndroidIdleWatcher(_ session: DeviceSession) {
    guard session.watchesAndroidIdle else { return }
    do { try startWatcher("_watch-android-idle", session.id) }
    catch { printError("Android auto-pause watcher could not start: \(error.localizedDescription)") }
}

func runSession(_ arguments: [String]) throws {
    switch arguments.first {
    case "preboot":
        var values = arguments.dropFirst()
        var timeout: Int?
        var launch: String?
        let usage = "Usage: devices session preboot [--timeout seconds] [--launch bundle-id] <name> [simulator:auto|simulator:UDID]"
        while let option = values.first, option.hasPrefix("--") {
            guard let value = values.dropFirst().first, !value.hasPrefix("--") else { throw CLIError(message: usage) }
            switch option {
            case "--timeout" where timeout == nil:
                guard let seconds = Int(value) else { throw CLIError(message: "Provide a preboot timeout in seconds.") }
                timeout = seconds
            case "--launch" where launch == nil:
                launch = value
            default:
                throw CLIError(message: usage)
            }
            values = values.dropFirst(2)
        }
        guard let name = values.first, values.count <= 2, values.last?.hasPrefix("--") == false else {
            throw CLIError(message: usage)
        }
        try withPrebootSignals { signals in
            let session = try DeviceSessions.preboot(name: name, target: values.dropFirst().first ?? "simulator:auto",
                                                     timeout: timeout ?? 30, launch: launch) { id in
                try startWatcher("_watch-preboot", id)
            }
            if signals.withLock({ $0.received != nil }) {
                _ = try DeviceSessions.cancelPreboot(session.id)
                throw CancellationError()
            }
            try printJSON(session)
        }
    case "_watch-preboot" where arguments.count == 2:
        guard let id = UUID(uuidString: arguments[1]) else { throw CLIError(message: "Invalid reservation.") }
        try DeviceSessions.supervisePreboot(id)
    case "_watch-android-idle" where arguments.count == 2:
        guard let id = UUID(uuidString: arguments[1]) else { throw CLIError(message: "Invalid session.") }
        try DeviceSessions.superviseAndroidIdle(id)
    case "_watch-wallpaper" where arguments.count == 2:
        guard let id = UUID(uuidString: arguments[1]) else { throw CLIError(message: "Invalid session.") }
        try DeviceSessions.finishWallpaperSetup(id)
    case "start":
        var values = arguments.dropFirst()
        var slim = false
        var androidFullHD = false
        var androidCold = false
        var androidRequireRestore = false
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
            case "--require-restore" where !androidRequireRestore:
                androidRequireRestore = true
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
            androidFullHD: androidFullHD, androidCold: androidCold, androidRequireRestore: androidRequireRestore
        )
        if session.startup == .submitted, session.slim?.wallpaperSetupPending == true {
            do { try startWatcher("_watch-wallpaper", session.id) }
            catch { try DeviceSessions.finishWallpaperSetup(session.id) }
        }
        ensureAndroidIdleWatcher(session)
        try printJSON(session)
        if let boot = session.androidBoot, let reason = boot.reason,
           boot.outcome == .coldFallback || boot.outcome == .unknown {
            printError(boot.outcome == .coldFallback ? "Android cold boot: \(reason)" : "Android boot: \(reason)")
        }
        if case .failed(let errors) = session.startup { throw CLIError(message: errors.joined(separator: "\n")) }
    case "list" where arguments.count == 1:
        try DeviceSessions.reapExpiredPreboots()
        try printJSON(DeviceSessions.list())
    case "recover-display" where arguments.count == 2:
        guard let id = UUID(uuidString: arguments[1]) else { throw CLIError(message: "Provide a session ID.") }
        try printJSON(DeviceSessions.recoverDisplay(id))
    case "wait" where arguments.count == 2:
        guard let id = UUID(uuidString: arguments[1]) else { throw CLIError(message: "Provide a session ID.") }
        if try DeviceSessions.load(id).preboot != nil {
            try withPrebootSignals { signals in
                try printJSON(DeviceSessions.waitUntilReady(id) { signals.withLock { $0.received != nil } })
            }
        } else {
            let session = try DeviceSessions.waitUntilReady(id)
            ensureAndroidIdleWatcher(session)
            try printJSON(session)
        }
    case "auto-pause" where arguments.count == 3:
        guard let id = UUID(uuidString: arguments[1]), ["on", "off"].contains(arguments[2]) else {
            throw CLIError(message: "Usage: devices session auto-pause <session-id> <on|off>")
        }
        let session = try DeviceSessions.setAndroidAutoPause(id, enabled: arguments[2] == "on")
        ensureAndroidIdleWatcher(session)
        try printJSON(session)
    case "exec", "e2e":
        let e2e = arguments[0] == "e2e"
        let record = e2e && arguments.count >= 4 && arguments[2] == "--record"
        let separator = record ? 4 : 2
        guard arguments.count > separator + 1, arguments[separator] == "--" else {
            let option = e2e ? " [--record <canvas.mp4>]" : ""
            throw CLIError(message: "Use 'devices session \(arguments[0]) <session-id>\(option) -- <command> [args...]'.")
        }
        let command = Array(arguments.dropFirst(separator + 1))
        guard let id = UUID(uuidString: arguments[1]), !command[0].hasPrefix("-"), !command[0].contains("=") else {
            throw CLIError(message: "Enter a session ID and a command to run.")
        }
        ensureAndroidIdleWatcher(try DeviceSessions.load(id))
        let status = try withSessionCommandSignals(e2e: e2e) { signals in
            let run: (DeviceSession) throws -> Int32 = { session in
                func launch() throws -> Int32 {
                    try runSessionCommand(command, session: session, signals: signals, e2e: e2e)
                }
                guard record else { return try launch() }
                return try CanvasRecording.record(session: session, to: URL(filePath: arguments[3]), cancelled: {
                    signals.withLock { $0.received != nil }
                }, run: launch)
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
    case "renew", "release", "close", "cancel":
        guard arguments.count == 2, let id = UUID(uuidString: arguments[1]) else {
            throw CLIError(message: "Provide a session ID from 'devices session list'.")
        }
        switch arguments[0] {
        case "cancel": try printJSON(DeviceSessions.cancelPreboot(id))
        case "renew", "release":
            let session = arguments[0] == "renew" ? try DeviceSessions.renew(id) : try DeviceSessions.release(id)
            ensureAndroidIdleWatcher(session)
            try printJSON(session)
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

private func withPrebootSignals(_ operation: (OSAllocatedUnfairLock<CommandSignals>) throws -> Void) throws {
    let status = try withSessionCommandSignals(e2e: false) { signals in
        do {
            try operation(signals)
            return 0
        } catch is CancellationError {
            return signals.withLock { ($0.received ?? SIGINT) + 128 }
        }
    }
    if status != 0 { exit(status) }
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
    let syncDirectory = FileManager.default.temporaryDirectory.appending(path: "devices-e2e-" + UUID().uuidString)
    if e2e {
        try FileManager.default.createDirectory(at: syncDirectory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        environment["DEVICES_E2E_SYNC"] = syncDirectory.path
    }
    defer { if e2e { try? FileManager.default.removeItem(at: syncDirectory) } }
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
