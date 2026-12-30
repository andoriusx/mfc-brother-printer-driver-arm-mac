import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import BrotherScan

/// Gemeinsamer Zugriff auf das Gerät: alle Verbindungen laufen über eine serielle Warteschlange,
/// damit Statusabfragen und Scans sich nie überschneiden.
final class Device {
    let scanner: BrotherScanner
    let queue = DispatchQueue(label: "device")
    private let lock = NSLock()
    private var _status: FeederStatus = .unknown
    private var _statusTime = Date.distantPast
    private(set) var busyScanning = false
    var lastScanEnd = Date.distantPast

    init(host: String) {
        scanner = BrotherScanner(host: host)
        scanner.idleTimeout = 60
        scanner.busyRetries = 3
    }

    var cachedStatus: (FeederStatus, Date) {
        lock.lock(); defer { lock.unlock() }
        return (_status, _statusTime)
    }

    /// Fragt den Einzug ab (synchron auf der Gerätewarteschlange). Während eines Scans: letzter Wert.
    func refreshStatus() -> FeederStatus {
        queue.sync {
            if busyScanning { return cachedStatus.0 }
            let s = (try? scanner.feederStatus()) ?? .unknown
            lock.lock()
            if s != .unknown { _status = s }
            _statusTime = Date()
            lock.unlock()
            return s
        }
    }

    func setScanning(_ b: Bool) {
        lock.lock(); busyScanning = b; if !b { lastScanEnd = Date() }; lock.unlock()
    }
}

/// Ein eSCL-Scanauftrag. Seiten werden geliefert, sobald sie vom Gerät kommen.
final class ScanJob {
    let id = UUID().uuidString.lowercased()
    let format: String          // image/jpeg | image/png | application/pdf
    let options: ScanOptions
    let created = Date()
    private let lock = NSLock()
    private var ready: [Data] = []
    private var pendingPDFPages: [ScannedPage] = []
    private(set) var finished = false
    private(set) var error: Error?
    private var waiters: [(Data?) -> Void] = []
    private(set) var delivered = 0
    var state: String { finished ? (error == nil ? "Completed" : "Aborted") : "Processing" }

    init(format: String, options: ScanOptions) {
        self.format = format
        self.options = options
    }

    func add(_ page: ScannedPage) {
        if format == "application/pdf" {
            lock.lock(); pendingPDFPages.append(page); lock.unlock()
            return
        }
        guard let data = try? ESCL.encode(page, format: format) else { return }
        push(data)
    }

    func finish(_ err: Error?) {
        lock.lock()
        let pdfPages = pendingPDFPages
        pendingPDFPages = []
        lock.unlock()
        if format == "application/pdf", !pdfPages.isEmpty, let pdf = try? ESCL.pdf(pdfPages) {
            push(pdf)
        }
        lock.lock()
        finished = true
        error = err
        let w = waiters; waiters = []
        lock.unlock()
        w.forEach { $0(nil) }
    }

    private func push(_ d: Data) {
        lock.lock()
        if !waiters.isEmpty {
            let w = waiters.removeFirst()
            delivered += 1
            lock.unlock()
            w(d)
        } else {
            ready.append(d)
            lock.unlock()
        }
    }

    /// Liefert das nächste Dokument, sobald verfügbar; nil = keine weiteren.
    func next(_ cb: @escaping (Data?) -> Void) {
        lock.lock()
        if !ready.isEmpty {
            let d = ready.removeFirst(); delivered += 1
            lock.unlock(); cb(d); return
        }
        if finished { lock.unlock(); cb(nil); return }
        waiters.append(cb)
        lock.unlock()
    }
}

final class ESCLService {
    let settings: Settings
    let device: Device
    let uuid: String
    private var jobs: [String: ScanJob] = [:]
    private let lock = NSLock()

    init(settings: Settings, device: Device) {
        self.settings = settings
        self.device = device
        // Stabile UUID je Rechner, damit Clients den Scanner wiedererkennen
        let d = Settings.defaults
        if let u = d.string(forKey: "uuid") { uuid = u } else {
            uuid = UUID().uuidString.lowercased(); d.set(uuid, forKey: "uuid")
        }
    }

    var txtRecord: [String: String] {
        [
            "txtvers": "1", "vers": "2.63", "rs": "eSCL",
            "ty": "Brother MFC-9970CDW", "note": "MFC Scan Bridge (brscand)",
            "pdl": "application/pdf,image/jpeg,image/png",
            "cs": "color,grayscale,binary", "is": "platen,adf", "duplex": "T",
            "uuid": uuid,
        ]
    }

