# Brother-Netzwerk-Scanprotokoll (MFC-9970CDW)

Ermittelt am 2. Dezember 2026 durch Mitschnitte (`nc`) und Tests am Gerät.
Ergänzt die Community-Doku (brother-mfc.sourceforge.net, v0lp3/mfc-j430w, rumpeltux/brother-scand).

## Verbindung

- TCP-Port **54921**, eine Verbindung je Vorgang.
- Begrüßung des Geräts: `+OK 200\r\n` – oder `-NG 401\r\n` = **belegt**.
  `401` kam immer dann, wenn der alte Brother-ICA-Treiberprozess („Brother Scanner“)
  nach dem Schließen von Digitale Bilder weiterlief und den Scanner reserviert hielt.
  Mit Papier hat es nichts zu tun.
- Im Energiesparmodus kommt manchmal nur `+OK 200` ohne Antwort auf Befehle.

## Befehle

Aufbau: `ESC` (0x1B), Buchstabe, `\n`, Parameterzeilen `X=wert\n`, Abschluss-Byte `0x80`.

| Befehl | Zweck | Antwort |
|---|---|---|
| `ESC D \n ADF \n 0x80` | Papier im Einzug? | `0x80` = Papier, `0xC2` = leer |
| `ESC I \n R=x,y \n M=modus \n D=SIN\|DUP \n 0x80` | Scanparameter anfordern | `00 LL 00 "xdpi,ydpi,adf,mm_b,px_b,mm_h,px_h," 00` |
| `ESC X \n R= M= C= J=MID B=50 N=50 A=x1,y1,x2,y2 D= G=1 L=128 \n 0x80` | Scan starten | Datenpakete, zuletzt `0x80` |

Lease-Beispiele: Flachbett 300 dpi `300,300,2,209,2480,349,4129,`;
Einzug `300,300,1,209,2480,0,0,` (adf = 1, Höhe 0).

## Modi

| M= | C= | Ergebnis |
|---|---|---|
| `CGRAY` | `JPEG` | Farbe, ein JPEG je Seite (Pakettyp 0x64) |
| `GRAY64` | `NONE` | Graustufen, 1 Paket je Zeile, 8 bit/Pixel (0x40), 0xFF = weiß |
| `TEXT` | `RLENGTH` | Schwarzweiß, 1 Paket je Zeile, PackBits (0x42), 1 bit/Pixel, Bit 1 = schwarz |
| `GRAY64` | `JPEG` | liefert nichts |
| `CGRAY` | `NONE` | liefert nichts |

Weitere Parameter aus dem Brother-Treiber (nicht alle getestet): `M=C256`, `M=ERRDIF`,
Auflösungen 100–600 dpi (`R=300,600`, `R=200,400` existieren ebenfalls).

## Datenpakete

```
Typ (1 Byte) | Kopf-Restlänge uint16 LE | Kopf-Rest (Seitennummer uint16 LE an Byte 3–4)
bei 0x40/0x42/0x64 zusätzlich: Nutzlänge uint16 LE | Nutzdaten
```

- Kopf-Restlänge: 7 bei Datenpaketen, 3 beim Seitenende (Community-Doku nennt das fälschlich „magic 0x0007“).
- `0x82` = Seitenende, ein einzelnes `0x80` = Scanende.
- **Einzug/Flachbett** wählt das Gerät selbst: Liegt Papier im Einzug, wird daraus gescannt.
- **Mehrseitig:** Seitennummer im Kopf zählt hoch.
- **Duplex** (`D=DUP`): Vorder- und Rückseite, Pakete abwechselnd; beide Seiten aufrecht.
  Das `0x82` (Seitenende) der Rückseite kommt VOR dem der Vorderseite (2, 1, 4, 3 …) –
  der Parser hält fertige Seiten zurück und gibt sie in Nummernfolge aus (seit 3. Dezember 2026).

## Eigenheiten

- Der Einzug liefert weniger Zeilen als im JPEG-Kopf angekündigt (A4 300 dpi: 3424 statt 3508).
  Decoder füllen den Rest grau auf; Apples ImageIO dekodiert nur bis zum letzten
  vollständigen 16-Zeilen-Block (3408). `brscan` schneidet die Auffüllung ab.
- Einzug streckt senkrecht um etwa 1,4 %; Flachbett ist maßhaltig (±0,2 %).
- Energiesparmodus: Begrüßung `+OK 200` kommt, auf `ESC D ADF` aber keine Antwort. Status-Abfragen
  daher nur kurz (1,5 s) abwarten – mit 5 s Wartezeit und 5 s Abfrage-Takt hielt die Brücke den Scanner
  dauernd belegt, andere Programme bekamen `-NG 401` (behoben 2. Dezember 2026, 23:16).
- `ESC D ADF` über ImageCaptureCore (`documentLoaded`) ist unbrauchbar (immer true);
  SNMP liefert keinen Einzug-Status.

## Dateien

- `testsheet.typ` / `testsheet.pdf` – Testblatt (Schrift: Libertinus Serif, OFL) mit Sollwerten (Lineale, Passkreuze, Farben, Graustufen)
- `parse.py` – zerlegt `nc`-Mitschnitte in Seiten
- `*.bin` – Mitschnitte (mit `brscan --replay DATEI` auswertbar)
