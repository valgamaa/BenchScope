# Third-party notices

BenchScope itself is licensed under the GNU General Public License v3.0 or later (`LICENSE`).
The following third-party components are bundled in or embedded into the built app.

## libusb

- Version: 1.0.30 (as installed by Homebrew when the app is built)
- Licence: GNU Lesser General Public License v2.1 or later
- Copyright: the libusb project contributors
- Source: https://github.com/libusb/libusb
- How it's used: dynamically linked. `scripts/build-app.sh` copies the shared library into
  `BenchScope.app/Contents/Frameworks/libusb-1.0.0.dylib`. Under the LGPL you may replace that file
  with a modified build of libusb. The app loads it through `@rpath`.

## Hantek 6022BL oscilloscope firmware (`dso6022bl-firmware.hex`)

- Version: FW 0x0210 (Hantek6022API v2.10)
- Licence: GNU General Public License v3.0 or later. The parts derived from fx2lib are under
  the GNU Lesser General Public License v2.1.
- Source: https://github.com/Ho-Ro/Hantek6022API
- How it's used: embedded as Intel HEX in `Sources/BenchUSB/EmbeddedFirmware.swift` and uploaded to
  the device's RAM.

## sigrok fx2lafw (`fx2lafw-sigrok-fx2-16ch.fw`)

- Version: 0.1.7
- Licence: GNU General Public License v2.0 or later
- Source: https://sigrok.org/wiki/Fx2lafw (https://github.com/sigrokproject/sigrok-firmware-fx2lafw)
- How it's used: embedded as base64 in `Sources/BenchUSB/EmbeddedFirmware.swift` and uploaded to
  the device's RAM when it's in logic-analyser mode.
