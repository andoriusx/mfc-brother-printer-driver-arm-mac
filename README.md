# mfc9970-native

Scan and print with a **Brother MFC-9970CDW** on a current Mac – natively, without Brother's
legacy x86 drivers (which only run under Rosetta 2).

| Part | What it does |
|---|---|
| **Scan bridge** (`brscand`) | Speaks Brother's network scan protocol (TCP 54921) and offers the device as an **eSCL / AirScan** scanner via Bonjour. Image Capture, Preview and every eSCL client can scan from the flatbed and the duplex document feeder. |
| **Auto-open** | Opens Image Capture as soon as paper is placed in the document feeder (optional). |
| **Blank backs** | Optionally drops blank back sides in duplex scans. |
| **CLI** (`brscan`) | Scans straight to PDF / JPEG / PNG / TIFF from the terminal. |
| **Printer** (`printer/`) | A PostScript PPD for the device's built-in BR-Script 3 interpreter; printing uses macOS's own filters only. Duplex, colour/greyscale, A4/Letter … |
| **iPhone / iPad** | Optional: share the queue so iOS devices can print through the Mac. |

Tested on macOS 27 (Apple Silicon) with an MFC-9970CDW. Other Brother models that use the same
scan protocol may work with small changes – reports welcome.

> **Not affiliated with Brother or Apple.** "Brother" and "MFC" are trademarks of Brother Industries,
> Ltd.; "AirPrint", "AirScan" and "macOS" are trademarks of Apple Inc. They are used here only to
> describe compatibility.

## Requirements

- macOS 13 or later, Xcode Command Line Tools (`xcode-select --install`)
- The printer on your network; you need its host name (e.g. `BRNxxxxxxxxxxxx.local`, shown on the
  printer's network report) or IP address

## Installation

```sh
git clone <this repository> mfc9970-native && cd mfc9970-native

# Scanning: builds the bridge, installs "MFC Scan Bridge.app" to ~/Applications
# and a LaunchAgent (starts at login)
brscan/install.sh BRNxxxxxxxxxxxx.local

# Printing: creates the queue "MFC9970CDW_native" and makes it the default printer
printer/install-printer.sh BRNxxxxxxxxxxxx.local

# Optional, on a Mac that is usually running: let iPhone/iPad print through it
printer/install-airprint.sh
```

On first start macOS asks whether "MFC Scan Bridge" may find devices on the local network –
allow it. Uninstall: `brscan/uninstall.sh`, `printer/install-airprint.sh --entfernen`,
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

**Printer option "Farbumrechnung" (`BRColorSpace`):** macOS sends calibrated colours (CIEBased),
which the printer renders as a bluish CMY mix instead of true black. The default `Device` maps them
to device colours (black and grey from the black toner only); `Calibrated` restores the macOS
behaviour.

## Known limitations

- If paper is in the document feeder, the device always scans from there – even if "Flatbed" is
  selected.
- Feeder scans are stretched vertically by about 1.4 % and lose the last few millimetres.
- PPD files are deprecated in CUPS; if Apple removes support, printing has to move into the bridge.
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
