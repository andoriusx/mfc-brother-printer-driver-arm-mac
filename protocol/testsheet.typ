// Scanner-Testblatt Brother MFC-9970CDW – Sollwerte für den Scan-Vergleich
// Alle Positionen in mm, gemessen von der linken oberen Blattecke.
#set page(paper: "a4", margin: 0mm)
#set text(font: "Libertinus Serif", size: 8pt, lang: "de")

#let at(x, y, body) = place(top + left, dx: x, dy: y, body)
#let kreuz(x, y) = {
  at(x - 4mm, y, line(length: 8mm, stroke: 0.3pt))
  at(x, y - 4mm, line(length: 8mm, angle: 90deg, stroke: 0.3pt))
  at(x - 2mm, y - 2mm, circle(radius: 2mm, stroke: 0.3pt))
}
#let farben = (
  ("Rot", rgb(255, 0, 0)), ("Grün", rgb(0, 255, 0)), ("Blau", rgb(0, 0, 255)),
  ("Cyan", rgb(0, 255, 255)), ("Magenta", rgb(255, 0, 255)), ("Gelb", rgb(255, 255, 0)),
  ("Schwarz", rgb(0, 0, 0)), ("Weiß", rgb(255, 255, 255)),
)

#let seite(n) = {
  // Rahmen 10 mm vom Rand
  at(10mm, 10mm, rect(width: 190mm, height: 277mm, stroke: 0.5pt))
  // Passkreuze, Mittelpunkt 15 mm vom Rand
  for (x, y) in ((15mm, 15mm), (195mm, 15mm), (15mm, 282mm), (195mm, 282mm)) { kreuz(x, y) }
  // Asymmetrie-Marke oben links
  at(22mm, 17mm, polygon(fill: black, (0mm, 0mm), (10mm, 0mm), (0mm, 10mm)))

  // Lineal oben: y = 35 mm, x = 20..190 mm
  for i in range(20, 191) {
    let l = if calc.rem(i, 10) == 0 { 4mm } else if calc.rem(i, 5) == 0 { 2.5mm } else { 1.5mm }
    at(i * 1mm, 35mm - l, line(length: l, angle: 90deg, stroke: 0.3pt))
    if calc.rem(i, 10) == 0 { at(i * 1mm - 3mm, 27mm, box(width: 6mm, align(center, text(6pt)[#i]))) }
  }
  at(191mm, 32mm, text(6pt)[mm])
  // Lineal links: x = 20 mm, y = 47..267 mm (Beschriftung = Abstand von oben)
  for i in range(47, 268) {
    let l = if calc.rem(i, 10) == 0 { 4mm } else if calc.rem(i, 5) == 0 { 2.5mm } else { 1.5mm }
    at(20mm, i * 1mm, line(length: l, stroke: 0.3pt))
    if calc.rem(i, 10) == 0 { at(25.5mm, i * 1mm - 1.2mm, text(6pt)[#i]) }
  }

  // Kopf
  at(0mm, 40mm, box(width: 210mm, align(center)[
    #polygon(fill: black, (0mm, 4mm), (3mm, 0mm), (6mm, 4mm)) \
    #text(16pt, weight: "bold")[OBEN] \
    #text(10pt)[Scanner-Testblatt Brother MFC-9970CDW — A4, 210 × 297 mm]
  ]))
  // Große Seitennummer
  at(0mm, 68mm, box(width: 210mm, align(center, text(60pt, weight: "bold")[SEITE #n])))

  // Farbfelder 17 × 17 mm, Oberkante 115 mm, x ab 35 mm im Abstand 19 mm
  for (k, (name, c)) in farben.enumerate() {
    at(35mm + k * 19mm, 115mm, rect(width: 17mm, height: 17mm, fill: c, stroke: 0.3pt))
    at(35mm + k * 19mm, 133.5mm, box(width: 17mm, align(center, text(7pt, name))))
  }
  // Graustufen 0..100 %, 14 × 15 mm, Oberkante 143 mm
  at(35mm, 139mm, text(7pt)[Schwärzung in Prozent:])
  for k in range(11) {
    at(35mm + k * 14mm, 143mm, rect(width: 14mm, height: 15mm, fill: luma(100% - k * 10%), stroke: 0.3pt))
    at(35mm + k * 14mm, 159mm, box(width: 14mm, align(center, text(7pt)[#(k * 10)])))
  }
  // Linienbreiten, Länge 60 mm, ab y = 172 mm
  for (k, w) in (0.1, 0.25, 0.5, 1, 2).enumerate() {
    at(35mm, 172mm + k * 4mm, line(length: 60mm, stroke: w * 1pt))
    at(98mm, 170.6mm + k * 4mm, text(7pt)[#w pt])
  }
  // Linienpaare: 1, 2, 3, 4 Linien/mm, je 10 mm breit, 20 mm hoch, Oberkante 172 mm
  for (k, lpm) in (1, 2, 3, 4).enumerate() {
    let x0 = 120 + k * 18
    for j in range(10 * lpm) {
      at(x0 * 1mm + j * 1mm / lpm, 172mm, line(length: 20mm, angle: 90deg, stroke: 0.2pt))
    }
    at(x0 * 1mm, 193mm, box(width: 10mm, align(center, text(7pt)[#lpm L/mm])))
  }
  // Schriftgrößen
  let y = 205mm
  for s in (6, 8, 10, 12, 16, 24) {
    let t = if s >= 16 [#s pt: Üben quält 0123456789] else [#s pt: Falsches Üben von Xylophonmusik quält 0123456789]
    at(35mm, y, text(s * 1pt, t))
    y += s * 0.45mm + 3mm
  }
  // Fuß
  at(0mm, 277mm, box(width: 210mm, align(center, text(8pt)[UNTEN — Seite #n von 2])))
}

#seite(1)
#pagebreak()
#seite(2)
