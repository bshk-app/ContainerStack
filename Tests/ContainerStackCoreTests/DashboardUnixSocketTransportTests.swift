import Darwin
import Foundation
import Testing

@testable import ContainerStackCore

struct DashboardUnixSocketTransportTests {
    @Test
    func legacyReadCompletesWhileDashboardRequestsAreHeld() async throws {
        let count = ProcessInfo.processInfo.activeProcessorCount + 1
        let held = try DashboardSocketFixture(expected: count)
        let legacy = try DashboardSocketFixture(reply: httpResponse(status: 200, body: Data("OK".utf8)))
        defer {
            held.stop()
            legacy.stop()
        }
        let transport = DashboardUnixSocketTransport(path: held.path)
        let finished = AsyncStream<Bool>.makeStream()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<count {
                group.addTask {
                    _ = try? await transport.send(request: Data("GET".utf8), timeout: .seconds(90))
                }
            }
            guard await held.accepted() else {
                Issue.record("Watchdog expired before all \(count) Dashboard connections were pending")
                group.cancelAll()
                return
            }
            held.watchdog { finished.continuation.yield(false) }
            group.addTask {
                let client = DockerAPIClient(socketPath: legacy.path)
                let reply = try? await client.ping()
                finished.continuation.yield(reply == true)
            }
            var events = finished.stream.makeAsyncIterator()
            let completed = await events.next()
            #expect(completed == true, "The legacy request must finish while all Dashboard connections are held")
            if completed == true {
                #expect(await held.hasAllPeers())
            }
            held.stop()
            group.cancelAll()
        }
    }

    @Test
    func fragmentsAndChunkedHTTPUseSharedParser() async throws {
        let reply = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nOK\r\n0\r\n\r\n"
        let endpoint = try DashboardSocketFixture(reply: Data(reply.utf8), fragment: true)
        defer { endpoint.stop() }
        let client = DockerAPIClient(socketPath: endpoint.path)
        let response = try await client.dashboardRead(path: "/_ping")
        #expect(response == (try DockerHTTPResponseParser.parse(Data(reply.utf8))))
    }

    @Test
    func writesEntireRequestAcrossSocketBufferBoundaries() async throws {
        let request = Data(repeating: 65, count: 1 << 20)
        let endpoint = try DashboardSocketFixture(reply: Data("OK".utf8), replyAfterBytes: request.count)
        defer { endpoint.stop() }
        let transport = DashboardUnixSocketTransport(path: endpoint.path)
        #expect(try await transport.send(request: request, timeout: .seconds(25)) == Data("OK".utf8))
        #expect(await endpoint.bytesReceived() == request.count)
    }

    @Test
    func absoluteDeadlineIgnoresTrickle() async throws {
        let endpoint = try DashboardSocketFixture(trickleFor: .seconds(18))
        defer { endpoint.stop() }
        let transport = DashboardUnixSocketTransport(path: endpoint.path)
        let start = ContinuousClock.now
        await #expect(throws: UnixSocketError.timedOut) {
            try await transport.send(request: Data("GET".utf8), timeout: .seconds(4))
        }
        #expect(ContinuousClock.now - start < .seconds(15))
        #expect(await endpoint.peerClosed())
        #expect(await endpoint.bytesSent() > 1)
    }

    @Test
    func cancellationWhileReadingClosesPeer() async throws {
        let endpoint = try DashboardSocketFixture()
        defer { endpoint.stop() }
        let transport = DashboardUnixSocketTransport(path: endpoint.path)
        let task = Task { try await transport.send(request: Data("GET".utf8), timeout: .seconds(90)) }
        #expect(await endpoint.accepted())
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await endpoint.peerClosed())
    }

    @Test
    func cancellationBeforeSetupWinsOverInvalidAddress() async {
        let transport = DashboardUnixSocketTransport(path: String(repeating: "x", count: 1000))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await transport.send(request: Data(), timeout: .seconds(4))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test(arguments: [DashboardSocketPhase.connect, .write])
    func stalledWritableReadinessHonorsDeadline(phase: DashboardSocketPhase) async throws {
        let endpoint = try DashboardSocketFixture()
        defer { endpoint.stop() }
        let transport = stalledTransport(path: endpoint.path, phase: phase)
        await #expect(throws: UnixSocketError.timedOut) {
            try await transport.send(request: Data("GET".utf8), timeout: .seconds(4))
        }
        #expect(await endpoint.peerClosed())
        #expect(await endpoint.bytesReceived() == 0)
    }

    @Test(arguments: [DashboardSocketPhase.connect, .write])
    func cancellationWhileWaitingForWritableReadiness(phase: DashboardSocketPhase) async throws {
        let endpoint = try DashboardSocketFixture()
        defer { endpoint.stop() }
        let transport = stalledTransport(path: endpoint.path, phase: phase)
        let task = Task { try await transport.send(request: Data("GET".utf8), timeout: .seconds(90)) }
        #expect(await endpoint.accepted())
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await endpoint.peerClosed())
        #expect(await endpoint.bytesReceived() == 0)
    }

    private func stalledTransport(path: String, phase: DashboardSocketPhase) -> DashboardUnixSocketTransport {
        DashboardUnixSocketTransport(
            path: path,
            connect: { descriptor, address in
                let pending = try DashboardUnixSocketTransport.beginConnect(descriptor, address: address)
                return phase == .connect || pending
            },
            writableSource: { current, descriptor, queue in
                guard current != phase else { return nil }
                return DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: queue)
            }
        )
    }
}
