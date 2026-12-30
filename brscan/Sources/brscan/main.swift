import Foundation
import BrotherScan

let usage = """
brscan – scannt nativ vom Brother MFC-9970CDW (ohne Brother-Treiber)

Aufruf:
  brscan [Optionen] [Ausgabedatei]
  brscan --status

Optionen:
  --host NAME       Scanner-Name oder IP (Pflicht, oder Umgebungsvariable $BRSCAN_HOST)
  -r, --res DPI     Auflösung: 100, 150, 200, 300, 600 (Standard: 300)
  -m, --mode MODUS  color | gray | bw  (Standard: color)
  -d, --duplex      beidseitig (nur Einzug)
  -b, --skip-blank  bei beidseitigem Scan leere Rückseiten weglassen
  -s, --size FORMAT a4 | letter | legal | BREITExHÖHE in mm (Standard: a4)
  --status          nur melden, ob Papier im Einzug liegt
  -v, --verbose     Protokolldetails ausgeben
  -h, --help        diese Hilfe

Ausgabedatei: Endung bestimmt das Format (.pdf, .jpg, .png, .tiff).
Standard: ~/Desktop/Scan-JJJJ-MM-TT-hhmmss.pdf
Die Quelle wählt der Scanner selbst: Liegt Papier im Einzug, wird daraus gescannt,
sonst vom Flachbett.
"""

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("brscan: \(msg)\n".utf8))
    exit(1)
}

var host = ProcessInfo.processInfo.environment["BRSCAN_HOST"] ?? ""
var opts = ScanOptions()
var statusOnly = false
var verbose = false
var output: String?
var replayFile: String?

var args = Array(CommandLine.arguments.dropFirst())
func next(_ flag: String) -> String {
    guard !args.isEmpty else { fail("\(flag) braucht einen Wert") }
    return args.removeFirst()
}
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "-h", "--help": print(usage); exit(0)
    case "--host": host = next(a)
    case "-r", "--res":
        guard let r = Int(next(a)), [100, 150, 200, 300, 600].contains(r) else { fail("Auflösung muss 100, 150, 200, 300 oder 600 sein") }
        opts.resolution = r
    case "-m", "--mode":
        guard let m = ColorMode(rawValue: next(a)) else { fail("Modus muss color, gray oder bw sein") }
        opts.mode = m
    case "-d", "--duplex": opts.duplex = true
    case "-b", "--skip-blank": opts.skipBlankBacks = true
    case "-s", "--size":
        let s = next(a).lowercased()
        switch s {
        case "a4": opts.areaMM = (210, 297)
        case "letter": opts.areaMM = (215.9, 279.4)
        case "legal": opts.areaMM = (215.9, 355.6)
        default:
            let p = s.split(separator: "x").compactMap { Double($0) }
            guard p.count == 2 else { fail("Format: a4, letter, legal oder BREITExHÖHE in mm") }
            opts.areaMM = (p[0], p[1])
        }
    case "--status": statusOnly = true
    case "--replay": replayFile = next(a)   // Entwicklung: Mitschnitt statt Gerät
    case "-v", "--verbose": verbose = true
    default:
        if a.hasPrefix("-") { fail("unbekannte Option \(a) (siehe --help)") }
        output = a
    }
}

if host.isEmpty && replayFile == nil { fail("kein Scanner angegeben: --host NAME oder BRSCAN_HOST setzen") }
let scanner = BrotherScanner(host: host)
scanner.busyRetries = 8   // die Brücke fragt regelmäßig den Einzug ab – kurz warten statt abbrechen
if verbose { scanner.log = { FileHandle.standardError.write(Data("  \($0)\n".utf8)) } }

do {
    if statusOnly {
        print(try scanner.feederStatus().rawValue)
        exit(0)
    }

    let outURL: URL = {
        if let o = output { return URL(fileURLWithPath: (o as NSString).expandingTildeInPath) }
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd-HHmmss"
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop/Scan-\(f.string(from: Date())).pdf")
    }()
    guard let format = OutputFormat(rawValue: outURL.pathExtension.lowercased() == "jpeg" ? "jpg" : outURL.pathExtension.lowercased()) else {
        fail("unbekannte Endung .\(outURL.pathExtension) – erlaubt: pdf, jpg, png, tiff")
    }

    let start = Date()
    FileHandle.standardError.write(Data("Scanne (\(opts.resolution) dpi, \(opts.mode.rawValue)\(opts.duplex ? ", beidseitig" : ""))…\n".utf8))
    let (info, pages) = try replayFile.map {
        try BrotherScanner.replay(Data(contentsOf: URL(fileURLWithPath: $0)), mode: opts.mode)
    } ?? scanner.scan(opts) { p in
        FileHandle.standardError.write(Data("  Seite \(p.number) empfangen\n".utf8))
    }
    guard !pages.isEmpty else { fail("keine Seite empfangen") }
    let ordered = opts.filterBlankBacks(pages.sorted { $0.number < $1.number }) {
        FileHandle.standardError.write(Data("  \($0)\n".utf8))
    }
    let files = try PageWriter.write(ordered, to: outURL, format: format)
    let secs = String(format: "%.0f", Date().timeIntervalSince(start))
    FileHandle.standardError.write(Data("\(pages.count) Seite(n) von \(info.feederUsed ? "Einzug" : "Flachbett") in \(secs) s\n".utf8))
    for f in files { print(f.path) }
} catch {
    fail("\(error)")
}
