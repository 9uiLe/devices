import Darwin
import Foundation

struct AndroidSessionAVD {
    let home: URL
    let canRestore: Bool

    static func directory(for id: UUID) -> URL {
        ManagedDevices.directory.appending(path: "AndroidSessions/\(id.uuidString)")
    }

    static func source(for name: String) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              !name.contains(where: \.isNewline) else { throw DeviceError("Invalid AVD name.") }
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let roots = [env["ANDROID_AVD_HOME"], env["ANDROID_EMULATOR_HOME"].map { $0 + "/avd" },
                     env["ANDROID_USER_HOME"].map { $0 + "/avd" }, env["ANDROID_SDK_HOME"].map { $0 + "/.android/avd" },
                     home + "/.android/avd"]
        guard let source = roots.compactMap({ $0 }).first(where: {
            FileManager.default.fileExists(atPath: $0 + "/" + name + ".ini")
        }) else { throw DeviceError("Cannot locate the template for AVD '\(name)'.") }
        return URL(filePath: source)
    }

    init(name: String, source: URL, home: URL, fullHD: Bool) throws {
        let manager = FileManager.default
        let descriptor = try Self.settings(source.appending(path: name + ".ini"))
        guard let path = descriptor["path"], path.hasPrefix("/"), path.hasSuffix(".avd") else {
            throw DeviceError("Cannot locate the data directory for AVD '\(name)'.")
        }
        let original = URL(filePath: path).resolvingSymlinksInPath()
        guard !manager.fileExists(atPath: original.appending(path: "hardware-qemu.ini.lock").path) else {
            throw DeviceError("AVD '\(name)' is locked. Use a stopped template.")
        }
        let copy = home.appending(path: name + ".avd")
        try manager.createDirectory(at: home.deletingLastPathComponent(), withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        try manager.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            if clonefile(original.path, copy.path, UInt32(CLONE_NOFOLLOW)) != 0 {
                guard errno == ENOTSUP || errno == EXDEV else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                try manager.copyItem(at: original, to: copy)
            }
            try Self.checkContents(copy)
            let config = try Self.settings(copy.appending(path: "config.ini"))
            for (key, value) in config where key.hasSuffix(".path") && key != "skin.path" {
                if value.hasPrefix("/") || value.split(separator: "/").contains("..") {
                    throw DeviceError("Cannot isolate AVD '\(name)' with an external disk path (\(key)).")
                }
            }
            var ini = "avd.ini.encoding=UTF-8\npath=\(copy.path)\n"
            if let target = descriptor["target"] { ini += "target=\(target)\n" }
            try ini.write(to: home.appending(path: name + ".ini"), atomically: true, encoding: .utf8)
            self.home = home
            canRestore = config["fastboot.forceColdBoot"] != "yes" &&
                Self.hasSnapshot(in: copy, fullHD: fullHD)
        } catch {
            try manager.removeItem(at: home)
            throw error
        }
    }

    private static func checkContents(_ copy: URL) throws {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey]
        for file in try manager.contentsOfDirectory(at: copy, includingPropertiesForKeys: Array(keys)) {
            let info = try file.resourceValues(forKeys: keys)
            guard info.isSymbolicLink == false else {
                throw DeviceError("Cannot isolate an AVD containing symbolic links.")
            }
            if info.isDirectory == true { try checkContents(file) }
        }
    }

    static func hasSnapshot(in copy: URL, fullHD: Bool) -> Bool {
        let snapshot = copy.appending(path: "snapshots/default_boot")
        for file in ["snapshot.pb", "ram.bin"] {
            let info = try? snapshot.appending(path: file).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard info?.isRegularFile == true, (info?.fileSize ?? 0) > 0 else { return false }
        }
        guard fullHD else { return true }
        let hardware = try? settings(snapshot.appending(path: "hardware.ini"))
        return hardware?["hw.lcd.width"] == "1080" && hardware?["hw.lcd.height"] == "1920"
            && hardware?["hw.lcd.density"] == "480"
    }

    static func settings(_ url: URL) throws -> [String: String] {
        var settings = [String: String]()
        for line in try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline) {
            guard let separator = line.firstIndex(of: "=") else { continue }
            settings[line[..<separator].trimmingCharacters(in: .whitespaces)] =
                line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        }
        return settings
    }
}
