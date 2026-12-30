# mfc-brother-printer-driver-arm-mac

**Brother printing & scanning for Apple Silicon Macs – native, with AirPrint.**

Scan and print with a **Brother MFC-9970CDW** on a current Mac – natively, without Brother's
legacy x86 drivers (which only run under Rosetta 2).

> I like my Brother printer, but macOS 28 will no longer support the official driver. Sadly, the
> printer couldn't do AirPrint either. Since it still delivers great prints and I don't want to buy
> a new one just because support ran out, I developed a new driver that runs natively on ARM and
> supports AirPrint. Claude took care of the programming part :)

## Why use it

- **ARM-native.** Everything runs natively on Apple Silicon: a small Swift app for scanning and
  macOS's own print filters for printing. No Rosetta 2, no Brother x86 drivers – it keeps working
  after Rosetta is gone.
- **AirPrint for a printer that never had it.** Your Mac shares the printer so iPhone and iPad can
  print to it, and it shows up as an AirScan scanner in Image Capture and Preview – no driver to
  install on other Macs.
- **Made for a whole model family.** It speaks Brother's standard network scan protocol and the
  printer's built-in PostScript (BR-Script 3), which many Brother devices of the same generation
  share (see [Compatibility](#compatibility)).
- **Better prints than before.** True black from the black toner instead of the bluish CMY mix
  macOS produces by default.
- **No more unstoppable print jobs.** Optional print buffer and print guard let you cancel accidental
  or duplicate jobs, even while printing.

| Part | What it does |
|---|---|
| **Scan bridge** (`brscand`) | Speaks Brother's network scan protocol (TCP 54921) and offers the device as an **eSCL / AirScan** scanner via Bonjour. Image Capture, Preview and every eSCL client can scan from the flatbed and the duplex document feeder. |
| **Auto-open** | Opens Image Capture as soon as paper is placed in the document feeder (optional). |
| **Blank backs** | Optionally drops blank back sides in duplex scans. |
| **CLI** (`brscan`) | Scans straight to PDF / JPEG / PNG / TIFF from the terminal. |
| **Printer** (`printer/`) | A PostScript PPD for the device's built-in BR-Script 3 interpreter; printing uses macOS's own filters only. Duplex, colour/greyscale, A4/Letter … |
| **iPhone / iPad** | Optional: share the queue so iOS devices can print through the Mac. |
| **Print buffer** | Optional: new jobs wait a few seconds before printing, so accidental ones can still be deleted; likely duplicates are held and you are asked. |
| **Print guard** | Optional: feeds the printer a few pages at a time, so jobs stay visible in the queue until they are printed and can be cancelled mid-job. |

## Compatibility

Tested on macOS 27 (Apple Silicon) with an **MFC-9970CDW**. The models below share its print engine
and generation and are expected to work, possibly with small changes (some options, such as two-sided
printing or the feeder status, may differ). **Not tested yet – reports welcome** (open an issue with
your model and what worked).

| Model | Printing (PPD) | Scanning (bridge) | Status |
|---|---|---|---|
| MFC-9970CDW | ✓ | ✓ incl. duplex feeder | tested |
| MFC-9560CDW, MFC-9460CDN, MFC-9465CDN | likely | likely | untested |
| DCP-9270CDN, DCP-9055CDN | likely | likely | untested |
| HL-4570CDW(T), HL-4150CDN | likely | – (no scanner) | untested |
| Other Brother lasers with BR-Script 3 | possible | – | untested |
| Other Brother network scanners (≈ 2006–2015) | – | possible, may need changes | untested |

Not supported: models without PostScript (GDI/PCL only, e.g. HL-3040CN, DCP-9010CN, MFC-9120CN).
Newer Brother devices (≈ 2016 and later) often support AirPrint and AirScan themselves and don't need
this project.

> **Not affiliated with Brother or Apple.** "Brother" and "MFC" are trademarks of Brother Industries,
> Ltd.; "AirPrint", "AirScan" and "macOS" are trademarks of Apple Inc. They are used here only to
> describe compatibility.

## Requirements

- macOS 13 or later, Xcode Command Line Tools (`xcode-select --install`)
- The printer on your network; you need its host name (e.g. `BRNxxxxxxxxxxxx.local`, shown on the
  printer's network report) or IP address

## Installation

```sh
git clone https://github.com/andoriusx/mfc-brother-printer-driver-arm-mac.git
cd mfc-brother-printer-driver-arm-mac

# Scanning: builds the bridge, installs "MFC Scan Bridge.app" to ~/Applications
# and a LaunchAgent (starts at login)
brscan/install.sh BRNxxxxxxxxxxxx.local

# Printing: creates the queue "MFC9970CDW_native" and makes it the default printer
printer/install-printer.sh BRNxxxxxxxxxxxx.local

# Optional, on a Mac that is usually running: let iPhone/iPad print through it
printer/install-airprint.sh

# Optional: cancel accidental or duplicate jobs (see "Cancelling print jobs" below)
printer/install-printbuffer.sh            # jobs wait 20 s, duplicates are held
printer/install-printguard.sh BRNxxxxxxxxxxxx.local   # jobs stay cancellable until printed
```

On first start macOS asks whether "MFC Scan Bridge" may find devices on the local network –
allow it. Uninstall: `brscan/uninstall.sh`, `printer/install-airprint.sh --entfernen`,
`printer/install-printbuffer.sh --entfernen`, `printer/install-printguard.sh --entfernen`,
`lpadmin -x MFC9970CDW_native`.

## Usage

**Scanning:** Image Capture → "MFC-9970CDW (Scan Bridge)". If paper is in the document feeder,
the device scans from there, otherwise from the flatbed.

**Command line** (the binary is inside the app bundle):

```sh
B="$HOME/Applications/MFC Scan Bridge.app/Contents/MacOS/brscan"
export BRSCAN_HOST=BRNxxxxxxxxxxxx.local
$B                                   # PDF on the Desktop
$B -d -b -r 200 ~/Desktop/letter.pdf # duplex, skip blank backs, 200 dpi
$B -m gray ~/Desktop/page.png        # greyscale
$B --status                          # paper in the feeder?
```

**Bridge settings** (then `launchctl kickstart -k gui/$UID/local.brscand`):

```sh
defaults write local.brscand skipBlankBacks -bool true          # drop blank back sides
defaults write local.brscand autoOpenImageCapture -bool false   # don't open Image Capture
defaults write local.brscand host 192.168.1.20                  # scanner address
defaults write local.brscand pollInterval -float 5              # feeder polling interval (s)
```

Log: `~/Library/Logs/brscand.log`

**Printer option "Color Conversion" (`BRColorSpace`):** macOS sends calibrated colours (CIEBased),
which the printer renders as a bluish CMY mix instead of true black. The default "Printer (true black)" (`Device`) maps them
to device colours (black and grey from the black toner only); "macOS color management" (`Calibrated`)
restores the macOS behaviour.

## Cancelling print jobs

The MFC-9970CDW has 256 MB of memory and swallows a normal job within seconds. For macOS the job is
then finished, so it cannot be cancelled any more, and the printer itself offers no remote cancel.

- **Print buffer** (`install-printbuffer.sh [seconds]`): the queue accepts new jobs on hold
  (`job-hold-until-default=indefinite`) and a LaunchAgent releases them after 20 s, with a
  notification. A job with the same name and size within 10 minutes is treated as a duplicate: it
  stays on hold and a dialog offers "Löschen" (delete) or "Trotzdem drucken" (print anyway). Jobs
  from the print dialog send `job-hold-until=no-hold` and bypass the buffer; the print guard covers
  them. If the agent is not running, jobs stay on hold. Log: `~/Library/Logs/mfc9970-printbuffer.log`.
- **Print guard** (`install-printguard.sh HOST [seconds]`): the queue prints to a small Python
  service on `127.0.0.1:9109`, which waits until the job is 20 s old, then sends the PostScript
  page by page, at most 4 pages ahead of the printer's page counter (read via SNMP). Deleting the job
  in the print window stops the transfer; up to 4 pages already sent still come out. The job stays
  in the queue until the printer has finished. The print data is not changed. Needs SNMP (on by
  default on the device). Log: `~/Library/Logs/mfc9970-printguard.log`.

## Known limitations

- If paper is in the document feeder, the device always scans from there – even if "Flatbed" is
  selected.
- Feeder scans are stretched vertically by about 1.4 % and lose the last few millimetres.
- PPD files are deprecated in CUPS; if Apple removes support, printing has to move into the bridge.
- The print guard assumes one queue and one printer; it was tested with the MFC-9970CDW only.
- In power-saving mode the device does not answer feeder status queries. If scanning stops working
  entirely (greeting `+OK 200`, but no reply to commands), switching the printer off and on helps.
- The user interface texts and code comments are mostly German (translations welcome).

## How it works

`protocol/PROTOCOL.de.md` documents the scan protocol as observed on the device (German).
`protocol/*.bin` are raw captures that `brscan --replay FILE` can decode without a device;
`protocol/testsheet.typ/.pdf` is a test sheet with reference values.

The protocol knowledge builds on earlier community work: brother-mfc.sourceforge.net,
[v0lp3/mfc-j430w](https://github.com/v0lp3/mfc-j430w) and
[rumpeltux/brother-scand](https://github.com/rumpeltux/brother-scand). No code was taken from them.

## License

MIT – see [LICENSE](LICENSE).
