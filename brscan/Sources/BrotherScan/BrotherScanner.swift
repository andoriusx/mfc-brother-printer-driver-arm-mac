import Foundation

// Brother-Netzwerk-Scanprotokoll (TCP 54921), ermittelt am MFC-9970CDW.
//
// Ablauf:  Gerät -> "+OK 200\r\n"  (oder "-NG 401\r\n" = belegt)
//          Client -> ESC I \n R=x,y \n M=.. \n D=.. \n 0x80      (Lease anfordern)
//          Gerät -> 00 LL 00 "xdpi,ydpi,adf,mm_b,px_b,mm_h,px_h," 00
//          Client -> ESC X \n R= M= C= J= B= N= A= D= G= L= \n 0x80   (Scan starten)
//          Gerät -> Pakete, zuletzt ein einzelnes 0x80
// Paket:   Typ(1) | Kopf-Restlänge uint16 LE | Kopf-Rest (Seite uint16 LE an Byte 3) |
//          bei 0x40/0x42/0x64 zusätzlich Nutzlänge uint16 LE + Nutzdaten.
//          0x40 = Rohzeile, 0x42 = PackBits-Zeile, 0x64 = JPEG-Teil, 0x82 = Seitenende.
// Status:  ESC D \n ADF \n 0x80  ->  0x80 Papier im Einzug, 0xC2 leer.

public enum ScanError: Error, CustomStringConvertible {
    case network(String)
    case busy
    case protocolError(String)

    public var description: String {
        switch self {
        case .network(let s): return "Netzwerkfehler: \(s)"
        case .busy: return "Scanner ist belegt (-NG 401). Läuft noch der Brother-Treiber („Brother Scanner“) oder ein anderer Scan?"
        case .protocolError(let s): return "Protokollfehler: \(s)"
        }
    }
}

public enum ColorMode: String, CaseIterable {
    case color, gray, bw

    var wireMode: String { [.color: "CGRAY", .gray: "GRAY64", .bw: "TEXT"][self]! }
    var wireCompression: String { [.color: "JPEG", .gray: "NONE", .bw: "RLENGTH"][self]! }
}

public enum FeederStatus: String {
    case loaded = "Papier im Einzug"
    case empty = "Einzug leer"
    case unknown = "unbekannt"
}

public struct ScanOptions {
    public var resolution: Int = 300
    public var mode: ColorMode = .color
    public var duplex: Bool = false
    /// Scanbereich in mm (Breite, Höhe) ab oberer linker Ecke. nil = volle Breite, A4-Höhe.
    public var areaMM: (width: Double, height: Double)? = nil
    /// Offset des Scanbereichs in mm (für Ausschnitte, z. B. aus der Vorschau).
    public var offsetMM: (x: Double, y: Double) = (0, 0)
    /// Bei beidseitigem Scan leere Rückseiten weglassen.
    public var skipBlankBacks: Bool = false
    public var brightness: Int = 50
    public var contrast: Int = 50
    public init() {}
}

/// Eine gescannte Seite. `pixels` je nach Modus: JPEG-Daten, 8-bit-Grau-Zeilen oder 1-bit-Zeilen.
public struct ScannedPage {
    public enum Content {
        case jpeg(Data)
        case gray8(Data, width: Int, height: Int)
        case bw1(Data, width: Int, height: Int, bytesPerRow: Int)
    }
    public let number: Int
    public let content: Content
    public let resolution: Int
}

public struct ScanInfo {
    public let xdpi: Int, ydpi: Int
    public let feederUsed: Bool
    public let widthMM: Int, widthPx: Int
    public let heightMM: Int, heightPx: Int
}

public final class BrotherScanner {
    public let host: String
    public let port: UInt16
    /// Wie lange ohne Daten gewartet wird, bevor der Scan als hängend gilt.
    public var idleTimeout: TimeInterval = 30
    /// Wie oft bei „-NG 401“ (belegt) im Sekundenabstand neu verbunden wird.
    public var busyRetries = 0
    public var log: (String) -> Void = { _ in }

    public init(host: String, port: UInt16 = 54921) {
        self.host = host
        self.port = port
    }

    // MARK: Status

    public func feederStatus() throws -> FeederStatus {
        let c = try open()
        try c.send(command("D", ["ADF"]))
        // Wach antwortet das Gerät sofort; im Energiesparmodus gar nicht. Kurz warten,
        // sonst hält die regelmäßige Abfrage des Einzug-Wächters den Scanner dauernd belegt.
        guard let d = try c.receive(timeout: 1.5), let b = d.first else { return .unknown }
        switch b {
        case 0x80: return .loaded
        case 0xC2: return .empty
        default: return .unknown
        }
    }

    // MARK: Scan

