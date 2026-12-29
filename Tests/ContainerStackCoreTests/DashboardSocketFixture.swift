import Darwin
import Foundation

@testable import ContainerStackCore

final class DashboardSocketFixture: @unchecked Sendable {
    let path: String
    private let directory: URL
    private let queue = DispatchQueue(label: "DashboardSocketFixture")
    private let acceptance = AsyncStream<Bool>.makeStream()
    private let closure = AsyncStream<Bool>.makeStream()
    private let expected: Int
    private let replyAfterBytes: Int
    private let reply: Data?
    private let fragment: Bool
    private let trickleFor: DispatchTimeInterval?
    private var listener: (any DispatchSourceRead)?
    private var peers: [Int32: any DispatchSourceRead] = [:]
    private var received = 0
    private var sent = 0

    init(
        expected: Int = 1, reply: Data? = nil, fragment: Bool = false, trickleFor: DispatchTimeInterval? = nil,
        replyAfterBytes: Int = 1
    ) throws {
        self.expected = expected
        self.replyAfterBytes = replyAfterBytes
        self.reply = reply
        self.fragment = fragment
        self.trickleFor = trickleFor
        directory = URL(fileURLWithPath: "/tmp/ds-\(UUID().uuidString.prefix(12))", isDirectory: true)
        path = directory.appendingPathComponent("socket").path
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try openListener()
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        queue.asyncAfter(deadline: .now() + .seconds(25)) { [weak self] in
            guard let self else { return }
            if self.peers.count < self.expected {
                self.closeAll()
            }
            self.acceptance.continuation.yield(false)
        }
        queue.asyncAfter(deadline: .now() + .seconds(55)) { [weak self] in self?.closeAll() }
    }

    func accepted() async -> Bool {
        var iterator = acceptance.stream.makeAsyncIterator()
        return await iterator.next() == true
    }

    func peerClosed() async -> Bool {
        var iterator = closure.stream.makeAsyncIterator()
        return await iterator.next() == true
    }

    func bytesReceived() async -> Int {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.received) }
        }
    }

    func bytesSent() async -> Int {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.sent) }
        }
    }

    func hasAllPeers() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.peers.count == self.expected) }
        }
    }

    func watchdog(_ expired: @escaping @Sendable () -> Void) {
        queue.asyncAfter(deadline: .now() + .seconds(20)) { [weak self] in
            guard let self, self.listener != nil else { return }
            expired()
            self.closeAll()
        }
    }

    func stop() { queue.async { self.closeAll() } }

    private func openListener() throws {
        var address = try makeUnixSocketAddress(path: path)
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw UnixSocketError.systemCallFailed(errno) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0, listen(descriptor, Int32(expected + 1)) == 0
        else {
            let code = errno
            Darwin.close(descriptor)
            throw UnixSocketError.systemCallFailed(code)
        }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptPeer(descriptor) }
        source.setCancelHandler { Darwin.close(descriptor) }
        listener = source
        source.activate()
    }

    private func acceptPeer(_ descriptor: Int32) {
        while listener != nil {
            let peer = accept(descriptor, nil, nil)
            guard peer >= 0 else { return }
            var ignore: Int32 = 1
            _ = setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &ignore, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(peer, F_SETFL, O_NONBLOCK)
            let source = DispatchSource.makeReadSource(fileDescriptor: peer, queue: queue)
            source.setEventHandler { [weak self] in self?.readPeer(peer) }
            source.setCancelHandler { Darwin.close(peer) }
            peers[peer] = source
            source.activate()
            if peers.count == expected { acceptance.continuation.yield(true) }
        }
    }

    private func readPeer(_ descriptor: Int32) {
        var buffer = [UInt8](repeating: 0, count: 8192)
        let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
        if count == 0 {
            closure.continuation.yield(true)
            closePeer(descriptor)
        }
        guard count > 0 else { return }
        received += count
        guard received >= replyAfterBytes, received - count < replyAfterBytes else { return }
        if let reply {
            if fragment {
                let split = reply.count / 2
                write(Data(reply.prefix(split)), to: descriptor)
                queue.asyncAfter(deadline: .now() + .milliseconds(50)) { [weak self] in
                    self?.finishReply(Data(reply.dropFirst(split)), to: descriptor)
                }
            } else {
                finishReply(reply, to: descriptor)
            }
        } else if let trickleFor {
            trickleByte(to: descriptor, until: .now() + trickleFor)
        }
    }

    private func trickleByte(to descriptor: Int32, until end: DispatchTime) {
        guard peers[descriptor] != nil, DispatchTime.now() < end else { return }
        write(Data([65]), to: descriptor)
        queue.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
            self?.trickleByte(to: descriptor, until: end)
        }
    }

    private func finishReply(_ data: Data, to descriptor: Int32) {
        write(data, to: descriptor)
        closePeer(descriptor)
    }

    private func write(_ data: Data, to descriptor: Int32) {
        guard peers[descriptor] != nil else { return }
        let count = data.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        sent += max(count, 0)
    }

    private func closePeer(_ descriptor: Int32) {
        peers.removeValue(forKey: descriptor)?.cancel()
    }

    private func closeAll() {
        listener?.cancel()
        listener = nil
        for source in peers.values { source.cancel() }
        peers.removeAll()
        acceptance.continuation.finish()
        closure.continuation.finish()
        try? FileManager.default.removeItem(at: directory)
    }
}
