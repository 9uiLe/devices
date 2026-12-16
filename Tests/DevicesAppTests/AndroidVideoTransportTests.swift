import AndroidVideo
import Darwin
import Foundation
import Testing

struct AndroidVideoTransportTests {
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
        var checked: UInt16 = 0
        AndroidVideoStream(port, "private-test-token", [0, 0, 0, 0, 0], 5, &checked,
            { context, clientPort in
                context.storeBytes(of: clientPort, as: UInt16.self)
                return false
            }, { _, _, _ in false }, { _ in false })
        try #require(checked > 0)
        try #require(fcntl(listener, F_SETFL, O_NONBLOCK) == 0)
        let peer = accept(listener, nil, nil)
        try #require(peer >= 0)
        defer { close(peer) }
        var bytes = [UInt8](repeating: 0, count: 4096)
        let count = recv(peer, &bytes, bytes.count, MSG_DONTWAIT)
        #expect(count <= 0)
    }
}
