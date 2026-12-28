import Foundation

enum DockerHTTPRequest {
    static func bytes(method: String, path: String, body: Data?) -> Data {
        var headers = [
            "\(method) \(path) HTTP/1.1",
            "Host: localhost",
            "Connection: close",
            "Accept: application/json",
        ]
        if let body {
            headers.append("Content-Type: application/json")
            headers.append("Content-Length: \(body.count)")
        }
        return Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8) + (body ?? Data())
    }
}

public struct DockerHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, headers: [String: String], body: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }
}

public enum DockerHTTPParseError: Error, Equatable, Sendable {
    case missingHeaderTerminator
    case invalidHeaderEncoding
    case invalidStatusLine
    case invalidStatusCode
    case invalidHeader
    case invalidChunkedBody
}

/// Thrown inside the one shared `request`, so doctor can render it on four check lines: without
/// `LocalizedError` a human reads Foundation's bridge, which names the module and a case index.
extension DockerHTTPParseError: LocalizedError, CustomStringConvertible {
    public var description: String {
        switch self {
        case .missingHeaderTerminator: return "The Docker API sent a response whose headers never ended."
        case .invalidHeaderEncoding: return "The Docker API sent response headers that are not valid UTF-8."
        case .invalidStatusLine: return "The Docker API sent a response with no status line."
        case .invalidStatusCode: return "The Docker API sent a response whose status code is not a number."
        case .invalidHeader: return "The Docker API sent a response header that is not a name and a value."
        case .invalidChunkedBody: return "The Docker API sent a chunked response body that could not be decoded."
        }
    }

    public var errorDescription: String? { description }
}

public enum DockerHTTPResponseParser {
    public static func parse(_ data: Data) throws -> DockerHTTPResponse {
        let delimiter = Data("\r\n\r\n".utf8)
        guard let separator = data.range(of: delimiter) else {
            throw DockerHTTPParseError.missingHeaderTerminator
        }

        let headerData = data[..<separator.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            throw DockerHTTPParseError.invalidHeaderEncoding
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else {
            throw DockerHTTPParseError.invalidStatusLine
        }

        let statusParts = statusLine.split(separator: " ", maxSplits: 2)
        guard statusParts.count >= 2 else {
            throw DockerHTTPParseError.invalidStatusLine
        }
        guard let statusCode = Int(statusParts[1]) else {
            throw DockerHTTPParseError.invalidStatusCode
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else {
                throw DockerHTTPParseError.invalidHeader
            }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                throw DockerHTTPParseError.invalidHeader
            }
            headers[name] = value
        }
        let rawBody = Data(data[separator.upperBound...])
        let body: Data
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            body = try decodeChunkedBody(rawBody)
        } else {
            body = rawBody
        }

        return DockerHTTPResponse(
            statusCode: statusCode,
            headers: headers,
            body: body
        )
    }
    private static func decodeChunkedBody(_ data: Data) throws -> Data {
        var offset = 0
        var decoded = Data()

        while true {
            var lineEnd: Int?
            if data.count >= 2, offset <= data.count - 2 {
                for index in offset...(data.count - 2) where data[index] == 13 && data[index + 1] == 10 {
                    lineEnd = index
                    break
                }
            }
            guard let lineEnd else {
                throw DockerHTTPParseError.invalidChunkedBody
            }

            let sizeData = data[offset..<lineEnd]
            guard let sizeLine = String(data: sizeData, encoding: .ascii) else {
                throw DockerHTTPParseError.invalidChunkedBody
            }
            guard
                let sizeToken = sizeLine.split(
                    separator: ";",
                    maxSplits: 1,
                    omittingEmptySubsequences: true
                ).first,
                let size = Int(sizeToken, radix: 16),
                size >= 0
            else {
                throw DockerHTTPParseError.invalidChunkedBody
            }
            offset = lineEnd + 2

            if size == 0 {
                return decoded
            }

            // A chunk-size line is attacker- or corruption-controlled and parses up to
            // Int.max, so `offset + size` can overflow. Swift traps on overflow, which would
            // crash the process instead of reporting a malformed body.
            let (chunkEnd, chunkEndOverflowed) = offset.addingReportingOverflow(size)
            let (terminatorEnd, terminatorOverflowed) = chunkEnd.addingReportingOverflow(2)
            guard !chunkEndOverflowed,
                !terminatorOverflowed,
                terminatorEnd <= data.count,
                data[chunkEnd] == 13,
                data[chunkEnd + 1] == 10
            else {
                throw DockerHTTPParseError.invalidChunkedBody
            }
            decoded.append(data[offset..<chunkEnd])
            offset = chunkEnd + 2
        }
    }
}

extension DockerAPIClient {
    static func requireSuccessful(_ response: DockerHTTPResponse) throws -> DockerHTTPResponse {
        guard (200..<300).contains(response.statusCode) else {
            throw DockerAPIError.httpStatus(response.statusCode, message: failureMessage(in: response.body))
        }
        return response
    }

    /// Docker error bodies are `{"message": "..."}` and socktainer matches that shape (#18). A few of
    /// its routes still answer with bare text, so fall back to the body itself rather than dropping a
    /// sentence that was written for the person reading it.
    static func failureMessage(in body: Data) -> String? {
        struct Failure: Decodable { let message: String? }
        if let decoded = try? JSONDecoder().decode(Failure.self, from: body),
            let message = decoded.message?.trimmingCharacters(in: .whitespacesAndNewlines),
            !message.isEmpty
        {
            return message
        }
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text.count > 500 ? nil : text
    }
}