    func handle(_ r: HTTPRequest, _ respond: @escaping (HTTPResponse) -> Void) {
        let path = r.path.split(separator: "?").first.map(String.init) ?? r.path
        log("\(r.method) \(path)")
        switch (r.method, path) {
        case ("GET", "/eSCL/ScannerCapabilities"):
            respond(.xml(ESCL.capabilities(uuid: uuid, name: settings.serviceName)))
        case ("GET", "/eSCL/ScannerStatus"):
            respond(.xml(statusXML()))
        case ("POST", "/eSCL/ScanJobs"):
            DispatchQueue.global().async { self.createJob(r, respond) }
        case ("GET", "/"), ("GET", "/eSCL"):
            respond(.text(200, "brscand – eSCL scan bridge for the Brother MFC-9970CDW\n"))
        default:
            let parts = path.split(separator: "/").map(String.init)   // eSCL ScanJobs <id> [NextDocument]
            if parts.count >= 3, parts[0] == "eSCL", parts[1] == "ScanJobs" {
                let job = lock.withLock { jobs[parts[2]] }
                guard let job else { respond(.text(404)); return }
                if r.method == "DELETE" {
                    lock.withLock { jobs[parts[2]] = nil }
                    respond(.text(200)); return
                }
                if r.method == "GET", parts.count == 4, parts[3] == "NextDocument" {
                    job.next { data in
                        if let data {
                            respond(HTTPResponse(status: 200, headers: ["Content-Type": job.format], body: data))
                        } else {
                            if let e = job.error { log("Auftrag \(job.id) beendet mit Fehler: \(e)") }
                            respond(.text(404))
                        }
                    }
                    return
                }
                if r.method == "GET", parts.count == 4, parts[3] == "ScanImageInfo" {
                    respond(.xml(ESCL.imageInfo(job))); return
                }
            }
            respond(.text(404))
        }
    }

    private func statusXML() -> String {
        // Nie auf das Gerät warten: Zwischenspeicher liefern, bei Bedarf im Hintergrund auffrischen
        let (s, t) = device.cachedStatus
        if !device.busyScanning, Date().timeIntervalSince(t) > 3 {
            DispatchQueue.global().async { [device] in _ = device.refreshStatus() }
        }
        let all = lock.withLock { Array(jobs.values) }
        return ESCL.status(processing: device.busyScanning, feeder: s, jobs: all)
    }

    private func createJob(_ r: HTTPRequest, _ respond: @escaping (HTTPResponse) -> Void) {
        let xml = String(decoding: r.body, as: UTF8.self)
        let req = ESCL.parseSettings(xml)
        log("Scanauftrag: \(req)")

        if device.busyScanning { respond(.text(503, "busy")); return }
        if req.feeder {
            let s = device.refreshStatus()
            if s == .empty { respond(.text(409, "ScannerAdfEmpty")); return }
        }

        var o = ScanOptions()
        o.resolution = [100, 150, 200, 300, 600].min { abs($0 - req.resolution) < abs($1 - req.resolution) }!
        o.mode = req.mode
        o.duplex = req.feeder && req.duplex
        o.skipBlankBacks = settings.skipBlankBacks
        if let reg = req.region {   // 1/300 Zoll -> mm
            let mm = { (v: Int) in Double(v) * 25.4 / 300 }
            o.offsetMM = (mm(reg.x), mm(reg.y))
            o.areaMM = (mm(reg.w), mm(reg.h))
        }
        let job = ScanJob(format: req.format, options: o)
        lock.withLock {
            jobs = jobs.filter { Date().timeIntervalSince($0.value.created) < 3600 }
            jobs[job.id] = job
        }

        device.setScanning(true)
        device.queue.async { [device] in
            log("Starte Scan \(job.id): \(o.resolution) dpi, \(o.mode.rawValue)\(o.duplex ? ", beidseitig" : "")")
            var count = 0
            do {
                try device.scanner.scan(o) { page in
                    if o.duplex, o.skipBlankBacks, page.number % 2 == 0,
                       let img = try? page.makeImage(), BlankDetector.isBlank(img) {
                        log("Seite \(page.number) leer – weggelassen"); return
                    }
                    count += 1
                    log("Seite \(page.number) empfangen")
                    job.add(page)
                }
                log("Scan \(job.id) fertig: \(count) Seite(n)")
                job.finish(nil)
            } catch {
                log("Scan \(job.id) fehlgeschlagen: \(error)")
                job.finish(error)
            }
            device.setScanning(false)
        }
        respond(HTTPResponse(status: 201, headers: ["Location": "/eSCL/ScanJobs/\(job.id)"]))
    }
}