    /// Scannt alle Seiten (Flachbett: eine; Einzug: bis er leer ist).
    /// `onPage` wird aufgerufen, sobald eine Seite vollständig ist.
    @discardableResult
    public func scan(_ o: ScanOptions, onPage: ((ScannedPage) -> Void)? = nil) throws -> (ScanInfo, [ScannedPage]) {
        let c = try open()
        let r = "\(o.resolution),\(o.resolution)"
        let d = o.duplex ? "DUP" : "SIN"

        try c.send(command("I", ["R=\(r)", "M=\(o.mode.wireMode)", "D=\(d)"]))
        let info = try readLease(c)
        log("Lease: \(info)")

        let mmToPx = { (mm: Double, dpi: Int) in Int((mm * Double(dpi) / 25.4).rounded()) }
        let x0 = min(mmToPx(o.offsetMM.x, info.xdpi), info.widthPx - 1)
        let y0 = mmToPx(o.offsetMM.y, info.ydpi)
        let widthPx = o.areaMM.map { min(mmToPx($0.width, info.xdpi), info.widthPx - x0) } ?? (info.widthPx - x0)
        var heightPx = o.areaMM.map { mmToPx($0.height, info.ydpi) } ?? mmToPx(297, info.ydpi)
        if info.heightPx > 0 { heightPx = min(heightPx, info.heightPx - y0) }

        try c.send(command("X", [
            "R=\(r)", "M=\(o.mode.wireMode)", "C=\(o.mode.wireCompression)", "J=MID",
            "B=\(o.brightness)", "N=\(o.contrast)", "A=\(x0),\(y0),\(x0 + widthPx),\(y0 + heightPx)",
            "D=\(d)", "G=1", "L=128",
        ]))

        var parser = PacketParser(mode: o.mode, widthPx: widthPx, resolution: info.xdpi)
        var pages: [ScannedPage] = []
        while true {
            guard let chunk = try c.receive(timeout: idleTimeout) else {
                throw ScanError.protocolError("keine Daten seit \(Int(idleTimeout)) s (Papierstau?)")
            }
            if chunk.isEmpty { throw ScanError.protocolError("Verbindung vorzeitig beendet") }
            let (done, finished) = try parser.feed(chunk)
            for p in finished { pages.append(p); onPage?(p) }
            if done { break }
        }
        return (info, pages)
    }

    /// Wertet einen mitgeschnittenen Datenstrom aus (Entwicklung/Tests, ohne Gerät).
    public static func replay(_ capture: Data, mode: ColorMode) throws -> (ScanInfo, [ScannedPage]) {
        let b = [UInt8](capture)
        guard let r = capture.range(of: Data("+OK 200\r\n".utf8)) else { throw ScanError.protocolError("kein +OK 200") }
        var i = r.upperBound
        let ll = Int(b[i + 1])
        let n = String(decoding: b[(i + 3)..<(i + 2 + ll)], as: UTF8.self).split(separator: ",").compactMap { Int($0) }
        let info = ScanInfo(xdpi: n[0], ydpi: n[1], feederUsed: n[2] == 1, widthMM: n[3], widthPx: n[4], heightMM: n[5], heightPx: n[6])
        i += 3 + ll
        var parser = PacketParser(mode: mode, widthPx: info.widthPx, resolution: info.xdpi)
        let (done, pages) = try parser.feed(capture.subdata(in: i..<capture.count))
        guard done else { throw ScanError.protocolError("Mitschnitt ohne Scanende") }
        return (info, pages)
    }

    // MARK: Intern

    private func open() throws -> Connection {
        var attempt = 0
        while true {
            do { return try openOnce() } catch ScanError.busy where attempt < busyRetries {
                attempt += 1
                log("Scanner belegt – neuer Versuch \(attempt)/\(busyRetries)")
                Thread.sleep(forTimeInterval: 1)
            }
        }
    }

    private func openOnce() throws -> Connection {
        let c = try Connection(host: host, port: port, timeout: 5)
        var greet = Data()
        while !greet.contains(0x0A) {
            guard let d = try c.receive(timeout: 5), !d.isEmpty else {
                throw ScanError.network("keine Begrüßung vom Scanner")
            }
            greet.append(d)
        }
        let s = String(decoding: greet, as: UTF8.self)
        if s.hasPrefix("-NG 401") { throw ScanError.busy }
        guard s.hasPrefix("+OK 200") else { throw ScanError.protocolError("unerwartete Begrüßung: \(s)") }
        return c
    }

    private func command(_ letter: Character, _ params: [String]) -> Data {
        var d = Data([0x1B])
        d.append(contentsOf: Array("\(letter)\n".utf8))
        for p in params { d.append(contentsOf: Array("\(p)\n".utf8)) }
        d.append(0x80)
        return d
    }

