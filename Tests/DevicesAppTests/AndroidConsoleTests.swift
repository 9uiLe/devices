@testable import DevicesVideo
import Foundation
import Testing
@testable import DevicesApp
@testable import DevicesCore

struct AndroidConsoleTests {
    @Test func mapsTheSamePhysicalPointAcrossAllFourOrientations() throws {
        let expected = [(123, 456), (456, 956), (956, 1463), (1463, 123)]
        for (rotation, point) in expected.enumerated() {
            let dims = rotation.isMultiple(of: 2) ? "w=1080 h=1920" : "w=1920 h=1080"
            let display = try #require(AndroidFrames.parseDisplay("init=1080x1920 480dpi\nDisplayFrames \(dims) r=\(rotation)"))
            let orientation = try #require(display.consoleRotation)
            let (x, y) = AndroidConsole.position(x: point.0, y: point.1, size: display.size, rotation: orientation)
            #expect(x == 123 && y == 456)
        }
    }

    @Test func keepsLogicalCoordinatesWhenPhysicalMappingIsUnknown() throws {
        for text in [
            "init=1080x1920 base=720x1280\nDisplayFrames w=720 h=1280 r=0",
            "DisplayFrames w=720 h=1280 r=0",
            "init=720x1280\nDisplayFrames w=720 h=1280",
            "init=720x1280\nDisplayFrames w=720 h=1280 r=4",
        ] {
            let display = try #require(AndroidFrames.parseDisplay(text))
            #expect(display.size == CGSize(width: 720, height: 1280))
            #expect(display.consoleRotation == nil)
        }
    }
}
