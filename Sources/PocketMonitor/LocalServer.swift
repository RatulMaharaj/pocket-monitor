import Foundation
import Network

// A small web server that only this Mac can reach. The monitor window loads the
// interface from it, and the interface calls back to it for the things a web
// page cannot do alone: moving the gimbal, reading the LUT folder, writing files.

struct HTTPRequest {
    var method = "GET"
    var path = "/"
    var query: [String: String] = [:]
    var headers: [String: String] = [:]
    var body = Data()
}

struct HTTPResponse {
    var status = 200
    var type = "application/json"
    var body = Data()

    static func json(_ text: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, type: "application/json", body: Data(text.utf8))
    }
    static func ok(_ ok: Bool, status: Int? = nil) -> HTTPResponse {
        json(ok ? #"{"ok":true}"# : #"{"ok":false}"#, status: status ?? (ok ? 200 : 400))
    }
    static let notFound = HTTPResponse(status: 404, type: "text/plain", body: Data("Not found".utf8))
}

final class LocalServer {
    typealias Handler = (HTTPRequest, @escaping (HTTPResponse) -> Void) -> Void

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "pocket.server", attributes: .concurrent)
    private let handler: Handler
    private(set) var port: UInt16 = 0
    private static let maxBody = 256 << 20

    init(handler: @escaping Handler) { self.handler = handler }

    /// Listens on the preferred port so saved settings (which browsers key by
    /// address) survive a relaunch, or on any free port when that one is taken.
    func start(preferred: UInt16) -> Bool {
        if listen(on: preferred) { return true }
        return listen(on: 0)
    }

    private func listen(on wanted: UInt16) -> Bool {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: wanted) ?? .any)
        guard let l = try? NWListener(using: params) else { return false }
        let ready = DispatchSemaphore(value: 0)
        var ok = false
        l.stateUpdateHandler = { state in
            switch state {
            case .ready: ok = true; ready.signal()
            case .failed, .cancelled: ready.signal()
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: self.queue)
            self.receive(c, buffer: Data())
        }
        l.start(queue: queue)
        _ = ready.wait(timeout: .now() + 3)
        guard ok, let p = l.port?.rawValue else { l.cancel(); return false }
        l.stateUpdateHandler = nil
        listener = l
        port = p
        return true
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let head = buf.range(of: Data("\r\n\r\n".utf8)) {
                guard var request = Self.parseHead(buf.subdata(in: buf.startIndex..<head.lowerBound)) else { c.cancel(); return }
                let need = Int(request.headers["content-length"] ?? "") ?? 0
                guard need >= 0, need <= Self.maxBody else { c.cancel(); return }
                let have = buf.count - (head.upperBound - buf.startIndex)
                if have >= need {
                    request.body = buf.subdata(in: head.upperBound..<(head.upperBound + need))
                    self.handler(request) { response in self.send(response, on: c) }
                    return
                }
            } else if buf.count > 64 << 10 {
                c.cancel(); return
            }
            if done || error != nil { c.cancel(); return }
            self.receive(c, buffer: buf)
        }
    }

    private static func parseHead(_ data: Data) -> HTTPRequest? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return nil }
        var request = HTTPRequest()
        request.method = String(first[0])
        let target = String(first[1])
        let parts = target.split(separator: "?", maxSplits: 1)
        request.path = String(parts.first ?? "/").removingPercentEncoding ?? "/"
        if parts.count == 2 {
            for pair in parts[1].split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                let key = String(kv[0]).removingPercentEncoding ?? ""
                let value = kv.count == 2 ? String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? "" : ""
                request.query[key] = value
            }
        }
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            request.headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return request
    }

    private func send(_ response: HTTPResponse, on c: NWConnection) {
        let reason = [200: "OK", 400: "Bad Request", 403: "Forbidden", 404: "Not Found"][response.status] ?? "OK"
        var out = Data("""
        HTTP/1.1 \(response.status) \(reason)\r
        Content-Type: \(response.type)\r
        Content-Length: \(response.body.count)\r
        Cache-Control: no-store\r
        Connection: close\r
        \r

        """.utf8)
        out.append(response.body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }
}