    private func readLease(_ c: Connection) throws -> ScanInfo {
        var buf = Data()
        while true {
            if buf.count >= 3 {
                let total = 3 + Int(buf[buf.startIndex + 1])
                if buf.count >= total { break }
            }
            guard let d = try c.receive(timeout: 10), !d.isEmpty else {
                throw ScanError.protocolError("keine Lease-Antwort")
            }
            buf.append(d)
        }
        let b = [UInt8](buf)
        guard b[0] == 0 else {
            throw ScanError.protocolError("Lease-Antwort beginnt mit \(String(format: "%02x", b[0]))")
        }
        let text = String(decoding: b[3..<(3 + Int(b[1]) - 1)], as: UTF8.self)
        let n = text.split(separator: ",").compactMap { Int($0) }
        guard n.count >= 7 else { throw ScanError.protocolError("Lease unlesbar: \(text)") }
        return ScanInfo(xdpi: n[0], ydpi: n[1], feederUsed: n[2] == 1,
                        widthMM: n[3], widthPx: n[4], heightMM: n[5], heightPx: n[6])
    }
}

/// Zerlegt den Datenstrom in Seiten. Pakete verschiedener Seiten dürfen sich abwechseln (Duplex).
struct PacketParser {
    let mode: ColorMode
    let widthPx: Int
    let resolution: Int
    private var buf = [UInt8]()
    private var pos = 0
    private var data: [Int: Data] = [:]
    private var rows: [Int: Int] = [:]
    private var rowBytes: [Int: Int] = [:]
    /// Beim Duplex meldet das Gerät die Rückseite (gerade Nummer) VOR der Vorderseite fertig.
    /// Fertige Seiten warten hier, bis alle kleineren Nummern ausgegeben sind.
    private var pending: [Int: ScannedPage] = [:]
    private var nextPage = 1

    init(mode: ColorMode, widthPx: Int, resolution: Int) {
        self.mode = mode; self.widthPx = widthPx; self.resolution = resolution
    }

    /// Gibt zurück, ob der Scan beendet ist, und die in diesem Schritt fertig gewordenen Seiten.
    mutating func feed(_ chunk: Data) throws -> (Bool, [ScannedPage]) {
        buf.append(contentsOf: chunk)
        var finished: [ScannedPage] = []
        while pos < buf.count {
            let t = buf[pos]
            if t == 0x80 {
                // Scanende: Übriges (z. B. Lücken in der Nummerierung) sortiert ausgeben
                finished += pending.keys.sorted().compactMap { pending.removeValue(forKey: $0) }
                return (true, finished)
            }
            guard buf.count - pos >= 3 else { break }
            let hl = Int(buf[pos + 1]) | Int(buf[pos + 2]) << 8
            guard buf.count - pos >= 3 + hl else { break }
            let page = hl >= 2 ? Int(buf[pos + 3]) | Int(buf[pos + 4]) << 8 : 0
            switch t {
            case 0x40, 0x42, 0x64:
                guard buf.count - pos >= 5 + hl else { return (false, finished) }
                let ln = Int(buf[pos + 3 + hl]) | Int(buf[pos + 4 + hl]) << 8
                let start = pos + 5 + hl
                guard buf.count >= start + ln else { return (false, finished) }
                let payload = buf[start..<(start + ln)]
                switch t {
                case 0x64:
                    data[page, default: Data()].append(contentsOf: payload)
                case 0x40:
                    data[page, default: Data()].append(contentsOf: payload)
                    rows[page, default: 0] += 1; rowBytes[page] = ln
                default: // 0x42 PackBits
                    let row = PacketParser.unpackBits(payload)
                    data[page, default: Data()].append(contentsOf: row)
                    rows[page, default: 0] += 1; rowBytes[page] = row.count
                }
                pos = start + ln
            case 0x82:
                pos += 3 + hl
                pending[page] = makePage(page)
                while let p = pending.removeValue(forKey: nextPage) {
                    finished.append(p)
                    nextPage += 1
                }
            default:
                throw ScanError.protocolError(String(format: "unbekannter Pakettyp %02x", t))
            }
        }
        // Verarbeitete Bytes verwerfen, damit der Puffer klein bleibt
        if pos > 1 << 20 { buf.removeFirst(pos); pos = 0 }
        return (false, finished)
    }

    private mutating func makePage(_ n: Int) -> ScannedPage {
        let d = data.removeValue(forKey: n) ?? Data()
        let h = rows.removeValue(forKey: n) ?? 0
        let rb = rowBytes.removeValue(forKey: n) ?? 0
        switch mode {
        case .color: return ScannedPage(number: n, content: .jpeg(d), resolution: resolution)
        case .gray: return ScannedPage(number: n, content: .gray8(d, width: rb, height: h), resolution: resolution)
        case .bw: return ScannedPage(number: n, content: .bw1(d, width: rb * 8, height: h, bytesPerRow: rb), resolution: resolution)
        }
    }

    static func unpackBits(_ s: ArraySlice<UInt8>) -> [UInt8] {
        var out = [UInt8](); var i = s.startIndex
        while i < s.endIndex {
            let v = s[i]; i += 1
            if v == 0x80 { continue }
            if v > 0x80 {
                guard i < s.endIndex else { break }
                out.append(contentsOf: repeatElement(s[i], count: 0x101 - Int(v))); i += 1
            } else {
                let n = Int(v) + 1
                out.append(contentsOf: s[i..<min(i + n, s.endIndex)]); i += n
            }
        }
        return out
    }
}
