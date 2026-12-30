import Foundation
import AppKit
import Network
import BrotherScan

// brscand – AirScan/eSCL-Brücke für den Brother MFC-9970CDW.
// Bietet den Scanner per Bonjour (_uscan._tcp) an und öffnet bei Bedarf „Digitale Bilder“,
// sobald Papier in den Einzug gelegt wird.

let settings = Settings.load()
if settings.host.isEmpty {
    log("Kein Scanner eingestellt. Einrichten: defaults write \(Settings.suite) host <Name oder IP>  (oder install.sh <Name oder IP>)")
    exit(78) // EX_CONFIG
}
log("brscand startet – Scanner \(settings.host), Port \(settings.port), "
    + "App öffnen: \(settings.autoOpenImageCapture ? "an" : "aus"), leere Rückseiten weglassen: \(settings.skipBlankBacks ? "an" : "aus")")

let device = Device(host: settings.host)
let service = ESCLService(settings: settings, device: device)

let txt = NWTXTRecord(service.txtRecord)
let server = try HTTPServer(
    port: settings.port,
    service: NWListener.Service(name: settings.serviceName, type: "_uscan._tcp", domain: nil, txtRecord: txt),
    handler: service.handle
)
server.start()

// Einzug-Wächter: öffnet „Digitale Bilder“, wenn der Einzug von leer auf belegt wechselt.
let imageCaptureID = "com.apple.Image_Capture"
var lastFeeder: FeederStatus = .empty
let watchQueue = DispatchQueue(label: "watch")
let timer = DispatchSource.makeTimerSource(queue: watchQueue)
timer.schedule(deadline: .now() + 2, repeating: settings.pollInterval)
timer.setEventHandler {
    // Während eines Scans und kurz danach nicht abfragen (Einzug leert sich gerade)
    if device.busyScanning || Date().timeIntervalSince(device.lastScanEnd) < 10 {
        lastFeeder = .empty; return
    }
    let s = device.refreshStatus()
    guard s != .unknown else { return }
    if s != lastFeeder { log("Einzug: \(s.rawValue)") }
    if settings.autoOpenImageCapture, s == .loaded, lastFeeder == .empty {
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: imageCaptureID).isEmpty
        if !running, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: imageCaptureID) {
            log("Papier erkannt – öffne Digitale Bilder")
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
    lastFeeder = s
}
timer.resume()

signal(SIGTERM) { _ in log("beendet"); exit(0) }
RunLoop.main.run()
