# Snowdrift ❄️

[![Build](https://github.com/mhbemani/snowdrift/actions/workflows/build.yml/badge.svg)](https://github.com/mhbemani/snowdrift/actions/workflows/build.yml) [![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Snow that falls over your whole desktop (macOS and Windows), piles up on your windows and the Dock or taskbar, and reacts to your mouse and to windows you move, with physics close to real life. Now and then Santa flies over and parachutes a gift onto one of your windows; click it for a surprise.

Built to run all day, so it is designed for the lowest possible CPU and memory use.

> macOS 1.2.2 and Windows 1.1 are out: download from [Releases](../../releases).

| | |
|---|---|
| ![Home: a live preview and quick controls](docs/images/window-home.png) | ![Appearance: snow colour, flake size, depth](docs/images/window-look.png) |
| ![Santa & Gifts: visits and your collection](docs/images/window-santa.png) | ![Accuracy: the two optional permissions](docs/images/window-access.png) |

*The macOS window in development for the next release. Pictures made by the app itself: `--window-shots DIR`.*

## Status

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
| M12 | The Snowdrift window (sidebar: Home, Snow, Appearance, Santa & Gifts, Accuracy, System, About), snow colour / flake size / depth / where it settles, how often Santa comes, Check for Updates, a shorter ❄ menu | ✅ macOS on `main` · next release |

See the [original plan](docs/Snowdrift-Starter-Sheet.pdf), [macOS 1.3 checks](docs/macos-1.3.md) and [Windows plan](docs/windows-plan.md).

## How it stays light

- **Stateless GPU particles.** Snow falls at terminal velocity, so each flake's position is a closed-form function of time computed in the vertex shader. The CPU never loops over flakes: one time value and one draw call per frame.
- **Static GPU data.** Flake data is uploaded once at startup and never touched again.
- **1x drawables, 2 buffers.** Flakes are soft dots, so the overlay renders at 1x instead of Retina 2x with 2 drawables instead of 3: about 4x less GPU memory per screen.
- **Adaptive window polling on its own thread.** Reading the window list costs ~1 ms and can wait ~10 ms, so it never runs on the render thread. It polls 4 times a second when idle and every frame only while the mouse is down or something just moved.
- **Piles grow from a rate, not from flakes.** The GPU moves every flake; the CPU only knows how many land per second (~9) and adds snow as random bumps on whatever surface is exposed. A pile stops growing at 60% of its max height *on average*, so it stays lumpy.
- **Snow that settles by itself.** Piles are height maps with a sand-pile rule at 20 Hz, but every spot has its own random stickiness (0.7–2× the normal slope limit). Slumping stops on its own within seconds, keeps natural bumps, and can't build towers; piles at rest cost nothing.
- **Occlusion for free.** Windows are drawn into a depth buffer only, so snow on a window behind another is hidden by the GPU. On Apple GPUs that depth buffer is memoryless (tile memory, no RAM).
- **Jitter-proof window physics.** Window positions are sampled at 60 Hz out of sync with WindowServer, so a steady 400 pt/s drag reads as 3, 10, 6, 7, 3, 11 pt steps and "acceleration" swings ±10,000 pt/s². So a window's snow is one slab tested against where free-flying snow would be (position-based, with one sample of tolerance): it rides along, hops on a stop, and only breaks apart on a fast flick. Sideways, static and kinetic friction act on a smoothed window speed: no slip from jitter, a slide on a sudden stop. Every rule was replayed on measured window motion before it shipped, and `--selftest` keeps it that way.
- **Flakes remember landing in the shader.** One number per flake, written by the flake vertex shader itself, so there's no extra GPU pass.
- **Lumps fade by real distance.** Falling lumps thin out and are gone within 6–7 cm, measured with the display's physical size.
- **Dock without permissions.** The Dock's platter is computed the way the Dock lays itself out: icon size and items give its natural width (59 pt per icon at size 55), and when that doesn't fit the screen minus 40 pt per side it shrinks to fit. Checked against four measured Docks on two displays (within 1 pt); it follows the Dock as apps launch, quit, or get pinned.
- **A plow that only touches what it touches.** The cursor is a 10 pt circle following its real path; snow it passes through gathers into a gentle rounded hill that travels with it as its own layer (no eating or leaving bits of the snow under it). A full hill takes no more snow, and stops whole against a screen edge.
- **Prediction.** Window positions are extrapolated to the moment the frame reaches the screen, so snow doesn't trail a dragged window.
- **Santa costs nothing between visits.** He comes every 20–45 minutes; in between, the visit is one time check per frame. His sprites are drawn by Core Animation at full Retina sharpness (the snow draws at 1x) in a full-screen window that exists only while something moves; a resting gift lives in its own small window, and layers are only touched when the picture changed (it wiggles every ~5 s). Profiled, a whole visit costs about 0.3% of one core (0.6% for the wishing star, the busiest moment), and a resting gift or snowman nothing measurable. The art is one 1024×1000 sprite sheet, decoded when a visit starts and freed when it ends (memory goes back to idle): the team, the parachute, gifts in four shapes (classic, big square, 2:1, 3:1) and six wrappings (ruby, frost, candy cane, starry night, kraft, pine), and the surprises. Long gifts hang at a slant and land flat. The blizzard's extra flakes are stateless GPU particles like the rest and exist only while it lasts. Ropes are springs (each sags the way a rope of its length would at the current distance, through a lightly damped spring), and each reindeer gallops at its own rate, so the team never moves in lockstep.
- **Per-display frame pacing (macOS).** Each screen follows its own refresh rate. At the default 60 fps, a 120 Hz screen draws every other refresh. A 75 Hz screen draws on four out of five refreshes, averaging 60 fps. Changing just the refresh rate keeps the existing piles.
- **Zero cost when nobody's looking.** Drawing and window polling stop entirely while snow is off, the screen is locked, the screensaver runs or the displays sleep. Low Power Mode caps drawing at 30 fps, including during Space switches.
- **Each window's own corner, measured once.** Apps round their windows differently (Finder about 16 pt, Telegram about 29 pt) and macOS reports none of it: the window server keeps every window as a plain rectangle. With Precise Corners on, the first time a window shows up its top-left 40×40 pt are captured once (that window alone, without its shadow) and the transparency gives the curve; it's kept until the window closes. Snow covers the first two-thirds of the curve and tucks just behind its own window, while staying in that window's place among the others.
- **Space switches.** A window the system moves (coming back from another Space or a full-screen app) carries its snow locked on until it stops, and the frame rate goes up for those moments.
- **No permissions needed, no network.** By default only window rectangles are read (no titles, no pixels). It goes online only when you click Check for Updates (one request to GitHub's public release list; nothing about your Mac is sent). Precise Dock (Accessibility) and Precise Corners (Screen Recording) are optional; each is offered once, and nothing is saved or sent.

Measured on an Apple Silicon Mac with piles: about 2–5% of one CPU core (depends on system load) and 20–50 MB of memory at 60 fps.

## Install

### macOS

1. Download `Snowdrift-1.2.2.zip` from [Releases](../../releases) and unzip it.
2. Move **Snowdrift.app** to your Applications folder.
3. Open it. The first time, macOS says it can't check the app (it's signed by me, not notarized by Apple):
   open **System Settings → Privacy & Security**, scroll down, click **Open Anyway**, and confirm. You only do this once.
4. A ❄ appears in the menu bar. Turn on **Launch at Login** there if you want it every day.

Works on Apple Silicon and Intel Macs with macOS 14 or later. It needs no permissions (two optional ones make the Dock and corners exact) and uses no network (except Check for Updates, when you click it).

### Windows

1. Download `Snowdrift-windows-1.1.0.zip` from [Releases](../../releases) and unzip it anywhere (it's portable: one exe, nothing to install).
2. Double-click **Snowdrift.exe**. The first time, Windows SmartScreen may say it protected your PC (the exe isn't code-signed): click **More info → Run anyway**.
3. A ❄ appears in the tray (bottom-right; under **^** if hidden): the same menu as on the Mac. Tick **Launch at Login** there if you want it every day.

Windows 11 (Windows 10 should work), x64, any DirectX 11.1 graphics. Settings are kept in `snowdrift.ini` next to the exe. To remove it: untick Launch at Login, quit, delete the folder.

## Build

```bash
macos/scripts/build-app.sh 1.2.2      # → macos/dist/Snowdrift.app and Snowdrift-1.2.2.zip (universal, ad-hoc signed by its identifier, so permissions survive updates)
```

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
| `--fps F` | target per display, 1–120 (default 60); limited by that display and Low Power Mode, temporarily raised during Space switches |
| `--debug` | outline tracked windows and the Dock estimate (cyan top edge = snow surface), print stats on quit |
| `--lead L` | predict window positions L frames ahead, 0–5 (default 1) |
| `--snowrate R` | pile growth speed multiplier (default 1; 20 to see piles fast) |
| `--log` | print why snow leaves a window (tracking, slab breaking, sliding) |
| `--santa S` | send Santa S seconds after start |
| `--santa-every S` | a visit every S seconds, for testing |
| `--surprise NAME` / `--surprise-cycle` | every gift brings that surprise (snowman, blizzard, snowball, wish, cane) / each in turn, for testing |
| `--auto-open S` | landed gifts open themselves after S seconds (and snowmen get pushed over 3 s later), for testing |
| `--snapshots D` | save what the Santa visit draws (windows as plain boxes) as PNGs in folder D every 0.2 s |
| `--open` | open the Snowdrift window at launch |
| `--window-shots DIR` | save each section of the window as a PNG in DIR (the README pictures), then quit |
| `--busy-at P` | count CPU or GPU at P% as busy (default 85), to see the busy notice |
| `--pile-test F` | draw sample piles off-screen with the real shaders and save them 4× magnified as PNG `F` |
| `--selftest` | check snow physics, display pacing, update selection, gift landings, all five surprises and the cane’s pointer timing, then exit |

**The macOS window** (next release): choose ❄ → Open Snowdrift… or open the app again while it runs. While the window is open Snowdrift has a Dock icon and app menu. Close it to return to the menu bar. The ❄ menu keeps the quick actions: Open Snowdrift…, Snow on/off, Clear All Snow, Send Santa Now and Quit.

- **Home, Snow and Appearance** share a miniature desktop. Try different snowfall, wind, colour, flake size, depth, shading and motion settings. Choose whether snow settles on windows, the Dock and the screen bottom. With desktop snow off, Snow and Appearance show a still sample. Reduce Motion also keeps the preview still. The preview pauses when the window is hidden or minimized, and runs at up to 15 fps in Low Power Mode.
- **Santa & Gifts** sets the visit frequency and shows your illustrated collection, including each surprise’s odds and how many you’ve found. Santa’s Encore from older versions counts toward gifts opened, separately from candy canes. You can send Santa even with automatic visits off. Gifts still land with all three snow surfaces off.
- **Accuracy** offers two optional permissions: Accessibility for the Dock’s exact size and Screen Recording to measure each window’s corner once. Each is offered once. Nothing is saved or sent.
- **System** has Launch at Login, Show in Menu Bar, Hide from Screen Sharing, live resource usage and Warn When Mac Is Busy. If the CPU or GPU stays at 85% or more for 10 seconds, a notice shows what Snowdrift uses and offers to quit it, then stays quiet for 30 minutes.
- **About** shows the version and lets you check for updates.

Settings are remembered. Displays can be plugged in, removed or rearranged while it runs. The overlay never catches clicks; only a landed gift does (a hand cursor shows over it).

**Santa's visit:** every 20–45 minutes (first one 8–20 minutes after start) a sleigh and four reindeer cross the top third of a screen. 40% of the time the gift goes to the exposed top of a window picked at random, otherwise to the Dock (or taskbar) or the bottom of the screen; it lands on the snow there, rides its window, and fades after 10 minutes if nobody opens it. Clicking it brings one surprise:

| Surprise | Odds | What happens |
|---|---|---|
| Round snowman | 30% | stands on the window and waves; after 2 s, push him with the mouse and his snowballs tumble off and shatter into snow; melts after 4 minutes |
| Blizzard | 25% | 37 seconds of heavy, windy snow, five times as thick; piles grow fifty times as fast |
| Snowball fight | 25% | a snowman on the Dock or taskbar throws one at you: it splats on the glass, clings, slides down and drops into the snow; he stays |
| Wishing star | 12% | the sky darkens, a star streaks across shedding glitter, and "Make a wish" fades in |
| Magical candy cane | 8% | for 45 seconds a candy cane is your pointer: it leans as you move, sheds glitter and real snow that piles up, and taps its hook with a burst when you click (the real pointer is hidden meanwhile and comes back on its own even if the app quits) |

![Seven snowmen with different heights, faces and twig arms. One waves and another holds a snowball.](docs/images/snowmen.png)

*Snowmen in the next release (macOS and Windows).* Each has its own proportions, gaze, coal eyes and carrot. Each arm gets one of five twig shapes, its own length and a resting angle. The same twigs wave, throw a snowball and tumble with the middle ball when you push the snowman over. Scarves (20%), hats (12%) and buttons (25%) are independent, so just over half come without accessories.

## Code

The repo has one folder per platform: `macos/` (Swift), `windows/` (Rust), and `docs/`.

macOS files, under `macos/Sources/Snowdrift/` unless noted:

| File | Role |
|---|---|
| `main.swift` | startup, validated command-line options |
| `Controller.swift` | menu bar, settings, pause rules, displays, Dock refresh |
| `AppWindow.swift`, `SnowPreview.swift`, `GiftArtwork.swift` | the Snowdrift window (SwiftUI), miniature desktop and illustrated collection |
| `Snowpack.swift` | coordinates the snow: surfaces, piles, window motion, plow, growth, lumps, landing maps |
| `Model.swift` | surfaces, lumps, piles and the per-pile physics (slab, friction, plow hill, slumping) |
| `Physics.swift` | every tunable, in one place |
| `WindowTracker.swift` | window positions on a background thread (no permissions) |
| `Dock.swift` | the Dock's platter from its layout, or exactly via Accessibility |
| `CornerProbe.swift` | Precise Corners: each window's corner, measured once; the permission offer |
| `Renderer.swift`, `Shaders.swift` | Metal: shared GPU setup, per-screen drawing, the shaders |
| `Visit.swift` | Santa's visit: schedule, the team's motion and ropes, the gift's fall, landing and ride |
| `VisitView.swift`, `VisitAtlas.swift` | draws the visit with Core Animation; the sprite sheet (generated) |
| `SelfTest.swift` | `--selftest` |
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

[MIT](LICENSE)
