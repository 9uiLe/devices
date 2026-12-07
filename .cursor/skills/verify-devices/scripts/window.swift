import AppKit
import CoreGraphics
import Foundation

let bundle = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "local.devices.workspace")
    .first(where: { $0.bundleURL?.standardizedFileURL.path == bundle.path }) else {
    FileHandle.standardError.write(Data("The workspace Devices.app is not running.\n".utf8))
    exit(1)
}

guard let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]],
      let window = windows.first(where: {
          $0[kCGWindowOwnerPID as String] as? Int32 == app.processIdentifier
              && $0[kCGWindowLayer as String] as? Int == 0
              && (($0[kCGWindowBounds as String] as? [String: CGFloat])?["Height"] ?? 0) >= 560
      }),
      let windowID = window[kCGWindowNumber as String] as? Int,
      let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
      let width = bounds["Width"], let height = bounds["Height"] else {
    FileHandle.standardError.write(Data("Bring the Devices main window onto the desktop and close app sheets.\n".utf8))
    exit(1)
}

print("\(windowID) \(app.processIdentifier) \(Int(width)) \(Int(height))")
