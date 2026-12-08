# BenchScope

A native macOS app for the **Hantek 6022BL** USB oscilloscope and 16-channel logic analyser.

## Using it

1. Set the **H/P** button on the 6022BL *before* plugging in the USB cable:
   - **H** (pressed in): 2-channel oscilloscope
   - **P** (released): 16-channel logic analyser
2. Start BenchScope. It loads the right firmware into the device automatically. The firmware lives in RAM, so this happens on every plug-in.
3. To switch modes, unplug the device, change the button, and plug it back in.

There's also a demo oscilloscope and demo logic analyser with simulated signals (in the Device menu or on the start screen). They run the same processing code as the real device.

### Oscilloscope

- 2 channels, 20 mV to 5 V per division (×1 or ×10 probe), DC coupling, plus AC if you've done the hardware mod
- Timebase from 50 ns/div to 10 s/div. Slow timebases oversample (average) at up to 10 MS/s to lower the noise, and from 100 ms/div up the trace rolls continuously
- Turning CH2 off doubles the maximum sample rate to 30 MS/s
- Trigger modes Auto, Normal and Single, on a rising, falling or either edge, with hysteresis and sub-sample alignment. Set the level by dragging on the screen, and drag the trigger point anywhere across it
- Measurements for frequency, period, Vpp, max, min, mean, RMS, AC RMS, amplitude, duty cycle, and rise and fall time
- Time and voltage cursors
- FFT with five windows, peak markers and THD
- Math channel (CH1 + CH2, CH1 − CH2, CH1 × CH2), XY mode, persistence, dots or sin(x)/x interpolation
- Adjustable probe calibration output from 32 Hz to 100 kHz
- Calibration: the factory values are read from the scope's EEPROM. One-click zero-offset calibration saves its results on the Mac and can also write them to the EEPROM
- Export as CSV or a PNG screenshot

### Logic analyser

- 8 channels at up to 24 MS/s, or 16 channels at up to 12 MS/s
- Captures from 10 k to 100 M samples
- Trigger on a level or edge pattern across any channels, with an adjustable pre-trigger
- UART decoder with automatic baud detection, plus I²C and SPI decoders. Results show in lanes under the traces and in a clickable table
- Zoom with the scroll wheel or a pinch, drag to pan, and place A/B cursors for ΔT and 1/ΔT
- Frequency and duty cycle per channel for the visible window
- Export as VCD (opens in PulseView or GTKWave) and decoded data as CSV

## Requirements

### Hardware

- **Hantek 6022BL** (oscilloscope + 16-channel logic analyser). The 6022BE is detected but not supported yet: this build only loads 6022BL firmware.
- A direct USB 2.0 port or a powered hub. Some unpowered hubs can't supply enough current.

### To run the app

- **macOS 27 or later** if you build against Homebrew's libusb. Homebrew builds its bottles for the macOS you're running, and the bundled `libusb-1.0.0.dylib` carries that minimum. The app itself targets macOS 13 (see *Building for older macOS* below).
- **No drivers or kernel extensions.** BenchScope talks to the device through libusb in user space.
- **No firmware downloads.** Both firmware images are compiled into the app and uploaded to the device's RAM on every plug-in:

