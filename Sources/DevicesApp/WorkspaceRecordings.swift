import AppKit
import DevicesCore
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class WorkspaceRecordings {
    enum State {
        case starting
        case recording(InteractiveRecording)
        case finishing

        var title: String {
            switch self {
            case .starting: "録画を準備中"
            case .recording: "録画を停止"
            case .finishing: "録画を保存中"
            }
        }

        var canStop: Bool {
            if case .recording = self { return true }
            return false
        }
    }

    private(set) var active: [Device.ID: State] = [:]
    var error: String?

    func toggle(_ device: Device) {
        switch active[device.id] {
        case .recording:
            stop(device.id)
        case .none:
            active[device.id] = .starting
            Task { await capture(device) }
        default:
            break
        }
    }

    func stop(_ id: Device.ID) {
        switch active[id] {
        case .starting:
            active[id] = .finishing
        case .recording(let recording):
            active[id] = .finishing
            recording.stop()
        case .finishing, .none:
            break
        }
    }

    func stopAll() {
        for id in active.keys { stop(id) }
    }

    private func capture(_ device: Device) async {
        defer { active[device.id] = nil }
        do {
            let recording = try await Task.detached { try InteractiveRecording(device: device) }.value
            if case .finishing = active[device.id] {
                recording.stop()
            } else {
                active[device.id] = .recording(recording)
            }
            try await Task.detached { try await recording.finish() }.value
            active[device.id] = .finishing
            try await save(recording)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save(_ recording: InteractiveRecording) async throws {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = recording.file.lastPathComponent
        panel.allowedContentTypes = [recording.file.pathExtension == "mov" ? .quickTimeMovie : .mpeg4Movie]
        guard await panel.begin() == .OK, let destination = panel.url else { return }
        try await Task.detached {
            let manager = FileManager.default
            if manager.fileExists(atPath: destination.path) {
                _ = try manager.replaceItemAt(destination, withItemAt: recording.file)
            } else {
                try manager.moveItem(at: recording.file, to: destination)
            }
        }.value
    }
}
