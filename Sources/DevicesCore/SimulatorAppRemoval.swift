import Foundation

enum SimulatorAppRemoval {
    // Interrupting an unregister operation can force a full app scan on the next boot.
    static func wait(in directory: URL, timeout: Duration = .seconds(10)) {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline && isPending(in: directory) {
            Thread.sleep(forTimeInterval: 0.05)
        }
    }

    static func isPending(in directory: URL) -> Bool {
        guard let files = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { return false }

        for case let file as URL in files where file.pathExtension == "plist" {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let data = try? Data(contentsOf: file),
                  let archive = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let objects = archive["$objects"] as? [Any] else { continue }
            if objects.contains(where: {
                ($0 as? [String: Any])?["$classname"] as? String == "MILaunchServicesUnregisterOperation"
            }) { return true }
        }
        return false
    }
}
