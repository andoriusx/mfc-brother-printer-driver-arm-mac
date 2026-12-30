import Foundation

/// Einstellungen, änderbar per `defaults write local.brscand <Schlüssel> <Wert>` (danach Dienst neu starten).
struct Settings {
    static let suite = "local.brscand"
    let host: String
    let port: UInt16
    let serviceName: String
    let autoOpenImageCapture: Bool
    let skipBlankBacks: Bool
    let pollInterval: TimeInterval

    /// Einstellungsbereich; fällt auf .standard zurück, falls macOS den Bereich verweigert.
    static var defaults: UserDefaults { UserDefaults(suiteName: suite) ?? .standard }

    static func load() -> Settings {
        let d = defaults
        d.register(defaults: [
            "host": "",   // Pflicht: defaults write local.brscand host <Name oder IP> (install.sh setzt ihn)
            "port": 9290,
            "serviceName": "MFC-9970CDW (Scan Bridge)",
            "autoOpenImageCapture": true,
            "skipBlankBacks": false,
            "pollInterval": 5.0,
        ])
        return Settings(
            host: d.string(forKey: "host")!,
            port: UInt16(clamping: d.integer(forKey: "port")),
            serviceName: d.string(forKey: "serviceName")!,
            autoOpenImageCapture: d.bool(forKey: "autoOpenImageCapture"),
            skipBlankBacks: d.bool(forKey: "skipBlankBacks"),
            pollInterval: max(2, d.double(forKey: "pollInterval"))
        )
    }
}

func log(_ s: String) {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    print("\(f.string(from: Date())) \(s)")
    fflush(stdout)
}
