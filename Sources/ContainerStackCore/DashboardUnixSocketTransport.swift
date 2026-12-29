import Darwin
import Foundation

enum DashboardSocketPhase: Sendable {
    case connect, write, read
}

public struct DashboardUnixSocketTransport: DockerAPITransport {
    typealias Connect = @Sendable (Int32, sockaddr_un) throws -> Bool
    typealias WritableSource = @Sendable (DashboardSocketPhase, Int32, DispatchQueue) -> (any DispatchSourceWrite)?

    public let path: String
    private let connect: Connect
    private let writableSource: WritableSource

    public init(path: String) {
        self.init(path: path, connect: Self.beginConnect) { _, descriptor, queue in
            DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: queue)
        }
    }

    init(path: String, connect: @escaping Connect, writableSource: @escaping WritableSource) {
        self.path = path
        self.connect = connect
        self.writableSource = writableSource
    }

    public func send(request: Data) async throws -> Data {
        try await send(request: request, timeout: .seconds(4))
    }

    public func send(request: Data, timeout: Duration?) async throws -> Data {
        try Task.checkCancellation()
        let deadline = timeout.map { DispatchTime.now() + max(0, $0.secondsAsDouble) }
        let exchange = DashboardSocketExchange(
            path: path, request: request, deadline: deadline, connect: connect, writableSource: writableSource
        )
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { exchange.start($0) }
        } onCancel: {
            exchange.cancel()
        }
    }

    static func beginConnect(_ descriptor: Int32, address: sockaddr_un) throws -> Bool {
        var address = address
        let status = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard status != 0 else { return false }
        let code = errno
        guard code == EINPROGRESS || code == EINTR || code == EALREADY else {
            throw UnixSocketError.systemCallFailed(code)
        }
        return true
    }
}

private final class DashboardSocketExchange: @unchecked Sendable {
    private let queue = DispatchQueue(label: "DashboardUnixSocketTransport")
    private let path: String
    private let request: Data
    private let deadline: DispatchTime?
    private let connect: DashboardUnixSocketTransport.Connect
    private let writableSource: DashboardUnixSocketTransport.WritableSource

    private var descriptor: Int32 = -1
    private var source: (any DispatchSourceProtocol)?
    private var timer: (any DispatchSourceTimer)?
    private var continuation: CheckedContinuation<Data, any Error>?
    private var result: Result<Data, any Error>?
    private var phase: DashboardSocketPhase = .connect
    private var offset = 0
    private var response = Data()
    private var buffer = [UInt8](repeating: 0, count: 8192)

    init(
        path: String, request: Data, deadline: DispatchTime?, connect: @escaping DashboardUnixSocketTransport.Connect,
        writableSource: @escaping DashboardUnixSocketTransport.WritableSource
    ) {
        self.path = path
        self.request = request
        self.deadline = deadline
        self.connect = connect
        self.writableSource = writableSource
    }

    func start(_ continuation: CheckedContinuation<Data, any Error>) {
        queue.async {
            self.continuation = continuation
            if self.result != nil {
                self.closeAndResume()
            } else {
                self.open()
            }
        }
    }

    func cancel() {
        queue.async { self.finish(.failure(CancellationError())) }
    }

    private func open() {
        guard withinDeadline() else { return }
        if let deadline {
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: deadline)
            timer.setEventHandler { [weak self] in self?.finish(.failure(UnixSocketError.timedOut)) }
            self.timer = timer
            timer.activate()
        }

        do {
            let address = try makeUnixSocketAddress(path: path)
            descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard descriptor >= 0 else { throw UnixSocketError.systemCallFailed(errno) }
            var ignore: Int32 = 1
            guard fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0,
                setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &ignore, socklen_t(MemoryLayout<Int32>.size)) == 0
            else { throw UnixSocketError.systemCallFailed(errno) }

            phase = try connect(descriptor, address) ? .connect : .write
            monitor()
        } catch {
            finish(.failure(error))
        }
    }

    private func monitor() {
        let phase = self.phase
        let source: (any DispatchSourceProtocol)?
        switch phase {
        case .connect, .write:
            source = writableSource(phase, descriptor, queue)
        case .read:
            source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        }
        guard let source else { return }
        self.source = source
        source.setEventHandler { [weak self] in self?.ready(phase) }
        source.setCancelHandler { [weak self] in self?.sourceRetired() }
        source.activate()
    }

    private func ready(_ monitoredPhase: DashboardSocketPhase) {
        guard result == nil, phase == monitoredPhase, withinDeadline() else { return }
        switch phase {
        case .connect: checkConnect()
        case .write: writeRequest()
        case .read: readResponse()
        }
    }

    private func checkConnect() {
        var code: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        if getsockopt(descriptor, SOL_SOCKET, SO_ERROR, &code, &length) != 0 {
            if errno != EINTR { finish(.failure(UnixSocketError.systemCallFailed(errno))) }
        } else if code == 0 {
            advance(to: .write)
        } else {
            finish(.failure(UnixSocketError.systemCallFailed(code)))
        }
    }

    private func writeRequest() {
        for _ in 0..<16 {
            guard offset < request.count else {
                advance(to: .read)
                return
            }
            guard withinDeadline() else { return }
            let count = request.withUnsafeBytes {
                Darwin.write(descriptor, $0.baseAddress?.advanced(by: offset), request.count - offset)
            }
            if count > 0 {
                offset += count
            } else if count == 0 {
                finish(.failure(UnixSocketError.systemCallFailed(EIO)))
                return
            } else if !retryInterruptedCall() {
                return
            }
        }
    }

    private func readResponse() {
        for _ in 0..<16 {
            guard withinDeadline() else { return }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                response.append(buffer, count: count)
            } else if count == 0 {
                finish(.success(response))
                return
            } else if !retryInterruptedCall() {
                return
            }
        }
    }

    private func retryInterruptedCall() -> Bool {
        let code = errno
        if code == EINTR { return true }
        if code != EAGAIN && code != EWOULDBLOCK {
            finish(.failure(UnixSocketError.systemCallFailed(code)))
        }
        return false
    }

    private func withinDeadline() -> Bool {
        guard let deadline, DispatchTime.now() >= deadline else { return true }
        finish(.failure(UnixSocketError.timedOut))
        return false
    }

    private func advance(to next: DashboardSocketPhase) {
        phase = next
        source?.cancel()
    }

    private func sourceRetired() {
        source = nil
        if result == nil {
            if withinDeadline() { monitor() }
        } else {
            closeAndResume()
        }
    }

    private func finish(_ result: Result<Data, any Error>) {
        guard self.result == nil else { return }
        self.result = result
        timer?.cancel()
        timer = nil
        if let source {
            source.cancel()
        } else {
            closeAndResume()
        }
    }

    private func closeAndResume() {
        if descriptor >= 0 {
            Darwin.close(descriptor)
            descriptor = -1
        }
        if let result, let continuation {
            self.continuation = nil
            continuation.resume(with: result)
        }
    }
}

extension Duration {
    var secondsAsDouble: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
