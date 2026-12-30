import Foundation
import Network

struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]   // Schlüssel klein geschrieben
    let body: Data
}

struct HTTPResponse {
    var status: Int
    var headers: [String: String] = [:]
    var body = Data()

    static func text(_ status: Int, _ s: String = "") -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "text/plain; charset=utf-8"], body: Data(s.utf8))
    }
    static func xml(_ s: String) -> HTTPResponse {
        HTTPResponse(status: 200, headers: ["Content-Type": "text/xml"], body: Data(s.utf8))
    }

    static let reasons = [200: "OK", 201: "Created", 400: "Bad Request", 404: "Not Found",
                          405: "Method Not Allowed", 409: "Conflict", 500: "Internal Server Error",
                          503: "Service Unavailable"]
}

/// Minimaler HTTP/1.1-Server: eine Anfrage je Verbindung („Connection: close“).
/// Der Handler antwortet über einen Rückruf, damit Antworten warten können (z. B. auf die nächste Seite).
final class HTTPServer {
    typealias Handler = (HTTPRequest, @escaping (HTTPResponse) -> Void) -> Void
    private let listener: NWListener
    private let queue = DispatchQueue(label: "http")
    private let handler: Handler

    init(port: UInt16, service: NWListener.Service?, handler: @escaping Handler) throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port)!)
        listener.service = service
        self.handler = handler
    }

    func start() {
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: log("HTTP-Server bereit auf Port \(self.listener.port?.rawValue ?? 0)")
            case .failed(let e): log("HTTP-Server Fehler: \(e)"); exit(1)
            default: break
            }
        }
        listener.serviceRegistrationUpdateHandler = { change in
            if case .add(let ep) = change { log("Bonjour angemeldet: \(ep)") }
        }
        listener.newConnectionHandler = { [weak self] c in self?.accept(c) }
        listener.start(queue: queue)
    }

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        read(c, buffer: Data())
    }

    private func read(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if let req = HTTPServer.parse(buf) {
                self.handler(req) { resp in self.send(resp, on: c, method: req.method) }
            } else if done || err != nil {
                c.cancel()
            } else {
                self.read(c, buffer: buf)
            }
        }
    }

    private func send(_ r: HTTPResponse, on c: NWConnection, method: String) {
        var head = "HTTP/1.1 \(r.status) \(HTTPResponse.reasons[r.status] ?? "")\r\n"
        var h = r.headers
        h["Content-Length"] = String(r.body.count)
        h["Connection"] = "close"
        h["Server"] = "brscand"
        for (k, v) in h { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        var out = Data(head.utf8)
        if method != "HEAD" { out.append(r.body) }
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }

    /// Gibt eine vollständige Anfrage zurück oder nil, wenn noch Daten fehlen.
    static func parse(_ buf: Data) -> HTTPRequest? {
        guard let end = buf.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: buf[buf.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let reqLine = lines.removeFirst().split(separator: " ")
        guard reqLine.count >= 2 else { return HTTPRequest(method: "BAD", path: "", headers: [:], body: Data()) }
        var headers: [String: String] = [:]
        for l in lines {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        var body = Data(buf[end.upperBound...])
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            guard let decoded = dechunk(body) else { return nil }
            body = decoded
        } else {
            let len = Int(headers["content-length"] ?? "0") ?? 0
            guard body.count >= len else { return nil }
            body = body.prefix(len)
        }
        // Pfad ohne Schema/Host (manche Clients senden absolute URIs)
        var path = String(reqLine[1])
        if let r = path.range(of: "://"), let slash = path[r.upperBound...].firstIndex(of: "/") {
            path = String(path[slash...])
        }
        return HTTPRequest(method: String(reqLine[0]), path: path, headers: headers, body: body)
    }

    static func dechunk(_ d: Data) -> Data? {
        var out = Data(); var i = d.startIndex
        while true {
            guard let le = d[i...].range(of: Data("\r\n".utf8)) else { return nil }
            let sizeStr = String(decoding: d[i..<le.lowerBound], as: UTF8.self).split(separator: ";").first ?? ""
            guard let size = Int(sizeStr.trimmingCharacters(in: .whitespaces), radix: 16) else { return nil }
            i = le.upperBound
            if size == 0 { return out }
            guard d.endIndex >= i + size + 2 else { return nil }
            out.append(d[i..<(i + size)]); i += size + 2
        }
    }
}
