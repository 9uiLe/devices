import DevicesCore
import Foundation

let help = """
Usage: devices <command>

  list [--json]
  capacity
  avds
  avds prepare <template> [--full-hd]
  avds status <template> --json
  add <ios|android|both> [options]
  boot <device> [--no-wait|--measure]
  inspect <simulator> [--requires push,storekit,universal-links,icloud,widgets]
  shutdown <device>
  resume <android>
  session start [--slim [--keep siri,spotlight,health,home,weather,news,wallpaper]]
                [--full-hd] [--cold|--require-restore] [--name] <name> <device> [<device>]
  session preboot [--timeout seconds] [--launch bundle-id] <name> [simulator:auto|simulator:UDID]
  session cancel <session-id>
  session recover-display <session-id>
  session list
  session <wait|renew|release|close> <session-id>
  session auto-pause <session-id> <on|off>
  session e2e <session-id> [--record <canvas.mp4>] -- <command> [args...]
  session exec <session-id> -- <command> [args...]
  screenshot <device> <output.png>
  record <device> <seconds> <output.mp4>
  measure-mirror <device> <seconds>
  diagnose <device>
  describe <device>
  tap <device> <x> <y>
  tap <simulator> --label <label>
  tap <simulator> --id <identifier>
  swipe <device> <x1> <y1> <x2> <y2>
  home <device>
  type <device> <text>
  apps <device>
  install <device> <file.apk>
  launch <device> <app-id>
  open-url <device> <url>
  appearance <device> <light|dark>
  batch <home|light|dark> <device>...

Use the device ID from 'devices list'. Apple coordinates are in points.
Android coordinates are in pixels. Quote text, labels and URLs in your shell.
Each session accepts one iOS simulator, one Android emulator, or one of each.
Preboot reserves one stopped, unassigned iOS simulator. Run session wait to use it, or cancel to stop it.
With --launch, preboot opens an installed app before wait, even if the reservation is later cancelled.
Unused preboots stop after 30 seconds by default (1 to 60 seconds).
Use simulator:auto to reuse an unassigned managed simulator, preferring a booted one.
It never creates a simulator and cannot be combined with --slim.
Use avd:TEMPLATE@PORT to start an Android emulator with an isolated copy of the AVD.
Prepare a Quick Boot base with 'devices avds prepare <template>' while the source AVD is stopped.
Add --full-hd to prepare a separate Full HD base. Use 'avds status <template> --json' to check both.
The source AVD is kept intact. Preparation temporarily uses an Android capacity slot.
Session start reports cold fallback or unconfirmed restoration on stderr and in androidBoot.
Use --require-restore to fail unless Quick Boot is confirmed, or --cold to skip restoration.
Add --full-hd for 1080x1920 at 480 dpi. Both options require an avd: template.
If an explicit device ID is assigned, start requests a separate instance. Use the returned member IDs.
On iOS 27.0 build 24A434, a new conflict copy also limits wallpaper rendering after boot.
Run session wait to confirm setup. Close stops this copy and removes the temporary setting.
Use session recover-display only if diagnose reports unlocked=true and screenAwake=false.
With --slim, start creates a dedicated iOS 27.0 simulator using the source device type.
Use --keep to retain selected service groups. On iOS 27.0 build 24A434, slim reduces wallpaper
prewarming by default. Add wallpaper to --keep to retain it. Close shuts down the dedicated simulator.
Android sessions pause when hidden and unused, 60 seconds after release or lease expiry
and the last operation or display, whichever is later.
Devices resumes a paused session for use. Run 'devices resume <android>' before external adb,
or turn auto-pause off for the session.
Release ends the agent lease. Close frees the assigned devices and removes the session's AVD copy.
Run 'devices add --help' for device provisioning.
"""

struct CLIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func coordinate(_ value: String) throws -> Int {
    guard let number = Int(value), number >= 0 else {
        throw CLIError(message: "A coordinate must be a non-negative integer.")
    }
    return number
}

func printJSON(_ value: some Encodable) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    FileHandle.standardOutput.write(try encoder.encode(value))
    FileHandle.standardOutput.write(Data([0x0A]))
}

