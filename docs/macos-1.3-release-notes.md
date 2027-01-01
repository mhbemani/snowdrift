# Snowdrift 1.3.0 for macOS

**[Download Snowdrift-1.3.0.zip](https://github.com/mhbemani/snowdrift/releases/download/v1.3.0/Snowdrift-1.3.0.zip)** · macOS 14 or later · Apple Silicon and Intel

Choose **❄ → Open Snowdrift…** to see the new settings window. Closing it returns Snowdrift
to the menu bar. If you've hidden the ❄ icon, opening the app again brings the window back.

![Winter Evening in the new Snowdrift settings window](https://raw.githubusercontent.com/mhbemani/snowdrift/v1.3.0/docs/images/window-weather.png)

## What's new

- **Weather presets.** Choose Gentle Snowfall, Winter Evening or Snowstorm. Custom brings back
  your own snowfall, wind, colour, flake size and pile depth. The miniature desktop lets you
  try a look while desktop snow is off.
- **Natural snowfall.** Turn this on in **Snow** to let the weather change slowly. The last
  flakes finish falling before a clear spell, and the first returning flakes enter from the top.
- **Living snowmen.** Snowmen blink, look towards the pointer and wave when you approach.
  With Reduce Motion enabled they stay still until you push them over.
- **Snowball fights.** A fuller splash with a soft snow-coloured edge eases into its slide.
  Smaller splashes melt independently, leaving short, irregular frost marks. Fixed geometry
  is prepared once and stationary sprites reuse their drawing state.
- **Santa & Gifts.** Set how often Santa visits, see your illustrated collection and keep
  your earlier finds. You can send Santa manually even with automatic visits off.
- **Smart Battery Saver.** Snowdrift draws at up to 30 fps on battery, or 20 fps at 20%
  charge or less. Plugging in restores normal pacing. You can change this under **System**.
- **About → Check for Updates** checks the public GitHub release list only when clicked.
  You choose whether to download and install an update.

Each display now follows its own refresh rate. On vertically stacked displays, falling snow
lands on the correct screen. Snow stays behind overlapping windows, and a landing flake no
longer stretches into a diagonal white flash. Moving the pointer during a pause no longer
pushes snow when you resume.

## Installing or upgrading

For Apple Silicon and Intel Macs on macOS 14 or later. Quit the running copy from the ❄ menu,
unzip `Snowdrift-1.3.0.zip`, and replace Snowdrift in Applications. Settings and gifts from
1.2.x carry over automatically. Previews use their own separate preferences.

The app is ad-hoc signed. If macOS blocks it on first launch, use **System Settings → Privacy
& Security → Open Anyway**. No permissions are required. Accessibility for the precise Dock
and Screen Recording to measure window corners remain optional under **Accuracy**.

**On Windows?** [Snowdrift 1.1.0 for Windows](https://github.com/mhbemani/snowdrift/releases/tag/windows-v1.1.0) is the current Windows release.

## Source and license

[Download the corresponding source code](https://github.com/mhbemani/snowdrift/archive/refs/tags/v1.3.0.zip) · [Build instructions](https://github.com/mhbemani/snowdrift/blob/v1.3.0/README.md#build) · [Test results](https://github.com/mhbemani/snowdrift/blob/v1.3.0/docs/macos-1.3.md)

Snowdrift 1.3.0 is licensed under [GNU GPL version 3 only](https://github.com/mhbemani/snowdrift/blob/v1.3.0/LICENSE). The [previous MIT permissions](https://github.com/mhbemani/snowdrift/blob/v1.3.0/NOTICE) still apply to previously published MIT code.

SHA-256 for `Snowdrift-1.3.0.zip`: `958c42a64db072ca55b9ba06a46e9d76ed154ff52b1f40376b085c47d2c577a4`
