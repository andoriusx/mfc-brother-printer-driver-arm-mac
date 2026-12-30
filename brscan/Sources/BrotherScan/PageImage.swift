import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public enum OutputFormat: String, CaseIterable {
    case jpg, png, tiff, pdf

    var utType: UTType {
        switch self { case .jpg: .jpeg; case .png: .png; case .tiff: .tiff; case .pdf: .pdf }
    }
}

extension ScannedPage {
    /// Erzeugt ein CGImage. Bei JPEG aus dem Einzug wird der vom Decoder aufgefüllte
    /// Bereich unten (Einzug liefert weniger Zeilen als angekündigt) abgeschnitten.
    public func makeImage() throws -> CGImage {
        switch content {
        case .jpeg(let d):
            guard let src = CGImageSourceCreateWithData(d as CFData, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                throw ScanError.protocolError("JPEG von Seite \(number) nicht lesbar")
            }
            let used = ScannedPage.usedRows(img)
            return used < img.height ? img.cropping(to: CGRect(x: 0, y: 0, width: img.width, height: used))! : img

        case .gray8(let d, let w, let h):
            return try ScannedPage.grayImage(d, width: w, height: h)

        case .bw1(let d, let w, let h, let bpr):
            // Gerät: Bit 1 = schwarz. CoreGraphics DeviceGray: 0 = schwarz -> invertieren.
            let inv = Data(d.map { ~$0 })
            guard let prov = CGDataProvider(data: inv as CFData),
                  let img = CGImage(width: w, height: h, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: bpr,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: prov,
                                    decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
                throw ScanError.protocolError("S/W-Bild von Seite \(number) nicht erzeugbar")
            }
            return img
        }
    }

    static func grayImage(_ d: Data, width w: Int, height h: Int) throws -> CGImage {
        guard let prov = CGDataProvider(data: d as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: prov,
                                decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw ScanError.protocolError("Graubild nicht erzeugbar")
        }
        return img
    }

    /// Zählt die echten Zeilen: Am Ende stehende Zeilen, die exakt einfarbig und identisch
    /// mit der letzten Zeile sind, gelten als Auffüllung des Decoders.
    static func usedRows(_ img: CGImage) -> Int {
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return h }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return h }
        // Im Kontext liegt Zeile 0 (oben im Bild) am Pufferanfang.
        func uniform(_ y: Int) -> UInt8? {
            let row = p + y * w
            let v = row[0]
            for x in stride(from: 0, to: w, by: 2) where row[x] != v { return nil }
            return v
        }
        guard let fill = uniform(h - 1) else { return h }
        var y = h - 1
        while y > 0, uniform(y) == fill { y -= 1 }
        let padded = h - 1 - y
        // Nur abschneiden, wenn es nach Auffüllung aussieht (mehr als ein paar Zeilen)
        return padded >= 8 ? y + 1 : h
    }
}

public enum PageWriter {
    /// Schreibt Seiten. PDF: alle Seiten in eine Datei. Sonst: eine Datei je Seite
    /// (bei mehreren Seiten mit -1, -2 … vor der Endung). Gibt die geschriebenen Pfade zurück.
    public static func write(_ pages: [ScannedPage], to url: URL, format: OutputFormat) throws -> [URL] {
        if format == .pdf {
            try writePDF(pages, to: url)
            return [url]
        }
        var out: [URL] = []
        for (i, page) in pages.enumerated() {
            let u = pages.count == 1 ? url
                : URL(fileURLWithPath: url.deletingPathExtension().path + "-\(i + 1).\(url.pathExtension)")
            let img = try page.makeImage()
            // Vollständiges Farb-JPEG direkt übernehmen (keine erneute Kompression)
            if format == .jpg, case .jpeg(let d) = page.content,
               let src = CGImageSourceCreateWithData(d as CFData, nil),
               let h = (CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any])?[kCGImagePropertyPixelHeight] as? Int,
               h == img.height {
                try d.write(to: u)
            } else {
                try writeImage(img, dpi: page.resolution, to: u, type: format.utType)
            }
            out.append(u)
        }
        return out
    }

    static func writeImage(_ img: CGImage, dpi: Int, to url: URL, type: UTType) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw ScanError.protocolError("Kann \(url.path) nicht schreiben")
        }
        let props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi,
            kCGImageDestinationLossyCompressionQuality: 0.9,
        ]
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw ScanError.protocolError("Schreiben von \(url.path) fehlgeschlagen") }
    }

    static func writePDF(_ pages: [ScannedPage], to url: URL) throws {
        guard let ctx = CGContext(url as CFURL, mediaBox: nil, nil) else {
            throw ScanError.protocolError("PDF \(url.path) nicht anlegbar")
        }
        for page in pages {
            let img = try page.makeImage()
            let s = 72.0 / Double(page.resolution)
            var box = CGRect(x: 0, y: 0, width: Double(img.width) * s, height: Double(img.height) * s)
            ctx.beginPage(mediaBox: &box)
            ctx.interpolationQuality = .high
            ctx.draw(img, in: box)
            ctx.endPage()
        }
        ctx.closePDF()
    }
}
