# macmtp

Copy files between a Mac and any MTP device from the terminal. No drivers and no other packages needed.

## Install

Needs macOS 12 or later and Xcode or the Xcode Command Line Tools.

```sh
git clone https://github.com/xMikeyzZ/macmtp.git
cd macmtp
swift build -c release
sudo install -d /usr/local/bin
sudo install .build/release/macmtp /usr/local/bin/
```

## Use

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

Existing files are never overwritten, on either side, and macmtp cannot delete anything on the device.
`send` and `get` exit with an error if any file was not copied. Set `NO_COLOR` to turn colors off.

## Troubleshooting

- **"In use by another program"**: only one program can use the device at a time. Quit the one named in the message.
- **Device not found**: unlock it, check that MTP is on, and try another cable. Some cables only charge.
- **After an interrupted transfer**: reconnect the device or restart its MTP mode.

## Tested devices

Nintendo Switch with the DBI homebrew. Android phones should work but have not been tested yet.

On a Switch, macmtp only writes to the SD card and DBI's install storages. System partitions, saves and
other areas are read-only, because a wrong file there could damage the console. These rules are in
`Sources/MTPKit/Quirks.swift`.

## Development

`swift run selftest` checks the protocol against a simulated device. `swift run selftest menu` opens the
menu with two simulated devices.

## License

[MIT](LICENSE)
