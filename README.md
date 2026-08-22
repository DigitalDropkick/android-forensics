# Digital Dropkick Android Logical Collector

This repository contains a consent-based Android evidence collector for devices whose owner has given current verbal and written authorization. It performs a logical acquisition through the access Android grants to an authorized ADB shell.

It does **not** root, exploit, unlock, install software on, remount, or bypass access controls on a device. It is not a physical image and cannot promise protected app data, deleted data, or data outside Android's scoped-storage and shell permissions.

## What version 3 improves

- Pins every device command to one exact ADB serial and refuses ambiguous multi-device collection.
- Requires a case ID and records an explicit authority affirmation, examiner, UTC times, device/host identity, collector version, and collector hash.
- Creates a unique private case directory under a restrictive `umask 077`.
- Records `OK`, `WARN`, `BLOCKED`, and `SKIPPED` results without describing failed commands as successful.
- Uses `adb pull -a` so timestamps and modes are preserved where Android and the transport expose them.
- Pulls shared storage once instead of creating redundant copies.
- Saves `adb shell content query` results as raw text—not misleading CSV—and distinguishes permission blocks from returned rows.
- Pulls every exposed base and split APK path reported by `pm path`.
- Captures package, policy, accessibility, notification, usage, network, process, logcat, and bugreport evidence.
- Finalizes metadata before hashing, then immediately verifies the SHA-256 manifest.
- Handles interruption by retaining, labeling, and hashing the partial case when possible.

The old `android_forensic_extract_v2.sh` filename remains as a compatibility launcher for the maintained collector.

## Requirements

- Linux with Bash 4 or newer and GNU core utilities
- Android Platform Tools (`adb`)
- An unlocked, owner-authorized Android device with USB debugging enabled and the host RSA prompt accepted
- Optional: ExifTool for local image metadata analysis

The collector does not install dependencies and should not be run with `sudo`.

Current ADB documents exact device selection with `-s SERIAL` and timestamp-preserving pulls with `pull -a`. The current ADB manual no longer includes the old `adb backup` command, and Android 12+ also restricts app data in legacy ADB backups. Version 3 therefore omits the previous backup phase rather than presenting an unavailable or severely incomplete archive as evidence.

- [Current ADB manual](https://android.googlesource.com/platform/packages/modules/adb/+/refs/heads/master/docs/user/adb.1.md)
- [Android 12 ADB backup restriction](https://developer.android.com/about/versions/12/behavior-changes-12#adb-backup-restrictions)

## Before collection

1. Record the work order/case ID and preserve the owner's written authorization outside the evidence directory.
2. Photograph or otherwise document the device's initial physical state if your procedure requires it.
3. On the device, enable Developer options and USB debugging. Keep the device unlocked.
4. Connect a known-good data cable and accept the host RSA fingerprint on the device.
5. Check what ADB sees:

   ```bash
   ./android_forensic_extract.sh --list-devices
   ```

Enabling Developer options, authorizing ADB, issuing ADB reads, generating a bugreport, and keeping the device awake can change logs or other device state. Record those actions in the case notes. This tool minimizes its own behavior but cannot make a live logical collection forensically inert.

## Run it

Interactive use with one authorized device:

```bash
./android_forensic_extract.sh --case-id DD-2026-001 --examiner "Addam"
```

If more than one device is connected, pin the intended serial shown by `--list-devices`:

```bash
./android_forensic_extract.sh \
  --case-id DD-2026-001 \
  --examiner "Addam" \
  --serial R58M123456A
```

For a supervised non-interactive run after authority has been checked:

```bash
./android_forensic_extract.sh \
  --case-id DD-2026-001 \
  --examiner "Addam" \
  --serial R58M123456A \
  --acknowledge-authority \
  --no-pause
```

Use `--help` for skip options. A normal complete run exits `0`; a finalized run containing one or more command warnings exits `2`; setup or hash-finalization failure exits `1`; interruption exits `130`. Provider permission blocks are tracked separately because they are normal on current Android releases.

## Case layout

Cases default to `~/forensics/<case>_<model>_<utc>_<random>/` and include:

```text
analysis/       Local timelines and candidate inventories
apks/           Exposed third-party base and split APKs
bugreport/      Android bugreport, when requested and available
dumpsys/        Service state and focused system reports
logs/           Exact command log, stderr/transfer logs, and acquisition status
meta/           Case metadata, device state, and exact collector used
providers/      Raw ADB content-provider responses
reports/        Human-readable case summary
screen/         Initial and final screenshots
storage/shared/ Shared storage returned by adb pull -a
hashes.sha256   SHA-256 manifest for every other regular case file
```

Review `logs/acquisition_status.tsv` first. `BLOCKED` means Android refused access or the provider was unavailable; it does not mean zero owner data existed. Empty `.stderr.log` files are intentionally retained so the case records both output channels.

Verify integrity later from inside the case directory:

```bash
sha256sum --check hashes.sha256
```

The manifest proves later files match this collection output; it is not a digital signature and does not independently establish who acquired it. Preserve the case on controlled storage and use your normal evidence transfer log.

## After collection

1. Confirm the manifest verifies and review every warning or blocked artifact.
2. Copy the case using your evidence-handling procedure; do not work from the only copy.
3. On the device, restore any operator-changed settings, disable USB debugging if it was not previously enabled, and revoke the workstation's debugging authorization when appropriate.
4. Document the ending physical state, tool exit code, warnings, and every transfer of the case.

## Validate the repository

No device is required for host-side checks. The suite includes a strict simulated-device acquisition that rejects unpinned commands and verifies the completed case manifest:

```bash
./tests/run_tests.sh
```

Real-device acceptance still matters. Test representative Android/OEM versions with owner-authorized lab devices and review `acquisition_status.tsv`, transfer logs, file timestamps, APK splits, bugreport behavior, and `sha256sum --check` before relying on a release in casework.