| Firmware | Used for | Source | Version | Licence |
|----------|----------|--------|---------|---------|
| `dso6022bl-firmware.hex` | Oscilloscope (H position) | [Ho-Ro/Hantek6022API](https://github.com/Ho-Ro/Hantek6022API) | FW 0x0210 (v2.10) | GPL-3.0-or-later, with LGPL-2.1 fx2lib parts |
| `fx2lafw-sigrok-fx2-16ch.fw` | Logic analyser (P position) | [sigrok-firmware-fx2lafw](https://sigrok.org/wiki/Fx2lafw) | 0.1.7 | GPL-2.0-or-later |

`scripts/genfw.py` regenerates `Sources/BenchUSB/EmbeddedFirmware.swift` from those two files.

### To build it

| Dependency | Version used | Install |
|------------|--------------|---------|
| Xcode, or the Command Line Tools, with Swift 6.x | Swift 6.4 (Xcode, macOS SDK 27) | `xcode-select --install` or Xcode from the App Store |
| [Homebrew](https://brew.sh) | any current | see brew.sh |
| libusb | 1.0.30 | `brew install libusb` |
| pkgconf (provides `pkg-config`) | 3.0.11 | `brew install pkgconf` |

`./scripts/build-app.sh` installs libusb and pkgconf for you if they're missing.

## Building

```sh
git clone https://github.com/valgamaa/BenchScope.git
cd BenchScope
./scripts/build-app.sh      # builds build/BenchScope.app with libusb bundled inside
open build/BenchScope.app
```

Copy `build/BenchScope.app` to `/Applications` if you want to keep it.

For development, point SwiftPM at Homebrew's pkg-config files first:

```sh
export PKG_CONFIG_PATH="$(brew --prefix)/lib/pkgconfig"
swift build
swift test                  # signal processing, decoders and firmware tests
swift run BenchScope
```

### Building for older macOS

To run on macOS 13–26, build libusb yourself with a lower deployment target and put it ahead of Homebrew's:

```sh
curl -LO https://github.com/libusb/libusb/releases/download/v1.0.30/libusb-1.0.30.tar.bz2
tar xf libusb-1.0.30.tar.bz2 && cd libusb-1.0.30
MACOSX_DEPLOYMENT_TARGET=13.0 ./configure --prefix="$HOME/libusb-13" && make install
cd ..
PKG_CONFIG_PATH="$HOME/libusb-13/lib/pkgconfig" ./scripts/build-app.sh
```

## Text size

All text is drawn 1.5× larger than the macOS default. Change it in the **View** menu:

| Command | Shortcut |
|---------|----------|
| Bigger Text | ⌘ + |
| Smaller Text | ⌘ − |
| Default Text Size (1.5×) | ⌘ 0 |

The range is 0.8× to 2.5×, and the app remembers your choice.

## Troubleshooting

- **"BenchScope is damaged" or "can't be opened"**: the app is signed ad hoc, not by a registered Apple developer. Right-click it in Finder and choose **Open**, or allow it in System Settings > Privacy & Security. If you downloaded a built copy, `xattr -cr BenchScope.app` clears the quarantine flag.
- **Device not detected**: check the start screen's status line. Try another cable (some are charge-only) and a port directly on the Mac or a powered hub. `system_profiler SPUSBDataType` should list a device with one of the IDs in the table below.
- **Wrong mode**: the H/P button is only read at power-up. Unplug, change the button, and plug back in.
- **Firmware upload fails, or the device vanishes after upload**: that's normal for a moment. The device re-enumerates with a new USB ID after the upload. If it doesn't come back, unplug for a few seconds and try again, and close other programs that might hold the device (sigrok/PulseView, OpenHantek).
- **6022BE**: detected, but not driven yet (see Requirements).

## How it works

| Mode  | Before firmware | After firmware | Firmware |
|-------|-----------------|----------------|----------|
| Scope | `04b4:602a`     | `04b5:602a`    | DSO6022BL from [Ho-Ro/Hantek6022API](https://github.com/Ho-Ro/Hantek6022API) (v2.10) |
| LA    | `0925:3881`     | `1d50:608d`    | `fx2lafw-sigrok-fx2-16ch` from [sigrok-firmware-fx2lafw](https://sigrok.org/wiki/Fx2lafw) 0.1.7 |

- `Sources/BenchCore`: pure Swift code for scope conversion and calibration, triggering, measurements, FFT, logic capture, decoders and VCD/CSV export. It has unit tests.
- `Sources/BenchUSB`: the libusb wrapper with asynchronous bulk streaming, the FX2 firmware loader, the device drivers and hot-plug handling.
- `Sources/BenchScope`: the SwiftUI app.

## Licence

BenchScope is GPL-3.0-or-later (see `LICENSE`).

Third-party components:

- **libusb** 1.0.30, LGPL-2.1-or-later, © the libusb contributors. It's linked dynamically and copied into `BenchScope.app/Contents/Frameworks/libusb-1.0.0.dylib` by `build-app.sh`. You can replace that file with your own build of libusb. Source: https://github.com/libusb/libusb
- **Hantek 6022BL scope firmware** from Ho-Ro/Hantek6022API, GPL-3.0-or-later, with LGPL-2.1 fx2lib parts. Embedded in the app.
- **sigrok fx2lafw** 0.1.7, GPL-2.0-or-later. Embedded in the app.

See `THIRD_PARTY_NOTICES.md` for details.
