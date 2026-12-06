import Foundation
import Network

/// A tiny HTTP/1.1 server used to serve media files and live streams to TVs
/// on the local Wi-Fi network. It supports GET, HEAD, POST and byte ranges.
public final class HTTPServer {
    public struct Request {
        public let method: String
        public let path: String
        public let query: [String: String]
        public let headers: [String: String]
        public let body: Data
    }

    public enum Body {
        case data(Data)
        case file(URL)
        /// The response is produced later (for example after a network fetch).
        case deferred((@escaping (Response) -> Void) -> Void)
    }

    public struct Response {
        public var status: Int
        public var contentType: String
        public var body: Body
        public var extraHeaders: [String: String]

        public init(status: Int = 200, contentType: String, body: Body, extraHeaders: [String: String] = [:]) {
            self.status = status
            self.contentType = contentType
            self.body = body
            self.extraHeaders = extraHeaders
        }

        public static func text(_ text: String, status: Int = 200, contentType: String = "text/plain; charset=utf-8") -> Response {
            Response(status: status, contentType: contentType, body: .data(Data(text.utf8)))
        }

        public static let notFound = Response.text("Not found", status: 404)
    }

    public typealias Handler = (Request) -> Response

    public let port: UInt16
    private let handler: Handler
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "http.server", qos: .userInitiated)

    public private(set) var isRunning = false
    /// True when the listener stopped by itself (for example after the app was suspended).
    public private(set) var hasFailed = false

    public init(port: UInt16, handler: @escaping Handler) {
        self.port = port
        self.handler = handler
    }

    public func start() throws {
        guard listener == nil else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.isRunning = true
            case .failed:
                self?.isRunning = false
                self?.hasFailed = true
            case .cancelled: self?.isRunning = false
            default: break
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 512 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let parsed = HTTPServer.parse(buffer) {
                if parsed.missingBody > 0 && !isComplete && error == nil {
                    self.receiveRequest(on: connection, buffer: buffer)
                    return
                }
                self.respond(to: parsed.request, on: connection)
            } else if isComplete || error != nil || buffer.count > 25_000_000 {
                connection.cancel()
            } else {
                self.receiveRequest(on: connection, buffer: buffer)
            }
        }
    }

    /// Parses a raw HTTP request. Returns nil until the header block is complete.
    static func parse(_ buffer: Data) -> (request: Request, missingBody: Int)? {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: buffer[buffer.startIndex..<headerEnd.lowerBound], encoding: .utf8) else { return nil }
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines {
            guard let idx = line.firstIndex(of: ":") else { continue }
            let key = line[..<idx].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: idx)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }
        let target = String(requestLine[1])
        let comps = URLComponents(string: target)
        var query: [String: String] = [:]
        comps?.queryItems?.forEach { query[$0.name] = $0.value ?? "" }
        let body = buffer[headerEnd.upperBound...]
        let expected = Int(headers["content-length"] ?? "0") ?? 0
        let request = Request(
            method: String(requestLine[0]).uppercased(),
            path: comps?.percentEncodedPath.removingPercentEncoding ?? target,
            query: query,
            headers: headers,
            body: Data(body.prefix(expected))
        )
        return (request, max(0, expected - body.count))
    }

    /// Parses a "bytes=start-end" Range header for a resource of the given size.
    static func parseRange(_ header: String?, size: Int) -> ClosedRange<Int>? {
        guard let header, header.hasPrefix("bytes="), size > 0 else { return nil }
        let spec = header.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { return nil }
        if parts[0].isEmpty {
            guard let suffix = Int(parts[1]), suffix > 0 else { return nil }
            return max(0, size - suffix)...(size - 1)
        }
        guard let start = Int(parts[0]), start < size else { return nil }
        let end = Int(parts[1]).map { min($0, size - 1) } ?? (size - 1)
        guard end >= start else { return nil }
        return start...end
    }

    private func respond(to request: Request, on connection: NWConnection) {
        let response: Response
        if request.method == "OPTIONS" {
            response = .text("")
        } else {
            response = handler(request)
        }
        send(response, for: request, on: connection)
    }

    private func send(_ response: Response, for request: Request, on connection: NWConnection) {
        if case .deferred(let produce) = response.body {
            produce { [weak self] later in
                self?.queue.async { self?.send(later, for: request, on: connection) }
            }
            return
        }
        var headers = response.extraHeaders
        headers["Content-Type"] = response.contentType
        headers["Access-Control-Allow-Origin"] = "*"
        headers["Access-Control-Allow-Headers"] = "*"
        headers["Access-Control-Allow-Methods"] = "GET, HEAD, POST, OPTIONS"
        headers["Connection"] = "close"
        headers["Cache-Control"] = headers["Cache-Control"] ?? "no-cache"

        switch response.body {
        case .data(let data):
            var status = response.status
            var payload = data
            if status == 200, let range = HTTPServer.parseRange(request.headers["range"], size: data.count) {
                status = 206
                payload = data.subdata(in: range.lowerBound..<(range.upperBound + 1))
                headers["Content-Range"] = "bytes \(range.lowerBound)-\(range.upperBound)/\(data.count)"
            }
            headers["Accept-Ranges"] = "bytes"
            headers["Content-Length"] = "\(payload.count)"
            let head = HTTPServer.header(status: status, headers: headers)
            let out = request.method == "HEAD" ? head : head + payload
            connection.send(content: out, completion: .contentProcessed { _ in connection.cancel() })
        case .file(let url):
            sendFile(url, request: request, headers: headers, connection: connection)
        case .deferred:
            connection.cancel()
        }
    }

    private func sendFile(_ url: URL, request: Request, headers: [String: String], connection: NWConnection) {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue else {
            let head = HTTPServer.header(status: 404, headers: ["Content-Length": "0", "Connection": "close"])
            connection.send(content: head, completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        var headers = headers
        var status = 200
        var range = 0...(max(size, 1) - 1)
        if let requested = HTTPServer.parseRange(request.headers["range"], size: size) {
            status = 206
            range = requested
            headers["Content-Range"] = "bytes \(requested.lowerBound)-\(requested.upperBound)/\(size)"
        }
        let length = size == 0 ? 0 : range.count
        headers["Accept-Ranges"] = "bytes"
        headers["Content-Length"] = "\(length)"
        let head = HTTPServer.header(status: status, headers: headers)
        if request.method == "HEAD" || length == 0 {
            try? handle.close()
            connection.send(content: head, completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        try? handle.seek(toOffset: UInt64(range.lowerBound))
        connection.send(content: head, completion: .contentProcessed { _ in })
        streamChunks(handle: handle, remaining: length, connection: connection)
    }

    private func streamChunks(handle: FileHandle, remaining: Int, connection: NWConnection) {
        let chunkSize = min(remaining, 256 * 1024)
        guard chunkSize > 0, let chunk = try? handle.read(upToCount: chunkSize), !chunk.isEmpty else {
            try? handle.close()
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        connection.send(content: chunk, completion: .contentProcessed { [weak self] error in
            if error != nil {
                try? handle.close()
                connection.cancel()
                return
            }
            self?.streamChunks(handle: handle, remaining: remaining - chunk.count, connection: connection)
        })
    }

    static func header(status: Int, headers: [String: String]) -> Data {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 206: reason = "Partial Content"
        case 404: reason = "Not Found"
        case 400: reason = "Bad Request"
        default: reason = "OK"
        }
        var text = "HTTP/1.1 \(status) \(reason)\r\n"
        for (key, value) in headers.sorted(by: { $0.key < $1.key }) {
            text += "\(key): \(value)\r\n"
        }
        text += "\r\n"
        return Data(text.utf8)
    }
}
