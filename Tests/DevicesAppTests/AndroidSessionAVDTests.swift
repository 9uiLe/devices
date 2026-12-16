import Foundation
import Testing
@testable import DevicesCore

struct AndroidSessionAVDTests {
    private func withTemplate(_ body: (URL, URL) throws -> Void) throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
        let avd = root.appending(path: "Pixel.avd")
        let snapshot = avd.appending(path: "snapshots/default_boot")
        try manager.createDirectory(at: snapshot, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        try Data("path=\(avd.path)\ntarget=android-32".utf8).write(to: root.appending(path: "Pixel.ini"))
        try Data("skin.path=/sdk/skins/pixel".utf8).write(to: avd.appending(path: "config.ini"))
        try Data("hw.lcd.width = 1080\nhw.lcd.height = 1920\nhw.lcd.density = 480".utf8)
            .write(to: snapshot.appending(path: "hardware.ini"))
        try Data([1]).write(to: snapshot.appending(path: "ram.bin"))
        try Data([2]).write(to: snapshot.appending(path: "snapshot.pb"))
        try body(root, avd)
    }

    @Test func twoCopiesNeverShareMutableMetadataOrGuestDisks() throws {
        try withTemplate { root, avd in
            let disk = "userdata-qemu.img"
            try Data([3]).write(to: avd.appending(path: disk))
            let first = try AndroidSessionAVD(name: "Pixel", source: root, home: root.appending(path: "one"), fullHD: true)
            let second = try AndroidSessionAVD(name: "Pixel", source: root, home: root.appending(path: "two"), fullHD: false)
            #expect(first.canRestore && second.canRestore)
            for file in [disk, "snapshots/default_boot/snapshot.pb", "snapshots/default_boot/ram.bin"] {
                let original = try Data(contentsOf: avd.appending(path: file))
                try Data([0]).write(to: first.home.appending(path: "Pixel.avd/" + file))
                #expect(try Data(contentsOf: avd.appending(path: file)) == original)
                #expect(try Data(contentsOf: second.home.appending(path: "Pixel.avd/" + file)) == original)
            }
        }
    }

    @Test func incompleteOrDisabledSnapshotBootsCold() throws {
        try withTemplate { root, avd in
            try Data("fastboot.forceColdBoot=yes".utf8).write(to: avd.appending(path: "config.ini"))
            let forced = try AndroidSessionAVD(name: "Pixel", source: root, home: root.appending(path: "forced"), fullHD: false)
            #expect(!forced.canRestore)
            try Data().write(to: avd.appending(path: "config.ini"))
            try Data().write(to: avd.appending(path: "snapshots/default_boot/ram.bin"))
            let partial = try AndroidSessionAVD(name: "Pixel", source: root, home: root.appending(path: "partial"), fullHD: true)
            #expect(!partial.canRestore)
        }
    }

    @Test func refusesLinksExternalDisksAndLockedSourcesWithoutLeavingCopies() throws {
        try withTemplate { root, avd in
            let workspace = root.appending(path: "copy")
            let manager = FileManager.default
            func rejected() {
                #expect(throws: (any Error).self) {
                    try AndroidSessionAVD(name: "Pixel", source: root, home: workspace, fullHD: false)
                }
                #expect(!manager.fileExists(atPath: workspace.path))
            }
            let link = avd.appending(path: "snapshots/linked")
            try manager.createSymbolicLink(at: link, withDestinationURL: root)
            rejected()
            try manager.removeItem(at: link)
            let config = avd.appending(path: "config.ini")
            for path in ["/tmp/external", "../external"] {
                try Data("sdcard.path=\(path)".utf8).write(to: config)
                rejected()
            }
            try Data().write(to: config)
            try Data().write(to: avd.appending(path: "hardware-qemu.ini.lock"))
            rejected()
        }
    }
}
