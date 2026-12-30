#!/bin/zsh
# Druckpuffer: Neue Aufträge der Warteschlange kommen angehalten an (job-hold-until-default=
# indefinite, gesetzt von install-printbuffer.sh). Dieser Dienst gibt sie nach DELAY Sekunden frei –
# bis dahin lassen sie sich im Drucker-Fenster (Dock) löschen.
# Sieht ein Auftrag aus wie ein doppelter (gleicher Name + gleiche Größe innerhalb von WINDOW s),
# bleibt er angehalten und es erscheint eine Rückfrage.
# Läuft als LaunchAgent local.mfc9970-printbuffer (Kopie in ~/Library/Application Support/mfc9970-native).

QUEUE=${DRUCKPUFFER_QUEUE:-MFC9970CDW_native}
DELAY=${DRUCKPUFFER_DELAY:-20}
WINDOW=${DRUCKPUFFER_WINDOW:-600}
TEST=${0:A:h}/printbuffer-jobs.test
URI="ipp://localhost/printers/$QUEUE"

typeset -A seen release_at recent   # recent[name|größe] = Erstellungszeit
log() { print -r -- "$(date '+%F %T') $*" }
notify() { osascript -e "display notification \"${2//\"/'}\" with title \"${1//\"/'}\"" >/dev/null 2>&1 }

ask_duplicate() {  # im Hintergrund: Rückfrage, Auftrag bleibt bis zur Antwort angehalten
  local id=$1 name=${2//\"/\'}
  local r
  r=$(osascript -e "display dialog \"Der Druckauftrag „$name“ wurde gerade schon einmal gedruckt.\n\nIst das ein versehentlicher Doppelauftrag?\" with title \"Druckpuffer\" buttons {\"Löschen\", \"Trotzdem drucken\"} default button \"Löschen\" with icon caution giving up after 900" 2>/dev/null)
  case $r in
    *"Trotzdem drucken"*) lp -i $id -H resume >/dev/null && log "Auftrag $id: Doppel trotzdem gedruckt" ;;
    *"Löschen"*)          cancel $id && log "Auftrag $id: Doppel gelöscht" ;;
    *) log "Auftrag $id: keine Antwort – bleibt angehalten"
       notify "Druckpuffer" "„$name“ wartet angehalten im Drucker-Fenster." ;;
  esac
}

# Liefert je Auftrag: id<TAB>state<TAB>hold<TAB>time<TAB>kB<TAB>name
jobs_list() {
  ipptool -tv "$URI" "$TEST" 2>/dev/null | awk '
    function flush() { if (id != "") print id "\t" st "\t" hold "\t" t "\t" kb "\t" nm; id=st=hold=t=kb=nm="" }
    /-- separator --/ { flush(); next }
    / = / {
      key=$1; val=$0; sub(/^[^=]*= /, "", val)
      if (key=="job-id") id=val; else if (key=="job-state") st=val
      else if (key=="job-hold-until") hold=val; else if (key=="time-at-creation") t=val
      else if (key=="job-k-octets") kb=val; else if (key=="job-name") nm=val
    }
    END { flush() }'
}

log "Druckpuffer gestartet: $QUEUE, Verzögerung $DELAY s, Doppel-Fenster $WINDOW s"
while true; do
  now=$(date +%s)
  typeset -A present=()
  while IFS=$'\t' read -r id st hold t kb name; do
    [[ -z $id ]] && continue
    present[$id]=1
    if [[ -z ${seen[$id]} ]]; then
      seen[$id]=1
      key="$name|$kb"
      if [[ $st == pending-held && $hold == indefinite ]]; then
        if [[ -n ${recent[$key]} ]] && (( t - recent[$key] <= WINDOW )); then
          log "Auftrag $id „$name“ ($kb kB): möglicher Doppelauftrag – angehalten"
          ask_duplicate $id "$name" &!
        else
          (( release_at[$id] = (t + DELAY > now + 3) ? t + DELAY : now + 3 ))
          log "Auftrag $id „$name“ ($kb kB): Freigabe in $(( release_at[$id] - now )) s"
          notify "Druckauftrag „$name“" "Wird in $(( release_at[$id] - now )) s gedruckt – abbrechen im Drucker-Fenster."
        fi
      fi
      recent[$key]=$t
    fi
    if [[ -n ${release_at[$id]} ]] && (( now >= release_at[$id] )); then
      unset "release_at[$id]"
      [[ $st == pending-held ]] && lp -i $id -H resume >/dev/null && log "Auftrag $id freigegeben"
    fi
  done < <(jobs_list)
  # Verschwundene Aufträge (gelöscht/fertig) vergessen; alte Doppel-Merker aufräumen
  for id in ${(k)release_at}; do [[ -z ${present[$id]} ]] && { unset "release_at[$id]"; log "Auftrag $id vor Freigabe gelöscht"; }; done
  for k in ${(k)recent}; do (( now - recent[$k] > WINDOW )) && unset "recent[$k]"; done
  for id in ${(k)seen}; do [[ -z ${present[$id]} ]] && unset "seen[$id]"; done
  sleep 2
done
