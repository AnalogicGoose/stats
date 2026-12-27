<p align="center">
  <img src=".github/assets/banner.svg" alt="Stats: your Mac, live in the menu bar" width="100%">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-12%2B-1b1b1f" alt="macOS 12 or newer">
  <img src="https://img.shields.io/badge/Swift-AppKit-d9553f" alt="Swift and AppKit">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-4a7df0" alt="MIT license"></a>
</p>

A fork of [Stats](https://github.com/exelban/stats), the macOS system monitor by [Serhiy Mytrovtsiy](https://github.com/exelban), with a control panel, fan curves, Liquid Glass popups and CPU power that works on macOS 27.

> [!NOTE]
> This is an independent fork. For the official app, its releases and its support, go to [exelban/stats](https://github.com/exelban/stats).

## Control panel

<img src=".github/assets/panel.gif" alt="The control panel opens the fan curve and its points are dragged" width="360" align="right">

One menu bar icon for the things you change all day, inspired by [G-Helper](https://github.com/seerge/g-helper) and laid out like Control Center.

- **Power mode:** Low, Automatic or High Power, always read live from macOS
- **Fans:** Automatic, your own curve or full speed
- **Keep Awake:** 1 hour, 4 hours or always
- **Charge limit:** 80% to 100%
- **Screen:** refresh rate, brightness, Dark Mode, Night Shift and True Tone
- **Keyboard light:** brightness and automatic mode
- **At a glance:** CPU, GPU, RAM, temperature, fan speed and power draw

The refresh rate can follow the charger: 60 Hz on battery, 120 Hz when plugged in.

<br clear="right">

## Fan curves

<p align="center">
  <img src=".github/assets/fans.svg" alt="The fan curve changes between the Quiet and the Cool preset" width="100%">
</p>

Every power mode has its own fan setting. When you allow fan control, Low Power starts with the Quiet curve and High Power with the Cool curve, while Automatic leaves the fans to macOS.

- **Gradual:** the fans start slowly and never jump to full speed
- **Response:** Relaxed, Normal or Quick
- **Protected:** from 80°C the fans can't run slower than the red area, whatever the curve says
- **Failsafe:** macOS gets the fans back when Stats quits, crashes or stops responding

> [!WARNING]
> Fan control changes how your Mac cools itself, and you use it at your own risk. It has been tested only on a 14-inch MacBook Pro with M5 Pro. Don't run it together with another fan control app.

## Popups on glass

<p align="center">
  <img src=".github/assets/cpu.gif" alt="The CPU popup while the load rises" width="260" valign="top">
  <img src=".github/assets/ram.png" alt="The RAM popup" width="260" valign="top">
  <img src=".github/assets/gpu.png" alt="The GPU popup" width="260" valign="top">
</p>

Every popup is made of floating tiles that follow the Liquid Glass setting of macOS 26 and newer. Glass uses more GPU while something moves behind a popup. For the lightest look, turn off **Translucent popups** in the settings.

## CPU power that works

On macOS 27 the counter that Stats used updates only every few minutes for third-party apps, so CPU power showed 0 W. This fork reads a live one, without administrator rights. In two five-minute runs on an M5 Pro it matched Apple's `powermetrics`:

| | This fork | powermetrics |
|---|---|---|
| Run 1 | 7.46 W | 7.48 W |
| Run 2 | 2.62 W | 2.61 W |

Other chips are supported but not verified yet.

## Everything else from Stats

CPU, GPU, memory, disk, network, battery, sensors, Bluetooth devices and world clocks, all in the menu bar.

## Installation

There are no ready-made downloads yet, so build it with Xcode 26 or newer (tested with 27.2):

```bash
git clone https://github.com/AnalogicGoose/stats.git
cd stats
xcodebuild -project Stats.xcodeproj -scheme Stats -configuration Release -derivedDataPath build CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM=
ditto build/Build/Products/Release/Stats.app /Applications/Stats.app
```

This replaces the official app if it is installed, and both use the same settings. `brew install stats` installs the official version, not this fork.

Changing the power mode and controlling the fans ask for an administrator password once. Both permissions can be removed in the settings. Turn them off there before you delete the app.

### Known limits

- The macOS widgets and the older fan controls in the Sensors popup need a build signed with a paid Apple Developer ID.
- Stats has to be running for a fan curve to work.

## FAQ

### How do you change the order of the menu bar icons?
macOS decides the order of the menu bar items not `Stats` - it may change after the first reboot after installing Stats.

To change the order of any menu bar icon - macOS Mojave (version 10.14) and up.

1. Hold down ⌘ (command key).
2. Drag the icon to the desired position on the menu bar.
3. Release ⌘ (command key)

### Stats icons do not appear in the menu bar
macOS 26 introduced a new privacy control under System Settings → Menu Bar. Apps must be explicitly allowed there to display menu bar items. If Stats is running with at least one module active and one widget enabled, but none of its icons show up in the menu bar, this is almost certainly the cause. More details you can find [here](https://github.com/exelban/stats/issues/3120).

**Solution:** open **System Settings → Menu Bar** and toggle **Stats** ON.

### Wi-Fi network name shows Unknown
macOS requires Location Services permission to read the Wi-Fi network name. If access for Stats is disabled, the network name may show as `Unknown` without a permission popup.

**Solution:** open **System Settings → Privacy & Security → Location Services**, make sure Location Services is enabled, and toggle **Stats** ON. Then quit and reopen Stats.

### Sensors show incorrect CPU/GPU core count
CPU/GPU sensors are simply thermal zones (sensors) on the CPU/GPU. They have no relation to the number of cores or specific cores.
For example, a CPU is typically divided into two clusters: efficiency and performance. Each cluster contains multiple temperature sensors, and Stats simply displays these sensors. However, "CPU Efficient Core 1" does not represent the temperature of a single efficient core—it only indicates one of the temperature sensors within the efficiency core cluster.
Additionally, with each new SoC, Apple changes the sensor keys. As a result, it takes time to determine which SMC values correspond to the appropriate sensors.

### What does Stats send over the network?
Stats does not collect any telemetry or analytics. It requests only:

- `api.github.com` to check this repository for updates
- `ip.mac-stats.com` to show your public IP address in the Network module
- the System Stats service of the original project, only if you turn on the Remote module

## Credits

- [Stats](https://github.com/exelban/stats) by Serhiy Mytrovtsiy and its contributors. Nearly everything here stands on their work.
- [G-Helper](https://github.com/seerge/g-helper) for the ideas behind the control panel and the values behind the fan presets. No code was copied.

## License

[MIT](LICENSE)
