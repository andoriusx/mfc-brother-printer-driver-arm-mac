# Changelog

## 0.2.0

- **Project renamed** to `mfc-brother-printer-driver-arm-mac` (was `mfc9970-native`; the old GitHub
  address redirects).
- **README:** introduction, key features ("Why use it") and a compatibility table for related
  Brother models (only the MFC-9970CDW is tested so far).
- **Printer options in English** ("Color Conversion", "Two-Sided", …); option keywords unchanged.
- **Print guard** (`printer/install-printguard.sh`): jobs stay in the queue until printed and can be
  cancelled mid-job; pages are sent in portions based on the printer's SNMP page counter.
- **Print buffer** (`printer/install-printbuffer.sh`): new jobs wait before printing; likely duplicates
  are held and confirmed in a dialog.
- **Scan bridge:** limits for incoming HTTP requests (header and body size, read timeout, number of
  connections).

## 0.1.0

- Scan bridge (eSCL/AirScan via Bonjour), CLI, native PostScript PPD with device colour mapping,
  optional sharing for iPhone/iPad, correct page order for duplex scans.
