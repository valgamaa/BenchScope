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

## Building

You need the Xcode command line tools (`xcode-select --install`) and [Homebrew](https://brew.sh).

```sh
./scripts/build-app.sh      # installs libusb + pkgconf if needed, builds build/BenchScope.app
open build/BenchScope.app
```

For development:

```sh
swift build
swift test                  # signal processing, decoders and firmware tests
swift run BenchScope
```

## How it works

| Mode  | Before firmware | After firmware | Firmware |
|-------|-----------------|----------------|----------|
| Scope | `04b4:602a`     | `04b5:602a`    | DSO6022BL from [Ho-Ro/Hantek6022API](https://github.com/Ho-Ro/Hantek6022API) (v2.10) |
| LA    | `0925:3881`     | `1d50:608d`    | `fx2lafw-sigrok-fx2-16ch` from [sigrok-firmware-fx2lafw](https://sigrok.org/wiki/Fx2lafw) 0.1.7 |

- `Sources/BenchCore`: pure Swift code for scope conversion and calibration, triggering, measurements, FFT, logic capture, decoders and VCD/CSV export. It has unit tests.
- `Sources/BenchUSB`: the libusb wrapper with asynchronous bulk streaming, the FX2 firmware loader, the device drivers and hot-plug handling.
- `Sources/BenchScope`: the SwiftUI app.

## Licence

GPL-3.0-or-later. The embedded firmware is GPL/LGPL: the Ho-Ro DSO6022BL firmware is GPL-3.0-or-later with LGPL-2.1 fx2lib parts, and sigrok fx2lafw is GPL-2.0-or-later.
