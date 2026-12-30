import Foundation
import CoreGraphics

public enum BlankDetector {
    /// Anteil „bedruckter“ Pixel, unter dem eine Seite als leer gilt.
    public static var inkThreshold = 0.0003

    /// Prüft, ob eine Seite leer ist. Die Seite wird verkleinert; ein Pixel zählt als bedruckt,
    /// wenn sein dunkelster Farbkanal deutlich unter Papierweiß liegt (erfasst auch Gelb).
    /// Ränder (4 %) werden ignoriert, weil dort Blattkanten und Einzugsschatten liegen.
    public static func isBlank(_ img: CGImage) -> Bool { inkRatio(img) < inkThreshold }

    public static func inkRatio(_ img: CGImage) -> Double {
        let w = 200
        let h = max(1, Int(Double(img.height) * Double(w) / Double(img.width)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return 1 }
        ctx.interpolationQuality = .medium
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return 1 }

        // Papierweiß schätzen: Median des hellsten Kanals im Innenbereich
        let mx = w * 4 / 100, my = h * 4 / 100
        var hist = [Int](repeating: 0, count: 256)
        var total = 0
        for y in my..<(h - my) {
            for x in mx..<(w - mx) {
                let o = (y * w + x) * 4
                hist[Int(min(p[o], p[o + 1], p[o + 2]))] += 1
                total += 1
            }
        }
        guard total > 0 else { return 1 }
        var acc = 0, paper = 255
        for v in stride(from: 255, through: 0, by: -1) {
            acc += hist[v]
            if acc * 2 >= total { paper = v; break }
        }
        let limit = max(0, paper - 60)
        let ink = hist[0..<limit].reduce(0, +)
        return Double(ink) / Double(total)
    }
}

extension ScanOptions {
    /// Entfernt leere Rückseiten (gerade Seitennummern) bei beidseitigem Scan.
    public func filterBlankBacks(_ pages: [ScannedPage], log: (String) -> Void = { _ in }) -> [ScannedPage] {
        guard duplex, skipBlankBacks else { return pages }
        return pages.filter { p in
            guard p.number % 2 == 0, let img = try? p.makeImage() else { return true }
            let r = BlankDetector.inkRatio(img)
            let blank = r < BlankDetector.inkThreshold
            log(String(format: "Seite %d: Tintenanteil %.4f %%%@", p.number, r * 100, blank ? " -> leer, entfernt" : ""))
            return !blank
        }
    }
}