/// eSCL-XML und Bildkodierung.
enum ESCL {
    struct Request: CustomStringConvertible {
        var feeder = false, duplex = false
        var mode: ColorMode = .color
        var resolution = 300
        var format = "image/jpeg"
        var region: (x: Int, y: Int, w: Int, h: Int)?
        var description: String {
            "\(feeder ? "Einzug" : "Flachbett")\(duplex ? " beidseitig" : ""), \(mode.rawValue), \(resolution) dpi, \(format)"
                + (region.map { ", Bereich \($0.x),\($0.y) \($0.w)x\($0.h) (1/300\")" } ?? "")
        }
    }

    static func tag(_ xml: String, _ name: String) -> String? {
        // findet <ns:Name>wert</ns:Name> unabhängig vom Namensraum-Präfix
        guard let r = xml.range(of: "<([A-Za-z0-9]+:)?\(name)>([^<]*)</", options: .regularExpression) else { return nil }
        let m = String(xml[r])
        guard let a = m.firstIndex(of: ">") else { return nil }
        return String(m[m.index(after: a)...].dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func parseSettings(_ xml: String) -> Request {
        var r = Request()
        r.feeder = tag(xml, "InputSource") == "Feeder"
        r.duplex = tag(xml, "Duplex")?.lowercased() == "true"
        switch tag(xml, "ColorMode") {
        case "Grayscale8", "Grayscale16": r.mode = .gray
        case "BlackAndWhite1": r.mode = .bw
        default: r.mode = .color
        }
        r.resolution = Int(tag(xml, "XResolution") ?? "") ?? 300
        if let f = tag(xml, "DocumentFormatExt") ?? tag(xml, "DocumentFormat"),
           ["image/jpeg", "image/png", "application/pdf"].contains(f) { r.format = f }
        if let w = Int(tag(xml, "Width") ?? ""), let h = Int(tag(xml, "Height") ?? "") {
            r.region = (Int(tag(xml, "XOffset") ?? "") ?? 0, Int(tag(xml, "YOffset") ?? "") ?? 0, w, h)
        }
        return r
    }

    static func encode(_ page: ScannedPage, format: String) throws -> Data {
        let img = try page.makeImage()
        // Vollständiges Original-JPEG unverändert durchreichen
        if format == "image/jpeg", case .jpeg(let d) = page.content,
           let src = CGImageSourceCreateWithData(d as CFData, nil),
           let h = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])?[kCGImagePropertyPixelHeight] as? Int,
           h == img.height {
            return d
        }
        let type: UTType = format == "image/png" ? .png : .jpeg
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else {
            throw ScanError.protocolError("Kodierer nicht verfügbar")
        }
        var bitmap = img
        if type == .jpeg, img.bitsPerPixel == 1, let g = toGray8(img) { bitmap = g }   // JPEG kann kein 1 bit
        let props: [CFString: Any] = [kCGImagePropertyDPIWidth: page.resolution, kCGImagePropertyDPIHeight: page.resolution,
                                      kCGImageDestinationLossyCompressionQuality: 0.9]
        CGImageDestinationAddImage(dest, bitmap, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ScanError.protocolError("Kodieren fehlgeschlagen") }
        return out as Data
    }

