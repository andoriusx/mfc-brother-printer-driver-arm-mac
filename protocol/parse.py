# Zerlegt einen Brother-Scan-Mitschnitt (nc-Ausgabe) in Seiten-JPEGs.
import sys
d = open(sys.argv[1], 'rb').read()
pref = sys.argv[2] if len(sys.argv) > 2 else 'seite'
i = d.index(b'+OK 200\r\n') + 9
assert d[i] == 0, "keine Lease-Antwort"; ll = d[i+1]
print("Lease:", d[i+3:i+3+ll-1].decode(errors='replace')); i += 3 + ll
pages = {}; order = []
while i < len(d):
    t = d[i]
    if t == 0x80: print("Scanende @", i); break
    hl = d[i+1] | d[i+2] << 8; hdr = d[i:i+3+hl]; pg = d[i+3] | d[i+4] << 8
    if t in (0x40, 0x42, 0x64):
        ln = d[i+3+hl] | d[i+4+hl] << 8
        if pg not in pages: pages[pg] = bytearray(); order.append(pg)
        pages[pg] += d[i+5+hl:i+5+hl+ln]; i += 5 + hl + ln
    else:
        print(f"Marker {t:#04x} Kopf={hdr.hex()} Seite={pg}"); i += 3 + hl
else:
    print("Daten endeten ohne Scanende-Marker, Rest:", d[i:i+16].hex())
for pg in order:
    fn = f"{pref}{pg}.jpg"; open(fn, 'wb').write(pages[pg]); print(fn, len(pages[pg]), "Bytes")
