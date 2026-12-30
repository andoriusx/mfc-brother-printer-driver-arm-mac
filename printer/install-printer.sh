#!/bin/zsh
# Legt die native PostScript-Druckwarteschlange für den Brother MFC-9970CDW an
# (ohne Brother-x86-Filter) und macht sie zum Standarddrucker.
# Aufruf:  ./install-printer.sh <Drucker-Name oder IP>   z. B. ./install-printer.sh 192.168.1.20
# Erneut ausführen = Warteschlange mit aktueller PPD neu anlegen (Adresse dann optional).
set -euo pipefail
cd "${0:A:h}"

QUEUE="MFC9970CDW_native"
PPD="MFC9970CDW-native.ppd"

GUARD="$HOME/Library/LaunchAgents/local.mfc9970-printguard.plist"
if [[ -e "$GUARD" ]]; then
  # Druckwächter eingerichtet: weiter über ihn drucken (Druckeradresse steht in seiner Einrichtung)
  URI="socket://127.0.0.1:9109/?waiteof=true&snmp=false"
  [[ -n "${1:-}" ]] && print "Hinweis: Neue Druckeradresse für den Druckwächter mit ./install-printguard.sh $1 setzen."
elif [[ -n "${1:-}" ]]; then
  URI="socket://$1:9100"
elif URI=$(lpstat -v "$QUEUE" 2>/dev/null | sed -n 's/^[^:]*: //p') && [[ -n "$URI" ]]; then
  : # vorhandene Warteschlange: Adresse übernehmen
else
  echo "Aufruf: $0 <Drucker-Name oder IP>   (z. B. BRNxxxxxxxxxxxx.local oder 192.168.1.20)"; exit 1
fi

cupstestppd -q "$PPD"
# Freigabe nur, wenn auf diesem Mac die iPhone/iPad-Ankündigung eingerichtet ist (install-airprint.sh)
SHARED=false
[[ -e "$HOME/Library/LaunchAgents/local.airprint-mfc9970.plist" ]] && SHARED=true
lpadmin -p "$QUEUE" -E -v "$URI" -P "$PPD" \
  -D "Brother MFC-9970CDW (native)" -L "Network" -o printer-is-shared=$SHARED
# Druckpuffer (install-printbuffer.sh) eingerichtet? Dann Aufträge weiter angehalten annehmen
[[ -e "$HOME/Library/LaunchAgents/local.mfc9970-printbuffer.plist" ]] && lpadmin -p "$QUEUE" -o job-hold-until-default=indefinite
lpoptions -d "$QUEUE" >/dev/null
echo "✓ Warteschlange $QUEUE ($URI) eingerichtet und als Standard gesetzt."
lpoptions -p "$QUEUE" -l