    static func toGray8(_ img: CGImage) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: img.width,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return ctx.makeImage()
    }

    static func pdf(_ pages: [ScannedPage]) throws -> Data {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("brscand-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: tmp) }
        _ = try PageWriter.write(pages.sorted { $0.number < $1.number }, to: tmp, format: .pdf)
        return try Data(contentsOf: tmp)
    }

    static func imageInfo(_ job: ScanJob) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <scan:ScanImageInfo xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm" xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03">
          <pwg:JobUri>/eSCL/ScanJobs/\(job.id)</pwg:JobUri>
          <pwg:JobUuid>\(job.id)</pwg:JobUuid>
          <scan:ActualWidth>0</scan:ActualWidth>
          <scan:ActualHeight>0</scan:ActualHeight>
          <scan:ActualBytesPerLine>0</scan:ActualBytesPerLine>
        </scan:ScanImageInfo>
        """
    }

    static func status(processing: Bool, feeder: FeederStatus, jobs: [ScanJob]) -> String {
        let adf: String = switch feeder {
        case .loaded: "ScannerAdfLoaded"
        case .empty: "ScannerAdfEmpty"
        case .unknown: "ScannerAdfEmpty"
        }
        let jobXML = jobs.map { j in
            """
              <scan:JobInfo>
                <pwg:JobUri>/eSCL/ScanJobs/\(j.id)</pwg:JobUri>
                <pwg:JobUuid>\(j.id)</pwg:JobUuid>
                <scan:Age>\(Int(Date().timeIntervalSince(j.created)))</scan:Age>
                <pwg:ImagesCompleted>\(j.delivered)</pwg:ImagesCompleted>
                <pwg:ImagesToTransfer>0</pwg:ImagesToTransfer>
                <pwg:JobState>\(j.state)</pwg:JobState>
                <pwg:JobStateReasons><pwg:JobStateReason>\(j.finished ? "JobCompletedSuccessfully" : "JobScanning")</pwg:JobStateReason></pwg:JobStateReasons>
              </scan:JobInfo>
            """
        }.joined(separator: "\n")
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <scan:ScannerStatus xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm" xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03">
          <pwg:Version>2.63</pwg:Version>
          <pwg:State>\(processing ? "Processing" : "Idle")</pwg:State>
          <scan:AdfState>\(adf)</scan:AdfState>
          <scan:Jobs>
        \(jobXML)
          </scan:Jobs>
        </scan:ScannerStatus>
        """
    }

    static func inputCaps(_ tagName: String, maxHeight: Int) -> String {
        let res = [100, 150, 200, 300, 600].map {
            "<scan:DiscreteResolution><scan:XResolution>\($0)</scan:XResolution><scan:YResolution>\($0)</scan:YResolution></scan:DiscreteResolution>"
        }.joined()
        return """
            <scan:\(tagName)>
              <scan:MinWidth>16</scan:MinWidth>
              <scan:MaxWidth>2480</scan:MaxWidth>
              <scan:MinHeight>16</scan:MinHeight>
              <scan:MaxHeight>\(maxHeight)</scan:MaxHeight>
              <scan:MaxScanRegions>1</scan:MaxScanRegions>
              <scan:SettingProfiles>
                <scan:SettingProfile>
                  <scan:ColorModes>
                    <scan:ColorMode>RGB24</scan:ColorMode>
                    <scan:ColorMode>Grayscale8</scan:ColorMode>
                    <scan:ColorMode>BlackAndWhite1</scan:ColorMode>
                  </scan:ColorModes>
                  <scan:DocumentFormats>
                    <pwg:DocumentFormat>image/jpeg</pwg:DocumentFormat>
                    <pwg:DocumentFormat>image/png</pwg:DocumentFormat>
                    <pwg:DocumentFormat>application/pdf</pwg:DocumentFormat>
                    <scan:DocumentFormatExt>image/jpeg</scan:DocumentFormatExt>
                    <scan:DocumentFormatExt>image/png</scan:DocumentFormatExt>
                    <scan:DocumentFormatExt>application/pdf</scan:DocumentFormatExt>
                  </scan:DocumentFormats>
                  <scan:SupportedResolutions><scan:DiscreteResolutions>\(res)</scan:DiscreteResolutions></scan:SupportedResolutions>
                  <scan:ColorSpaces><scan:ColorSpace>RGB</scan:ColorSpace></scan:ColorSpaces>
                </scan:SettingProfile>
              </scan:SettingProfiles>
              <scan:SupportedIntents>
                <scan:Intent>Document</scan:Intent>
                <scan:Intent>TextAndGraphic</scan:Intent>
                <scan:Intent>Photo</scan:Intent>
                <scan:Intent>Preview</scan:Intent>
              </scan:SupportedIntents>
              <scan:MaxOpticalXResolution>600</scan:MaxOpticalXResolution>
              <scan:MaxOpticalYResolution>600</scan:MaxOpticalYResolution>
              <scan:RiskyLeftMargin>0</scan:RiskyLeftMargin>
              <scan:RiskyRightMargin>0</scan:RiskyRightMargin>
              <scan:RiskyTopMargin>0</scan:RiskyTopMargin>
              <scan:RiskyBottomMargin>0</scan:RiskyBottomMargin>
            </scan:\(tagName)>
        """
    }

    static func capabilities(uuid: String, name: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <scan:ScannerCapabilities xmlns:pwg="http://www.pwg.org/schemas/2010/12/sm" xmlns:scan="http://schemas.hp.com/imaging/escl/2011/05/03">
          <pwg:Version>2.63</pwg:Version>
          <pwg:MakeAndModel>Brother MFC-9970CDW</pwg:MakeAndModel>
          <pwg:SerialNumber>\(uuid.replacingOccurrences(of: "-", with: "").prefix(12))</pwg:SerialNumber>
          <scan:UUID>\(uuid)</scan:UUID>
          <scan:Platen>
        \(inputCaps("PlatenInputCaps", maxHeight: 3508))
          </scan:Platen>
          <scan:Adf>
        \(inputCaps("AdfSimplexInputCaps", maxHeight: 4200))
        \(inputCaps("AdfDuplexInputCaps", maxHeight: 4200))
            <scan:FeederCapacity>35</scan:FeederCapacity>
            <scan:AdfOptions>
              <scan:AdfOption>DetectPaperLoaded</scan:AdfOption>
              <scan:AdfOption>Duplex</scan:AdfOption>
            </scan:AdfOptions>
          </scan:Adf>
        </scan:ScannerCapabilities>
        """
    }
}
