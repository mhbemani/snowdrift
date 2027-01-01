# Snowdrift ❄️

[![Build](https://github.com/mhbemani/snowdrift/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/mhbemani/snowdrift/actions/workflows/build.yml) [![License: GPL-3.0-only](https://img.shields.io/badge/license-GPLv3-blue.svg)](LICENSE)

Snow falls across your desktop and piles up on windows, the Dock or the taskbar. Push it with your pointer, flick a window to shake it loose, or click a gift when Santa drops by. The snow lets your clicks pass through.

**[Download for macOS · 1.3.0](https://github.com/mhbemani/snowdrift/releases/download/v1.3.0/Snowdrift-1.3.0.zip)** · **[Download for Windows · 1.1.0](https://github.com/mhbemani/snowdrift/releases/download/windows-v1.1.0/Snowdrift-windows-1.1.0.zip)** · [Installation](#install) · [All releases](https://github.com/mhbemani/snowdrift/releases)

## New in [1.3.0 for macOS](docs/macos-1.3-release-notes.md)

Choose **❄ → Open Snowdrift…** to try [weather presets](#weather-presets-macos), let [Natural snowfall](#natural-snowfall-macos) drift into a clear spell, or browse your gift collection. Snowmen follow your pointer and wave. Snowball fights have a fuller splash, a smooth slide and small fragments that melt separately. [Smart Battery Saver](#smart-battery-saver-macos) slows the snow automatically when you unplug.

| Home · Winter Evening | Santa & Gifts · sample collection |
|---|---|
| ![A miniature desktop and four weather choices](docs/images/window-weather.png) | ![All five gift illustrations and their chances](docs/images/window-santa.png) |

More screenshots: [Natural snowfall](docs/images/window-natural.png) · [Appearance](docs/images/window-look.png) · [Accuracy](docs/images/window-access.png) · [Light mode](docs/images/window-home.png)

<details>
<summary>Development milestones and test reports</summary>

| Milestone | What | State |
|---|---|---|
| M0 | Click-through overlay on every screen, Metal-drawn falling snow | ✅ |
| M1 | Window tracking (position, z-order, velocity) with lag prediction | ✅ |
| M2 | Snow piles on window tops, the Dock and the screen bottom | ✅ |
| M3 | Window motion physics: snow rides along, lifts off, is thrown up; rounded corners, Stage Manager, Dock shape, full screen | ✅ |
| M4 | Mouse pushes and compacts snow; slab physics, sideways friction, fading lumps | ✅ |
| M5 | Menu bar settings, multiple monitors, pause rules | ✅ |
| M6 | Packaged .app, launch at login, signed release | ✅ |
| M7 | Santa's visit: a sleigh and four reindeer cross the screen and parachute a gift onto a window | ✅ macOS 1.1 · Windows 1.1 |
| M8 | Gift surprises: round snowman, blizzard, snowball fight, wishing star, magical candy cane (Santa's encore until 1.1, still on Windows 1.1); a collection in the menu | ✅ macOS 1.2 · Windows 1.1 |
| M9 | Softer snow (smoothed, shaded piles; window snow that leans, sloshes and bounces; powder on fast pushes), snow kept across Spaces, a notice when the Mac is busy | ✅ macOS 1.2 · Windows next |
| M10 | Exact Dock (Accessibility, opt-in), Apple's continuous window corners (measured) | ✅ macOS 1.2.1 · Windows next |
| M11 | Precise Corners (each window's own corner, measured once; Screen Recording, opt-in), snow tucked behind its window's corners, snow that stays on through Space switches | ✅ macOS 1.2.2 · Windows next |
| M12 | Settings window, live preview, gift collection and manual update checks | ✅ macOS 1.3 |
| M13 | [Living snowmen](docs/living-snowmen.md): blinking, watching the pointer and waving hello | ✅ macOS 1.3 |
| M14 | [Weather presets](#weather-presets-macos): Gentle Snowfall, Winter Evening, Snowstorm and Custom | ✅ macOS 1.3 |
| M15 | [Smart Battery Saver](#smart-battery-saver-macos): automatic desktop and preview frame limits on battery | ✅ macOS 1.3 |
| M16 | [Natural snowfall](#natural-snowfall-macos): slow changes in intensity, occasional clear spells and a gradual return | ✅ macOS 1.3 |

See the [original plan](docs/Snowdrift-Starter-Sheet.pdf), [macOS 1.3 checks](docs/macos-1.3.md), [Phase 3 preview checks](docs/phase-3.md) and [Windows plan](docs/windows-plan.md).

</details>

<details>
<summary>How the snow physics, rendering and power management work</summary>

- **Stateless GPU particles.** Snow falls at terminal velocity, so each flake's position is a closed-form function of time computed in the vertex shader. The CPU never loops over flakes: one time value and one draw call per frame.
- **Static GPU data.** Flake data is uploaded once at startup and never touched again.
- **1x drawables, 2 buffers.** Flakes are soft dots, so the overlay renders at 1x instead of Retina 2x with 2 drawables instead of 3: about 4x less GPU memory per screen.
- **Adaptive window polling on its own thread.** Reading the window list costs ~1 ms and can wait ~10 ms. The tracker polls four times a second when idle. While dragging or just after a move it polls up to 60 times a second, or 30 or 20 under the corresponding power limit.
- **Piles grow from a rate, not from flakes.** The GPU moves every flake; the CPU only knows how many land per second (~9) and adds snow as random bumps on whatever surface is exposed. A pile stops growing at 60% of its max height *on average*, so it stays lumpy.
- **Snow that settles by itself.** Piles are height maps with a sand-pile rule at 20 Hz, but every spot has its own random stickiness (0.7–2× the normal slope limit). Slumping stops on its own within seconds, keeps natural bumps, and can't build towers; piles at rest cost nothing.
- **Snow behind windows.** The GPU draws window shapes into a depth buffer to hide the snow behind them. On macOS, even windows that can't collect snow still hide it. Covered parts of a pile reappear when uncovered. On Apple GPUs the depth buffer uses tile memory only.
- **Jitter-proof window physics.** Window positions are sampled at 60 Hz out of sync with WindowServer, so a steady 400 pt/s drag reads as 3, 10, 6, 7, 3, 11 pt steps and "acceleration" swings ±10,000 pt/s². So a window's snow is one slab tested against where free-flying snow would be (position-based, with one sample of tolerance): it rides along, hops on a stop, and only breaks apart on a fast flick. Sideways, static and kinetic friction act on a smoothed window speed: no slip from jitter, a slide on a sudden stop. Every rule was replayed on measured window motion before it shipped, and `--selftest` keeps it that way.
- **Flakes remember landing in the shader.** Each corner checks the same crossing. One corner records the landing for later frames, so there's no extra GPU pass. [Why this prevents diagonal flashes](docs/phase-3.md#preview-4--diagonal-white-flash--2026-12-28).
- **Lumps fade by real distance.** Falling lumps thin out and are gone within 6–7 cm, measured with the display's physical size.
- **Dock without permissions.** The Dock's platter is computed the way the Dock lays itself out: icon size and items give its natural width (59 pt per icon at size 55), and when that doesn't fit the screen minus 40 pt per side it shrinks to fit. Checked against four measured Docks on two displays (within 1 pt); it follows the Dock as apps launch, quit, or get pinned.
- **A plow that only touches what it touches.** The cursor is a 10 pt circle following its real path; snow it passes through gathers into a gentle rounded hill that travels with it as its own layer (no eating or leaving bits of the snow under it). A full hill takes no more snow, and stops whole against a screen edge.
- **Prediction.** Window positions are extrapolated to the moment the frame reaches the screen, so snow doesn't trail a dragged window.
- **Santa costs nothing between visits.** He comes every 20–45 minutes; in between, the visit is one time check per frame. His sprites are drawn by Core Animation at full Retina sharpness (the snow draws at 1x) in a full-screen window that exists only while something moves; a resting gift lives in its own small window, and layers are only touched when the picture changed (it wiggles every ~5 s). Profiled, a whole visit costs about 0.3% of one core (0.6% for the wishing star, the busiest moment), and a resting gift or snowman nothing measurable. The Mac art is one 1024×1400 sprite sheet, decoded when a visit starts and freed when it ends (memory goes back to idle): the team, the parachute, gifts in four shapes (classic, big square, 2:1, 3:1) and six wrappings (ruby, frost, candy cane, starry night, kraft, pine), and the surprises. Long gifts hang at a slant and land flat. The blizzard's extra flakes are stateless GPU particles like the rest and exist only while it lasts. Ropes are springs (each sags the way a rope of its length would at the current distance, through a lightly damped spring), and each reindeer gallops at its own rate, so the team never moves in lockstep.
- **Per-display frame pacing (macOS).** Each screen follows its own refresh rate. At the default 60 fps, a 120 Hz screen draws every other refresh. A 75 Hz screen draws on four out of five refreshes, averaging 60 fps. Changing just the refresh rate keeps the existing piles.
- **Zero cost when nobody's looking.** Drawing and window polling stop entirely while snow is off, the screen is locked, the screensaver runs or the displays sleep. Low Power Mode caps drawing at 30 fps, including during Space switches.
- **Each window's own corner, measured once.** Apps round their windows differently (Finder about 16 pt, Telegram about 29 pt) and macOS reports none of it: the window server keeps every window as a plain rectangle. With Precise Corners on, the first time a window shows up its top-left 40×40 pt are captured once (that window alone, without its shadow) and the transparency gives the curve; it's kept until the window closes. Snow covers the first two-thirds of the curve and tucks just behind its own window, while staying in that window's place among the others.
- **Space switches.** A window the system moves (coming back from another Space or a full-screen app) carries its snow locked on until it stops, and the frame rate goes up for those moments.
- **No permissions needed, no network.** By default only window rectangles are read (no titles, no pixels). It goes online only when you click Check for Updates (one request to GitHub's public release list; nothing about your Mac is sent). Precise Dock (Accessibility) and Precise Corners (Screen Recording) are optional; each is offered once, and nothing is saved or sent.

In [two runs on an M2](docs/macos-1.3.md#release-retest--2026-12-31), ordinary snowfall at 60 fps used 5.09–6.30% of one CPU core and about 37 MiB of memory. Results vary with display, power mode and window activity.

</details>

## Install

### macOS

1. Download [Snowdrift-1.3.0.zip](https://github.com/mhbemani/snowdrift/releases/download/v1.3.0/Snowdrift-1.3.0.zip) and unzip it.
2. Quit any running copy from the ❄ menu. Move **Snowdrift.app** to Applications, replacing the previous version. Settings and gifts from 1.2.x carry over.
3. Open the app. It's ad-hoc signed and not notarized. If macOS blocks the first launch, go to **System Settings → Privacy & Security → Open Anyway** and confirm.
4. Choose **❄ → Open Snowdrift…** in the menu bar. To start it automatically, turn on **System → Launch at Login**.

Works on Apple Silicon and Intel Macs with macOS 14 or later. It needs no permissions (two optional ones make the Dock and corners exact) and uses no network (except Check for Updates, when you click it).

### Windows

1. Download [Snowdrift-windows-1.1.0.zip](https://github.com/mhbemani/snowdrift/releases/download/windows-v1.1.0/Snowdrift-windows-1.1.0.zip) and unzip it anywhere (it's portable: one exe, nothing to install).
2. Double-click **Snowdrift.exe**. The first time, Windows SmartScreen may say it protected your PC (the exe isn't code-signed): click **More info → Run anyway**.
3. Open the ❄ tray menu (bottom-right; under **^** if hidden) to change settings or enable **Launch at Login**. Windows 1.1 uses the tray rather than the Mac settings window.

Windows 11 (Windows 10 should work), x64, any DirectX 11.1 graphics. Settings are kept in `snowdrift.ini` next to the exe. To remove it: untick Launch at Login, quit, delete the folder.

## Build

```bash
macos/scripts/build-app.sh 1.3.0   # → macos/dist/Snowdrift.app and macos/dist/Snowdrift-1.3.0.zip
```

For the exact source of the macOS release, use the [v1.3.0 tag](https://github.com/mhbemani/snowdrift/tree/v1.3.0). For Windows, see the [Windows build instructions](windows/README.md#development-checks).

With a paid Apple developer account, set `SIGN_ID="Developer ID Application: …"` before running it (then notarize the zip with `notarytool`).

## Run from source

Requires macOS 14+ and the Xcode Command Line Tools (full Xcode isn't needed: shaders compile at runtime).

```bash
cd macos && swift run -c release Snowdrift
```

| Option | Meaning |
|---|---|
| `--seconds N` | quit automatically after N seconds |
| `--bench N` | warm up for 3 seconds, measure the live overlay for N seconds, print each display's target and completed FPS plus CPU, Metal time, memory and (where available) instructions/s and estimated process power, then quit |
| `--fps F` | target per display, 1–120 (default 60); limited by the display and power settings, temporarily raised during Space switches only at normal power |
| `--debug` | outline tracked windows and the Dock estimate (cyan top edge = snow surface), print stats on quit |
| `--lead L` | predict window positions L frames ahead, 0–5 (default 1) |
| `--snowrate R` | pile growth speed multiplier (default 1; 20 to see piles fast) |
| `--log` | print why snow leaves a window (tracking, slab breaking, sliding) |
| `--santa S` | send Santa S seconds after start |
| `--snowman-demo` | start with a snowman on the Dock or screen edge; gifts opened during this test run don't count toward the collection |
| `--snowball-demo` | start a snowball throw immediately without changing the gift collection |
| `--snowball-study FILE` | export a repeatable native animation and its atlas as JSON for offline review; add `--reduce-motion` to compare that mode |
| `--natural-demo` | speed up one weather cycle (heavier, thinning, clear and snowing again) without saving the switch or counting test gifts |
| `--santa-every S` | a visit every S seconds, for testing |
| `--surprise NAME` / `--surprise-cycle` | every gift brings that surprise (snowman, blizzard, snowball, wish, cane) / each in turn, for testing |
| `--auto-open S` | landed gifts open themselves after S seconds (and snowmen get pushed over 3 s later), for testing |
| `--snapshots D` | save what the Santa visit draws (windows as plain boxes) as PNGs in folder D every 0.2 s |
| `--open` | open the Snowdrift window at launch |
| `--window-shots DIR` | save each section of the window as a PNG in DIR (the README pictures), then quit |
| `--busy-at P` | count CPU or GPU at P% as busy (default 85), to see the busy notice |
| `--pile-test F` | draw sample piles off-screen with the real shaders and save them 4× magnified as PNG `F` |
| `--selftest` | check snow physics, window overlap (including Metal pixels when available), weather presets, natural snowfall, display pacing, battery limits, update selection, gift landings, all five surprises, snowman reactions and the cane’s pointer timing, then exit |

## Using Snowdrift on macOS

Choose **❄ → Open Snowdrift…** or open the app again while it runs. While the window is open Snowdrift has a Dock icon and app menu. Close it to return to the menu bar. The ❄ menu keeps the quick actions: Open Snowdrift…, Snow on/off, Clear All Snow, Send Santa Now and Quit.

- **Home, Snow and Appearance** share a miniature desktop. Pick a weather preset on Home or adjust snowfall, wind, colour, flake size, depth, shading and motion individually. Choose whether snow settles on windows, the Dock and the screen bottom. With desktop snow off or Reduce Motion on, the preview shows a still sample. It pauses when the window is hidden or minimized, and runs at up to 15 fps in Low Power Mode.
- **Santa & Gifts** sets the visit frequency and shows your illustrated collection, including each surprise’s odds and how many you’ve found. Santa’s Encore from older versions counts toward gifts opened, separately from candy canes. You can send Santa even with automatic visits off. Gifts still land with all three snow surfaces off.
- **Accuracy** offers two optional permissions: Accessibility for the Dock’s exact size and Screen Recording to measure each window’s corner once. Each is offered once. Nothing is saved or sent.
- **System** has Smart Battery Saver, Launch at Login, Show in Menu Bar, Hide from Screen Sharing, live resource usage and Warn When Mac Is Busy. If the CPU or GPU stays at 85% or more for 10 seconds, a notice shows what Snowdrift uses and offers to quit it, then stays quiet for 30 minutes.
- **About** shows the version and lets you check for updates.

Settings are remembered. Displays can be plugged in, removed or rearranged while it runs. The overlay never catches clicks; only a landed gift does (a hand cursor shows over it).

### Weather presets (macOS)

Choose a preset on **Home** to change the weather on all displays. You can preview a preset with **Desktop snow** off, then turn it on when you're ready.

| Preset | Snowfall | Wind | Colour | Flake size | Pile depth |
|---|---|---|---|---|---|
| Gentle Snowfall | Light | Calm | Pure white | Small | Thin |
| Winter Evening | Medium | Breeze | Moonlight | Medium | Medium |
| Snowstorm | Heavy | Windy | Pure white | Large | Deep |

**Custom** restores your last manual settings, even after a restart. Changing any of the five controls above while a preset is active saves the edited combination as your new Custom weather. Presets keep existing piles and change how deep new snow can grow. They leave settling surfaces, shading, window motion and Santa's schedule alone.

### Natural snowfall (macOS)

Turn on **Snow → Natural snowfall** to let snow ease up or get heavier around the Light, Medium or Heavy setting you picked. The switch is off by default and works with every preset.

The weather usually holds for 8–16 minutes between changes. Each change takes a few minutes. After several changes, the snowfall dwindles to just a few flakes, stops for a while, then starts again at the top of the screen. When the sky is clear, Snowdrift keeps the last picture until something changes. You can still push snow, move windows and receive gifts.

Try a faster cycle from `macos/` (about two minutes on a 1080p screen):

```sh
swift run -c release Snowdrift --natural-demo --seconds 120
```

### Smart Battery Saver (macOS)

**System → Smart Battery Saver** is on by default. The line under the switch shows the current power source and frame limit. Plugging in restores normal pacing automatically. Snowdrift keeps your weather, existing piles and visits in place.

| Power source | Desktop snow | Visible preview |
|---|---|---|
| External power | Normal speed (60 fps by default) | Up to 30 fps |
| Battery above 20% or charge unknown | Up to 30 fps | Up to 15 fps |
| Battery at 20% or less | Up to 20 fps | Still image |

Turning the switch off restores normal pacing on battery. macOS Low Power Mode still caps the desktop at 30 fps and the preview at 15 fps. The lower limit wins, even during Space switches. Snowdrift listens for power changes and checks again on wake. It doesn't poll the battery or change macOS power settings.

### Santa and gifts

**Santa's visit:** every 20–45 minutes (first one 8–20 minutes after start) a sleigh and four reindeer cross the top third of a screen. 40% of the time the gift goes to the exposed top of a window picked at random, otherwise to the Dock (or taskbar) or the bottom of the screen; it lands on the snow there, rides its window, and fades after 10 minutes if nobody opens it. Clicking it brings one surprise:

| Surprise | Odds | What happens |
|---|---|---|
| Round snowman | 30% | stands on the window and waves; after 2 s, push him with the mouse and his snowballs tumble off and shatter into snow; melts after 4 minutes |
| Blizzard | 25% | 37 seconds of heavy, windy snow, five times as thick; piles grow fifty times as fast |
| Snowball fight | 25% | a snowman on the Dock or taskbar throws one at you: it splats on the glass, clings, slides down and drops into the snow; he stays |
| Wishing star | 12% | the sky darkens, a star streaks across shedding glitter, and "Make a wish" fades in |
| Magical candy cane | 8% | for 45 seconds a candy cane is your pointer: it leans as you move, sheds glitter and real snow that piles up, and taps its hook with a burst when you click (the real pointer is hidden meanwhile and comes back on its own even if the app quits) |

![Seven snowmen with different heights, faces and twig arms. One waves and another holds a snowball.](docs/images/snowmen.png)

Each snowman has its own proportions, gaze, coal eyes and carrot. Each arm gets one of five twig shapes, its own length and a resting angle. The same twigs wave, throw a snowball and tumble with the middle ball when you push the snowman over. Scarves (20%), hats (12%) and buttons (25%) are independent, so just over half come without accessories.

![A snowman waves, looks both ways and blinks](docs/images/living-snowman.png)

**Living snowmen (macOS 1.3).** Move the pointer in an arc just above a snowman. Its eyes and carrot follow you, and it waves as you approach. Move away and it settles back into its original pose. The snowball thrower does this too after the throw. Reduce Motion keeps standing snowmen still. Try it for a minute from `macos/`:

```sh
swift run -c release Snowdrift --snowman-demo --seconds 60
```

## Code

The repo has one folder per platform: `macos/` (Swift), `windows/` (Rust), and `docs/`.

macOS files, under `macos/Sources/Snowdrift/` unless noted:

| File | Role |
|---|---|
| `main.swift` | startup, validated command-line options |
| `Controller.swift` | menu bar, settings, pause rules, displays, Dock refresh |
| `Weather.swift` | preset conditions, saved selection and manual snow settings |
| `NaturalSnowfall.swift` | gradual intensity changes and the history of flakes entering the sky, shared by every display |
| `BatterySaver.swift` | active power source, battery notifications and frame limits |
| `AppWindow.swift`, `SnowPreview.swift`, `GiftArtwork.swift` | the Snowdrift window (SwiftUI), miniature desktop and illustrated collection |
| `Snowpack.swift` | coordinates the snow: surfaces, piles, window motion, plow, growth, lumps, landing maps |
| `Model.swift` | surfaces, lumps, piles and the per-pile physics (slab, friction, plow hill, slumping) |
| `Physics.swift` | every tunable, in one place |
| `WindowTracker.swift` | window positions on a background thread (no permissions) |
| `Dock.swift` | the Dock's platter from its layout, or exactly via Accessibility |
| `CornerProbe.swift` | Precise Corners: each window's corner, measured once; the permission offer |
| `Renderer.swift`, `Shaders.swift` | Metal: shared GPU setup, per-screen drawing, the shaders |
| `Visit.swift` | Santa's visit: schedule, the team's motion and ropes, the gift's fall, landing and ride |
| `SnowmanMotion.swift` | pointer tracking, blinks, greeting waves and throwing poses |
| `VisitView.swift`, `VisitAtlas.swift` | draws the visit with Core Animation; the sprite sheet (generated) |
| `SelfTest.swift` | `--selftest` |
| `SnowballStudy.swift` | offline export of the real snowball animation for review |
| `macos/scripts/build-app.sh` | universal `.app`, signing, release zip |
| `macos/scripts/make-icon.swift` | draws `macos/Resources/AppIcon.icns` |
| `assets/visit/` | Santa's art: SVG sources, `make.py` (reindeer frames, gift colours), `make-atlas.swift` (the sprite sheet for both apps) |

Windows files, under `windows/src/` unless noted (same physics and self-check scenarios as macOS):

| File | Role |
|---|---|
| `main.rs` | options, the live loop (pausing, rebuilds), the headless checks and `--bench` |
| `desktop.rs` | monitors, windows (event hooks + DWM frames), taskbar, full screen, mouse |
| `snowpack.rs`, `model.rs`, `physics.rs` | the snow, ported line for line from Swift |
| `gpu.rs`, `shaders.rs`, `overlay.rs` | Direct3D 11 drawing, HLSL, one DirectComposition overlay per monitor |
| `tray.rs`, `settings.rs` | tray menu, lock/display-off events, `snowdrift.ini`, Launch at Login |
| `visit.rs`, `giftwin.rs`, `atlas.rs` | Santa's visit and the surprises (ported from Swift), the gifts' click windows, the generated sprite-sheet rects |
| `selftest.rs` | `--selftest` |
| `windows/build.rs` | links the icon into the exe |
| `windows/sync.sh`, `test.sh`, `package.sh` | build, check and zip on the Windows test machine over SSH |

Windows: measured 0.5–1.2% of one CPU core and a 17 MB working set at 60 fps (`--bench`, laptops with RTX graphics, 1080p; the range is background load). With a Santa visit every 15 s and every surprise in turn, about 1.5%; the sprite sheet is loaded only during a visit, and memory goes back down afterwards. The overlay window is one pixel shorter than the screen, because Windows treats a topmost window covering a whole monitor as a full-screen app (and then holds back notifications).

## Tech

macOS: Swift 6 · AppKit · Metal (runtime-compiled MSL) · Core Graphics window list · Swift Package Manager

Windows: Rust · Direct3D 11 · DirectComposition · HLSL (runtime-compiled) · WinEvent hooks · DWM

## License

Copyright © 2026 mhbemani. Snowdrift is free software under the [GNU General Public License, version 3 only](LICENSE) (`GPL-3.0-only`), without warranty. You may use it commercially. If you distribute modified versions, you must follow the GPL, including its corresponding-source requirements for binaries.

Code previously published under MIT remains available under those terms. See [NOTICE](NOTICE) for the original license and the transition point.
