import Darwin
import Foundation

enum ManagedDevices {
    struct AndroidInstance: Codable {
        let pid: Int32
        let startSeconds: UInt64
        let startMicroseconds: UInt64
        let avd: String
        var ready = false
        var fullHD: Bool?
        var sessionID: UUID?
        var preparingSnapshot: Bool?

        init(pid: Int32, avd: String) throws {
            guard let process = Self.process(pid) else { throw DeviceError("The Android emulator already exited.") }
            self.pid = pid
            startSeconds = process.pbi_start_tvsec
            startMicroseconds = process.pbi_start_tvusec
            self.avd = avd
        }

        var isRunning: Bool {
            guard let process = Self.process(pid) else { return false }
            return process.pbi_start_tvsec == startSeconds && process.pbi_start_tvusec == startMicroseconds
        }

        func ownsConsole(_ serial: String, clientPort: UInt16? = nil) -> Bool {
            guard let port = UInt16(serial.dropFirst("emulator-".count)) else { return false }
            return ownsSocket(port: port, clientPort: clientPort)
        }

        func ownsSocket(port: UInt16, clientPort: UInt16? = nil) -> Bool {
            let stride = MemoryLayout<proc_fdinfo>.stride
            let requiredBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard requiredBytes > 0 else { return false }
            var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(requiredBytes) / stride + 16)
            let bytes = descriptors.withUnsafeMutableBytes { buffer in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
            }
            guard bytes > 0 else { return false }
            let socketSize = Int32(MemoryLayout<socket_fdinfo>.stride)
            return descriptors.prefix(Int(bytes) / stride).contains { descriptor in
                guard descriptor.proc_fdtype == PROX_FDTYPE_SOCKET else { return false }
                var info = socket_fdinfo()
                guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, socketSize) == socketSize,
                      Int(info.psi.soi_kind) == SOCKINFO_TCP else { return false }
                let tcp = info.psi.soi_proto.pri_tcp
                guard UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)) == port else { return false }
                guard let clientPort else { return tcp.tcpsi_state == TSI_S_LISTEN }
                return tcp.tcpsi_state == TSI_S_ESTABLISHED
                    && UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_fport)) == clientPort
            } && isRunning
        }

        private static func process(_ pid: Int32) -> proc_bsdinfo? {
            guard pid > 0 else { return nil }
            var process = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &process, size) == size,
                  process.pbi_uid == getuid(), process.pbi_status != SZOMB else { return nil }
            return process
        }
    }

    static var directory: URL {
        URL.applicationSupportDirectory.appending(path: "Devices", directoryHint: .isDirectory)
    }

    static func simulators() throws -> Set<UUID> {
        try load("ManagediOS.json", default: [])
    }

    static func registerSimulator(_ id: UUID) throws {
        var ids = try simulators()
        ids.insert(id)
        try save(ids, as: "ManagediOS.json")
    }

    static func runningEmulators() throws -> [String: AndroidInstance] {
        let instances: [String: AndroidInstance] = try load("ManagedAndroid.json", default: [:])
        return instances.filter { $0.value.isRunning }
    }

    static func connectedEmulators() throws -> [String: AndroidInstance] {
        try runningEmulators().filter { $0.value.preparingSnapshot != true && $0.value.ready && $0.value.ownsConsole($0.key) }
    }

    static func saveEmulator(_ instance: AndroidInstance, serial: String) throws {
        var instances = try runningEmulators()
        instances[serial] = instance
        try save(instances, as: "ManagedAndroid.json")
    }

    static func require(_ device: Device) throws {
        let managed: Bool
        switch device.platform {
        case .simulator:
            let ids = try simulators()
            managed = UUID(uuidString: device.identifier).map(ids.contains) ?? false
        case .android:
            let instance = try runningEmulators()[device.identifier]
            managed = instance?.preparingSnapshot != true && instance?.ready == true && instance?.ownsConsole(device.identifier) == true
        }
        guard managed else { throw DeviceError("Device '\(device.id)' is not managed by Devices. Run 'devices list'.") }
    }

    private static func load<Value: Decodable>(_ filename: String, default fallback: Value) throws -> Value {
        let file = directory.appending(path: filename)
        do { return try JSONDecoder().decode(Value.self, from: Data(contentsOf: file)) }
        catch CocoaError.fileReadNoSuchFile { return fallback }
        catch { throw DeviceError("Cannot read the managed device registry at \(file.path). \(error.localizedDescription)") }
    }

    private static func save(_ value: some Encodable, as filename: String) throws {
        try JSONEncoder().encode(value).write(to: directory.appending(path: filename), options: .atomic)
    }
}
