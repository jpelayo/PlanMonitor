import Foundation

/// A parsed HTTP/1.x request. Header names are lowercased; values are trimmed.
nonisolated struct ServiceHTTPRequest: Sendable, Equatable {
    var method: String
    var path: String
    var version: String
    var headers: [(name: String, value: String)]
    var body: Data

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.method == rhs.method && lhs.path == rhs.path && lhs.version == rhs.version
            && lhs.body == rhs.body
            && lhs.headers.map(\.name) == rhs.headers.map(\.name)
            && lhs.headers.map(\.value) == rhs.headers.map(\.value)
    }

    func header(_ name: String) -> String? {
        headers.first { $0.name == name.lowercased() }?.value
    }

    func headers(named name: String) -> [String] {
        headers.filter { $0.name == name.lowercased() }.map(\.value)
    }
}

nonisolated struct ServiceHTTPResponse: Sendable, Equatable {
    var status: Int
    var headers: [(name: String, value: String)]
    var body: Data

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.status == rhs.status && lhs.body == rhs.body
            && lhs.headers.map(\.name) == rhs.headers.map(\.name)
            && lhs.headers.map(\.value) == rhs.headers.map(\.value)
    }

    init(status: Int, headers: [(name: String, value: String)] = [], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    static func json(_ value: ServiceJSON, status: Int = 200, headers: [(name: String, value: String)] = []) -> Self {
        Self(status: status, headers: [("Content-Type", "application/json")] + headers, body: value.data)
    }

    /// A status with the error body every non-200 carries: `{"error":"<code>"}`.
    static func error(_ status: Int, _ code: String, headers: [(name: String, value: String)] = []) -> Self {
        json(ServiceSnapshot.error(code), status: status, headers: headers)
    }

    func header(_ name: String) -> String? {
        headers.first { $0.name.lowercased() == name.lowercased() }?.value
    }

    /// The bytes on the wire. Every response closes the connection; a HEAD response keeps the
    /// headers (with the real length) and drops the body.
    func serialized(omitBody: Bool = false) -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        for header in headers { head += "\(header.name): \(header.value)\r\n" }
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n\r\n"
        var data = Data(head.utf8)
        if !omitBody { data.append(body) }
        return data
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 202: "Accepted"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 408: "Request Timeout"
        case 413: "Content Too Large"
        case 503: "Service Unavailable"
        default: "Error"
        }
    }
}

/// The minimal HTTP/1.x reader: just enough for `GET /v1/status` and `POST /mcp`, strict about
/// everything else so no framing trick reaches the router (plan §3).
nonisolated enum ServiceHTTPParser {
    static let maxHeaderBytes = 16 * 1024
    static let maxBodyBytes = 64 * 1024

    enum Result: Sendable, Equatable {
        /// Need more bytes.
        case incomplete
        case complete(ServiceHTTPRequest)
        /// Answer with this status (400 or 413) and close.
        case failure(status: Int, code: String)
    }

    private static let separator = Data("\r\n\r\n".utf8)

    static func parse(_ buffer: Data) -> Result {
        guard let headerEnd = buffer.range(of: separator) else {
            return buffer.count > maxHeaderBytes ? .failure(status: 413, code: "headersTooLarge") : .incomplete
        }
        let headerBytes = buffer[buffer.startIndex..<headerEnd.lowerBound]
        guard headerBytes.count <= maxHeaderBytes else { return .failure(status: 413, code: "headersTooLarge") }
        guard let headerText = String(data: headerBytes, encoding: .utf8) else {
            return .failure(status: 400, code: "badRequest")
        }

        var lines = headerText.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3 else { return .failure(status: 400, code: "badRequest") }
        let method = String(requestLine[0])
        let target = String(requestLine[1])
        let version = String(requestLine[2])
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else { return .failure(status: 400, code: "badVersion") }
        guard !method.isEmpty, method.allSatisfy({ $0.isLetter && $0.isUppercase }) else {
            return .failure(status: 400, code: "badRequest")
        }
        guard target.hasPrefix("/") else { return .failure(status: 400, code: "badRequest") }

        var headers: [(name: String, value: String)] = []
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .failure(status: 400, code: "badRequest") }
            let name = line[line.startIndex..<colon]
            // No whitespace before the colon (RFC 9112 §5.1), and no obsolete line folding.
            guard !name.isEmpty, !name.contains(" "), !name.contains("\t"),
                  !line.hasPrefix(" "), !line.hasPrefix("\t") else {
                return .failure(status: 400, code: "badRequest")
            }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers.append((name.lowercased(), value))
        }

        // Only Content-Length framing: anything chunked or ambiguous is refused outright.
        if headers.contains(where: { $0.name == "transfer-encoding" }) {
            return .failure(status: 400, code: "transferEncoding")
        }
        let lengths = headers.filter { $0.name == "content-length" }.map(\.value)
        guard lengths.count <= 1 else { return .failure(status: 400, code: "contentLength") }
        var bodyLength = 0
        if let length = lengths.first {
            guard !length.isEmpty, length.allSatisfy(\.isASCIIDigit), let value = Int(length) else {
                return .failure(status: 400, code: "contentLength")
            }
            bodyLength = value
        }
        guard bodyLength <= maxBodyBytes else { return .failure(status: 413, code: "bodyTooLarge") }

        let bodyStart = headerEnd.upperBound
        let available = buffer.distance(from: bodyStart, to: buffer.endIndex)
        guard available >= bodyLength else { return .incomplete }
        let body = Data(buffer[bodyStart..<buffer.index(bodyStart, offsetBy: bodyLength)])

        // The query string plays no part in routing.
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        return .complete(ServiceHTTPRequest(method: method, path: path, version: version, headers: headers, body: body))
    }
}

private extension Character {
    nonisolated var isASCIIDigit: Bool { isASCII && isNumber }
}
