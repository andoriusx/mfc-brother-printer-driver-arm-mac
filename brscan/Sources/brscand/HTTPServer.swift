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
                          405: "Method Not Allowed", 408: "Request Timeout", 409: "Conflict",
                          413: "Payload Too Large", 500: "Internal Server Error", 503: "Service Unavailable"]
}

/// Grenzen gegen fehlerhafte oder böswillige Anfragen aus dem WLAN.
/// eSCL-Anfragen sind winzig (Scan-Einstellungen als XML, wenige KB).
enum HTTPLimits {
    static let maxHeader = 16 * 1024          // Kopfzeilen
    static let maxBody = 256 * 1024           // Rumpf
    static let readTimeout: TimeInterval = 20 // bis die Anfrage vollständig ist
    static let maxConnections = 64            // gleichzeitig offene Verbindungen
}

/// Ergebnis der Analyse eines Puffers.
enum ParseResult {
    case incomplete
    case complete(HTTPRequest)
    case invalid(Int)   // HTTP-Status für die Ablehnung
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

    private var openConnections = 0   // nur auf `queue` verändert

    private func accept(_ c: NWConnection) {
        guard openConnections < HTTPLimits.maxConnections else {
            log("Zu viele Verbindungen – lehne \(c.endpoint) ab")
            c.cancel(); return
        }
        openConnections += 1
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled: self?.openConnections -= 1
            case .failed: c.cancel()   // löst .cancelled aus
            default: break
            }
        }
        c.start(queue: queue)
        // Wer die Anfrage nicht rechtzeitig vollständig schickt, fliegt raus.
        let timeout = DispatchWorkItem { [weak self] in
            self?.send(.text(408), on: c, method: "GET")
        }
        queue.asyncAfter(deadline: .now() + HTTPLimits.readTimeout, execute: timeout)
        read(c, buffer: Data(), timeout: timeout)
    }

    private func read(_ c: NWConnection, buffer: Data, timeout: DispatchWorkItem) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, err in
            guard let self, !timeout.isCancelled else { return }
            var buf = buffer
            if let data { buf.append(data) }
            switch HTTPServer.parse(buf) {
            case .complete(let req):
                timeout.cancel()
                self.handler(req) { resp in self.queue.async { self.send(resp, on: c, method: req.method) } }
            case .invalid(let status):
                timeout.cancel()
                log("Ungültige Anfrage von \(c.endpoint) abgelehnt (\(status))")
                self.send(.text(status), on: c, method: "GET")
            case .incomplete:
                if done || err != nil {
                    timeout.cancel(); c.cancel()
                } else {
                    self.read(c, buffer: buf, timeout: timeout)
                }
            }
        }
    }

    private func send(_ r: HTTPResponse, on c: NWConnection, method: String) {
        if case .cancelled = c.state { return }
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

    /// Analysiert den Puffer: vollständige Anfrage, fehlende Daten oder Ablehnung.
    static func parse(_ buf: Data) -> ParseResult {
        guard let end = buf.range(of: Data("\r\n\r\n".utf8)) else {
            return buf.count > HTTPLimits.maxHeader ? .invalid(413) : .incomplete
        }
        guard end.lowerBound - buf.startIndex <= HTTPLimits.maxHeader else { return .invalid(413) }
        let head = String(decoding: buf[buf.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let reqLine = lines.removeFirst().split(separator: " ")
        guard reqLine.count >= 2 else { return .invalid(400) }
        var headers: [String: String] = [:]
        for l in lines {
            guard let i = l.firstIndex(of: ":") else { continue }
            headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        var body = Data(buf[end.upperBound...])
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            switch dechunk(body) {
            case .some(.some(let decoded)): body = decoded
            case .some(.none): return .invalid(400)
            case .none: return body.count > HTTPLimits.maxBody * 2 ? .invalid(413) : .incomplete
            }
        } else {
            guard let len = Int(headers["content-length"] ?? "0"), len >= 0 else { return .invalid(400) }
            guard len <= HTTPLimits.maxBody else { return .invalid(413) }
            guard body.count >= len else { return .incomplete }
            body = body.prefix(len)
        }
        // Pfad ohne Schema/Host (manche Clients senden absolute URIs)
        var path = String(reqLine[1])
        if let r = path.range(of: "://"), let slash = path[r.upperBound...].firstIndex(of: "/") {
            path = String(path[slash...])
        }
        return .complete(HTTPRequest(method: String(reqLine[0]), path: path, headers: headers, body: body))
    }

    /// nil = noch unvollständig, .some(nil) = ungültig, .some(Daten) = fertig.
    static func dechunk(_ d: Data) -> Data?? {
        var out = Data(); var i = d.startIndex
        while true {
            guard let le = d[i...].range(of: Data("\r\n".utf8)) else { return nil }
            let sizeStr = String(decoding: d[i..<le.lowerBound], as: UTF8.self).split(separator: ";").first ?? ""
            let hex = sizeStr.trimmingCharacters(in: .whitespaces)
            guard !hex.isEmpty, hex.count <= 8, hex.allSatisfy(\.isHexDigit),
                  let size = Int(hex, radix: 16) else { return .some(nil) }
            i = le.upperBound
            if size == 0 { return .some(out) }
            guard out.count + size <= HTTPLimits.maxBody else { return .some(nil) }
            guard d.endIndex - i >= size + 2 else { return nil }
            out.append(d[i..<(i + size)]); i += size + 2
        }
    }
}
