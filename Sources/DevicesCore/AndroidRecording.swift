import Foundation
import os

final class AndroidRecording: Sendable {
    private enum State: Equatable, Sendable { case active, stopping, finished }

    private static let reconnectWindow: Duration = .seconds(30)
    private let device: Device
    private let path = "/data/local/tmp/devices-recording-\(UUID().uuidString)"
    private let state = OSAllocatedUnfairLock(initialState: State.active)

    init(device: Device) throws {
        self.device = device
        try Devices.androidShell(device, [
            "sh", "-c", Self.launch, "devices-recording", path, Self.worker,
        ])
    }

    func stop() {
        let shouldSend = state.withLock { state in
            guard state == .active else { return false }
            state = .stopping
            return true
        }
        guard shouldSend, (try? ManagedDevices.require(device)) != nil, let adb = Devices.androidExecutable else { return }
        // Also signal from a separate process so a normal app quit can stop the recorder.
        // The polling loop resends the same request if this connection was lost.
        let process = Process()
        process.executableURL = adb
        process.arguments = ["-s", device.identifier, "shell", "-T", "touch '\(path)/stop'"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    func finish(to file: URL) async throws {
        defer { state.withLock { $0 = .finished } }
        let clock = ContinuousClock()
        var lastContact = clock.now
        while true {
            try Task.checkCancellation()
            let response: String
            do {
                let command = state.withLock { $0 == .stopping } ? "stop" : "poll"
                let output = try Devices.androidShell(device, ["sh", "-c", Self.poll, "devices-recording", path, command])
                response = String(decoding: output, as: UTF8.self)
                lastContact = clock.now
            } catch {
                guard clock.now - lastContact < Self.reconnectWindow else {
                    throw DeviceError("The Android emulator did not reconnect within 30 seconds. \(error.localizedDescription)")
                }
                try await Task.sleep(for: .seconds(1))
                continue
            }

            let lines = response.split(separator: "\n", maxSplits: 1)
            switch lines.first {
            case "running":
                try await Task.sleep(for: .milliseconds(500))
            case "0":
                try await download(to: file)
                return
            case "lost":
                throw DeviceError("The Android recording is no longer available on the emulator.")
            default:
                try? removeRemoteFiles()
                let detail = lines.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines)
                throw DeviceError(detail.flatMap { $0.isEmpty ? nil : $0 }
                    ?? "The Android emulator did not return a recording (status \(lines.first ?? "unknown")).")
            }
        }
    }

    private func download(to file: URL) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + Self.reconnectWindow
        defer { try? removeRemoteFiles() }
        while true {
            try Task.checkCancellation()
            do {
                try Devices.android(device, ["pull", path + "/recording.mp4", file.path])
                break
            } catch {
                try? FileManager.default.removeItem(at: file)
                guard clock.now < deadline else { throw error }
                try await Task.sleep(for: .seconds(1))
            }
        }
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else {
            throw DeviceError("The Android emulator returned an empty recording.")
        }
    }

    private func removeRemoteFiles() throws {
        try Devices.androidShell(device, ["rm", "-rf", path])
    }

    private static let launch = #"""
        set -e
        command -v setsid >/dev/null
        umask 077
        mkdir "$1"
        cat /proc/sys/kernel/random/boot_id > "$1/boot"
        read -r uptime rest </proc/uptime
        printf '%s\n' "${uptime%%.*}" > "$1/contact"
        setsid sh -c "$2" devices-recording "$1" </dev/null >"$1/diagnostics" 2>&1 &
        """#

    private static let poll = #"""
        set -e
        umask 077
        path=$1
        if [ ! -d "$path" ]; then
            printf 'lost\n'
        elif [ "$(cat "$path/boot")" != "$(cat /proc/sys/kernel/random/boot_id)" ]; then
            rm -rf "$path"
            printf 'lost\n'
        elif [ -f "$path/result" ]; then
            cat "$path/result"
            if [ "$(cat "$path/result")" != 0 ]; then cat "$path/diagnostics"; fi
        else
            read -r uptime rest </proc/uptime
            printf '%s\n' "${uptime%%.*}" > "$path/contact-next"
            mv -f "$path/contact-next" "$path/contact"
            if [ "$2" = stop ]; then touch "$path/stop"; fi
            printf 'running\n'
        fi
        """#

    private static let worker = #"""
        path=$1
        connected() {
            read -r uptime rest </proc/uptime
            read -r contact < "$path/contact" || return 1
            [ "$(( ${uptime%%.*} - contact ))" -lt "$1" ]
        }
        owns_recorder() {
            [ "$(awk '$1 == "PPid:" {print $2}' "/proc/$recorder/status" 2>/dev/null)" = "$$" ]
        }
        set --
        if screenrecord --help 2>&1 | grep -q 'remove the time limit'; then
            set -- --time-limit 0
        fi
        screenrecord "$@" "$path/recording.mp4" &
        recorder=$!
        while kill -0 "$recorder" 2>/dev/null; do
            if [ -e "$path/stop" ] || ! connected 40; then
                # screenrecord installs its handler after launch. An earlier HUP kills it.
                attempts=0
                while kill -0 "$recorder" 2>/dev/null && [ "$attempts" -lt 80 ]; do
                    if owns_recorder && grep -q '^SigCgt:.*[13579bdf]$' "/proc/$recorder/status" 2>/dev/null; then
                        kill -HUP "$recorder" 2>/dev/null
                        break
                    fi
                    attempts=$((attempts + 1))
                    sleep 0.05
                done
                attempts=0
                while kill -0 "$recorder" 2>/dev/null && [ "$attempts" -lt 40 ]; do
                    attempts=$((attempts + 1))
                    sleep 0.25
                done
                if owns_recorder; then kill -KILL "$recorder" 2>/dev/null; fi
                break
            fi
            sleep 0.25
        done
        wait "$recorder"
        printf '%s\n' "$?" > "$path/result-next"
        mv -f "$path/result-next" "$path/result"
        if connected 40; then
            # Keep the completed file available while the host starts its download.
            while connected 120; do sleep 2; done
        fi
        rm -rf "$path"
        """#
}
