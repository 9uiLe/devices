import AndroidVideo
import Darwin
import Foundation
import Testing

struct AndroidVideoTransportTests {
    private struct Connection {
        let listener: Int32
        var peer: Int32 = -1
        var clientPort: UInt16 = 0
    }

    @Test func rejectsAnUnverifiedLoopbackConnectionBeforeSendingCredentials() throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        try #require(listener >= 0)
        defer { close(listener) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var size = socklen_t(address.sin_len)
        let listening = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, size) == 0 && listen(listener, 1) == 0 && getsockname(listener, $0, &size) == 0
            }
        }
        try #require(listening)
        let port = UInt16(bigEndian: address.sin_port)
        try #require(fcntl(listener, F_SETFL, O_NONBLOCK) == 0)
        var connection = Connection(listener: listener)
        AndroidVideoStream(port, "private-test-token", [0, 0, 0, 0, 0], 5, &connection,
            { context, clientPort in
                // Accept before the client rejects the connection. A closed socket
                // may disappear from the listen queue on macOS.
                let state = context.assumingMemoryBound(to: Connection.self)
                state.pointee.clientPort = clientPort
                var fd = pollfd(fd: state.pointee.listener, events: Int16(POLLIN), revents: 0)
                guard poll(&fd, 1, 1000) > 0 else { return false }
                state.pointee.peer = accept(state.pointee.listener, nil, nil)
                return false
            }, { _, _, _ in false }, { _ in false })
        let peer = connection.peer
        try #require(peer >= 0)
        defer { close(peer) }
        try #require(connection.clientPort > 0)
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = recv(peer, &bytes, bytes.count, MSG_DONTWAIT)
        #expect(count <= 0)
    }
}
