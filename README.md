# macmtp

Copy files between a Mac and any MTP device, with an app or from the terminal. No drivers and no other packages needed.

- **MacMTP.app**: a window with the files on the device. Needs macOS 14 or later.
- **macmtp**: a command line tool with a menu, also for scripts. Needs macOS 12 or later.

Both follow the same rules: existing files are never overwritten, on either side, and nothing can be deleted
on the device.

Download both from the [releases page](https://github.com/xMikeyzZ/macmtp/releases). They are not notarized by Apple, so
macOS blocks them the first time. The release notes say how to open them. Or build them yourself:

```sh
git clone https://github.com/xMikeyzZ/macmtp.git
cd macmtp
```

## The app

Building it needs Xcode.

```sh
scripts/build-app.sh
```

This creates `build/MacMTP.app`, signed for this Mac only. Move it to the Applications folder if you like.

Connect the device and turn on its file transfer (MTP) mode. The app notices it on its own.

- **Send**: drag files from the Finder into the window, or press ⇧⌘S.
- **Get**: select files or folders and press ⇧⌘G, then choose a folder on the Mac.
- Return opens a folder, ⌘↑ goes up, ⌘[ and ⌘] go back and forward, ⇧⌘. shows hidden files.
- ⌘E disconnects the device so that another program can use it.

Folders can be copied from the device, but not to it yet.

## The command line tool

Building it needs Xcode or the Xcode Command Line Tools.

```sh
swift build -c release
sudo install -d /usr/local/bin
sudo install .build/release/macmtp /usr/local/bin/
```

Connect the device, turn on its file transfer (MTP) mode, and run `macmtp`.

| Key | Action |
|---|---|
| ↑ ↓, Page Up/Down | move |
| Enter, →, or a number | open |
| s | send files to the open folder (file window) |
| d | send files by dragging them into the terminal |
| g | get the selected file or folder, or everything marked |
| Space | mark |
| h | show or hide dotfiles |
| b, Esc, ← | back |
| q | quit |

For scripts:

```sh
macmtp devices
macmtp storages
macmtp ls 1 DCIM/Camera
macmtp send 1 --to Music song.mp3
macmtp get 1 DCIM ~/Pictures
```

`send` and `get` exit with an error if any file was not copied. Set `NO_COLOR` to turn colors off.

## Troubleshooting

- **"In use by another program"**: only one program can use the device at a time. Quit the one named in the message.
- **Device not found**: unlock it, check that MTP is on, and try another cable. Some cables only charge.
- **After an interrupted transfer**: reconnect the device or restart its MTP mode. If you were sending, delete the
  incomplete file on the device first. It can show its full size there and would be skipped as already existing.

## Tested devices

Nintendo Switch with the DBI homebrew. Android phones should work but have not been tested yet.

On a Switch, both only write to the SD card and DBI's install storages. System partitions, saves and
other areas are read-only, because a wrong file there could damage the console. These rules are in
`Sources/MTPKit/Quirks.swift`.

## Development

`swift run selftest` checks the protocol against a simulated device. `swift run selftest menu` opens the
menu with two simulated devices. `swift test --package-path App` checks the app.

[HANDOVER.md](HANDOVER.md) explains how everything fits together.

## License

[MIT](LICENSE). The logo uses the FIGlet font "Bloody", see [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
