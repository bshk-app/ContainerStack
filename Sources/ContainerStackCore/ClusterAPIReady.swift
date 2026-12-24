import CoreFoundation
import Darwin
import Foundation
import Security
import Synchronization

public enum ClusterAPIReady {
    public struct ReadyWait: Sendable {
        static let standard = Self(interval: .seconds(5), probe: .seconds(3), limit: .seconds(30))
        let interval: Duration
        let probe: Duration
        let limit: Duration
    }

    struct ReadinessClock: Sendable {
        let now: @Sendable () -> ContinuousClock.Instant
        let sleep: @Sendable (ContinuousClock.Instant) async throws -> Void

        init<C: Clock>(_ clock: C) where C.Instant == ContinuousClock.Instant {
            now = { clock.now }
            sleep = { try await clock.sleep(until: $0, tolerance: nil) }
        }
    }

    public enum Result: Sendable, Equatable {
        case ready, notReady, connectionFailed, missingEndpoint, unreadableConfig, missingContext
        case invalidCA, timedOut, unexpectedBody
        case httpStatus(Int)

        public var detail: String? {
            switch self {
            case .ready, .notReady: nil
            case .connectionFailed: "The API connection was refused or reset."
            case .missingEndpoint: "No API endpoint is available."
            case .unreadableConfig: "Cannot read ~/.containerstack/kubeconfig."
            case .missingContext: "The app kubeconfig has no matching context. Use Write Kubeconfig."
            case .invalidCA: "The cluster CA is missing or invalid. Use Write Kubeconfig."
            case .timedOut: "The API readiness check timed out."
            case .httpStatus(let code): "The API returned HTTP \(code) for /readyz."
            case .unexpectedBody: "The API did not return ok for /readyz."
            }
        }
    }

    public static let localNetworkHint =
        "Likely cause: the runtime has no Local Network permission. Allow container-runtime-linux "
        + "in System Settings > Privacy & Security > Local Network."

    static func classify(_ error: NSError) -> Result {
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorTimedOut { return .timedOut }
        if error.domain == NSPOSIXErrorDomain {
            return [Int(ECONNREFUSED), Int(ECONNRESET)].contains(error.code) ? .connectionFailed : .notReady
        }
        if let streamDomain = error.userInfo["_kCFStreamErrorDomainKey"] as? Int,
            let streamCode = error.userInfo["_kCFStreamErrorCodeKey"] as? Int
        {
            if streamDomain == 1, [Int(ECONNREFUSED), Int(ECONNRESET)].contains(streamCode) {
                return .connectionFailed
            }
            if error.domain == NSURLErrorDomain, error.code == URLError.secureConnectionFailed.rawValue,
                streamDomain == Int(kCFStreamErrorDomainSSL),
                [Int(errSSLClosedNoNotify), Int(errSSLClosedAbort)].contains(streamCode)
            {
                return .connectionFailed
            }
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return classify(underlying)
        }
        return .notReady
    }

    public static func isReady(
        endpoint: URL?,
        context: String,
        kubeconfig: URL,
        timeout: Duration = .seconds(3)
    ) async -> Bool {
        await check(endpoint: endpoint, context: context, kubeconfig: kubeconfig, timeout: timeout) == .ready
    }

    static func wait(
        for cluster: KubernetesCluster, timing: ReadyWait, clock: ReadinessClock,
        observe: @Sendable (KubernetesCluster, Duration) async -> Result
    ) async throws -> Result {
        var tick = clock.now()
        let deadline = tick + timing.limit
        var result: Result = .notReady
        while tick < deadline {
            try await clock.sleep(tick)
            let left = clock.now().duration(to: deadline)
            guard left > .zero else { break }
            result = await observe(cluster, min(timing.probe, left))
            if result == .ready { return result }
            tick += timing.interval
        }
        return result
    }

    public static func check(
        endpoint: URL?, context: String, kubeconfig: URL, timeout: Duration = .seconds(3)
    ) async -> Result {
        let result = await observe(endpoint: endpoint, context: context, kubeconfig: kubeconfig, timeout: timeout)
        ClusterAPIHistory.shared.record(
            result, for: .init(endpoint: endpoint, context: context, kubeconfig: kubeconfig))
        return result
    }