func run(_ arguments: [String]) async throws {
    guard let command = arguments.first, !["help", "--help", "-h"].contains(command) else {
        print(help)
        return
    }

    let values = Array(arguments.dropFirst())
    let scope = try ProcessInfo.processInfo.environment["DEVICES_SESSION_ID"].map { raw in
        guard let id = UUID(uuidString: raw) else { throw CLIError(message: "Invalid DEVICES_SESSION_ID.") }
        return try DeviceSessions.load(id)
    }
    if command == "list" {
        guard values.isEmpty || values == ["--json"] else {
            throw CLIError(message: "Usage: devices list [--json]")
        }
        var inventory = Devices.inventory()
        if let scope {
            inventory = Inventory(devices: inventory.devices.filter { device in
                scope.members.contains { $0.matches(device) }
            }, issues: inventory.issues)
        }
        if values == ["--json"] {
            try printJSON(inventory)
        } else {
            for device in inventory.devices {
                print([device.id, device.state, device.name].joined(separator: "\t"))
            }
            if inventory.devices.contains(where: { $0.state == "Paused" }) {
                printError("Paused Android emulators: run 'devices resume <device>' before external adb.")
            }
            for issue in inventory.issues {
                printError(issue)
            }
        }
        return
    }
    if command == "capacity" {
        guard values.isEmpty else { throw CLIError(message: "Usage: devices capacity") }
        try printJSON(DeviceCapacity.report())
        return
    }
    if command == "avds" {
        switch values.first {
        case nil:
            for name in try Devices.androidAVDs() { print(name) }
        case "prepare" where scope == nil && (values.count == 2 || (values.count == 3 && values[2] == "--full-hd")):
            try printJSON(Devices.prepareAndroidBootBase(values[1], fullHD: values.count == 3, progress: printError))
        case "status" where scope == nil && values.count == 3 && values[2] == "--json":
            try printJSON(Devices.androidBootBaseStatus(values[1]))
        default:
            throw CLIError(message: "Usage: devices avds | avds prepare <template> [--full-hd] | avds status <template> --json")
        }
        return
    }
    if let scope {
        if command == "session", values == ["list"] {
            try printJSON([scope])
            return
        }
        let targets = command == "batch" ? values.dropFirst() : values.prefix(1)
        guard command != "add", command != "session",
              targets.allSatisfy({ target in scope.members.contains { $0.id == target } }) else {
            throw CLIError(message: "This command is outside session \(scope.id). Run 'devices list' for assigned IDs.")
        }
    }
    if command == "inspect" {
        try await inspectSimulator(values)
        return
    }
    if command == "add" {
        try runAdd(values)
        return
    }
    if command == "batch" {
        try runBatch(values)
        return
    }

    if command == "session" {
        try runSession(values)
        return
    }
    let arities: [String: Int] = [
        "boot": 1, "screenshot": 2, "record": 3, "measure-mirror": 2, "diagnose": 1, "describe": 1, "tap": 3, "swipe": 5,
        "home": 1, "type": 2, "apps": 1, "install": 2, "launch": 2, "open-url": 2, "appearance": 2,
        "shutdown": 1, "resume": 1,
    ]
    let noWait = command == "boot" && values.count == 2 && values[1] == "--no-wait"
    let measure = command == "boot" && values.count == 2 && values[1] == "--measure"
    guard let arity = arities[command], values.count == arity || noWait || measure else {
        throw CLIError(message: "Invalid command or arguments. Run 'devices --help'.")
    }

    let device: Device
    if ["tap", "swipe", "home"].contains(command) {
        device = try Devices.operationTarget(values[0])
    } else {
        let inventory = Devices.inventory()
        guard let match = inventory.devices.first(where: { $0.id == values[0] }) else {
            let details = inventory.issues.isEmpty ? "" : "\n" + inventory.issues.joined(separator: "\n")
            throw CLIError(message: "Device '\(values[0])' was not found. Run 'devices list'.\(details)")
        }
        device = match
    }

    let androidUse: AndroidUse?
    switch command {
    case "diagnose", "boot", "measure-mirror", "resume", "shutdown":
        androidUse = nil
    default:
        androidUse = try Devices.beginAndroidUse(device, sessionID: scope?.id)
    }
    defer { withExtendedLifetime(androidUse) {} }

    switch command {
    case "boot":
        if measure { try measureBoot(device) } else { try Devices.boot(device, wait: !noWait) }
    case "shutdown":
        try Devices.shutdown(device)
    case "resume":
        ensureAndroidIdleWatcher(try DeviceSessions.resumeAndroid(device))
    case "screenshot":
        let destination = URL(filePath: values[1])
        guard destination.pathExtension.lowercased() == "png" else {
            throw CLIError(message: "The screenshot filename must end in .png.")
        }
        try Devices.screenshot(device).write(to: destination, options: .atomic)
        print(destination.path)
    case "record":
        guard let seconds = Int(values[1]) else {
            throw CLIError(message: "The recording length must be an integer number of seconds.")
        }
        let destination = URL(filePath: values[2])
        try Devices.record(device, seconds: seconds, to: destination)
        print(destination.path)
    case "measure-mirror":
        guard let seconds = Int(values[1]) else {
            throw CLIError(message: "The sample length must be an integer number of seconds.")
        }
        try printJSON(FrameMeasurement.capture(device, seconds: seconds))
    case "diagnose":
        let result = Devices.diagnose(device)
        try printJSON(result)
        if !result.ready { throw CLIError(message: result.summary) }
    case "describe":
        FileHandle.standardOutput.write(try Devices.describe(device))
    case "tap":
        if values[1] == "--id" {
            try Devices.tapID(device, identifier: values[2])
        } else if values[1] == "--label" {
            try Devices.tapLabel(device, label: values[2])
        } else {
            try Devices.tap(device, x: coordinate(values[1]), y: coordinate(values[2]))
        }
    case "swipe":
        try Devices.swipe(
            device, fromX: coordinate(values[1]), fromY: coordinate(values[2]),
            toX: coordinate(values[3]), toY: coordinate(values[4])
        )
    case "home":
        try Devices.home(device)
    case "type":
        try Devices.type(device, text: values[1])
    case "apps":
        try printJSON(Devices.installedApps(device))
    case "install":
        try Devices.installAPK(device, from: URL(filePath: values[1]))
    case "launch":
        try Devices.launch(device, bundleID: values[1])
    case "open-url":
        guard let url = URL(string: values[1]), url.scheme != nil else {
            throw CLIError(message: "Provide a URL with a scheme, such as https://.")
        }
        try Devices.openURL(device, url: url)
    case "appearance":
        guard ["light", "dark"].contains(values[1]) else {
            throw CLIError(message: "Choose light or dark.")
        }
        try Devices.appearance(device, dark: values[1] == "dark")
    default:
        throw CLIError(message: "Unknown command.")
    }
}

func runBatch(_ arguments: [String]) throws {
    guard let name = arguments.first, arguments.count > 1 else {
        throw CLIError(message: "Usage: devices batch <home|light|dark> <device>...")
    }
    let action: DeviceAction
    switch name {
    case "home": action = .home
    case "light": action = .appearance(dark: false)
    case "dark": action = .appearance(dark: true)
    default: throw CLIError(message: "Choose home, light or dark.")
    }
    let inventory = Devices.inventory()
    let members = arguments.dropFirst().map { id in
        inventory.devices.first(where: { $0.id == id }).map(GroupMember.init(device:))
            ?? GroupMember(id: id, name: id)
    }
    let receipts = try Devices.execute(action, members: members, inventory: inventory)
    try printJSON(receipts)
    if receipts.contains(where: { receipt in
        switch receipt.outcome {
        case .completed: false
        case .failed, .unavailable: true
        }
    }) {
        throw CLIError(message: "One or more device operations did not complete. See the receipts.")
    }
}

do {
    try await run(Array(CommandLine.arguments.dropFirst()))
} catch {
    printError("devices: \(error.localizedDescription)")
    exit(EXIT_FAILURE)
}
