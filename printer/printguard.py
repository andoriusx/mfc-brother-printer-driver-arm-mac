#!/usr/bin/python3
"""Print guard (Druckwächter): hält Druckaufträge bis zum Ende in der Warteschlange und macht sie abbrechbar.

Warteschlange -> socket://127.0.0.1:9109 (dieser Dienst) -> Drucker:9100

Ohne ihn nimmt der Drucker kurze Aufträge in Sekunden in seinen Speicher; für macOS sind sie dann
fertig und nicht mehr abzubrechen. Der Dienst
  1. wartet, bis der Auftrag DELAY Sekunden alt ist (auch Aufträge aus dem Druckdialog, die
     „nicht anhalten“ mitschicken und deshalb am Druckpuffer vorbeigehen),
  2. schickt nur AHEAD Seiten voraus und die nächsten erst, wenn der Seitenzähler (SNMP) steigt,
  3. fragt CUPS laufend, ob der Auftrag gelöscht wurde, und schickt dann nichts mehr,
  4. gibt den Auftrag erst als fertig zurück, wenn der Drucker nicht mehr druckt.
Die Druckdaten selbst werden nicht verändert.
"""
import os
import re
import select
import socket
import subprocess
import sys
import tempfile
import threading
import time

QUEUE = os.environ.get("PRINTGUARD_QUEUE", "MFC9970CDW_native")
HOST = os.environ.get("PRINTGUARD_HOST", "")
PORT = int(os.environ.get("PRINTGUARD_PORT", "9100"))
LISTEN = int(os.environ.get("PRINTGUARD_LISTEN", "9109"))
DELAY = float(os.environ.get("PRINTGUARD_DELAY", "20"))
AHEAD = int(os.environ.get("PRINTGUARD_AHEAD", "4"))    # Druckseiten im Voraus (4 = 2 Blatt duplex)
STALL = float(os.environ.get("PRINTGUARD_STALL", "8"))  # Drucker untätig, Zähler steht: eine Seite weiter
STALL_BUSY = float(os.environ.get("PRINTGUARD_STALL_BUSY", "150"))  # dasselbe, während er druckt/aufwärmt
SNMPGET = os.environ.get("PRINTGUARD_SNMPGET", "/usr/bin/snmpget")

UEL = b"\x1b%-12345X"
OID_STATUS = ".1.3.6.1.2.1.25.3.5.1.1.1"     # hrPrinterStatus: 4 = druckt, 5 = wärmt auf
OID_ERRORS = ".1.3.6.1.2.1.25.3.5.1.2.1"     # hrPrinterDetectedErrorState
OID_COUNT = ".1.3.6.1.2.1.43.10.2.1.4.1.1"   # prtMarkerLifeCount
BLOCKED = 0x40 | 0x08 | 0x04                 # kein Papier, Klappe offen, Papierstau

JOBS_TEST = b"""{
 OPERATION Get-Jobs
 GROUP operation-attributes-tag
 ATTR charset attributes-charset utf-8
 ATTR naturalLanguage attributes-natural-language en
 ATTR uri printer-uri $uri
 ATTR name requesting-user-name $user
 ATTR keyword which-jobs not-completed
 ATTR keyword requested-attributes job-id,job-state,job-name,time-at-creation
}
"""


class Cancelled(Exception):
    pass


def log(text):
    print(time.strftime("%F %T"), text, flush=True)


def notify(title, text):
    script = "on run a\ndisplay notification (item 2 of a) with title (item 1 of a)\nend run"
    try:
        subprocess.run(["/usr/bin/osascript", "-e", script, title, text], capture_output=True, timeout=10)
    except (OSError, subprocess.SubprocessError):
        pass


def active_jobs():
    """Aufträge, die CUPS gerade verarbeitet: {id: (Name, Erstellungszeit)}; None = CUPS antwortet nicht."""
    try:
        with tempfile.NamedTemporaryFile(suffix=".test") as f:   # ipptool liest nur aus Dateien
            f.write(JOBS_TEST)
            f.flush()
            out = subprocess.run(["/usr/bin/ipptool", "-tv", "-T", "5", f"ipp://localhost/printers/{QUEUE}", f.name],
                                 capture_output=True, timeout=10).stdout.decode("utf-8", "replace")
    except (OSError, subprocess.SubprocessError):
        return None
    if "status-code = successful-ok" not in out:
        return None
    jobs = {}
    for block in out.split("status-code = ", 1)[1].split("-- separator --"):
        f = dict(re.findall(r"^\s+([a-z-]+) \([^)]*\) = (.*)$", block, re.M))
        if f.get("job-state") == "processing" and "job-id" in f:
            jobs[int(f["job-id"])] = (f.get("job-name", "?"), int(f.get("time-at-creation", time.time())))
    return jobs


