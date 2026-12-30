#!/bin/zsh
# Macht die native Warteschlange per AirPrint für iPhone/iPad (und andere Geräte) nutzbar.
# Nur auf dem Mac ausführen, der dauerhaft läuft und die Aufträge weiterreicht.
#
# Warum nötig: Der MFC-9970CDW kann selbst kein AirPrint (kein URF/_universal, nur PCL/Brother).
# macOS gibt die Warteschlange zwar frei, kündigt sie aber nur als _ipps ohne _universal an –
# iOS findet sie dann nicht. Ein LaunchAgent meldet sie deshalb zusätzlich als
# _ipp._tcp,_universal an. Die Aufträge laufen über CUPS dieses Macs
# und damit über die eigene PPD (kräftiges Schwarz).
#
# Erneut ausführen = aktualisieren.  Entfernen: ./install-airprint.sh --entfernen
set -euo pipefail

QUEUE="MFC9970CDW_native"
LABEL="local.airprint-mfc9970"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
NAME="MFC-9970CDW (via $(scutil --get ComputerName))"

if [[ "${1:-}" == "--entfernen" ]]; then
  launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
  rm -f "$PLIST"
  lpadmin -p "$QUEUE" -o printer-is-shared=false
  print "✓ AirPrint-Ankündigung entfernt, Warteschlange nicht mehr freigegeben."
  print "  (Druckerfreigabe allgemein ausschalten: cupsctl --no-share-printers)"
  exit 0
fi

lpstat -e | grep -qx "$QUEUE" || { print "Warteschlange $QUEUE fehlt – erst ./install-printer.sh"; exit 1; }

# Freigabe einschalten (Warteschlange + CUPS allgemein)
lpadmin -p "$QUEUE" -o printer-is-shared=true
# cupsctl startet cupsd neu – nur wenn nötig, danach kurz warten
cupsctl | grep -qx "_share_printers=1" || { cupsctl --share-printers; sleep 3; }

UUID=""
for i in {1..10}; do
  UUID=$(ipptool -tv "ipp://localhost/printers/$QUEUE" get-printer-attributes.test 2>/dev/null \
         | sed -n 's/.*printer-uuid (uri) = urn:uuid://p' | head -1) || true
  [[ -n "$UUID" ]] && break
  sleep 1
done
[[ -n "$UUID" ]] || { print "printer-uuid nicht lesbar (läuft CUPS?)"; exit 1; }
NOTE="$(scutil --get ComputerName)"

mkdir -p "$HOME/Library/LaunchAgents"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/dns-sd</string><string>-R</string>
    <string>$NAME</string><string>_ipp._tcp,_universal</string><string>local</string><string>631</string>
    <string>txtvers=1</string><string>qtotal=1</string>
    <string>rp=printers/$QUEUE</string>
    <string>ty=Brother MFC-9970CDW</string>
    <string>product=(Brother MFC-9970CDW)</string>
    <string>note=$NOTE</string>
    <string>priority=0</string>
    <string>pdl=application/pdf,image/urf,image/jpeg,image/png,application/postscript</string>
    <string>URF=W8,SRGB24,CP1,RS600,DM1,IS1</string>
    <string>Color=T</string><string>Duplex=T</string><string>Copies=T</string>
    <string>UUID=$UUID</string>
    <string>kind=document,photo</string>
    <string>PaperMax=legal-A4</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>StandardOutPath</key><string>/dev/null</string>
  <key>StandardErrorPath</key><string>$HOME/Library/Logs/airprint-mfc9970.log</string>
</dict>
</plist>
EOF
plutil -lint "$PLIST" >/dev/null
launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$UID" "$PLIST"
print "✓ „$NAME“ wird für iPhone/iPad angekündigt (UUID $UUID)."
print "  iPhone: Teilen → Drucken → Drucker wählen. Dieser Mac muss dafür laufen."
