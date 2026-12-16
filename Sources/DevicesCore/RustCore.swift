import Foundation
import RustDevicesBridge

public struct GroupMember: Codable, Hashable, Identifiable, Sendable {
    public let id: Device.ID
    public let name: String

    public init(device: Device) {
        self.init(id: device.id, name: device.name)
    }

    public init(id: Device.ID, name: String) {
        self.id = id
        self.name = name
    }

    public var platform: Device.Platform? {
        guard let separator = id.firstIndex(of: ":") else { return nil }
        return Device.Platform(rawValue: String(id[..<separator]))
    }

    public func matches(_ device: Device) -> Bool {
        id == device.id && (device.platform == .simulator || name == device.name)
    }
}

public struct DeviceGroup: Codable, Hashable, Sendable {
    public let name: String
    public let members: [GroupMember]

    public static func create(name: String, members: [GroupMember]) throws -> Self {
        try RustCore.decode(.createGroup(name: name, members: members))
    }
}

public enum DeviceAction: Codable, Sendable {
    case home
    case appearance(dark: Bool)
    case tap(x: UInt32, y: UInt32)
    case swipe(x: UInt32, y: UInt32, endX: UInt32, endY: UInt32)
}

public struct OperationReceipt: Codable, Sendable {
    public enum Outcome: Codable, Sendable {
        case completed
        case unavailable(reason: String)
        case failed(reason: String)
    }

    public let member: GroupMember
    public let outcome: Outcome
    public let startedAfterMs: Double?
    public let finishedAfterMs: Double?
}

enum RustCore {
    struct Job: Encodable {
        let member: GroupMember
        let device: Device?
        let action: DeviceAction
    }

    enum Request: Encodable {
        case run(executable: String, arguments: [String])
        case axe(executable: String, arguments: [String], inputBytes: Int?)
        case spawn(executable: String, arguments: [String], log: String, avdHome: String?)
        case inventory(adb: String?, simulators: Set<String>, emulators: [String: ManagedDevices.AndroidInstance], reuseAndroidReadiness: Bool)
        case createGroup(name: String, members: [GroupMember])
        case execute(jobs: [Job], adb: String?, axe: String?)
    }

    static func decode<T: Decodable>(_ request: Request) throws -> T {
        try JSONDecoder().decode(T.self, from: call(request))
    }

    static func call(_ request: Request) throws -> Data {
        let input = try JSONEncoder().encode(request)
        let buffer = input.withUnsafeBytes { bytes in
            devices_core_call(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        if buffer.failed != 0 {
            defer { devices_core_free(buffer) }
            let bytes = UnsafeBufferPointer(start: buffer.data, count: buffer.length)
            throw DeviceError(String(decoding: bytes, as: UTF8.self))
        }
        guard let pointer = buffer.data, buffer.length > 0 else {
            devices_core_free(buffer)
            return Data()
        }
        return Data(bytesNoCopy: pointer, count: buffer.length, deallocator: .custom { bytes, count in
            var allocation = DevicesBuffer()
            allocation.data = bytes.assumingMemoryBound(to: UInt8.self)
            allocation.length = count
            devices_core_free(allocation)
        })
    }
}