def printer_state():
    """(Status, Fehlerbits, Seitenzähler) per SNMP oder None."""
    try:
        r = subprocess.run([SNMPGET, "-v1", "-c", "public", "-t", "2", "-r", "1", "-Oqvne", "-Ox", HOST,
                            OID_STATUS, OID_ERRORS, OID_COUNT], capture_output=True, timeout=8)
        lines = r.stdout.decode("ascii", "replace").strip().splitlines()
        if r.returncode or len(lines) != 3:
            return None
        status = int(re.search(r"\d+", lines[0]).group())
        errors = re.search(r"[0-9A-Fa-f]{2}", lines[1])
        return status, int(errors.group(), 16) if errors else 0, int(lines[2])
    except (OSError, subprocess.SubprocessError, ValueError, AttributeError):
        return None


def split_pages(data):
    """[Vorspann, Seite 1, Seite 2, …]; die Teile ergeben zusammen genau data."""
    if b"%!PS" not in data[:2048]:
        return [data]
    cuts, depth = [], 0
    for m in re.finditer(rb"(?:(?<=\n)|(?<=\r))%%(BeginDocument|EndDocument|Page:)", data):
        if m.group(1) == b"BeginDocument":
            depth += 1
        elif m.group(1) == b"EndDocument":
            depth = max(0, depth - 1)
        elif depth == 0:
            cuts.append(m.start())
    edges = [0] + cuts + [len(data)]
    return [data[a:b] for a, b in zip(edges, edges[1:])]


