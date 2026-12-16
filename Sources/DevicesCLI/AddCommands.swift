import DevicesCore
import Foundation

private let addHelp = """
Usage: devices add ios --name <name> (--device-type <type> --runtime <ios-runtime> | --clone <simulator>)
       devices add android --avd <template> --port <port> [--cold] [--full-hd]
       devices add both --name <name> (--device-type <type> --runtime <ios-runtime> | --clone <simulator>)
                       --avd <template> --port <port> [--cold] [--full-hd]

Use --full-hd for a 1080x1920, 480 dpi Android instance without editing the AVD.
Waits for the selected devices to boot and returns their IDs as JSON.
"""

private struct AddRequest {
    enum IOSSource {
        case create(type: String, runtime: String)
        case clone(Device)
    }

    struct AndroidTarget {
        let id: Device.ID
        let avd: String
        let cold: Bool
        let fullHD: Bool
    }

    let ios: (name: String, source: IOSSource)?
    let android: AndroidTarget?

    init(_ arguments: [String]) throws {
        guard let mode = arguments.first, ["ios", "android", "both"].contains(mode) else {
            throw CLIError(message: addHelp)
        }
        var allowed: Set<String> = []
        if mode != "android" { allowed.formUnion(["--name", "--device-type", "--runtime", "--clone"]) }
        if mode != "ios" { allowed.formUnion(["--avd", "--port", "--cold", "--full-hd"]) }
        var options: [String: String] = [:]
        var remaining = arguments.dropFirst().makeIterator()
        while let option = remaining.next() {
            guard allowed.contains(option), options[option] == nil else {
                throw CLIError(message: "Unexpected or repeated option '\(option)'. Run 'devices add --help'.")
            }
            if option == "--cold" || option == "--full-hd" {
                options[option] = ""
            } else {
                guard let value = remaining.next(), !value.isEmpty, !value.hasPrefix("-") else {
                    throw CLIError(message: "Provide a value for '\(option)'. Run 'devices add --help'.")
                }
                options[option] = value
            }
        }

        if mode == "android" {
            ios = nil
        } else {
            guard let name = options["--name"], !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CLIError(message: "An iOS simulator name is required. Use '--name <name>'.")
            }
            switch (options["--device-type"], options["--runtime"], options["--clone"]) {
            case (let type?, let runtime?, nil):
                ios = (name, .create(type: type, runtime: runtime))
            case (nil, nil, let source?):
                let device = try Devices.operationTarget(source)
                guard device.platform == .simulator else {
                    throw CLIError(message: "Select an iOS simulator from 'devices list' for '--clone'.")
                }
                ios = (name, .clone(device))
            default:
                throw CLIError(message: "Use '--device-type <type> --runtime <ios-runtime>' or '--clone <simulator>'.")
            }
        }

        if mode == "ios" {
            android = nil
        } else {
            guard let template = options["--avd"], let port = options["--port"].flatMap(Int.init),
                  (5554...5682).contains(port), port.isMultiple(of: 2) else {
                throw CLIError(message: "Use '--avd <template> --port <port>' with an even port from 5554 to 5682.")
            }
            android = AndroidTarget(id: "android:emulator-\(port)", avd: template,
                                    cold: options["--cold"] != nil, fullHD: options["--full-hd"] != nil)
        }
    }
}

private struct AddedDevices: Encodable {
    var ios: Device.ID?
    var android: Device.ID?
}

func runAdd(_ arguments: [String]) throws {
    if arguments == ["--help"] || arguments == ["-h"]
        || (arguments.count == 2 && ["ios", "android", "both"].contains(arguments[0]) && ["--help", "-h"].contains(arguments[1])) {
        print(addHelp)
        return
    }
    let request = try AddRequest(arguments)
    var added = AddedDevices()
    do {
        if let android = request.android {
            try Devices.bootAndroid(id: android.id, avd: android.avd, cold: android.cold, fullHD: android.fullHD)
            added.android = android.id
        }
        if let ios = request.ios {
            let id: Device.ID
            switch ios.source {
            case .create(let type, let runtime):
                id = try Devices.createSimulator(name: ios.name, type: type, runtime: runtime)
            case .clone(let device):
                id = try Devices.cloneSimulator(device, name: ios.name)
            }
            added.ios = id
            try Devices.boot(Devices.operationTarget(id))
        }
        if let id = added.android { try Devices.waitForAndroidBoot(id) }
    } catch {
        // Report the devices that are already registered so a retry can reuse them.
        if added.ios != nil || added.android != nil { try printJSON(added) }
        throw error
    }
    try printJSON(added)
}