    static func observe(
        endpoint: URL?, context: String, kubeconfig: URL, timeout: Duration = .seconds(3)
    ) async -> Result {
        guard let endpoint else { return .missingEndpoint }
        guard let text = try? String(contentsOf: kubeconfig, encoding: .utf8) else { return .unreadableConfig }
        guard KubeconfigCA.entries(of: "contexts", in: text).contains(where: { $0["name"] == context }) else {
            return .missingContext
        }
        guard let encoded = KubeconfigCA.data(context: context, in: text),
            let anchor = KubeconfigCA.certificate(base64: encoded)
        else { return .invalidCA }

        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = seconds
        configuration.timeoutIntervalForResource = seconds
        configuration.urlCache = nil
        let session = URLSession(
            configuration: configuration, delegate: AnchorTrust(anchor: anchor), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: endpoint.appending(path: "readyz"), timeoutInterval: seconds)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (body, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { return .notReady }
            guard response.statusCode == 200 else { return .httpStatus(response.statusCode) }
            return String(decoding: body, as: UTF8.self) == "ok" ? .ready : .unexpectedBody
        } catch {
            return classify(error as NSError)
        }
    }

}

final class ClusterAPIHistory: Sendable {
    static let shared = ClusterAPIHistory()

    struct Key: Hashable {
        let endpoint: URL?
        let context: String
        let kubeconfig: URL
    }

    private struct Sample {
        let last: ContinuousClock.Instant
        let firstRefusal: ContinuousClock.Instant?
    }

    private let samples = Mutex([Key: Sample]())

    @discardableResult
    func record(_ result: ClusterAPIReady.Result, for key: Key, at now: ContinuousClock.Instant = .now) -> Bool {
        samples.withLock { values in
            let previous = values[key]
            if let previous, now < previous.last { return false }
            var first: ContinuousClock.Instant?
            if result == .connectionFailed {
                first = previous.flatMap { $0.last.duration(to: now) <= .seconds(6) ? $0.firstRefusal : nil } ?? now
            }
            values[key] = Sample(last: now, firstRefusal: first)
            return first.map { $0.duration(to: now) >= .seconds(30) } ?? false
        }
    }
}

private final class AnchorTrust: NSObject, URLSessionTaskDelegate, Sendable {
    private let anchor: SecCertificate

    init(anchor: SecCertificate) {
        self.anchor = anchor
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
            let trust = challenge.protectionSpace.serverTrust
        else { return (.performDefaultHandling, nil) }
        SecTrustSetAnchorCertificates(trust, [anchor] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        guard SecTrustEvaluateWithError(trust, nil) else { return (.cancelAuthenticationChallenge, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

enum KubeconfigCA {
    static func data(context name: String, in text: String) -> String? {
        guard let context = entries(of: "contexts", in: text).first(where: { $0["name"] == name }),
            let clusterName = context["context.cluster"],
            let cluster = entries(of: "clusters", in: text).first(where: { $0["name"] == clusterName })
        else { return nil }
        return cluster["cluster.certificate-authority-data"]
    }

    static func certificate(base64: String) -> SecCertificate? {
        guard let decoded = Data(base64Encoded: base64) else { return nil }
        let pem = String(decoding: decoded, as: UTF8.self)
        guard let begin = pem.range(of: "-----BEGIN CERTIFICATE-----"),
            let end = pem.range(of: "-----END CERTIFICATE-----", range: begin.upperBound..<pem.endIndex),
            let der = Data(
                base64Encoded: String(pem[begin.upperBound..<end.lowerBound]), options: .ignoreUnknownCharacters)
        else { return SecCertificateCreateWithData(nil, decoded as CFData) }
        return SecCertificateCreateWithData(nil, der as CFData)
    }

    static func entries(of section: String, in text: String) -> [[String: String]] {
        var items: [[String: String]] = []
        var inSection = false
        var itemColumn: Int?
        var parent: String?
        var childColumn: Int?
        for line in text.split(whereSeparator: \.isNewline) {
            let indent = line.prefix { $0 == " " }.count
            var content = line.dropFirst(indent)
            if content.isEmpty || content.hasPrefix("#") { continue }
            if indent == 0, !content.hasPrefix("-") {
                inSection = content.hasPrefix("\(section):")
                itemColumn = nil
                continue
            }
            guard inSection else { continue }
            var column = indent
            if content.hasPrefix("- ") {
                guard itemColumn == nil || itemColumn == indent + 2 else { continue }
                items.append([:])
                itemColumn = indent + 2
                parent = nil
                content = content.dropFirst(2)
                column += 2
            }
            guard let itemColumn, !items.isEmpty, let colon = content.firstIndex(of: ":") else { continue }
            let key = String(content[..<colon])
            let value = Self.scalar(content[content.index(after: colon)...])
            if column == itemColumn {
                parent = value.isEmpty ? key : nil
                childColumn = nil
                if !value.isEmpty { items[items.count - 1][key] = value }
            } else if let parent, column > itemColumn, column == (childColumn ?? column) {
                childColumn = column
                items[items.count - 1]["\(parent).\(key)"] = value
            }
        }
        return items
    }

    private static func scalar(_ raw: Substring) -> String {
        let value = raw.trimmingCharacters(in: .whitespaces)
        for quote in ["\"", "'"] where value.count >= 2 && value.hasPrefix(quote) && value.hasSuffix(quote) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}