class Job:
    def __init__(self, client):
        self.client = client
        self.id = None
        self.name = "?"
        self.created = time.time()
        self.next_check = 0
        self.next_ping = time.time() + 20

    def identify(self):
        for _ in range(5):
            jobs = active_jobs()
            if jobs:
                self.id = max(jobs)
                self.name, self.created = jobs[self.id]
                return
            time.sleep(0.5)
        log("Auftrag in CUPS nicht gefunden – Abbruch nur über die Verbindung erkennbar")

    def check(self):
        """Wirft Cancelled, wenn der Auftrag gelöscht wurde. Hält sonst das CUPS-Backend wach."""
        now = time.time()
        if now < self.next_check:
            return
        self.next_check = now + 1
        if self.id is not None:
            jobs = active_jobs()
            if jobs is not None and self.id not in jobs:
                raise Cancelled
        if now >= self.next_ping:   # das Backend gibt nach 90 s ohne Rückmeldung auf
            self.next_ping = now + 20
            try:
                self.client.sendall(b"\n")
            except OSError:
                raise Cancelled

    def pause(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            self.check()
            time.sleep(0.25)

    def receive(self):
        parts = []
        self.client.settimeout(1)
        while True:
            try:
                chunk = self.client.recv(262144)
            except socket.timeout:
                self.check()
                continue
            except OSError:
                raise Cancelled
            if not chunk:
                # Beim Löschen beendet CUPS die Filter: Das Ende kommt dann vorzeitig.
                self.next_check = 0
                self.check()
                return b"".join(parts)
            parts.append(chunk)

    def connect(self):
        warned = False
        while True:
            self.check()
            try:
                return socket.create_connection((HOST, PORT), timeout=5)
            except OSError as e:
                if not warned:
                    warned = True
                    log(f"Auftrag {self.id}: Drucker nicht erreichbar ({e}) – neuer Versuch alle 5 s")
                    notify("Drucker nicht erreichbar", f"„{self.name}“ wartet in der Warteschlange.")
                self.pause(5)

    def send(self, printer, data):
        view = memoryview(data)
        while view:
            readable, writable, _ = select.select([printer], [printer], [], 0.5)
            if readable and not printer.recv(65536):   # Rückmeldungen verwerfen
                raise OSError("Drucker hat die Verbindung geschlossen")
            if writable:
                try:
                    view = view[printer.send(view[:32768]):]
                except BlockingIOError:
                    pass
            self.check()

    def print_pages(self, printer, parts):
        head, pages = parts[0], parts[1:]
        state = printer_state()
        start = last = state[2] if state else 0
        moved = time.time()
        extra = 0
        if head:
            self.send(printer, head)
        for i, page in enumerate(pages):
            # Seite i erst schicken, wenn höchstens AHEAD Seiten ungedruckt beim Drucker liegen
            while i >= AHEAD + (last - start) + extra:
                self.check()
                state = printer_state()
                if state is None:       # ohne SNMP lässt sich nicht dosieren
                    if time.time() - moved > 30:
                        log(f"Auftrag {self.id}: kein SNMP – Rest ohne Dosierung")
                        extra = len(pages)
                elif state[2] > last:
                    last, moved = state[2], time.time()
                elif state[1] & BLOCKED:
                    moved = time.time()  # Papier fehlt o. Ä.: warten, nicht weiterschicken
                # Beim Aufwärmen (rund 60 s) meldet er „druckt“, ohne zu zählen: nicht nachschieben
                elif time.time() - moved > (STALL_BUSY if state[0] in (4, 5) else STALL):
                    extra, moved = extra + 1, time.time()
                time.sleep(0.5)
            self.send(printer, page)

    def wait_done(self):
        """Fertig, wenn der Drucker 6 s lang weder druckt noch zählt."""
        last, quiet = None, time.time()
        failures = 0
        while time.time() - quiet < 6:
            self.check()
            state = printer_state()
            if state is None:
                failures += 1
                if failures >= 5:
                    return
            else:
                failures = 0
                if state[0] in (4, 5) or state[1] & BLOCKED or state[2] != last:
                    last, quiet = state[2], time.time()
            time.sleep(1)

    def run(self):
        printer = None
        try:
            self.identify()
            data = self.receive()
            if not data:
                return
            wait = self.created + DELAY - time.time()
            parts = split_pages(data)
            log(f"Auftrag {self.id} „{self.name}“: {len(parts) - 1} Seiten, {len(data) // 1024} kB"
                + (f", Start in {wait:.0f} s" if wait > 1 else ""))
            if wait > 1:
                threading.Thread(target=notify, daemon=True, args=(
                    f"Druckauftrag „{self.name}“",
                    f"Wird in {wait:.0f} s gedruckt – abbrechen im Drucker-Fenster.")).start()
                self.pause(wait)
            printer = self.connect()
            printer.setblocking(False)
            self.print_pages(printer, parts)
            printer.shutdown(socket.SHUT_WR)
            self.wait_done()
            log(f"Auftrag {self.id} fertig")
        except Cancelled:
            log(f"Auftrag {self.id} abgebrochen")
            if printer:
                try:
                    printer.setblocking(True)
                    printer.settimeout(3)
                    printer.sendall(UEL)   # laufenden PostScript-Auftrag im Drucker beenden
                except OSError:
                    pass
        except OSError as e:
            log(f"Auftrag {self.id}: Fehler {e}")
            notify("Druckfehler", f"„{self.name}“: {e}")
        finally:
            if printer:
                printer.close()
            self.client.close()


def main():
    if not HOST:
        log("PRINTGUARD_HOST ist nicht gesetzt – bitte install-printguard.sh <Drucker> ausführen")
        return 78
    if "--pruefen" in sys.argv:   # darf dieser Prozess den Drucker erreichen?
        state = printer_state()
        print("SNMP:", state)
        with socket.create_connection((HOST, PORT), timeout=5):
            print("Port", PORT, "erreichbar")
        return 0 if state else 1
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(("127.0.0.1", LISTEN))
    server.listen(5)
    try:
        socket.create_connection((HOST, PORT), timeout=5).close()
        reachable = "ja"
    except OSError as e:
        reachable = f"nein ({e})"
    log(f"Druckwächter bereit: {QUEUE}, Port {LISTEN} -> {HOST}:{PORT}, "
        f"Drucker erreichbar: {reachable}, SNMP: {'ja' if printer_state() else 'nein'}")
    while True:
        client, _ = server.accept()
        Job(client).run()   # nacheinander: Der Drucker druckt ohnehin nur einen Auftrag


if __name__ == "__main__":
    sys.exit(main())
