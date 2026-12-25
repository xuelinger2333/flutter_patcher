# Acceptance tests

## A patchable host on a real device

```powershell
python test/acceptance/device_acceptance.py --strategy so --signing signed --flutter-sdk PATH --serial SERIAL
```

Needs Python 3.12+, a JDK, the Android SDK and an unlocked API 28+ arm64
device; runs on Windows, Linux or macOS. Use `--strategy bytecode` for a
bytecode host and `--signing unsigned` for a host without a patch key. Use
`--package appbundle --bundletool <bundletool-all.jar>` for a host built as an
App Bundle, installed as Google Play would. Each run
creates a fresh patch key (signed), a TLS certificate trusted only by the
fixture app, builds the host, makes three patches (a good one, one that throws
before its first frame, and a later good one), publishes them, a withdrawal
and the first patch again, serves the files from a local HTTPS origin reached
through `adb reverse`, then checks on the device:

- a tampered file (signature, or payload when unsigned) is rejected;
- a file the app fetches itself installs through `applyPatchBytes`;
- the patch boots twice, the same file is not applied again, rollback
  restores the original and the rolled-back file is not new;
- the crashing patch is quarantined by crash protection on the next start;
- a withdrawal removes the patch and an older file is not new after it;
- publishing the first patch again under a new sequence rolls back to it.

Output and `result.json` go to a fresh `.dart_tool/flutter_patcher/device/`
directory; the process exits nonzero on failure. Installation may need
on-device confirmation.

To build on the Linux builder instead, add `--remote gpu` (an SSH alias with
Flutter in `/opt/flutter` and the SDK in `/opt/android-sdk`; see
`--remote-*`). The current working tree, including uncommitted changes, is
snapshotted with a hash receipt (`source.json`), prepared remotely and the
APK, origin and TLS files are fetched back; the key and the baseline store stay
on the builder. `--prepare-only` stops before the device. After a device
problem, rerun only the device steps with `--resume-built --out THAT_DIR`.

To check that an app already released runs the patches this checkout makes, add
`--host-package DIR`, a copy of the released flutter_patcher (from the pub cache,
say): it builds the host, then the project upgrades to this checkout.

## The same on an iPhone

`--platform ios` runs the same steps for a bytecode host on an iPhone attached
to a Mac with Xcode and Homebrew `libimobiledevice` (`iproxy`). The fixture is
driven through `iproxy` and `xcrun devicectl`; the patch files go to it over
the same USB connection and it serves them to itself on `127.0.0.1`, so the
phone needs no network access and no taps. Attach it once: unlocked, trusted, Developer Mode on,
Auto-Lock Never, the team's developer trusted under Settings > General > VPN &
Device Management. Each run reinstalls the fixture; keep another app of the
team installed, as iOS may drop that trust with the team's last app.

Code signing needs the login keychain, so prepare in the Mac's desktop
Terminal (`TEAM`: a development team the iPhone is registered with;
`BUNDLE_ID`: an ID that team may register; the first build creates the
profile while the phone is attached):

```sh
python3 test/acceptance/device_acceptance.py --platform ios --signing signed --prepare-only \
  --team TEAM --bundle-id BUNDLE_ID --flutter-sdk SDK --out RUNS/ios-signed
python3 test/acceptance/device_acceptance.py --platform ios --signing unsigned --prepare-only \
  --team TEAM --bundle-id BUNDLE_ID --flutter-sdk SDK --out RUNS/ios-unsigned
```

Then run the device steps from any session on the Mac, e.g. over SSH:

```sh
python3 test/acceptance/device_acceptance.py --platform ios --signing signed --resume-built \
  --flutter-sdk SDK --out RUNS/ios-signed
```

`--serial` picks one of several iPhones (devicectl identifier or UDID). The
device log (`device.log`) and the `iproxy` log go to the output directory.

## Hosts of earlier releases

```sh
python3 test/acceptance/old_hosts.py 1.1.0 1.1.4 --work DIR --sdk FLUTTER_3_47 --sdk FLUTTER_3_50
```

Builds hosts with published flutter_patcher releases (default 1.1.0 to 1.1.4,
bytecode and SO, each on the newest `--sdk` it supports), upgrades their
projects to this checkout and patches them: only the upgrade, a text, an asset,
code of a dependency the host never used, newer packages of the command line,
a native change, a flutter_patcher function the host lacks, and a project
moved to the newest `--sdk`. Prints a line
per case and exits 1 when one is not as expected. Needs Linux, a JDK, the
Android SDK and network access; about 4 GB per Flutter version in `DIR`, which
keeps the hosts for the next run. `--strategy` and `--case` run a part.

## Other suites

- `native_tests.py` builds the plugin's JVM tests in a disposable host (CI).
- `linux_tests.py` runs the S3 store test against an isolated S3 emulator (CI).
- `test/ios/run.sh` runs the iOS rules and FPTC vectors on macOS.
- `ffi_boot/native_handles.cpp` checks the bootstrap FFI handles against an
  APK's library; see `android/BOOTSTRAP_FFI.md`.
