# Handover

Two products share one MTP core: the command line tool `macmtp` and the app `MacMTP.app`.

## Structure

| Place | What it does |
|---|---|
| `Sources/MTPKit` | The core, without any interface. `Wire` encoding and errors, `USB` transport, device list and plug events, `Session` the protocol, `Transfer` the rules for copying, `Quirks` rules for special devices |
| `Sources/Brand` | The logo as data |
| `Sources/TerminalUI`, `Sources/macmtp` | The command line tool |
| `Sources/selftest` | Tests of the core and the tool with simulated devices |
| `App` | The app, a package of its own because it needs macOS 14 and the tool only 12 |

Inside `App/Sources/MacMTP`:

- `Connection` owns one `MTPSession` and a serial queue. The session is synchronous and not thread-safe, so nothing else touches it.
- `Device` is one connected device and its state. `DeviceSource` supplies devices, real or simulated.
- `Transfer` holds one copy job and runs all of them, one after another per device and one file at a time.
  Folders can be opened between two files.
- `AppModel` is everything the window shows: devices, open folder, history, selection.
- `MainWindow`, `Detail`, `TransferList`, `LogoView` are the views.

## Build and test

```sh
swift build -c release          # the tool
scripts/build-app.sh            # the app, in build/MacMTP.app (needs Xcode)
scripts/build-dmg.sh            # the same app for Apple silicon and Intel, in a disk image
swift run selftest              # core and tool
swift test --package-path App   # the app's model
```

To see any state without hardware:

```sh
build/MacMTP.app/Contents/MacOS/MacMTP --simulate phone --appearance dark
```

Scenarios: none, connecting, busy, failed, locked, phone, folder, empty, console, install, readonly, sending,
installing, finished, stopped, unplug. They are in `SimulatedDevice.swift` and use the real protocol code.

## Decisions

- **Stopping.** MTP has a cancel request, but support for it is unknown on the devices we care about. So there are two ways:
  stop after the current file, which is always safe, or stop now, which closes the connection. The app says
  before and after that the device's MTP mode then has to be restarted. `MTPSession.isInSync` tells whether a session is still usable after an error.
- **Reconnecting** starts at the top level, because object handles are only valid within one session.
- **The app holds the device** while it is connected, and only one program can. Disconnect (⌘E) lets go of it.
  A busy device is checked every two seconds and connects by itself.
- **No App Sandbox.** USB access from inside it has not been tested.
- **Design.** Standard macOS controls. The logo appears only without a device and in the About window; its blue is the
  accent color. Transfers are in an inspector on the right, not at the bottom, where windows are often cut off.
- **SDK.** SwiftPM writes the oldest supported macOS into the app as its SDK. `build-app.sh` corrects this, otherwise macOS
  shows the window in an old design in which the sidebar's edge does not line up with the title bar.
- **Disk image.** `dmg-layout.swift` writes the `.DS_Store` itself, because the Finder no longer saves a scripted layout reliably.
- **Icon.** `scripts/make-icon.py` draws the layer, `App/Resources/AppIcon.icon` is the Icon Composer file.

## Known limits

- Folders can't be sent, in both products.
- Dragging files out to the Finder is not supported. Get does the same.
- If a download fails on the Mac's side in the middle of a file, for example because the disk is full, the connection is closed.
- The app is signed ad hoc. Giving it to others needs a Developer ID and notarization.
- The logo is based on the FIGlet font "Bloody" from the MIT-licensed figlet.js, see `THIRD-PARTY-NOTICES.md`. The font file names
  who converted it, but not who drew the original.
- Android phones have never been tested, in both products. macOS may hold them through `ptpcamerad`.
- Files over 4 GB are only tested with simulated devices.

## Next steps

1. Test the rest of the app with a real device. With a Switch running DBI, connecting, listing, sending (also by
   dragging), getting, both ways of stopping and installing a small nsp work. Unplugging was simulated by resetting the USB device during a download.
2. Test an Android phone.
3. Send folders (create them with SendObjectInfo, format 0x3001).
4. Decide on notarized downloads.
