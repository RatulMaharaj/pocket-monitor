import Foundation

// What the local server answers: the interface's own files, and the calls the
// interface makes for the gimbal, the LUT folder, recordings and screenshots.
final class Api {
    let gimbal = Gimbal()
    let recorder = Recorder()
    weak var camera: VirtualCamera?
    var port: UInt16 = 0
    private let web = Bundle.main.resourceURL!.appendingPathComponent("dist").standardizedFileURL
    private let work = DispatchQueue(label: "pocket.api", attributes: .concurrent)

    func handle(_ request: HTTPRequest, reply: @escaping (HTTPResponse) -> Void) {
        work.async { self.route(request, reply: reply) }
    }

    private func route(_ r: HTTPRequest, reply: @escaping (HTTPResponse) -> Void) {
        // Only the monitor window may use this server: not another site open in
        // a browser, and not a page that points a domain name at this Mac.
        let hosts = ["127.0.0.1:\(port)", "localhost:\(port)"]
        guard hosts.contains(r.headers["host"] ?? "") else { reply(HTTPResponse(status: 403, type: "text/plain")); return }
        let origin = r.headers["origin"]
        let local = origin == nil || hosts.contains { origin == "http://\($0)" }
        let type = r.headers["content-type"] ?? ""
        let trusted = r.method == "POST" && local && (type.hasPrefix("application/json") || type.hasPrefix("application/octet-stream"))
        let json = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any]

        switch r.path {
        case "/luts":
            reply(HTTPResponse(body: LutLibrary.listing()))
        case "/lut":
            if let body = LutLibrary.file(r.query["path"] ?? "") {
                reply(HTTPResponse(type: "text/plain; charset=utf-8", body: body))
            } else { reply(.notFound) }
        case "/gimbal":
            if r.method == "GET" { reply(.json(gimbal.send("get"))); return }
            guard trusted else { reply(.ok(false, status: 403)); return }
            var out: String?
            let num: (String) -> Double? = { key in (json?[key] as? NSNumber).flatMap { $0.doubleValue.isFinite ? $0.doubleValue : nil } }
            if let pan = num("pan"), let tilt = num("tilt") { out = gimbal.send("pt \(pan) \(tilt)") }
            if let zoom = num("zoom") { out = gimbal.send("zoom \(zoom)") }
            if let roll = num("roll") { out = gimbal.send("roll \(roll)") }
            reply(.json(out ?? gimbal.send("get")))
        case "/record/start":
            guard trusted else { reply(.ok(false, status: 403)); return }
            let ext = (json?["ext"] as? String) == "webm" ? "webm" : "mp4"
            if let id = recorder.start(ext: ext) { reply(.json(#"{"ok":true,"id":"\#(id)"}"#)) } else { reply(.ok(false)) }
        case "/record/chunk":
            guard trusted else { reply(.ok(false, status: 403)); return }
            reply(.ok(recorder.append(id: r.query["id"] ?? "", data: r.body), status: nil))
        case "/record/stop":
            guard trusted else { reply(.ok(false, status: 403)); return }
            recorder.stop(id: r.query["id"] ?? "") { file in
                guard let file, let body = try? JSONSerialization.data(withJSONObject: ["ok": true, "file": file]) else { reply(.ok(false, status: 404)); return }
                reply(HTTPResponse(body: body))
            }
        case "/vcam":
            if r.method == "POST" {
                guard trusted, let on = json?["on"] as? Bool else { reply(.ok(false, status: 403)); return }
                DispatchQueue.main.sync { self.camera?.set(on: on) }
            }
            reply(.json(DispatchQueue.main.sync { self.camera?.stateJSON } ?? #"{"available":false}"#))
        case "/vcam/frame":
            guard trusted else { reply(.ok(false, status: 403)); return }
            camera?.push(jpeg: r.body)
            reply(.ok(true))
        case "/save":
            guard trusted else { reply(.ok(false, status: 403)); return }
            reply(.ok(Recorder.save(name: r.query["name"] ?? "", data: r.body)))
        default:
            reply(r.method == "GET" ? file(r.path) : .notFound)
        }
    }

    private static let types = [
        "html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8", "css": "text/css; charset=utf-8",
        "json": "application/json", "webmanifest": "application/manifest+json", "svg": "image/svg+xml",
        "png": "image/png", "jpg": "image/jpeg", "ico": "image/x-icon", "woff2": "font/woff2", "ttf": "font/ttf",
    ]

    private func file(_ path: String) -> HTTPResponse {
        let target = web.appendingPathComponent(path == "/" ? "index.html" : path).standardizedFileURL
        guard target.path.hasPrefix(web.path + "/"), let body = try? Data(contentsOf: target) else { return .notFound }
        return HTTPResponse(type: Self.types[target.pathExtension.lowercased()] ?? "application/octet-stream", body: body)
    }
}
